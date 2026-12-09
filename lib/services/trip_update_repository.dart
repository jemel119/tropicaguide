import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'trip_repository.dart';

class TripUpdateCommand {
  TripUpdateCommand({
    required this.id,
    required this.tripId,
    required this.expectedRevision,
    required this.draft,
    required List<String> removeStopIds,
  }) : removeStopIds = List.unmodifiable(removeStopIds);

  final String id;
  final String tripId;
  final int expectedRevision;
  final TripDraft draft;
  final List<String> removeStopIds;

  Map<String, dynamic> toRequest(String uid) {
    return {
      'schemaVersion': 1,
      'actorUid': uid,
      'tripId': tripId,
      'expectedRevision': expectedRevision,
      'action': 'update',
      'payload': {
        'title': draft.title,
        'startDate': draft.startDate,
        'endDate': draft.endDate,
        'budgetCents': draft.budgetCents,
        'removeStopIds': removeStopIds,
      },
    };
  }

  factory TripUpdateCommand.fromRequest(
    String id,
    String uid,
    Map<String, dynamic> data,
  ) {
    final tripId = data['tripId'];
    final revision = data['expectedRevision'];
    final payload = data['payload'];

    if (!_validId(id) ||
        data['schemaVersion'] != 1 ||
        data['actorUid'] != uid ||
        data['action'] != 'update' ||
        tripId is! String ||
        !_validId(tripId) ||
        revision is! int ||
        revision < 1 ||
        revision >= 9007199254740991 ||
        payload is! Map<String, dynamic>) {
      throw const TripFailure(
        'An earlier trip update contains invalid information.',
        terminal: true,
      );
    }

    final title = payload['title'];
    final startDate = payload['startDate'];
    final endDate = payload['endDate'];
    final budget = payload['budgetCents'];
    final removals = payload['removeStopIds'];

    if (title is! String ||
        startDate is! String ||
        endDate is! String ||
        budget is! int ||
        removals is! List ||
        removals.length > 8 ||
        removals.any((value) => value is! String || !_validId(value)) ||
        removals.toSet().length != removals.length) {
      throw const TripFailure(
        'The saved trip details are invalid.',
        terminal: true,
      );
    }

    final draft = TripDraft(
      title: title,
      startDate: startDate,
      endDate: endDate,
      budgetCents: budget,
    );

    draft.validate();

    return TripUpdateCommand(
      id: id,
      tripId: tripId,
      expectedRevision: revision,
      draft: draft,
      removeStopIds: removals.cast<String>(),
    );
  }

  static bool _validId(String value) {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }
}

abstract class TripUpdateRepository {
  String newRequestId(String uid);

  Future<TripUpdateCommand?> loadPending(String uid, String tripId);

  Future<int> submit(String uid, TripUpdateCommand command);
}

class FirestoreTripUpdateRepository implements TripUpdateRepository {
  FirestoreTripUpdateRepository(this._firestore);

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _requests(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('tripUpdateRequests');
  }

  @override
  String newRequestId(String uid) => _requests(uid).doc().id;

  @override
  Future<TripUpdateCommand?> loadPending(
    String uid,
    String tripId,
  ) async {
    try {
      final snapshot = await _requests(uid)
          .where('tripId', isEqualTo: tripId)
          .where('status', isEqualTo: 'pending')
          .orderBy('createdAt')
          .limit(1)
          .get(const GetOptions(source: Source.server));

      if (snapshot.metadata.isFromCache ||
          snapshot.metadata.hasPendingWrites) {
        throw const TripFailure(
          'Earlier trip updates could not be confirmed.',
        );
      }

      if (snapshot.docs.isEmpty) {
        return null;
      }

      final document = snapshot.docs.single;

      return TripUpdateCommand.fromRequest(
        document.id,
        uid,
        document.data(),
      );
    } on TripFailure {
      rethrow;
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'Earlier trip updates could not be checked.',
      );
    }
  }

  @override
  Future<int> submit(String uid, TripUpdateCommand command) async {
    final requestRef = _requests(uid).doc(command.id);
    final expected = command.toRequest(uid);

    try {
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(requestRef);
        final existing = snapshot.data();

        if (snapshot.exists) {
          if (existing == null ||
              expected.entries.any(
                (entry) =>
                    _canonical(existing[entry.key]) !=
                    _canonical(entry.value),
              )) {
            throw const TripFailure(
              'This request ID belongs to a different trip update.',
              terminal: true,
            );
          }

          return;
        }

        transaction.set(requestRef, {
          ...expected,
          'status': 'pending',
          'createdAt': FieldValue.serverTimestamp(),
        });
      });

      final completed = await requestRef
          .snapshots(includeMetadataChanges: true)
          .where((snapshot) {
            if (snapshot.metadata.isFromCache ||
                snapshot.metadata.hasPendingWrites) {
              return false;
            }

            final status = snapshot.data()?['status'];

            return status == 'succeeded' || status == 'rejected';
          })
          .timeout(const Duration(seconds: 30))
          .first;

      final result = completed.data()!;

      if (result['status'] == 'rejected') {
        final error = result['error'];

        throw TripFailure(
          error is String ? error : 'The trip update was rejected.',
          terminal: true,
        );
      }

      final revision = result['resultRevision'];
      final removed = result['removedStopIds'];

      if (revision is! int ||
          revision != command.expectedRevision + 1 ||
          removed is! List ||
          removed.length != command.removeStopIds.length ||
          removed.toSet().length != removed.length ||
          removed.any((id) => !command.removeStopIds.contains(id))) {
        throw const TripFailure(
          'The trip update could not be confirmed. Retry the same request.',
        );
      }

      return revision;
    } on TripFailure {
      rethrow;
    } on TimeoutException {
      throw const TripFailure(
        'Update confirmation is taking longer than expected. '
        'Retry the same request.',
      );
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'The trip update could not be confirmed. Retry the same request.',
      );
    }
  }

  static String _canonical(dynamic value) {
    dynamic normalize(dynamic input) {
      if (input is Map) {
        final keys = input.keys.cast<String>().toList()..sort();

        return {
          for (final key in keys) key: normalize(input[key]),
        };
      }

      if (input is List) {
        return input.map(normalize).toList();
      }

      return input;
    }

    return jsonEncode(normalize(value));
  }

  static TripFailure _failure(FirebaseException error) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthenticated':
        return const TripFailure(
          'Your trip-editing access could not be verified. '
          'Sign in again or reload.',
        );
      case 'unavailable':
      case 'deadline-exceeded':
        return const TripFailure(
          'Connect to the internet and retry.',
        );
      case 'aborted':
        return const TripFailure(
          'The trip is changing. Please retry.',
        );
      case 'failed-precondition':
        return const TripFailure(
          'Trip editing is not ready. '
          'A required index may still be building.',
        );
      default:
        return const TripFailure(
          'The trip update could not be confirmed. Please retry.',
        );
    }
  }
}
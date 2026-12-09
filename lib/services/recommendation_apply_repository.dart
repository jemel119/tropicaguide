import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'trip_repository.dart';

class RecommendationApplyCommand {
  const RecommendationApplyCommand({
    required this.id,
    required this.tripId,
    required this.expectedRevision,
    required this.recommendationId,
    required this.method,
    required this.alternativeIndex,
  });

  final String id;
  final String tripId;
  final int expectedRevision;
  final String recommendationId;
  final String method;
  final int? alternativeIndex;

  Map<String, dynamic> toRequest(String uid) {
    return {
      'schemaVersion': 1,
      'actorUid': uid,
      'tripId': tripId,
      'expectedRevision': expectedRevision,
      'action': 'apply',
      'payload': {
        'recommendationId': recommendationId,
        'method': method,
        'alternativeIndex': alternativeIndex,
      },
    };
  }

  factory RecommendationApplyCommand.fromRequest(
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
        data['action'] != 'apply' ||
        tripId is! String ||
        !_validId(tripId) ||
        revision is! int ||
        revision < 1 ||
        revision >= 9007199254740991 ||
        payload is! Map<String, dynamic>) {
      throw const TripFailure(
        'An earlier plan application request contains invalid information.',
        terminal: true,
      );
    }

    final recommendationId = payload['recommendationId'];
    final method = payload['method'];
    final index = payload['alternativeIndex'];

    if (recommendationId is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(recommendationId) ||
        method is! String ||
        !['fixed', 'greedy', 'beam'].contains(method) ||
        (method == 'beam'
            ? index is! int || index < 0 || index > 2
            : index != null)) {
      throw const TripFailure(
        'The selected recommendation is invalid.',
        terminal: true,
      );
    }

    return RecommendationApplyCommand(
      id: id,
      tripId: tripId,
      expectedRevision: revision,
      recommendationId: recommendationId,
      method: method,
      alternativeIndex: index as int?,
    );
  }

  static bool _validId(String value) {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }
}

abstract class RecommendationApplyRepository {
  String newRequestId(String uid);

  Future<RecommendationApplyCommand?> loadPending(
    String uid,
    String tripId,
  );

  Future<int> submit(
    String uid,
    RecommendationApplyCommand command,
  );
}

class FirestoreRecommendationApplyRepository
    implements RecommendationApplyRepository {
  FirestoreRecommendationApplyRepository(this._firestore);

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _requests(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('recommendationApplyRequests');
  }

  @override
  String newRequestId(String uid) => _requests(uid).doc().id;

  @override
  Future<RecommendationApplyCommand?> loadPending(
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
          'Earlier plan applications could not be confirmed.',
        );
      }

      if (snapshot.docs.isEmpty) {
        return null;
      }

      final document = snapshot.docs.single;

      return RecommendationApplyCommand.fromRequest(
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
        'Earlier plan applications could not be checked.',
      );
    }
  }

  bool _sameRequest(
    Map<String, dynamic> existing,
    Map<String, dynamic> expected,
  ) {
    final existingPayload = existing['payload'];
    final expectedPayload = expected['payload'];

    if (existingPayload is! Map || expectedPayload is! Map) {
      return false;
    }

    for (final key in [
      'schemaVersion',
      'actorUid',
      'tripId',
      'expectedRevision',
      'action',
    ]) {
      if (existing[key] != expected[key]) {
        return false;
      }
    }

    if (existingPayload.length != expectedPayload.length) {
      return false;
    }

    return expectedPayload.entries.every(
      (entry) =>
          existingPayload.containsKey(entry.key) &&
          existingPayload[entry.key] == entry.value,
    );
  }

  @override
  Future<int> submit(
    String uid,
    RecommendationApplyCommand command,
  ) async {
    final requestRef = _requests(uid).doc(command.id);
    final expected = command.toRequest(uid);

    try {
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(requestRef);
        final existing = snapshot.data();

        if (snapshot.exists) {
          if (existing == null || !_sameRequest(existing, expected)) {
            throw const TripFailure(
              'This request ID belongs to a different plan application.',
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
          error is String
              ? error
              : 'The selected plan could not be applied.',
          terminal: true,
        );
      }

      final revision = result['resultRevision'];

      if (revision is! int ||
          revision != command.expectedRevision + 1 ||
          result['recommendationId'] != command.recommendationId) {
        throw const TripFailure(
          'Plan application could not be confirmed. '
          'Retry the same request.',
        );
      }

      return revision;
    } on TripFailure {
      rethrow;
    } on TimeoutException {
      throw const TripFailure(
        'Application confirmation is taking longer than expected. '
        'Retry the same request.',
      );
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'Plan application could not be confirmed. '
        'Retry the same request.',
      );
    }
  }

  static TripFailure _failure(FirebaseException error) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthenticated':
        return const TripFailure(
          'Your trip access could not be verified. '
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
          'Plan application is not ready. '
          'A required index may still be building.',
        );
      default:
        return const TripFailure(
          'Plan application could not be confirmed. Please retry.',
        );
    }
  }
}
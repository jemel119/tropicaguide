import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'trip_repository.dart';

class TripDeleteCommand {
  const TripDeleteCommand({
    required this.id,
    required this.tripId,
    required this.expectedRevision,
  });

  final String id;
  final String tripId;
  final int expectedRevision;

  Map<String, dynamic> toRequest(String uid) {
    return {
      'schemaVersion': 1,
      'actorUid': uid,
      'tripId': tripId,
      'expectedRevision': expectedRevision,
      'action': 'delete',
      'payload': <String, dynamic>{},
    };
  }

  factory TripDeleteCommand.fromRequest(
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
        data['action'] != 'delete' ||
        tripId is! String ||
        !_validId(tripId) ||
        revision is! int ||
        revision < 1 ||
        revision >= 9007199254740991 ||
        payload is! Map ||
        payload.isNotEmpty) {
      throw const TripFailure(
        'An earlier trip deletion request contains invalid information.',
        terminal: true,
      );
    }

    return TripDeleteCommand(
      id: id,
      tripId: tripId,
      expectedRevision: revision,
    );
  }

  static bool _validId(String value) {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }
}

abstract class TripDeleteRepository {
  String newRequestId(String uid);

  Future<TripDeleteCommand?> loadPending(String uid, String tripId);

  Future<void> submit(String uid, TripDeleteCommand command);
}

class FirestoreTripDeleteRepository implements TripDeleteRepository {
  FirestoreTripDeleteRepository(this._firestore);

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _requests(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('tripDeleteRequests');
  }

  @override
  String newRequestId(String uid) => _requests(uid).doc().id;

  @override
  Future<TripDeleteCommand?> loadPending(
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
          'Earlier deletion requests could not be confirmed.',
        );
      }

      if (snapshot.docs.isEmpty) {
        return null;
      }

      final document = snapshot.docs.single;

      return TripDeleteCommand.fromRequest(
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
        'Earlier deletion requests could not be checked.',
      );
    }
  }

  bool _sameRequest(
    Map<String, dynamic> existing,
    Map<String, dynamic> expected,
  ) {
    final payload = existing['payload'];

    if (payload is! Map || payload.isNotEmpty) {
      return false;
    }

    return [
      'schemaVersion',
      'actorUid',
      'tripId',
      'expectedRevision',
      'action',
    ].every((key) => existing[key] == expected[key]);
  }

  @override
  Future<void> submit(
    String uid,
    TripDeleteCommand command,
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
              'This request ID belongs to a different deletion request.',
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
          error is String ? error : 'Trip deletion was rejected.',
          terminal: true,
        );
      }

      if (result['phase'] != 'complete' ||
          result['resultRevision'] != command.expectedRevision + 1) {
        throw const TripFailure(
          'Deletion could not be confirmed. Retry the same request.',
        );
      }
    } on TripFailure {
      rethrow;
    } on TimeoutException {
      throw const TripFailure(
        'Deletion may still be running. '
        'Retry the same request to check its result.',
      );
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'Deletion could not be confirmed. Retry the same request.',
      );
    }
  }

  static TripFailure _failure(FirebaseException error) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthenticated':
        return const TripFailure(
          'Your deletion-request access could not be verified. '
          'Sign in again and retry.',
        );
      case 'unavailable':
      case 'deadline-exceeded':
        return const TripFailure(
          'Connect to the internet and retry the same request.',
        );
      case 'aborted':
        return const TripFailure(
          'The trip is changing. Please retry.',
        );
      case 'failed-precondition':
        return const TripFailure(
          'Trip deletion is not ready. '
          'A required index may still be building.',
        );
      default:
        return const TripFailure(
          'Deletion could not be confirmed. Retry the same request.',
        );
    }
  }
}
import 'package:cloud_firestore/cloud_firestore.dart';

class PendingTripDeletion {
  const PendingTripDeletion({
    required this.requestId,
    required this.tripId,
    required this.cleanupStarted,
  });

  final String requestId;
  final String tripId;
  final bool cleanupStarted;
}

class TripDeletionRecoveryFeed {
  const TripDeletionRecoveryFeed({
    required this.requests,
    required this.fromCache,
    required this.hasMore,
  });

  final List<PendingTripDeletion> requests;
  final bool fromCache;
  final bool hasMore;
}

abstract class TripDeletionRecoveryRepository {
  Stream<TripDeletionRecoveryFeed> watchPending(String uid);
}

class FirestoreTripDeletionRecoveryRepository
    implements TripDeletionRecoveryRepository {
  FirestoreTripDeletionRecoveryRepository(this._firestore);

  final FirebaseFirestore _firestore;

  static bool _validId(Object? value) {
    return value is String &&
        RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }

  @override
  Stream<TripDeletionRecoveryFeed> watchPending(String uid) {
    if (!_validId(uid)) {
      throw ArgumentError('The account identifier is invalid.');
    }

    return _firestore
        .collection('users')
        .doc(uid)
        .collection('tripDeleteRequests')
        .where('status', isEqualTo: 'pending')
        .limit(26)
        .snapshots(includeMetadataChanges: true)
        .map((snapshot) {
          final requests = <PendingTripDeletion>[];

          for (final document in snapshot.docs.take(25)) {
            final data = document.data();
            final tripId = data['tripId'];
            final phase = data['phase'];
            final revision = data['expectedRevision'];

            if (!_validId(document.id) ||
                !_validId(tripId) ||
                data['schemaVersion'] != 1 ||
                data['actorUid'] != uid ||
                data['action'] != 'delete' ||
                revision is! int ||
                revision < 1 ||
                (phase != null && phase != 'cleanup')) {
              throw StateError(
                'A pending trip deletion has an invalid record.',
              );
            }

            requests.add(
              PendingTripDeletion(
                requestId: document.id,
                tripId: tripId as String,
                cleanupStarted: phase == 'cleanup',
              ),
            );
          }

          return TripDeletionRecoveryFeed(
            requests: List.unmodifiable(requests),
            fromCache: snapshot.metadata.isFromCache,
            hasMore: snapshot.docs.length > 25,
          );
        });
  }
}
import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/discovery_activity.dart';

class DiscoveryFailure implements Exception {
  const DiscoveryFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

class DiscoveryFeed {
  const DiscoveryFeed({
    required this.activities,
    required this.fromCache,
    required this.invalidRecordCount,
  });

  final List<DiscoveryActivity> activities;
  final bool fromCache;
  final int invalidRecordCount;

  List<DiscoveryActivity> filtered({
    String? category,
    int? maximumCostCents,
    bool requiresStepFree = false,
  }) {
    return List.unmodifiable(
      activities.where(
        (activity) => activity.matches(
          destination: 'atlanta',
          selectedCategory: category,
          maximumCostCents: maximumCostCents,
          requiresStepFree: requiresStepFree,
        ),
      ),
    );
  }
}

abstract class DiscoveryRepository {
  Stream<DiscoveryFeed> watchAtlanta();
}

class FirestoreDiscoveryRepository implements DiscoveryRepository {
  FirestoreDiscoveryRepository(this._firestore);

  final FirebaseFirestore _firestore;

  static const maximumActivities = 12;

  @override
  Stream<DiscoveryFeed> watchAtlanta() {
    return _firestore
        .collection('activities')
        .where('destinationId', isEqualTo: 'atlanta')
        .orderBy(FieldPath.documentId)
        .limit(maximumActivities + 1)
        .snapshots(includeMetadataChanges: true)
        .map(_readFeed)
        .handleError((Object error, StackTrace stackTrace) {
          if (error is DiscoveryFailure) {
            throw error;
          }

          if (error is FirebaseException) {
            throw _failure(error);
          }

          throw const DiscoveryFailure(
            'Activities could not be loaded. Please retry.',
          );
        });
  }

  DiscoveryFeed _readFeed(
    QuerySnapshot<Map<String, dynamic>> snapshot,
  ) {
    if (snapshot.docs.length > maximumActivities) {
      throw const DiscoveryFailure(
        'The Atlanta catalog exceeds the 12-activity pilot limit. '
        'The catalog needs to be corrected before browsing.',
      );
    }

    final activities = <DiscoveryActivity>[];
    var invalidRecordCount = 0;

    for (final document in snapshot.docs) {
      final data = Map<String, dynamic>.from(document.data());
      final verifiedAt = data['verifiedAt'];

      if (verifiedAt is! Timestamp) {
        invalidRecordCount += 1;
        continue;
      }

      data['verifiedAt'] = verifiedAt.toDate();

      try {
        activities.add(
          DiscoveryActivity.fromMap(document.id, data),
        );
      } on ActivityDataException {
        invalidRecordCount += 1;
      }
    }

    activities.sort((first, second) {
      final titleOrder = first.title.toLowerCase().compareTo(
        second.title.toLowerCase(),
      );

      return titleOrder != 0
          ? titleOrder
          : first.id.compareTo(second.id);
    });

    return DiscoveryFeed(
      activities: List.unmodifiable(activities),
      fromCache: snapshot.metadata.isFromCache,
      invalidRecordCount: invalidRecordCount,
    );
  }

  static DiscoveryFailure _failure(FirebaseException error) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthenticated':
        return const DiscoveryFailure(
          'Activity access could not be verified. '
          'Sign in again and retry.',
        );
      case 'unavailable':
      case 'deadline-exceeded':
        return const DiscoveryFailure(
          'Connect to the internet and retry loading activities.',
        );
      case 'failed-precondition':
        return const DiscoveryFailure(
          'The activity catalog is not ready. '
          'Its required index may still be building.',
        );
      default:
        return const DiscoveryFailure(
          'Activities could not be loaded. Please retry.',
        );
    }
  }
}
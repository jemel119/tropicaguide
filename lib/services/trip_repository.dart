import 'package:cloud_firestore/cloud_firestore.dart';

class TripFailure implements Exception {
  const TripFailure(this.message, {this.terminal = false});

  final String message;
  final bool terminal;
}

class TripDraft {
  const TripDraft({
    required this.title,
    required this.startDate,
    required this.endDate,
    required this.budgetCents,
  });

  final String title;
  final String startDate;
  final String endDate;
  final int budgetCents;

  Map<String, dynamic> toMap() => {
    'title': title.trim(),
    'startDate': startDate,
    'endDate': endDate,
    'budgetCents': budgetCents,
  };

  factory TripDraft.fromMap(Map<String, dynamic> data) => TripDraft(
    title: data['title'] as String,
    startDate: data['startDate'] as String,
    endDate: data['endDate'] as String,
    budgetCents: data['budgetCents'] as int,
  );

  static DateTime? parseDate(String value) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
      return null;
    }

    final date = DateTime.tryParse('${value}T00:00:00Z');

    if (date == null || date.toIso8601String().substring(0, 10) != value) {
      return null;
    }

    return date;
  }

  void validate() {
    if (title.trim().length < 2 || title.trim().length > 80) {
      throw const TripFailure('Use 2 to 80 characters for the trip title.');
    }

    final start = parseDate(startDate);
    final end = parseDate(endDate);

    if (start == null || end == null || end.isBefore(start)) {
      throw const TripFailure('Choose valid dates in the correct order.');
    }

    if (end.difference(start).inDays > 2) {
      throw const TripFailure('Choose a trip lasting 1 to 3 days.');
    }

    if (budgetCents < 0 || budgetCents > 9007199254740991) {
      throw const TripFailure('Enter a valid non-negative trip budget.');
    }
  }
}

class PendingTrip {
  const PendingTrip(this.id, this.draft);

  final String id;
  final TripDraft draft;
}

class TripSummary {
  const TripSummary({
    required this.id,
    required this.title,
    required this.startDate,
    required this.endDate,
    required this.budgetCents,
  });

  final String id;
  final String title;
  final String startDate;
  final String endDate;
  final int budgetCents;
}

class TripFeed {
  const TripFeed(this.trips, {this.fromCache = false});

  final List<TripSummary> trips;
  final bool fromCache;
}

abstract class TripRepository {
  String newRequestId(String uid);

  Stream<TripFeed> watchTrips(String uid);

  Future<PendingTrip?> loadPending(String uid);

  Future<String> submit(String uid, String requestId, TripDraft draft);
}

class FirestoreTripRepository implements TripRepository {
  FirestoreTripRepository(this._firestore);

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _requests(String uid) =>
      _firestore.collection('users').doc(uid).collection('tripRequests');

  @override
  String newRequestId(String uid) => _requests(uid).doc().id;

  @override
  Stream<TripFeed> watchTrips(String uid) => _firestore
      .collection('trips')
      .where('memberIds', arrayContains: uid)
      .orderBy('updatedAt', descending: true)
      .limit(25)
      .snapshots(includeMetadataChanges: true)
      .map(
        (snapshot) => TripFeed(
          snapshot.docs.map((doc) {
            final data = doc.data();

            return TripSummary(
              id: doc.id,
              title: data['title'] as String,
              startDate: data['startDate'] as String,
              endDate: data['endDate'] as String,
              budgetCents: data['budgetCents'] as int,
            );
          }).toList(),
          fromCache: snapshot.metadata.isFromCache,
        ),
      );

  @override
  Future<PendingTrip?> loadPending(String uid) => _request(() async {
    final result = await _requests(uid)
        .where('status', isEqualTo: 'pending')
        .orderBy('createdAt')
        .limit(1)
        .get(const GetOptions(source: Source.server));

    if (result.metadata.hasPendingWrites) {
      throw const TripFailure(
        'Wait for the earlier request to finish syncing.',
      );
    }

    if (result.docs.isEmpty) {
      return null;
    }

    final doc = result.docs.first;

    return PendingTrip(
      doc.id,
      TripDraft.fromMap(
        Map<String, dynamic>.from(doc.data()['payload'] as Map),
      ),
    );
  });

  @override
  Future<String> submit(String uid, String requestId, TripDraft draft) =>
      _request(() async {
        draft.validate();

        final ref = _requests(uid).doc(requestId);
        final payload = draft.toMap();

        await _firestore.runTransaction((transaction) async {
          final existing = await transaction.get(ref);

          if (existing.exists) {
            final data = existing.data()!;
            final original = data['payload'] as Map;

            if (data['actorUid'] != uid ||
                payload.keys.any((key) => original[key] != payload[key])) {
              throw const TripFailure(
                'The request ID belongs to different trip details.',
                terminal: true,
              );
            }

            return;
          }

          transaction.set(ref, {
            'schemaVersion': 1,
            'actorUid': uid,
            'status': 'pending',
            'payload': payload,
            'createdAt': FieldValue.serverTimestamp(),
          });
        });

        final completed = await ref
            .snapshots(includeMetadataChanges: true)
            .where((snapshot) {
              final data = snapshot.data();

              return snapshot.exists &&
                  !snapshot.metadata.isFromCache &&
                  !snapshot.metadata.hasPendingWrites &&
                  (data?['status'] == 'succeeded' ||
                      data?['status'] == 'rejected');
            })
            .timeout(
              const Duration(seconds: 30),
              onTimeout: (sink) {
                sink.addError(
                  const TripFailure(
                    'The request is still unresolved. Retry the same request '
                    'to check its result.',
                  ),
                );
                sink.close();
              },
            )
            .first;

        final data = completed.data()!;

        if (data['status'] == 'rejected') {
          throw TripFailure(
            data['error'] as String? ?? 'The trip request was rejected.',
            terminal: true,
          );
        }

        final tripId = data['tripId'];

        if (tripId is! String || tripId.isEmpty) {
          throw const TripFailure('The trip result could not be confirmed.');
        }

        return tripId;
      });

  Future<T> _request<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on TripFailure {
      rethrow;
    } on FirebaseException catch (error) {
      final message = switch (error.code) {
        'permission-denied' =>
          'This account cannot access the requested trip data.',
        'failed-precondition' =>
          'The trip indexes are not ready. Wait for deployment to finish '
              'and retry.',
        _ => 'Connect to the internet and retry the same request.',
      };

      throw TripFailure(message);
    } catch (_) {
      throw const TripFailure(
        'The trip request could not finish. Please retry.',
      );
    }
  }
}

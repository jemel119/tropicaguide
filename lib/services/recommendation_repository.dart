import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'trip_repository.dart';

class RecommendationCommand {
  RecommendationCommand({
    required this.id,
    required this.tripId,
    required this.expectedRevision,
    required Map<String, dynamic> options,
  }) : _encodedOptions = jsonEncode(options);

  final String id;
  final String tripId;
  final int expectedRevision;
  final String _encodedOptions;

  Map<String, dynamic> get options =>
      Map<String, dynamic>.from(jsonDecode(_encodedOptions) as Map);

  Map<String, dynamic> toRequest(String uid) {
    return {
      'schemaVersion': 1,
      'actorUid': uid,
      'tripId': tripId,
      'expectedRevision': expectedRevision,
      'action': 'generate',
      'payload': options,
    };
  }

  factory RecommendationCommand.fromRequest(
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
        data['action'] != 'generate' ||
        tripId is! String ||
        !_validId(tripId) ||
        revision is! int ||
        revision < 1 ||
        revision >= 9007199254740991 ||
        payload is! Map<String, dynamic> ||
        payload['mode'] != 'simulated') {
      throw const TripFailure(
        'An earlier recommendation request contains invalid information.',
        terminal: true,
      );
    }

    return RecommendationCommand(
      id: id,
      tripId: tripId,
      expectedRevision: revision,
      options: payload,
    );
  }

  static bool _validId(String value) {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }
}

class RecommendationRecord {
  RecommendationRecord._({
    required this.id,
    required this.inputRevision,
    required this.status,
    required this.createdAt,
    required String comparison,
    required String inputSnapshot,
  }) : _encodedComparison = comparison,
       _encodedInputSnapshot = inputSnapshot;

  final String id;
  final int inputRevision;
  final String status;
  final DateTime createdAt;

  final String _encodedComparison;
  final String _encodedInputSnapshot;

  Map<String, dynamic> get comparison =>
      Map<String, dynamic>.from(jsonDecode(_encodedComparison) as Map);

  Map<String, dynamic> get inputSnapshot =>
      Map<String, dynamic>.from(jsonDecode(_encodedInputSnapshot) as Map);

  factory RecommendationRecord.fromMap(
    String id,
    Map<String, dynamic> data,
  ) {
    final revision = data['inputRevision'];
    final status = data['status'];
    final createdAt = data['createdAt'];
    final comparison = data['comparison'];
    final inputSnapshot = data['inputSnapshot'];
    final inputFingerprint = data['inputFingerprint'];

    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
        data['schemaVersion'] != 1 ||
        revision is! int ||
        revision < 1 ||
        status is! String ||
        !['ready', 'no-plan'].contains(status) ||
        createdAt is! Timestamp ||
        comparison is! Map<String, dynamic> ||
        comparison['status'] != status ||
        comparison['methods'] is! Map ||
        inputSnapshot is! Map<String, dynamic> ||
        inputSnapshot['provenance'] is! Map ||
        inputFingerprint is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(inputFingerprint)) {
      throw const TripFailure(
        'A recommendation contains invalid information.',
        terminal: true,
      );
    }

    return RecommendationRecord._(
      id: id,
      inputRevision: revision,
      status: status,
      createdAt: createdAt.toDate().toUtc(),
      comparison: jsonEncode(comparison),
      inputSnapshot: jsonEncode(inputSnapshot),
    );
  }
}

class RecommendationFeed {
  const RecommendationFeed({
    required this.records,
    required this.fromCache,
  });

  final List<RecommendationRecord> records;
  final bool fromCache;
}

abstract class RecommendationRepository {
  String newRequestId(String uid);

  Stream<RecommendationFeed> watchLatest(String tripId);

  Future<RecommendationCommand?> loadPending(
    String uid,
    String tripId,
  );

  Future<RecommendationRecord> load(
    String tripId,
    String recommendationId,
  );

  Future<RecommendationRecord> submit(
    String uid,
    RecommendationCommand command,
  );
}

class FirestoreRecommendationRepository
    implements RecommendationRepository {
  FirestoreRecommendationRepository(this._firestore);

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _requests(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('recommendationRequests');
  }

  CollectionReference<Map<String, dynamic>> _results(String tripId) {
    return _firestore
        .collection('trips')
        .doc(tripId)
        .collection('recommendations');
  }

  @override
  String newRequestId(String uid) => _requests(uid).doc().id;

  @override
  Stream<RecommendationFeed> watchLatest(String tripId) {
    return _results(tripId)
        .orderBy('createdAt', descending: true)
        .limit(5)
        .snapshots(includeMetadataChanges: true)
        .map(
          (snapshot) => RecommendationFeed(
            records: List.unmodifiable(
              snapshot.docs.map(
                (document) => RecommendationRecord.fromMap(
                  document.id,
                  document.data(),
                ),
              ),
            ),
            fromCache: snapshot.metadata.isFromCache,
          ),
        )
        .handleError(_streamError);
  }

  @override
  Future<RecommendationCommand?> loadPending(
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
          'Earlier recommendation requests could not be confirmed.',
        );
      }

      if (snapshot.docs.isEmpty) {
        return null;
      }

      final document = snapshot.docs.single;

      return RecommendationCommand.fromRequest(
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
        'Earlier recommendation requests could not be checked.',
      );
    }
  }

  @override
  Future<RecommendationRecord> load(
    String tripId,
    String recommendationId,
  ) async {
    try {
      final snapshot = await _results(tripId)
          .doc(recommendationId)
          .get(const GetOptions(source: Source.server));

      if (!snapshot.exists ||
          snapshot.metadata.isFromCache ||
          snapshot.metadata.hasPendingWrites) {
        throw const TripFailure(
          'The recommendation result could not be confirmed. Please retry.',
        );
      }

      return RecommendationRecord.fromMap(
        snapshot.id,
        snapshot.data()!,
      );
    } on TripFailure {
      rethrow;
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'The recommendation could not be loaded. Please retry.',
      );
    }
  }

  @override
  Future<RecommendationRecord> submit(
    String uid,
    RecommendationCommand command,
  ) async {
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
              'This request ID belongs to a different recommendation request.',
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
              : 'The recommendation request was rejected.',
          terminal: true,
        );
      }

      final recommendationId = result['recommendationId'];

      if (recommendationId is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(recommendationId)) {
        throw const TripFailure(
          'The recommendation result could not be confirmed. '
          'Retry the same request.',
        );
      }

      final record = await load(command.tripId, recommendationId);

      if (record.inputRevision != command.expectedRevision) {
        throw const TripFailure(
          'The recommendation revision could not be confirmed. '
          'Retry the same request.',
        );
      }

      return record;
    } on TripFailure {
      rethrow;
    } on TimeoutException {
      throw const TripFailure(
        'Planning confirmation is taking longer than expected. '
        'Retry the same request.',
      );
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'The recommendation could not be confirmed. '
        'Retry the same request.',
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

  static void _streamError(Object error, StackTrace stackTrace) {
    if (error is TripFailure) {
      throw error;
    }

    if (error is FirebaseException) {
      throw _failure(error);
    }

    throw const TripFailure(
      'Recommendation information could not be loaded.',
    );
  }

  static TripFailure _failure(FirebaseException error) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthenticated':
        return const TripFailure(
          'Your recommendation access could not be verified. '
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
          'The recommendation service is not ready. '
          'A required index may still be building.',
        );
      default:
        return const TripFailure(
          'The recommendation result could not be confirmed. Please retry.',
        );
    }
  }
}
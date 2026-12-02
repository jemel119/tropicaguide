import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/itinerary_stop.dart';
import 'trip_repository.dart';

class TripItinerary {
  const TripItinerary({
    required this.tripId,
    required this.title,
    required this.startDate,
    required this.endDate,
    required this.budgetCents,
    required this.revision,
    required this.role,
    required this.stops,
  });

  final String tripId;
  final String title;
  final String startDate;
  final String endDate;
  final int budgetCents;
  final int revision;
  final String role;
  final List<ItineraryStop> stops;

  bool get canEdit => role == 'owner' || role == 'editor';

  int get estimatedCostCents =>
      stops.fold(0, (total, stop) => total + stop.costCents);
}

class ItineraryCommand {
  ItineraryCommand({
    required this.id,
    required this.tripId,
    required this.expectedRevision,
    required this.action,
    required Map<String, dynamic> payload,
  }) : _encodedPayload = jsonEncode(payload);

  final String id;
  final String tripId;
  final int expectedRevision;
  final String action;
  final String _encodedPayload;

  Map<String, dynamic> get payload =>
      Map<String, dynamic>.from(jsonDecode(_encodedPayload) as Map);

  Map<String, dynamic> toRequest(String uid) {
    return {
      'schemaVersion': 1,
      'actorUid': uid,
      'tripId': tripId,
      'expectedRevision': expectedRevision,
      'action': action,
      'payload': payload,
    };
  }

  factory ItineraryCommand.fromRequest(
    String id,
    String uid,
    Map<String, dynamic> data,
  ) {
    final tripId = data['tripId'];
    final revision = data['expectedRevision'];
    final action = data['action'];
    final payload = data['payload'];

    if (data['schemaVersion'] != 1 ||
        data['actorUid'] != uid ||
        !_validId(id) ||
        tripId is! String ||
        !_validId(tripId) ||
        revision is! int ||
        revision < 1 ||
        revision >= 9007199254740991 ||
        action is! String ||
        !['add', 'update', 'remove', 'reorder'].contains(action) ||
        payload is! Map<String, dynamic>) {
      throw const TripFailure(
        'An earlier itinerary request contains invalid data.',
        terminal: true,
      );
    }

    return ItineraryCommand(
      id: id,
      tripId: tripId,
      expectedRevision: revision,
      action: action,
      payload: payload,
    );
  }

  static bool _validId(String value) {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }
}

abstract class ItineraryRepository {
  String newRequestId(String uid);

  Stream<TripItinerary> watch(String uid, String tripId);

  Future<TripItinerary> load(String uid, String tripId);

  Future<ItineraryCommand?> loadPending(String uid, String tripId);

  Future<int> submit(String uid, ItineraryCommand command);
}

class FirestoreItineraryRepository implements ItineraryRepository {
  FirestoreItineraryRepository(this._firestore);

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _requests(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('itineraryRequests');
  }

  @override
  String newRequestId(String uid) => _requests(uid).doc().id;

  @override
  Stream<TripItinerary> watch(String uid, String tripId) {
    return _firestore
        .collection('trips')
        .doc(tripId)
        .snapshots()
        .asyncMap((_) => load(uid, tripId));
  }

  @override
  Future<ItineraryCommand?> loadPending(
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
          'Earlier itinerary requests could not be confirmed. '
          'Connect and retry.',
        );
      }

      if (snapshot.docs.isEmpty) {
        return null;
      }

      final document = snapshot.docs.single;

      return ItineraryCommand.fromRequest(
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
        'Earlier itinerary requests could not be checked. Please retry.',
      );
    }
  }

  @override
  Future<TripItinerary> load(String uid, String tripId) async {
    final tripRef = _firestore.collection('trips').doc(tripId);

    try {
      return await _firestore.runTransaction((transaction) async {
        final tripSnapshot = await transaction.get(tripRef);
        final trip = tripSnapshot.data();

        if (!tripSnapshot.exists || trip == null) {
          throw const TripFailure(
            'This trip is no longer available.',
            terminal: true,
          );
        }

        final memberSnapshot = await transaction.get(
          tripRef.collection('members').doc(uid),
        );
        final member = memberSnapshot.data();

        final title = trip['title'];
        final startDate = trip['startDate'];
        final endDate = trip['endDate'];
        final budgetCents = trip['budgetCents'];
        final revision = trip['revision'];
        final orderedStopIds = trip['orderedStopIds'];
        final memberIds = trip['memberIds'];
        final role = member?['role'];

        if (member == null ||
            member['invitationStatus'] != 'accepted' ||
            memberIds is! List ||
            !memberIds.contains(uid) ||
            !['owner', 'editor', 'viewer'].contains(role)) {
          throw const TripFailure(
            'You no longer have access to this trip.',
            terminal: true,
          );
        }

        if (title is! String ||
            startDate is! String ||
            endDate is! String ||
            budgetCents is! int ||
            budgetCents < 0 ||
            revision is! int ||
            revision < 1 ||
            orderedStopIds is! List ||
            orderedStopIds.length > 8 ||
            orderedStopIds.any(
              (id) =>
                  id is! String ||
                  !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id),
            ) ||
            orderedStopIds.toSet().length != orderedStopIds.length) {
          throw const TripFailure(
            'This trip contains invalid itinerary data.',
            terminal: true,
          );
        }

        final stops = <ItineraryStop>[];

        for (final id in orderedStopIds.cast<String>()) {
          final snapshot = await transaction.get(
            tripRef.collection('stops').doc(id),
          );
          final data = snapshot.data();

          if (!snapshot.exists || data == null) {
            throw const TripFailure(
              'An itinerary activity is missing. Reload the trip.',
              terminal: true,
            );
          }

          final stop = ItineraryStop.fromMap(id, data);

          stop.validate(
            tripStartDate: startDate,
            tripEndDate: endDate,
          );

          stops.add(stop);
        }

        return TripItinerary(
          tripId: tripId,
          title: title,
          startDate: startDate,
          endDate: endDate,
          budgetCents: budgetCents,
          revision: revision,
          role: role as String,
          stops: List.unmodifiable(stops),
        );
      });
    } on TripFailure {
      rethrow;
    } on ItineraryValidationException catch (error) {
      throw TripFailure(error.message, terminal: true);
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'The itinerary could not be loaded. Please retry.',
      );
    }
  }

  @override
  Future<int> submit(String uid, ItineraryCommand command) async {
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
              'This request ID belongs to a different change.',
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
        final message = result['error'];

        throw TripFailure(
          message is String
              ? message
              : 'This itinerary change was rejected.',
          terminal: true,
        );
      }

      final revision = result['resultRevision'];

      if (revision is! int ||
          revision != command.expectedRevision + 1) {
        throw const TripFailure(
          'The change result could not be confirmed. '
          'Retry the same request.',
        );
      }

      return revision;
    } on TripFailure {
      rethrow;
    } on TimeoutException {
      throw const TripFailure(
        'Confirmation is taking longer than expected. '
        'Retry to check the same request.',
      );
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'The change could not be confirmed. Retry the same request.',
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
          'Your access could not be verified. '
          'Sign in again or reload the trip.',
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
          'The itinerary service is not ready. '
          'Its required index may still be building.',
        );
      default:
        return const TripFailure(
          'The itinerary could not be confirmed. Please retry.',
        );
    }
  }
}
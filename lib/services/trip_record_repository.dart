import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/itinerary_stop.dart';
import 'packing_repository.dart';

class TripRecordFailure implements Exception {
  const TripRecordFailure(this.message, {this.requiresReload = false});

  final String message;
  final bool requiresReload;
}

enum TripRecordKind { stops, packing }

class TripRecord {
  const TripRecord({
    required this.id,
    required this.title,
    required this.detail,
  });

  final String id;
  final String title;
  final String detail;
}

class TripRecordCursor {
  const TripRecordCursor({
    required this.tripId,
    required this.kind,
    required this.tripRevision,
    required this.listRevision,
    required this.lastId,
  });

  final String tripId;
  final TripRecordKind kind;
  final int tripRevision;
  final int listRevision;
  final String lastId;
}

class TripRecordPage {
  const TripRecordPage({
    required this.records,
    required this.nextCursor,
  });

  final List<TripRecord> records;
  final TripRecordCursor? nextCursor;
}

abstract class TripRecordRepository {
  Future<TripRecordPage> loadPage(
    String uid,
    String tripId,
    TripRecordKind kind, {
    TripRecordCursor? cursor,
  });
}

class FirestoreTripRecordRepository implements TripRecordRepository {
  FirestoreTripRecordRepository(this._firestore);

  final FirebaseFirestore _firestore;

  static const pageSize = 25;
  static const _server = GetOptions(source: Source.server);

  bool _validId(String value) {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }

  int _revision(Object? value) {
    if (value is! int || value < 0 || value > 9007199254740991) {
      throw const TripRecordFailure('A record version is invalid.');
    }

    return value;
  }

  @override
  Future<TripRecordPage> loadPage(
    String uid,
    String tripId,
    TripRecordKind kind, {
    TripRecordCursor? cursor,
  }) async {
    if (!_validId(uid) ||
        !_validId(tripId) ||
        (cursor != null &&
            (cursor.tripId != tripId ||
                cursor.kind != kind ||
                !_validId(cursor.lastId)))) {
      throw const TripRecordFailure('The record request is invalid.');
    }

    try {
      final tripRef = _firestore.collection('trips').doc(tripId);
      final before = await tripRef.get(_server);
      final trip = before.data();

      final member = await tripRef
          .collection('members')
          .doc(uid)
          .get(_server);

      final memberData = member.data();

      if (trip == null ||
          trip['status'] == 'deleting' ||
          trip['memberIds'] is! List ||
          !(trip['memberIds'] as List).contains(uid) ||
          memberData?['invitationStatus'] != 'accepted' ||
          !['owner', 'editor', 'viewer'].contains(memberData?['role'])) {
        throw const TripRecordFailure(
          'Your trip access could not be confirmed.',
        );
      }

      final tripRevision = _revision(trip['revision']);

      if (tripRevision < 1) {
        throw const TripRecordFailure('The trip version is invalid.');
      }

      final stateRef = tripRef.collection('packing').doc('state');

      final listRevision = kind == TripRecordKind.packing
          ? _revision(
              (await stateRef.get(_server)).data()?['revision'] ?? 0,
            )
          : tripRevision;

      if (cursor != null &&
          (cursor.tripRevision != tripRevision ||
              cursor.listRevision != listRevision)) {
        throw const TripRecordFailure(
          'The records changed. Reload from the first page.',
          requiresReload: true,
        );
      }

      Query<Map<String, dynamic>> query = tripRef
          .collection(
            kind == TripRecordKind.stops ? 'stops' : 'packingItems',
          )
          .orderBy(FieldPath.documentId)
          .limit(pageSize);

      if (cursor != null) {
        query = query.startAfter([cursor.lastId]);
      }

      final documents = await query.get(_server);
      final after = await tripRef.get(_server);

      final latestListRevision = kind == TripRecordKind.packing
          ? _revision(
              (await stateRef.get(_server)).data()?['revision'] ?? 0,
            )
          : _revision(after.data()?['revision']);

      if (!after.exists ||
          _revision(after.data()?['revision']) != tripRevision ||
          latestListRevision != listRevision) {
        throw const TripRecordFailure(
          'The records changed while loading. Reload from the first page.',
          requiresReload: true,
        );
      }

      final records = documents.docs.map((document) {
        if (kind == TripRecordKind.stops) {
          final stop = ItineraryStop.fromMap(
            document.id,
            document.data(),
          );

          stop.validate(
            tripStartDate: trip['startDate'] as String,
            tripEndDate: trip['endDate'] as String,
          );

          return TripRecord(
            id: document.id,
            title: stop.title,
            detail: '${stop.date} · ${stop.startLabel}–${stop.endLabel}',
          );
        }

        final item = PackingItem.fromMap(
          document.id,
          document.data(),
        );

        return TripRecord(
          id: document.id,
          title: item.label,
          detail:
              'Quantity ${item.quantity} · '
              '${item.packed ? 'Packed' : 'Not packed'}',
        );
      }).toList();

      return TripRecordPage(
        records: List.unmodifiable(records),
        nextCursor: documents.docs.length == pageSize
            ? TripRecordCursor(
                tripId: tripId,
                kind: kind,
                tripRevision: tripRevision,
                listRevision: listRevision,
                lastId: documents.docs.last.id,
              )
            : null,
      );
    } on TripRecordFailure {
      rethrow;
    } catch (_) {
      throw const TripRecordFailure(
        'Records could not be loaded. '
        'Check your connection and trip access.',
      );
    }
  }
}
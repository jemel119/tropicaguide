import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'trip_repository.dart';

class PackingItem {
  const PackingItem({
    required this.id,
    required this.label,
    required this.quantity,
    required this.packed,
    required this.assignedTo,
    required this.revision,
  });

  final String id;
  final String label;
  final int quantity;
  final bool packed;
  final String? assignedTo;
  final int revision;

  factory PackingItem.fromMap(
    String id,
    Map<String, dynamic> data,
  ) {
    final label = data['label'];
    final quantity = data['quantity'];
    final packed = data['packed'];
    final assignedTo = data['assignedTo'];
    final revision = data['revision'];

    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
        label is! String ||
        label.trim().isEmpty ||
        label.length > 120 ||
        quantity is! int ||
        quantity < 1 ||
        quantity > 999 ||
        packed is! bool ||
        (assignedTo != null &&
            (assignedTo is! String ||
                !RegExp(r'^[A-Za-z0-9_-]{1,128}$')
                    .hasMatch(assignedTo))) ||
        revision is! int ||
        revision < 1 ||
        revision > 9007199254740991) {
      throw const TripFailure(
        'A packing item contains invalid information.',
        terminal: true,
      );
    }

    return PackingItem(
      id: id,
      label: label,
      quantity: quantity,
      packed: packed,
      assignedTo: assignedTo as String?,
      revision: revision,
    );
  }
}

class PackingFeed {
  const PackingFeed({
    required this.items,
    required this.fromCache,
  });

  final List<PackingItem> items;
  final bool fromCache;

  int get packedCount => items.where((item) => item.packed).length;
}

class PackingCommand {
  PackingCommand({
    required this.id,
    required this.tripId,
    required this.expectedRevision,
    required this.action,
    required Map<String, dynamic> payload,
  }) : _encodedPayload = jsonEncode(payload);

  final String id;
  final String tripId;
  final int? expectedRevision;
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

  factory PackingCommand.fromRequest(
    String id,
    String uid,
    Map<String, dynamic> data,
  ) {
    final tripId = data['tripId'];
    final revision = data['expectedRevision'];
    final action = data['action'];
    final payload = data['payload'];

    if (!_validId(id) ||
        data['schemaVersion'] != 1 ||
        data['actorUid'] != uid ||
        tripId is! String ||
        !_validId(tripId) ||
        action is! String ||
        !['add', 'setPacked', 'setQuantity', 'assign', 'remove']
            .contains(action) ||
        payload is! Map<String, dynamic>) {
      throw const TripFailure(
        'An earlier packing request contains invalid information.',
        terminal: true,
      );
    }

    if ((action == 'add' && revision != null) ||
        (action != 'add' &&
            (revision is! int ||
                revision < 1 ||
                revision >= 9007199254740991))) {
      throw const TripFailure(
        'The packing request revision is invalid.',
        terminal: true,
      );
    }

    return PackingCommand(
      id: id,
      tripId: tripId,
      expectedRevision: revision as int?,
      action: action,
      payload: payload,
    );
  }

  static bool _validId(String value) {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }
}

class PackingResult {
  const PackingResult({
    required this.itemId,
    required this.duplicate,
    required this.revision,
  });

  final String itemId;
  final bool duplicate;
  final int revision;
}

abstract class PackingRepository {
  String newRequestId(String uid);

  Stream<PackingFeed> watch(String tripId);

  Future<PackingCommand?> loadPending(String uid, String tripId);

  Future<PackingResult> submit(String uid, PackingCommand command);
}

class FirestorePackingRepository implements PackingRepository {
  FirestorePackingRepository(this._firestore);

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _requests(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('packingRequests');
  }

  @override
  String newRequestId(String uid) => _requests(uid).doc().id;

  @override
  Stream<PackingFeed> watch(String tripId) {
    return _firestore
        .collection('trips')
        .doc(tripId)
        .collection('packingItems')
        .limit(101)
        .snapshots(includeMetadataChanges: true)
        .map((snapshot) {
          if (snapshot.docs.length > 100) {
            throw const TripFailure(
              'This packing list exceeds the 100-item limit.',
              terminal: true,
            );
          }

          final items = snapshot.docs
              .map(
                (document) => PackingItem.fromMap(
                  document.id,
                  document.data(),
                ),
              )
              .toList();

          items.sort((first, second) {
            final labelOrder = first.label.toLowerCase().compareTo(
              second.label.toLowerCase(),
            );

            return labelOrder != 0
                ? labelOrder
                : first.id.compareTo(second.id);
          });

          return PackingFeed(
            items: List.unmodifiable(items),
            fromCache: snapshot.metadata.isFromCache,
          );
        })
        .handleError(_streamError);
  }

  @override
  Future<PackingCommand?> loadPending(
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
          'Earlier packing requests could not be confirmed. '
          'Connect and retry.',
        );
      }

      if (snapshot.docs.isEmpty) {
        return null;
      }

      final document = snapshot.docs.single;

      return PackingCommand.fromRequest(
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
        'Earlier packing requests could not be checked. Please retry.',
      );
    }
  }

  @override
  Future<PackingResult> submit(
    String uid,
    PackingCommand command,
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
              'This request ID belongs to a different packing change.',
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
          error is String ? error : 'The packing change was rejected.',
          terminal: true,
        );
      }

      final itemId = result['itemId'];
      final duplicate = result['duplicate'];
      final revision = result['resultRevision'];
      final expectedRevision = command.expectedRevision;

      if (itemId is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(itemId) ||
          duplicate is! bool ||
          revision is! int ||
          revision < 1 ||
          revision > 9007199254740991 ||
          (duplicate && command.action != 'add') ||
          (expectedRevision != null &&
              revision <= expectedRevision)) {
        throw const TripFailure(
          'The packing result could not be confirmed. '
          'Retry the same request.',
        );
      }

      return PackingResult(
        itemId: itemId,
        duplicate: duplicate,
        revision: revision,
      );
    } on TripFailure {
      rethrow;
    } on TimeoutException {
      throw const TripFailure(
        'Confirmation is taking longer than expected. '
        'Retry the same request.',
      );
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'The packing change could not be confirmed. '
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
      'The packing list could not be loaded.',
    );
  }

  static TripFailure _failure(FirebaseException error) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthenticated':
        return const TripFailure(
          'Your packing-list access could not be verified. '
          'Sign in again or reload.',
        );
      case 'unavailable':
      case 'deadline-exceeded':
        return const TripFailure(
          'Connect to the internet and retry.',
        );
      case 'aborted':
        return const TripFailure(
          'The packing list is changing. Please retry.',
        );
      case 'failed-precondition':
        return const TripFailure(
          'The packing service is not ready. '
          'A required index may still be building.',
        );
      default:
        return const TripFailure(
          'The packing result could not be confirmed. Please retry.',
        );
    }
  }
}
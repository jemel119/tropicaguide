import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'trip_repository.dart';

class ChecklistItem {
  const ChecklistItem({
    required this.id,
    required this.label,
    required this.done,
    required this.assignedTo,
    required this.revision,
  });

  final String id;
  final String label;
  final bool done;
  final String? assignedTo;
  final int revision;

  factory ChecklistItem.fromMap(String id, Map<String, dynamic> data) {
    final label = data['label'];
    final done = data['done'];
    final assignedTo = data['assignedTo'];
    final revision = data['revision'];

    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
        label is! String ||
        label.trim().isEmpty ||
        label.length > 120 ||
        done is! bool ||
        (assignedTo != null &&
            (assignedTo is! String ||
                !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(assignedTo))) ||
        revision is! int ||
        revision < 1 ||
        revision > 9007199254740991) {
      throw const TripFailure(
        'A checklist item contains invalid information.',
        terminal: true,
      );
    }

    return ChecklistItem(
      id: id,
      label: label,
      done: done,
      assignedTo: assignedTo as String?,
      revision: revision,
    );
  }
}

class ChecklistFeed {
  const ChecklistFeed({
    required this.items,
    required this.revision,
    required this.restoreId,
  });

  final List<ChecklistItem> items;
  final int revision;

  // Present only when the latest reset is still safe to restore.
  final String? restoreId;

  int get completedCount => items.where((item) => item.done).length;
}

class PersonalChecklistTemplate {
  const PersonalChecklistTemplate({
    required this.id,
    required this.title,
    required this.items,
    required this.revision,
  });

  final String id;
  final String title;
  final List<String> items;
  final int revision;

  factory PersonalChecklistTemplate.fromMap(
    String id,
    Map<String, dynamic> data,
  ) {
    final title = data['title'];
    final items = data['items'];
    final revision = data['revision'];

    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
        data['schemaVersion'] != 1 ||
        title is! String ||
        title.trim().length < 2 ||
        title.length > 80 ||
        items is! List ||
        items.isEmpty ||
        items.length > 50 ||
        items.any(
          (item) => item is! String || item.trim().isEmpty || item.length > 120,
        ) ||
        items.toSet().length != items.length ||
        revision is! int ||
        revision < 1 ||
        revision > 9007199254740991) {
      throw const TripFailure(
        'A personal template contains invalid information.',
        terminal: true,
      );
    }

    return PersonalChecklistTemplate(
      id: id,
      title: title,
      items: List<String>.unmodifiable(items.cast<String>()),
      revision: revision,
    );
  }
}

class PersonalTemplateFeed {
  const PersonalTemplateFeed({
    required this.templates,
    required this.fromCache,
  });

  final List<PersonalChecklistTemplate> templates;
  final bool fromCache;
}

class ChecklistCommand {
  ChecklistCommand({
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

  factory ChecklistCommand.fromRequest(
    String id,
    String uid,
    Map<String, dynamic> data,
  ) {
    final tripId = data['tripId'];
    final action = data['action'];
    final revision = data['expectedRevision'];
    final payload = data['payload'];

    if (!_validId(id) ||
        data['schemaVersion'] != 1 ||
        data['actorUid'] != uid ||
        tripId is! String ||
        !_validId(tripId) ||
        action is! String ||
        ![
          'add',
          'applyTemplate',
          'applyPersonalTemplate',
          'saveTemplate',
          'setDone',
          'assign',
          'remove',
          'reset',
          'restore',
        ].contains(action) ||
        payload is! Map<String, dynamic>) {
      throw const TripFailure(
        'An earlier checklist request contains invalid information.',
        terminal: true,
      );
    }

    final merging = [
      'add',
      'applyTemplate',
      'applyPersonalTemplate',
    ].contains(action);

    final listAction = ['reset', 'restore', 'saveTemplate'].contains(action);

    if ((merging && revision != null) ||
        (!merging &&
            (revision is! int ||
                revision < (listAction ? 0 : 1) ||
                revision >= 9007199254740991))) {
      throw const TripFailure(
        'The checklist request revision is invalid.',
        terminal: true,
      );
    }

    return ChecklistCommand(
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

class ChecklistResult {
  const ChecklistResult({
    required this.revision,
    required this.addedCount,
    required this.resetId,
    this.templateId,
  });

  final int revision;
  final int addedCount;
  final String? resetId;
  final String? templateId;
}

abstract class ChecklistRepository {
  static const templates = {
    'travel-preparation': 'Travel preparation',
    'day-out': 'Day out',
  };

  String newRequestId(String uid);

  Stream<ChecklistFeed> watch(String tripId);

  Stream<PersonalTemplateFeed> watchTemplates(String uid);

  Future<ChecklistFeed> load(String tripId);

  Future<ChecklistCommand?> loadPending(String uid, String tripId);

  Future<ChecklistResult> submit(String uid, ChecklistCommand command);
}

class FirestoreChecklistRepository implements ChecklistRepository {
  FirestoreChecklistRepository(this._firestore);

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _requests(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('checklistRequests');
  }

  @override
  String newRequestId(String uid) => _requests(uid).doc().id;

  @override
  Stream<ChecklistFeed> watch(String tripId) {
    return _firestore
        .collection('trips')
        .doc(tripId)
        .collection('checklists')
        .doc('state')
        .snapshots()
        .asyncMap((_) => load(tripId))
        .handleError(_streamError);
  }

  @override
  Stream<PersonalTemplateFeed> watchTemplates(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('checklistTemplates')
        .orderBy('updatedAt', descending: true)
        .limit(25)
        .snapshots(includeMetadataChanges: true)
        .map(
          (snapshot) => PersonalTemplateFeed(
            templates: List.unmodifiable(
              snapshot.docs.map(
                (document) => PersonalChecklistTemplate.fromMap(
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

  (int, String?) _readState(Map<String, dynamic>? data) {
    if (data == null) {
      return (0, null);
    }

    final revision = data['revision'];
    final resetId = data['lastResetId'];

    if (revision is! int ||
        revision < 1 ||
        revision > 9007199254740991 ||
        (resetId != null &&
            (resetId is! String ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(resetId)))) {
      throw const TripFailure(
        'The checklist state contains invalid information.',
        terminal: true,
      );
    }

    return (revision, resetId as String?);
  }

  @override
  Future<ChecklistFeed> load(String tripId) async {
    final tripRef = _firestore.collection('trips').doc(tripId);
    final stateRef = tripRef.collection('checklists').doc('state');
    const server = GetOptions(source: Source.server);

    try {
      // Every server-side checklist change increments the state revision.
      // Matching revisions around these reads establish a consistent view.
      for (var attempt = 0; attempt < 3; attempt++) {
        final before = _readState((await stateRef.get(server)).data());

        final snapshot = await tripRef
            .collection('checklistItems')
            .limit(51)
            .get(server);

        if (snapshot.docs.length > 50) {
          throw const TripFailure(
            'This checklist exceeds the 50-item limit.',
            terminal: true,
          );
        }

        Map<String, dynamic>? reset;

        if (before.$2 != null) {
          reset =
              (await tripRef
                      .collection('checklistResets')
                      .doc(before.$2!)
                      .get(server))
                  .data();
        }

        final after = _readState((await stateRef.get(server)).data());

        if (before != after) {
          continue;
        }

        final items = snapshot.docs
            .map(
              (document) => ChecklistItem.fromMap(document.id, document.data()),
            )
            .toList();

        if (items.any((item) => item.revision > after.$1)) {
          throw const TripFailure(
            'The checklist items do not match their saved state.',
            terminal: true,
          );
        }

        items.sort((first, second) {
          final labelOrder = first.label.toLowerCase().compareTo(
            second.label.toLowerCase(),
          );

          return labelOrder != 0 ? labelOrder : first.id.compareTo(second.id);
        });

        final canRestore =
            reset != null &&
            reset['restored'] == false &&
            reset['resetRevision'] == after.$1;

        return ChecklistFeed(
          items: List.unmodifiable(items),
          revision: after.$1,
          restoreId: canRestore ? after.$2 : null,
        );
      }

      throw const TripFailure('The checklist is changing. Please reload it.');
    } on TripFailure {
      rethrow;
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'The checklist could not be loaded. Please retry.',
      );
    }
  }

  @override
  Future<ChecklistCommand?> loadPending(String uid, String tripId) async {
    try {
      final snapshot = await _requests(uid)
          .where('tripId', isEqualTo: tripId)
          .where('status', isEqualTo: 'pending')
          .orderBy('createdAt')
          .limit(1)
          .get(const GetOptions(source: Source.server));

      if (snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) {
        throw const TripFailure(
          'Earlier checklist requests could not be confirmed.',
        );
      }

      if (snapshot.docs.isEmpty) {
        return null;
      }

      final document = snapshot.docs.single;

      return ChecklistCommand.fromRequest(document.id, uid, document.data());
    } on TripFailure {
      rethrow;
    } on FirebaseException catch (error) {
      throw _failure(error);
    } catch (_) {
      throw const TripFailure(
        'Earlier checklist requests could not be checked.',
      );
    }
  }

  @override
  Future<ChecklistResult> submit(String uid, ChecklistCommand command) async {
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
                    _canonical(existing[entry.key]) != _canonical(entry.value),
              )) {
            throw const TripFailure(
              'This request ID belongs to a different checklist change.',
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
          error is String ? error : 'The checklist change was rejected.',
          terminal: true,
        );
      }

      final revision = result['resultRevision'];
      final addedCount = result['addedCount'];
      final resetId = result['resetId'];
      final templateId = result['templateId'];
      final expectedRevision = command.expectedRevision;
      final savingTemplate = command.action == 'saveTemplate';

      final invalidRevision =
          revision is! int || revision < 0 || revision > 9007199254740991;

      final invalidCounts =
          addedCount is! int || addedCount < 0 || addedCount > 50;

      final invalidResetId =
          resetId != null &&
          (resetId is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(resetId));

      final invalidTemplateId =
          templateId != null &&
          (templateId is! String ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(templateId));

      if (invalidRevision ||
          invalidCounts ||
          invalidResetId ||
          invalidTemplateId ||
          (command.action == 'reset' && resetId == null) ||
          (savingTemplate &&
              (templateId == null ||
                  revision != expectedRevision ||
                  addedCount != 0)) ||
          (!savingTemplate &&
              expectedRevision != null &&
              revision <= expectedRevision) ||
          (['reset', 'restore'].contains(command.action) &&
              (expectedRevision == null || revision != expectedRevision + 1))) {
        throw const TripFailure(
          'The checklist result could not be confirmed. '
          'Retry the same request.',
        );
      }

      return ChecklistResult(
        revision: revision,
        addedCount: addedCount,
        resetId: resetId as String?,
        templateId: templateId as String?,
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
        'The checklist change could not be confirmed. '
        'Retry the same request.',
      );
    }
  }

  static String _canonical(dynamic value) {
    dynamic normalize(dynamic input) {
      if (input is Map) {
        final keys = input.keys.cast<String>().toList()..sort();

        return {for (final key in keys) key: normalize(input[key])};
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

    throw const TripFailure('The checklist could not be loaded.');
  }

  static TripFailure _failure(FirebaseException error) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthenticated':
        return const TripFailure(
          'Your checklist access could not be verified. '
          'Sign in again or reload.',
        );
      case 'unavailable':
      case 'deadline-exceeded':
        return const TripFailure('Connect to the internet and retry.');
      case 'aborted':
        return const TripFailure('The checklist is changing. Please retry.');
      case 'failed-precondition':
        return const TripFailure(
          'The checklist service is not ready. '
          'A required index may still be building.',
        );
      default:
        return const TripFailure(
          'The checklist result could not be confirmed. Please retry.',
        );
    }
  }
}

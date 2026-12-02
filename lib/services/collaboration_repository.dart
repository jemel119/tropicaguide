import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'trip_repository.dart';

class TripInvitation {
  const TripInvitation({
    required this.tripId,
    required this.tripTitle,
    required this.ownerId,
    required this.role,
    required this.expiresAt,
  });

  final String tripId;
  final String tripTitle;
  final String ownerId;
  final String role;
  final DateTime expiresAt;

  bool isExpiredAt(DateTime now) {
    return !expiresAt.isAfter(now.toUtc());
  }

  factory TripInvitation.fromMap(
    String id,
    Map<String, dynamic> data,
  ) {
    final title = data['tripTitle'];
    final ownerId = data['ownerId'];
    final role = data['role'];
    final expiresAt = data['expiresAt'];

    if (data['tripId'] != id ||
        title is! String ||
        ownerId is! String ||
        role is! String ||
        !['editor', 'viewer'].contains(role) ||
        data['status'] != 'pending' ||
        expiresAt is! Timestamp) {
      throw const TripFailure(
        'An invitation contains invalid information.',
        terminal: true,
      );
    }

    return TripInvitation(
      tripId: id,
      tripTitle: title,
      ownerId: ownerId,
      role: role,
      expiresAt: expiresAt.toDate().toUtc(),
    );
  }
}

class TripMember {
  const TripMember({
    required this.uid,
    required this.role,
    required this.invitationStatus,
    this.expiresAt,
  });

  final String uid;
  final String role;
  final String invitationStatus;
  final DateTime? expiresAt;

  factory TripMember.fromMap(
    String uid,
    Map<String, dynamic> data,
  ) {
    final role = data['role'];
    final status = data['invitationStatus'];
    final expiresAt = data['expiresAt'];

    if (role is! String ||
        !['owner', 'editor', 'viewer'].contains(role) ||
        status is! String ||
        !['pending', 'accepted'].contains(status) ||
        (expiresAt != null && expiresAt is! Timestamp) ||
        (status == 'pending' && expiresAt is! Timestamp)) {
      throw const TripFailure(
        'A trip member contains invalid information.',
        terminal: true,
      );
    }

    return TripMember(
      uid: uid,
      role: role,
      invitationStatus: status,
      expiresAt: expiresAt is Timestamp
          ? expiresAt.toDate().toUtc()
          : null,
    );
  }
}

class InvitationFeed {
  const InvitationFeed({
    required this.invitations,
    required this.fromCache,
  });

  final List<TripInvitation> invitations;
  final bool fromCache;
}

class MemberFeed {
  const MemberFeed({
    required this.members,
    required this.fromCache,
  });

  final List<TripMember> members;
  final bool fromCache;
}

class CollaborationCommand {
  CollaborationCommand({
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

  factory CollaborationCommand.fromRequest(
    String id,
    String uid,
    Map<String, dynamic> data,
  ) {
    final tripId = data['tripId'];
    final action = data['action'];
    final revision = data['expectedRevision'];
    final payload = data['payload'];

    if (data['schemaVersion'] != 1 ||
        data['actorUid'] != uid ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id) ||
        tripId is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(tripId) ||
        action is! String ||
        !['invite', 'accept', 'decline', 'setRole', 'remove']
            .contains(action) ||
        payload is! Map<String, dynamic>) {
      throw const TripFailure(
        'An earlier collaboration request contains invalid data.',
        terminal: true,
      );
    }

    final responding = action == 'accept' || action == 'decline';

    if ((responding && revision != null) ||
        (!responding &&
            (revision is! int ||
                revision < 1 ||
                revision >= 9007199254740991))) {
      throw const TripFailure(
        'The collaboration request revision is invalid.',
        terminal: true,
      );
    }

    return CollaborationCommand(
      id: id,
      tripId: tripId,
      expectedRevision: revision as int?,
      action: action,
      payload: payload,
    );
  }
}

abstract class CollaborationRepository {
  String newRequestId(String uid);

  Stream<InvitationFeed> watchInvitations(String uid);

  Stream<MemberFeed> watchMembers(String tripId);

  Future<CollaborationCommand?> loadPending(String uid);

  Future<int> submit(String uid, CollaborationCommand command);
}

class FirestoreCollaborationRepository
    implements CollaborationRepository {
  FirestoreCollaborationRepository(this._firestore);

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _requests(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('collaborationRequests');
  }

  @override
  String newRequestId(String uid) => _requests(uid).doc().id;

  @override
  Stream<InvitationFeed> watchInvitations(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('tripInvites')
        .where('status', isEqualTo: 'pending')
        .orderBy('invitedAt', descending: true)
        .limit(25)
        .snapshots(includeMetadataChanges: true)
        .map(
          (snapshot) => InvitationFeed(
            invitations: List.unmodifiable(
              snapshot.docs.map(
                (document) => TripInvitation.fromMap(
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
  Stream<MemberFeed> watchMembers(String tripId) {
    return _firestore
        .collection('trips')
        .doc(tripId)
        .collection('members')
        .limit(5)
        .snapshots(includeMetadataChanges: true)
        .map((snapshot) {
          if (snapshot.docs.length > 4) {
            throw const TripFailure(
              'This trip exceeds the four-person pilot limit.',
              terminal: true,
            );
          }

          final members = snapshot.docs
              .map(
                (document) => TripMember.fromMap(
                  document.id,
                  document.data(),
                ),
              )
              .toList();

          members.sort((first, second) {
            if (first.role == 'owner' && second.role != 'owner') {
              return -1;
            }

            if (second.role == 'owner' && first.role != 'owner') {
              return 1;
            }

            return first.uid.compareTo(second.uid);
          });

          return MemberFeed(
            members: List.unmodifiable(members),
            fromCache: snapshot.metadata.isFromCache,
          );
        })
        .handleError(_streamError);
  }

  @override
  Future<CollaborationCommand?> loadPending(String uid) async {
    try {
      final snapshot = await _requests(uid)
          .where('status', isEqualTo: 'pending')
          .orderBy('createdAt')
          .limit(1)
          .get(const GetOptions(source: Source.server));

      if (snapshot.metadata.isFromCache ||
          snapshot.metadata.hasPendingWrites) {
        throw const TripFailure(
          'Earlier collaboration requests could not be confirmed. '
          'Connect and retry.',
        );
      }

      if (snapshot.docs.isEmpty) {
        return null;
      }

      final document = snapshot.docs.single;

      return CollaborationCommand.fromRequest(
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
        'Earlier collaboration requests could not be checked.',
      );
    }
  }

  @override
  Future<int> submit(
    String uid,
    CollaborationCommand command,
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
        final error = result['error'];

        throw TripFailure(
          error is String
              ? error
              : 'The collaboration change was rejected.',
          terminal: true,
        );
      }

      final revision = result['resultRevision'];
      final expectedRevision = command.expectedRevision;

      if (revision is! int ||
          revision < 1 ||
          (expectedRevision != null &&
              revision != expectedRevision + 1)) {
        throw const TripFailure(
          'The result could not be confirmed. Retry the same request.',
        );
      }

      return revision;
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

  static void _streamError(Object error, StackTrace stackTrace) {
    if (error is TripFailure) {
      throw error;
    }

    if (error is FirebaseException) {
      throw _failure(error);
    }

    throw const TripFailure(
      'Collaboration information could not be loaded.',
    );
  }

  static TripFailure _failure(FirebaseException error) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthenticated':
        return const TripFailure(
          'Your access could not be verified. '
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
          'The collaboration service is not ready. '
          'A required index may still be building.',
        );
      default:
        return const TripFailure(
          'The collaboration result could not be confirmed. Please retry.',
        );
    }
  }
}
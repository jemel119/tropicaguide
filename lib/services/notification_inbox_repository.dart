import 'package:cloud_firestore/cloud_firestore.dart';

import 'push_service.dart';

class NotificationInboxFailure implements Exception {
  const NotificationInboxFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

class InboxNotification {
  const InboxNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.target,
    required this.createdAt,
    required this.readAt,
  });

  final String id;
  final String title;
  final String body;
  final NotificationTarget target;
  final DateTime createdAt;
  final DateTime? readAt;

  bool get isRead => readAt != null;
}

class NotificationInboxFeed {
  const NotificationInboxFeed({
    required this.notifications,
    required this.fromCache,
    required this.hasPendingWrites,
  });

  final List<InboxNotification> notifications;
  final bool fromCache;
  final bool hasPendingWrites;

  int get unreadCount {
    return notifications.where((notification) => !notification.isRead).length;
  }
}

abstract class NotificationInboxRepository {
  Stream<NotificationInboxFeed> watchLatest(String uid);

  Future<void> markRead(
    String uid,
    String notificationId,
  );
}

class FirestoreNotificationInboxRepository
    implements NotificationInboxRepository {
  FirestoreNotificationInboxRepository(this._firestore);

  final FirebaseFirestore _firestore;

  static bool _validId(String value) {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }

  void _validateUid(String uid) {
    if (!_validId(uid)) {
      throw const NotificationInboxFailure(
        'The notification account is invalid.',
      );
    }
  }

  CollectionReference<Map<String, dynamic>> _collection(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('notifications');
  }

  InboxNotification _parse(
    String id,
    Map<String, dynamic> data,
  ) {
    final title = data['title'];
    final body = data['body'];
    final createdAt = data['createdAt'];
    final readAt = data['readAt'];

    final target = NotificationTarget.tryParse({
      'destination': data['destination'],
      'tripId': data['tripId'],
      'notificationId': id,
    });

    if (!_validId(id) ||
        data['schemaVersion'] != 1 ||
        title is! String ||
        title.trim().isEmpty ||
        title.length > 140 ||
        body is! String ||
        body.length > 500 ||
        createdAt is! Timestamp ||
        (readAt != null && readAt is! Timestamp) ||
        target == null) {
      throw const NotificationInboxFailure(
        'A notification could not be read. Reload the inbox.',
      );
    }

    return InboxNotification(
      id: id,
      title: title,
      body: body,
      target: target,
      createdAt: createdAt.toDate(),
      readAt: readAt is Timestamp ? readAt.toDate() : null,
    );
  }

  @override
  Stream<NotificationInboxFeed> watchLatest(String uid) {
    _validateUid(uid);

    return _collection(uid)
        .orderBy('createdAt', descending: true)
        .limit(25)
        .snapshots(includeMetadataChanges: true)
        .map((snapshot) {
          final notifications = snapshot.docs.map((document) {
            return _parse(document.id, document.data());
          }).toList();

          return NotificationInboxFeed(
            notifications: List.unmodifiable(notifications),
            fromCache: snapshot.metadata.isFromCache,
            hasPendingWrites: snapshot.metadata.hasPendingWrites,
          );
        })
        .handleError((Object error, StackTrace stackTrace) {
          if (error is NotificationInboxFailure) {
            Error.throwWithStackTrace(error, stackTrace);
          }

          Error.throwWithStackTrace(
            const NotificationInboxFailure(
              'Notifications could not be loaded. '
              'Check your connection and retry.',
            ),
            stackTrace,
          );
        });
  }

  @override
  Future<void> markRead(
    String uid,
    String notificationId,
  ) async {
    _validateUid(uid);

    if (!_validId(notificationId)) {
      throw const NotificationInboxFailure(
        'The notification identifier is invalid.',
      );
    }

    try {
      final reference = _collection(uid).doc(notificationId);

      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(reference);

        if (!snapshot.exists) {
          throw const NotificationInboxFailure(
            'This notification is no longer available.',
          );
        }

        final notification = _parse(
          snapshot.id,
          snapshot.data()!,
        );

        if (notification.isRead) {
          return;
        }

        transaction.update(reference, {
          'readAt': FieldValue.serverTimestamp(),
        });
      });
    } on NotificationInboxFailure {
      rethrow;
    } catch (_) {
      throw const NotificationInboxFailure(
        'The read status could not be confirmed. '
        'Connect to the internet and retry.',
      );
    }
  }
}
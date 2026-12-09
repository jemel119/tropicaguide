import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import '../firebase_options.dart';

@pragma('vm:entry-point')
Future<void> tropicaGuideMessagingBackgroundHandler(
  RemoteMessage message,
) async {
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  }

  // Notification payloads are displayed by the operating system.
  // Persistent inbox entries will be written by the backend.
}

class PushFailure implements Exception {
  const PushFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

enum PushPermission {
  notDetermined,
  denied,
  deniedPermanently,
  authorized,
  provisional,
}

enum PushDestination { itinerary, invitations, inbox }

class NotificationTarget {
  const NotificationTarget({
    required this.destination,
    this.tripId,
    this.notificationId,
  });

  final PushDestination destination;
  final String? tripId;
  final String? notificationId;

  static bool _validId(Object? value) {
    return value is String && RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }

  static NotificationTarget? tryParse(Map<String, dynamic> data) {
    final destinationValue = data['destination'];
    final tripId = data['tripId'];
    final notificationId = data['notificationId'];

    if (notificationId != null && !_validId(notificationId)) {
      return null;
    }

    final PushDestination destination;

    switch (destinationValue) {
      case 'itinerary':
        destination = PushDestination.itinerary;
      case 'invitations':
        destination = PushDestination.invitations;
      case 'inbox':
        destination = PushDestination.inbox;
      default:
        return null;
    }

    if (destination == PushDestination.itinerary) {
      if (!_validId(tripId)) {
        return null;
      }
    } else if (tripId != null) {
      return null;
    }

    return NotificationTarget(
      destination: destination,
      tripId: tripId as String?,
      notificationId: notificationId as String?,
    );
  }
}

class ForegroundPushNotice {
  const ForegroundPushNotice({
    required this.title,
    required this.body,
    required this.target,
    this.messageId,
  });

  final String title;
  final String body;
  final NotificationTarget? target;
  final String? messageId;

  static String _text(String? value, String fallback, int maximumLength) {
    final text = value?.trim();

    if (text == null || text.isEmpty) {
      return fallback;
    }

    return text.length <= maximumLength
        ? text
        : text.substring(0, maximumLength);
  }

  factory ForegroundPushNotice.fromMessage(RemoteMessage message) {
    return ForegroundPushNotice(
      title: _text(message.notification?.title, 'TropicaGuide update', 140),
      body: _text(
        message.notification?.body,
        'Open your notifications to view the update.',
        500,
      ),
      target: NotificationTarget.tryParse(message.data),
      messageId: message.messageId,
    );
  }
}

abstract class PushService {
  Stream<ForegroundPushNotice> get foregroundNotices;

  Stream<NotificationTarget> get openedTargets;

  Stream<String> get registrationChanges;

  Stream<String> get unregistrationChanges;

  Future<void> initialize();

  Future<PushPermission> getPermissionStatus();

  Future<PushPermission> requestPermission();

  Future<String> registerDevice();

  Future<void> unregisterDevice();

  Future<void> setAtlantaUpdatesEnabled(bool enabled);

  Future<NotificationTarget?> getInitialTarget();

  Future<void> dispose();
}

class FirebasePushService implements PushService {
  FirebasePushService(this._messaging);

  static const atlantaUpdatesTopic = 'atlanta_updates';
  static const _registrationTimeout = Duration(seconds: 30);

  final FirebaseMessaging _messaging;

  final _foregroundController =
      StreamController<ForegroundPushNotice>.broadcast();

  final _openedController = StreamController<NotificationTarget>.broadcast();

  StreamSubscription<RemoteMessage>? _foregroundSubscription;
  StreamSubscription<RemoteMessage>? _openedSubscription;

  bool _initialized = false;
  bool _disposed = false;

  @override
  Stream<ForegroundPushNotice> get foregroundNotices =>
      _foregroundController.stream;

  @override
  Stream<NotificationTarget> get openedTargets => _openedController.stream;

  @override
  Stream<String> get registrationChanges => _messaging.onRegistered;

  @override
  Stream<String> get unregistrationChanges => _messaging.onUnregistered;

  void _checkActive() {
    if (_disposed) {
      throw const PushFailure('The notification service has been closed.');
    }
  }

  @override
  Future<void> initialize() async {
    _checkActive();

    if (_initialized) {
      return;
    }

    FirebaseMessaging.onBackgroundMessage(
      tropicaGuideMessagingBackgroundHandler,
    );

    _foregroundSubscription = FirebaseMessaging.onMessage.listen(
      (message) {
        if (!_disposed) {
          _foregroundController.add(ForegroundPushNotice.fromMessage(message));
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_disposed) {
          _foregroundController.addError(
            const PushFailure(
              'A foreground notification could not be received.',
            ),
            stackTrace,
          );
        }
      },
    );

    _openedSubscription = FirebaseMessaging.onMessageOpenedApp.listen(
      (message) {
        final target = NotificationTarget.tryParse(message.data);

        if (!_disposed && target != null) {
          _openedController.add(target);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_disposed) {
          _openedController.addError(
            const PushFailure(
              'The notification destination could not be opened.',
            ),
            stackTrace,
          );
        }
      },
    );

    _initialized = true;
  }

  static PushPermission _permission(AuthorizationStatus status) {
    switch (status) {
      case AuthorizationStatus.notDetermined:
        return PushPermission.notDetermined;
      case AuthorizationStatus.denied:
        return PushPermission.denied;
      case AuthorizationStatus.deniedPermanently:
        return PushPermission.deniedPermanently;
      case AuthorizationStatus.authorized:
        return PushPermission.authorized;
      case AuthorizationStatus.provisional:
        return PushPermission.provisional;
    }
  }

  Future<T> _request<T>(
    Future<T> Function() action,
    String failureMessage,
  ) async {
    _checkActive();

    try {
      return await action();
    } on PushFailure {
      rethrow;
    } catch (_) {
      throw PushFailure(failureMessage);
    }
  }

  @override
  Future<PushPermission> getPermissionStatus() {
    return _request(() async {
      final settings = await _messaging.getNotificationSettings();

      return _permission(settings.authorizationStatus);
    }, 'Notification permission could not be checked. Please retry.');
  }

  @override
  Future<PushPermission> requestPermission() {
    return _request(() async {
      final settings = await _messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );

      return _permission(settings.authorizationStatus);
    }, 'Notification permission could not be requested. Please retry.');
  }

  @override
  Future<String> registerDevice() {
    return _request(
      () async {
        await initialize();

        final permission = await getPermissionStatus();

        if (permission != PushPermission.authorized &&
            permission != PushPermission.provisional) {
          throw const PushFailure(
            'Allow notifications before registering this device.',
          );
        }

        final registration = Completer<String>();

        final subscription = _messaging.onRegistered.listen(
          (installationId) {
            if (registration.isCompleted) {
              return;
            }

            if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(installationId)) {
              registration.completeError(
                const PushFailure(
                  'The notification registration identifier is invalid.',
                ),
              );
              return;
            }

            registration.complete(installationId);
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!registration.isCompleted) {
              registration.completeError(
                const PushFailure(
                  'This device could not be registered for notifications.',
                ),
                stackTrace,
              );
            }
          },
        );

        try {
          final results = await Future.wait<String>([
            _messaging
                .register()
                .timeout(_registrationTimeout)
                .then<String>((_) => ''),
            registration.future.timeout(_registrationTimeout),
          ], eagerError: true);

          _checkActive();

          return results[1];
        } finally {
          await subscription.cancel();
        }
      },
      'This device could not be registered for notifications. '
      'Check your connection and retry.',
    );
  }

  @override
  Future<void> unregisterDevice() {
    return _request(
      () => _messaging.unregister(),
      'Notification registration could not be removed. Please retry.',
    );
  }

  @override
  Future<void> setAtlantaUpdatesEnabled(bool enabled) {
    return _request(
      () async {
        if (enabled) {
          final permission = await getPermissionStatus();

          if (permission != PushPermission.authorized &&
              permission != PushPermission.provisional) {
            throw const PushFailure(
              'Allow notifications before enabling Atlanta updates.',
            );
          }

          await _messaging.subscribeToTopic(atlantaUpdatesTopic);
        } else {
          await _messaging.unsubscribeFromTopic(atlantaUpdatesTopic);
        }
      },
      'The Atlanta updates subscription could not be changed. '
      'Please retry.',
    );
  }

  @override
  Future<NotificationTarget?> getInitialTarget() {
    return _request(() async {
      final message = await _messaging.getInitialMessage();

      return message == null ? null : NotificationTarget.tryParse(message.data);
    }, 'The notification that opened the app could not be checked.');
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }

    _disposed = true;

    await _foregroundSubscription?.cancel();
    await _openedSubscription?.cancel();

    await _foregroundController.close();
    await _openedController.close();
  }
}

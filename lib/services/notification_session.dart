import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_service.dart';
import 'device_registration_repository.dart';
import 'push_service.dart';

abstract class NotificationRegistrationStore {
  Future<Set<String>> read(String uid);

  Future<void> write(String uid, Set<String> installationIds);

  Future<void> clear(String uid);
}

class SharedPreferencesNotificationRegistrationStore
    implements NotificationRegistrationStore {
  SharedPreferencesNotificationRegistrationStore(this._preferences);

  final SharedPreferencesAsync _preferences;

  String _key(String uid) => 'tropicaguide_push_registrations_$uid';

  @override
  Future<Set<String>> read(String uid) async {
    final values = await _preferences.getStringList(_key(uid)) ?? [];

    if (values.any(
      (value) => !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value),
    )) {
      throw const PushFailure(
        'The saved notification registration needs review.',
      );
    }

    return values.toSet();
  }

  @override
  Future<void> write(String uid, Set<String> installationIds) {
    final values = installationIds.toList()..sort();

    return _preferences.setStringList(_key(uid), values);
  }

  @override
  Future<void> clear(String uid) {
    return _preferences.remove(_key(uid));
  }
}

class NotificationSession {
  NotificationSession({
    required this.uid,
    required this.push,
    required this.registrations,
    NotificationRegistrationStore? store,
  }) : _store = store ??
           SharedPreferencesNotificationRegistrationStore(
             SharedPreferencesAsync(),
           );

  final String uid;
  final PushService push;
  final DeviceRegistrationRepository registrations;
  final NotificationRegistrationStore _store;

  StreamSubscription<String>? _registrationSubscription;
  StreamSubscription<String>? _unregistrationSubscription;

  Future<void>? _initialization;
  Future<void> _queue = Future<void>.value();

  bool _signingOut = false;
  bool _disposed = false;

  bool _allowed(PushPermission permission) {
    return permission == PushPermission.authorized ||
        permission == PushPermission.provisional;
  }

  void _checkActive() {
    if (_disposed || _signingOut) {
      throw const PushFailure(
        'The notification session has changed. Please reopen Notifications.',
      );
    }
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final operation = _queue.then((_) => action());

    _queue = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {},
    );

    return operation;
  }

  Future<void> initialize() {
    return _initialization ??= _initialize();
  }

  Future<void> _initialize() async {
    try {
      _registrationSubscription = push.registrationChanges.listen(
        (installationId) {
          unawaited(_synchronizeInBackground(installationId));
        },
        onError: (Object error, StackTrace stackTrace) {
          debugPrint(
            'TropicaGuide notification registration refresh failed.',
          );
        },
      );

      _unregistrationSubscription = push.unregistrationChanges.listen(
        (installationId) {
          unawaited(_removeInBackground(installationId));
        },
        onError: (Object error, StackTrace stackTrace) {
          debugPrint(
            'TropicaGuide notification unregistration update failed.',
          );
        },
      );

      await push.initialize();

      if (_disposed || _signingOut) {
        return;
      }

      final permission = await push.getPermissionStatus();

      if (_disposed || _signingOut || !_allowed(permission)) {
        return;
      }

      await _enqueue(_registerAndPersist);
    } catch (_) {
      debugPrint(
        'TropicaGuide notification session could not be restored.',
      );
    }
  }

  Future<void> _synchronizeInBackground(String installationId) async {
    if (_disposed || _signingOut) {
      return;
    }

    try {
      await _enqueue(() async {
        if (_disposed || _signingOut) {
          return;
        }

        final permission = await push.getPermissionStatus();

        if (_disposed || _signingOut || !_allowed(permission)) {
          return;
        }

        await _persistRegistration(installationId);
      });
    } catch (_) {
      debugPrint(
        'TropicaGuide refreshed registration could not be saved.',
      );
    }
  }

  Future<void> _removeInBackground(String installationId) async {
    if (_disposed || _signingOut) {
      return;
    }

    try {
      await _enqueue(() async {
        if (_disposed || _signingOut) {
          return;
        }

        final savedIds = await _store.read(uid);

        if (!savedIds.contains(installationId)) {
          return;
        }

        await registrations.unregister(uid, installationId);

        savedIds.remove(installationId);
        await _store.write(uid, savedIds);
      });
    } catch (_) {
      debugPrint(
        'TropicaGuide inactive registration could not be removed.',
      );
    }
  }

  Future<void> _persistRegistration(String installationId) async {
    _checkActive();

    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(installationId)) {
      throw const PushFailure(
        'The notification registration identifier is invalid.',
      );
    }

    final savedIds = await _store.read(uid);
    savedIds.add(installationId);

    await _store.write(uid, savedIds);

    _checkActive();

    await registrations.register(uid, installationId);

    for (final previousId in savedIds) {
      if (previousId != installationId) {
        await registrations.unregister(uid, previousId);
      }
    }

    await _store.write(uid, {installationId});
  }

  Future<void> _registerAndPersist() async {
    _checkActive();

    final installationId = await push.registerDevice();

    _checkActive();

    await _persistRegistration(installationId);
  }

  Future<void> registerDevice() async {
    await initialize();
    _checkActive();

    await _enqueue(_registerAndPersist);
  }

  Future<void> setAtlantaUpdatesEnabled(bool enabled) async {
    await initialize();
    _checkActive();

    await _enqueue(() async {
      _checkActive();

      if (enabled) {
        await _registerAndPersist();
      }

      _checkActive();

      await push.setAtlantaUpdatesEnabled(enabled);
    });
  }

  Future<void> signOut(
    Future<void> Function() performSignOut,
  ) async {
    if (_disposed || _signingOut) {
      throw const AuthFailure(
        'Sign-out is already running or the account has changed.',
      );
    }

    _signingOut = true;

    try {
      try {
        await _enqueue(() async {
          if (_disposed) {
            throw const PushFailure(
              'The account changed before notification cleanup.',
            );
          }

          final savedIds = await _store.read(uid);

          await push.setAtlantaUpdatesEnabled(false);

          for (final installationId in savedIds) {
            await registrations.unregister(uid, installationId);
          }

          await push.unregisterDevice();
          await _store.clear(uid);
        });
      } catch (_) {
        throw const AuthFailure(
          'Notification cleanup could not finish. '
          'Sign-out was not completed. '
          'Check your connection and retry signing out.',
        );
      }

      if (_disposed) {
        throw const AuthFailure(
          'The account changed before sign-out could finish.',
        );
      }

      await performSignOut();
    } finally {
      _signingOut = false;
    }
  }

  void dispose() {
    _disposed = true;
    _registrationSubscription?.cancel();
    _unregistrationSubscription?.cancel();
  }
}
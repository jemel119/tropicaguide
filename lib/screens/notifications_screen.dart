import 'dart:async';

import 'package:flutter/material.dart';

import '../services/device_registration_repository.dart';
import '../services/notification_inbox_repository.dart';
import '../services/notification_session.dart';
import '../services/push_service.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({
    super.key,
    required this.uid,
    required this.inbox,
    required this.push,
    required this.registrations,
    required this.onOpenTarget,
    this.session,
  });

  final String uid;
  final NotificationInboxRepository inbox;
  final PushService push;
  final DeviceRegistrationRepository registrations;
  final Future<void> Function(NotificationTarget target) onOpenTarget;
  final NotificationSession? session;

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen>
    with WidgetsBindingObserver {
  late Stream<NotificationInboxFeed> _feed;

  PushPermission? _permission;

  bool _checkingPermission = true;
  bool _busy = false;

  String? _message;
  String? _error;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);
    _feed = widget.inbox.watchLatest(widget.uid);
    unawaited(_checkPermission());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !_busy &&
        !_checkingPermission) {
      unawaited(_checkPermission());
    }
  }

  bool get _canOperate => !_busy && !_checkingPermission;

  bool _isAllowed(PushPermission permission) {
    return permission == PushPermission.authorized ||
        permission == PushPermission.provisional;
  }

  String _permissionLabel() {
    switch (_permission) {
      case PushPermission.authorized:
        return 'Notification permission is allowed.';
      case PushPermission.provisional:
        return 'Notifications are allowed quietly.';
      case PushPermission.denied:
        return 'Notification permission was denied. '
            'You can request it again using the button below.';
      case PushPermission.deniedPermanently:
        return 'Notification permission is blocked. '
            'Enable it in Android Settings → Apps → TropicaGuide '
            '→ Notifications, then return here.';
      case PushPermission.notDetermined:
        return 'Notification permission has not been requested.';
      case null:
        return 'Notification permission has not been checked.';
    }
  }

  String _failureMessage(Object error) {
    if (error is PushFailure) {
      return error.message;
    }

    if (error is DeviceRegistrationFailure) {
      return error.message;
    }

    if (error is NotificationInboxFailure) {
      return error.message;
    }

    return 'The notification operation could not be confirmed. Please retry.';
  }

  Future<void> _checkPermission() async {
    if (_busy) {
      return;
    }

    setState(() => _checkingPermission = true);

    try {
      final permission = await widget.push.getPermissionStatus();

      if (mounted) {
        setState(() => _permission = permission);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = _failureMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _checkingPermission = false);
      }
    }
  }

  Future<void> _runOperation(
    Future<void> Function() operation,
  ) async {
    if (!_canOperate) {
      return;
    }

    setState(() {
      _busy = true;
      _message = null;
      _error = null;
    });

    try {
      await operation();
    } catch (error) {
      if (mounted) {
        setState(() => _error = _failureMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _registerCurrentDevice() async {
    final session = widget.session;

    if (session != null) {
      await session.registerDevice();
      return;
    }

    final installationId = await widget.push.registerDevice();

    if (!mounted) {
      return;
    }

    await widget.registrations.register(
      widget.uid,
      installationId,
    );
  }

  Future<void> _enableNotifications() {
    return _runOperation(() async {
      final permission = await widget.push.requestPermission();

      if (!mounted) {
        return;
      }

      setState(() => _permission = permission);

      if (!_isAllowed(permission)) {
        setState(() {
          _message =
              'Push notifications are not enabled. '
              'Your notification inbox remains available.';
        });
        return;
      }

      await _registerCurrentDevice();

      if (mounted) {
        setState(() {
          _message = 'This device is registered for account notifications.';
        });
      }
    });
  }

  Future<void> _subscribeToAtlantaUpdates() {
    return _runOperation(() async {
      final permission = await widget.push.getPermissionStatus();

      if (!mounted) {
        return;
      }

      setState(() => _permission = permission);

      if (!_isAllowed(permission)) {
        setState(() {
          _message =
              'Enable notifications on this device before '
              'subscribing to Atlanta updates.';
        });
        return;
      }

      final session = widget.session;

      if (session != null) {
        await session.setAtlantaUpdatesEnabled(true);
      } else {
        await _registerCurrentDevice();

        if (!mounted) {
          return;
        }

        await widget.push.setAtlantaUpdatesEnabled(true);
      }

      if (mounted) {
        setState(() {
          _message = 'Public Atlanta updates are enabled on this device.';
        });
      }
    });
  }

  Future<void> _unsubscribeFromAtlantaUpdates() {
    return _runOperation(() async {
      final session = widget.session;

      if (session != null) {
        await session.setAtlantaUpdatesEnabled(false);
      } else {
        await widget.push.setAtlantaUpdatesEnabled(false);
      }

      if (mounted) {
        setState(() {
          _message = 'Public Atlanta updates are disabled on this device.';
        });
      }
    });
  }

  Future<void> _markRead(InboxNotification notification) {
    return _runOperation(() async {
      await widget.inbox.markRead(
        widget.uid,
        notification.id,
      );

      if (mounted) {
        setState(() => _message = 'Notification marked as read.');
      }
    });
  }

  Future<void> _openNotification(InboxNotification notification) {
    return _runOperation(() async {
      if (!notification.isRead) {
        try {
          await widget.inbox.markRead(
            widget.uid,
            notification.id,
          );
        } catch (error) {
          if (mounted) {
            setState(() => _error = _failureMessage(error));
          }
        }
      }

      if (!mounted) {
        return;
      }

      await widget.onOpenTarget(notification.target);
    });
  }

  void _reloadInbox() {
    setState(() {
      _error = null;
      _feed = widget.inbox.watchLatest(widget.uid);
    });
  }

  Widget _permissionControls() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Notifications on this device',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(_permissionLabel()),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _canOperate &&
                      _permission != PushPermission.deniedPermanently
                  ? _enableNotifications
                  : null,
              child: const Text('Enable notifications on this device'),
            ),
            OutlinedButton(
              onPressed: _canOperate ? _checkPermission : null,
              child: const Text('Check permission again'),
            ),
            const SizedBox(height: 16),
            Text(
              'Public Atlanta updates',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            const Text(
              'These updates contain public Atlanta information. '
              'Private trip updates use your account registration.',
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _canOperate
                  ? _subscribeToAtlantaUpdates
                  : null,
              child: const Text('Subscribe to Atlanta updates'),
            ),
            TextButton(
              onPressed: _canOperate
                  ? _unsubscribeFromAtlantaUpdates
                  : null,
              child: const Text('Unsubscribe from Atlanta updates'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _notificationCard(InboxNotification notification) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  notification.isRead
                      ? Icons.drafts_outlined
                      : Icons.mark_email_unread_outlined,
                  semanticLabel: notification.isRead ? 'Read' : 'Unread',
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    notification.title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(notification.body),
            const SizedBox(height: 8),
            Text(
              notification.createdAt.toLocal().toString(),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _canOperate
                  ? () => _openNotification(notification)
                  : null,
              child: const Text('Open'),
            ),
            if (!notification.isRead)
              TextButton(
                onPressed: _canOperate
                    ? () => _markRead(notification)
                    : null,
                child: const Text('Mark as read'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _inbox(AsyncSnapshot<NotificationInboxFeed> snapshot) {
    if (snapshot.hasError) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_failureMessage(snapshot.error!)),
          OutlinedButton(
            onPressed: _canOperate ? _reloadInbox : null,
            child: const Text('Retry loading notifications'),
          ),
        ],
      );
    }

    final feed = snapshot.data;

    if (feed == null) {
      return const Text('Loading notifications…');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Notification inbox',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        const Text('Latest 25 notifications'),
        Text('Unread among these notifications: ${feed.unreadCount}'),
        if (feed.fromCache) ...[
          const SizedBox(height: 8),
          const Text(
            'Showing saved notifications. '
            'Connect to refresh or confirm read status.',
          ),
        ],
        if (feed.hasPendingWrites) ...[
          const SizedBox(height: 8),
          const Text('A notification update is waiting for confirmation.'),
        ],
        const SizedBox(height: 12),
        if (feed.notifications.isEmpty)
          const Text('No notifications yet.')
        else
          for (final notification in feed.notifications)
            _notificationCard(notification),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (_busy || _checkingPermission)
            LinearProgressIndicator(
              semanticsLabel: _busy
                  ? 'Waiting for notification confirmation'
                  : 'Checking notification permission',
            ),
          if (_message != null) ...[
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(_message!),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(_error!),
            ),
          ],
          const SizedBox(height: 12),
          _permissionControls(),
          const SizedBox(height: 24),
          StreamBuilder<NotificationInboxFeed>(
            stream: _feed,
            builder: (context, snapshot) => _inbox(snapshot),
          ),
        ],
      ),
    );
  }
}
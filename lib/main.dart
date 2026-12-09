import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';

import 'firebase_options.dart';
import 'screens/account_screen.dart';
import 'screens/auth_screen.dart';
import 'screens/checklist_screen.dart';
import 'screens/invitations_screen.dart';
import 'screens/itinerary_screen.dart';
import 'screens/media_screen.dart';
import 'screens/notifications_screen.dart';
import 'screens/packing_screen.dart';
import 'screens/recommendations_screen.dart';
import 'screens/trip_delete_screen.dart';
import 'screens/trip_editor_screen.dart';
import 'screens/trip_members_screen.dart';
import 'screens/trips_screen.dart';
import 'services/app_configuration.dart';
import 'services/app_telemetry.dart';
import 'services/auth_service.dart';
import 'services/checklist_repository.dart';
import 'services/collaboration_repository.dart';
import 'services/device_registration_repository.dart';
import 'services/itinerary_repository.dart';
import 'services/media_repository.dart';
import 'services/notification_inbox_repository.dart';
import 'services/notification_session.dart';
import 'services/packing_repository.dart';
import 'services/profile_repository.dart';
import 'services/push_service.dart';
import 'services/recommendation_apply_repository.dart';
import 'services/recommendation_repository.dart';
import 'services/trip_delete_repository.dart';
import 'services/trip_deletion_recovery_repository.dart';
import 'services/trip_repository.dart';
import 'services/trip_update_repository.dart';
import 'widgets/trip_deletion_recovery_banner.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }

    final firestore = FirebaseFirestore.instance;

    final telemetry = FirebaseAppTelemetry(
      analytics: FirebaseAnalytics.instance,
      crashlytics: FirebaseCrashlytics.instance,
    );

    await telemetry.initialize();

    final configuration = FirebaseAppConfiguration(
      FirebaseRemoteConfig.instance,
    );

    runApp(
      TropicaGuideApp(
        auth: FirebaseAuthService(FirebaseAuth.instance),
        profiles: FirestoreProfileRepository(firestore),
        trips: FirestoreTripRepository(firestore),
        itineraries: FirestoreItineraryRepository(firestore),
        collaboration: FirestoreCollaborationRepository(firestore),
        packing: FirestorePackingRepository(firestore),
        checklists: FirestoreChecklistRepository(firestore),
        recommendations: FirestoreRecommendationRepository(firestore),
        recommendationApplications:
            FirestoreRecommendationApplyRepository(firestore),
        tripUpdates: FirestoreTripUpdateRepository(firestore),
        tripDeletions: FirestoreTripDeleteRepository(firestore),
        deletionRecovery: FirestoreTripDeletionRecoveryRepository(firestore),
        media: CloudStorageMediaRepository(FirebaseStorage.instance),
        configuration: configuration,
        telemetry: telemetry,
        push: FirebasePushService(FirebaseMessaging.instance),
        registrations: FirestoreDeviceRegistrationRepository(firestore),
        inbox: FirestoreNotificationInboxRepository(firestore),
      ),
    );

    unawaited(configuration.initialize());
  } catch (_) {
    runApp(const StartupFailureApp());
  }
}

class TropicaGuideApp extends StatefulWidget {
  const TropicaGuideApp({
    super.key,
    required this.auth,
    required this.profiles,
    required this.trips,
    this.itineraries,
    this.collaboration,
    this.packing,
    this.checklists,
    this.recommendations,
    this.recommendationApplications,
    this.tripUpdates,
    this.tripDeletions,
    this.deletionRecovery,
    this.media,
    this.configuration,
    this.telemetry,
    this.push,
    this.registrations,
    this.inbox,
  });

  final AuthService auth;
  final ProfileRepository profiles;
  final TripRepository trips;
  final ItineraryRepository? itineraries;
  final CollaborationRepository? collaboration;
  final PackingRepository? packing;
  final ChecklistRepository? checklists;
  final RecommendationRepository? recommendations;
  final RecommendationApplyRepository? recommendationApplications;
  final TripUpdateRepository? tripUpdates;
  final TripDeleteRepository? tripDeletions;
  final TripDeletionRecoveryRepository? deletionRecovery;
  final MediaRepository? media;
  final AppConfiguration? configuration;
  final AppTelemetry? telemetry;
  final PushService? push;
  final DeviceRegistrationRepository? registrations;
  final NotificationInboxRepository? inbox;

  @override
  State<TropicaGuideApp> createState() => _TropicaGuideAppState();
}

class _TropicaGuideAppState extends State<TropicaGuideApp> {
  final _pendingNotification = ValueNotifier<NotificationTarget?>(null);

  late Stream<AuthUser?> _authChanges;

  StreamSubscription<NotificationTarget>? _openedSubscription;

  int _notificationSequence = 0;

  @override
  void initState() {
    super.initState();

    _authChanges = widget.auth.userChanges;
    unawaited(_listenForPush());
  }

  @override
  void didUpdateWidget(covariant TropicaGuideApp oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.auth != widget.auth) {
      _authChanges = widget.auth.userChanges;
    }

    if (oldWidget.push != widget.push) {
      _openedSubscription?.cancel();
      _openedSubscription = null;
      _pendingNotification.value = null;
      unawaited(_listenForPush());
    }
  }

  @override
  void dispose() {
    _openedSubscription?.cancel();
    _pendingNotification.dispose();
    super.dispose();
  }

  void _queueNotification(NotificationTarget target) {
    if (!mounted) {
      return;
    }

    _notificationSequence++;
    _pendingNotification.value = target;
  }

  Future<void> _listenForPush() async {
    final push = widget.push;

    if (push == null) {
      return;
    }

    final sequence = _notificationSequence;

    try {
      _openedSubscription = push.openedTargets.listen(
        (target) {
          if (mounted && widget.push == push) {
            _queueNotification(target);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          debugPrint(
            'TropicaGuide notification navigation could not be updated.',
          );
        },
      );

      await push.initialize();

      if (!mounted || widget.push != push) {
        return;
      }

      final initialTarget = await push.getInitialTarget();

      if (!mounted || widget.push != push) {
        return;
      }

      if (initialTarget != null &&
          sequence == _notificationSequence) {
        _queueNotification(initialTarget);
      }
    } catch (_) {
      debugPrint(
        'TropicaGuide push initialization could not be completed.',
      );
    }
  }

  Widget _buildMaterialApp(Widget home) {
    return MaterialApp(
      title: 'TropicaGuide',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor:
              widget.configuration?.seedColor ??
              AppConfiguration.defaultSeedColor,
        ),
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
      ),
      home: home,
    );
  }

  Widget _buildHome() {
    return StreamBuilder<AuthUser?>(
      stream: _authChanges,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Scaffold(
            body: Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Your account could not be loaded. Please reopen the app.',
                ),
              ),
            ),
          );
        }

        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(
              child: CircularProgressIndicator(
                semanticsLabel: 'Loading account',
              ),
            ),
          );
        }

        final user = snapshot.data;

        if (user == null) {
          return AuthScreen(auth: widget.auth);
        }

        return SignedInHome(
          key: ValueKey(user.uid),
          auth: widget.auth,
          profiles: widget.profiles,
          trips: widget.trips,
          user: user,
          itineraries: widget.itineraries,
          collaboration: widget.collaboration,
          packing: widget.packing,
          checklists: widget.checklists,
          recommendations: widget.recommendations,
          recommendationApplications: widget.recommendationApplications,
          tripUpdates: widget.tripUpdates,
          tripDeletions: widget.tripDeletions,
          deletionRecovery: widget.deletionRecovery,
          media: widget.media,
          configuration: widget.configuration,
          telemetry: widget.telemetry,
          push: widget.push,
          registrations: widget.registrations,
          inbox: widget.inbox,
          pendingNotification: _pendingNotification,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final home = _buildHome();
    final settings = widget.configuration;

    if (settings == null) {
      return _buildMaterialApp(home);
    }

    return ListenableBuilder(
      listenable: settings,
      child: home,
      builder: (context, child) {
        return _buildMaterialApp(child!);
      },
    );
  }
}

enum _TripDestination {
  itinerary,
  edit,
  members,
  packing,
  checklist,
  recommendations,
  cover,
  delete,
}

class SignedInHome extends StatefulWidget {
  const SignedInHome({
    super.key,
    required this.auth,
    required this.profiles,
    required this.trips,
    required this.user,
    this.itineraries,
    this.collaboration,
    this.packing,
    this.checklists,
    this.recommendations,
    this.recommendationApplications,
    this.tripUpdates,
    this.tripDeletions,
    this.deletionRecovery,
    this.media,
    this.configuration,
    this.telemetry,
    this.push,
    this.registrations,
    this.inbox,
    this.pendingNotification,
  });

  final AuthService auth;
  final ProfileRepository profiles;
  final TripRepository trips;
  final AuthUser user;
  final ItineraryRepository? itineraries;
  final CollaborationRepository? collaboration;
  final PackingRepository? packing;
  final ChecklistRepository? checklists;
  final RecommendationRepository? recommendations;
  final RecommendationApplyRepository? recommendationApplications;
  final TripUpdateRepository? tripUpdates;
  final TripDeleteRepository? tripDeletions;
  final TripDeletionRecoveryRepository? deletionRecovery;
  final MediaRepository? media;
  final AppConfiguration? configuration;
  final AppTelemetry? telemetry;
  final PushService? push;
  final DeviceRegistrationRepository? registrations;
  final NotificationInboxRepository? inbox;
  final ValueNotifier<NotificationTarget?>? pendingNotification;

  @override
  State<SignedInHome> createState() => _SignedInHomeState();
}

class _SignedInHomeState extends State<SignedInHome> {
  StreamSubscription<ForegroundPushNotice>? _foregroundSubscription;
  NotificationSession? _notificationSession;

  int _selected = 0;
  bool _openingNotification = false;

  bool get _showPlanComparison {
    return widget.configuration?.planComparisonVisible ??
        AppConfiguration.defaultPlanComparisonVisible;
  }

  bool get _hasNotifications {
    return widget.push != null &&
        widget.registrations != null &&
        widget.inbox != null;
  }

  int get _notificationsIndex {
    return widget.collaboration == null ? 2 : 3;
  }

  @override
  void initState() {
    super.initState();

    _initializeNotificationSession();
    widget.pendingNotification?.addListener(_schedulePendingNotification);
    _listenForForegroundNotices();
    _schedulePendingNotification();
  }

  @override
  void didUpdateWidget(covariant SignedInHome oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.pendingNotification != widget.pendingNotification) {
      oldWidget.pendingNotification
          ?.removeListener(_schedulePendingNotification);
      widget.pendingNotification?.addListener(_schedulePendingNotification);
      _schedulePendingNotification();
    }

    if (oldWidget.push != widget.push) {
      _foregroundSubscription?.cancel();
      _foregroundSubscription = null;
      _listenForForegroundNotices();
    }

    if (oldWidget.push != widget.push ||
        oldWidget.registrations != widget.registrations ||
        oldWidget.user.uid != widget.user.uid) {
      _notificationSession?.dispose();
      _notificationSession = null;
      _initializeNotificationSession();
    }
  }

  @override
  void dispose() {
    widget.pendingNotification
        ?.removeListener(_schedulePendingNotification);
    _foregroundSubscription?.cancel();
    _notificationSession?.dispose();

    super.dispose();
  }

  void _initializeNotificationSession() {
    final push = widget.push;
    final registrations = widget.registrations;

    if (push == null || registrations == null) {
      return;
    }

    final session = NotificationSession(
      uid: widget.user.uid,
      push: push,
      registrations: registrations,
    );

    _notificationSession = session;
    unawaited(session.initialize());
  }

  Future<void> _signOut() async {
    final session = _notificationSession;

    if (session == null) {
      await widget.auth.signOut();
      return;
    }

    await session.signOut(widget.auth.signOut);
  }

  void _listenForForegroundNotices() {
    final push = widget.push;

    if (push == null) {
      return;
    }

    _foregroundSubscription = push.foregroundNotices.listen(
      (notice) {
        if (!mounted) {
          return;
        }

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${notice.title}\n${notice.body}'),
            action: SnackBarAction(
              label: 'Open',
              onPressed: () {
                if (!mounted) {
                  return;
                }

                unawaited(
                  _openNotificationSafely(
                    notice.target ??
                        const NotificationTarget(
                          destination: PushDestination.inbox,
                        ),
                  ),
                );
              },
            ),
          ),
        );
      },
      onError: (Object error, StackTrace stackTrace) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'A push update could not be received. '
                'Open Notifications to check your inbox.',
              ),
            ),
          );
        }
      },
    );
  }

  void _schedulePendingNotification() {
    if (!mounted ||
        _openingNotification ||
        widget.pendingNotification?.value == null) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_openPendingNotification());
      }
    });

    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _openPendingNotification() async {
    final pending = widget.pendingNotification;

    if (!mounted || _openingNotification || pending == null) {
      return;
    }

    final target = pending.value;

    if (target == null) {
      return;
    }

    _openingNotification = true;
    pending.value = null;

    try {
      await _openNotificationSafely(target);
    } finally {
      _openingNotification = false;

      if (mounted) {
        _schedulePendingNotification();
      }
    }
  }

  NotificationsScreen _notificationsScreen() {
    return NotificationsScreen(
      uid: widget.user.uid,
      inbox: widget.inbox!,
      push: widget.push!,
      registrations: widget.registrations!,
      session: _notificationSession,
      onOpenTarget: (target) {
        return _openNotificationSafely(
          target,
          fromInbox: true,
        );
      },
    );
  }

  Future<void> _openNotificationSafely(
    NotificationTarget target, {
    bool fromInbox = false,
  }) async {
    try {
      await _openNotificationTarget(
        target,
        fromInbox: fromInbox,
      );
    } on TripFailure catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.message)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'This notification could not be opened. '
              'Check your connection and current trip access.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _openNotificationTarget(
    NotificationTarget target, {
    required bool fromInbox,
  }) async {
    if (!mounted) {
      return;
    }

    switch (target.destination) {
      case PushDestination.itinerary:
        final itineraries = widget.itineraries;
        final tripId = target.tripId;

        if (itineraries == null ||
            tripId == null ||
            !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(tripId)) {
          throw StateError('The trip notification destination is invalid.');
        }

        await itineraries.load(widget.user.uid, tripId);

        if (!mounted) {
          return;
        }

        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => ItineraryScreen(
              uid: widget.user.uid,
              tripId: tripId,
              repository: itineraries,
            ),
          ),
        );

      case PushDestination.invitations:
        final collaboration = widget.collaboration;

        if (collaboration == null) {
          throw StateError('Invitations are unavailable.');
        }

        if (ModalRoute.of(context)?.isCurrent ?? true) {
          setState(() => _selected = 2);
        } else {
          await Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => InvitationsScreen(
                uid: widget.user.uid,
                repository: collaboration,
              ),
            ),
          );
        }

      case PushDestination.inbox:
        if (!_hasNotifications) {
          throw StateError('The notification inbox is unavailable.');
        }

        if (fromInbox) {
          return;
        }

        if (ModalRoute.of(context)?.isCurrent ?? true) {
          setState(() => _selected = _notificationsIndex);
        } else {
          await Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => _notificationsScreen(),
            ),
          );
        }
    }
  }

  Future<void> _openProfilePhoto() async {
    final media = widget.media;

    if (media == null) {
      return;
    }

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => MediaScreen(
          uid: widget.user.uid,
          repository: media,
        ),
      ),
    );
  }

  Future<void> _resumeTripDeletion(String tripId) async {
    final itineraries = widget.itineraries;
    final deletions = widget.tripDeletions;

    if (itineraries == null || deletions == null) {
      return;
    }

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => TripDeleteScreen(
          uid: widget.user.uid,
          tripId: tripId,
          itineraries: itineraries,
          deletions: deletions,
        ),
      ),
    );
  }

  Future<void> _openTrip(String tripId) async {
    final itineraries = widget.itineraries;
    final collaboration = widget.collaboration;
    final packing = widget.packing;
    final checklists = widget.checklists;
    final recommendations = widget.recommendations;
    final applications = widget.recommendationApplications;
    final tripUpdates = widget.tripUpdates;
    final tripDeletions = widget.tripDeletions;
    final media = widget.media;

    if (itineraries == null) {
      return;
    }

    Widget buildMenu(BuildContext sheetContext) {
      void choose(_TripDestination value) {
        Navigator.of(sheetContext).pop(value);
      }

      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.route_outlined),
                title: const Text('Open itinerary'),
                onTap: () => choose(_TripDestination.itinerary),
              ),
              if (tripUpdates != null)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('Edit trip'),
                  onTap: () => choose(_TripDestination.edit),
                ),
              if (collaboration != null)
                ListTile(
                  leading: const Icon(Icons.group_outlined),
                  title: const Text('Trip members'),
                  onTap: () => choose(_TripDestination.members),
                ),
              if (packing != null && collaboration != null)
                ListTile(
                  leading: const Icon(Icons.backpack_outlined),
                  title: const Text('Shared packing'),
                  onTap: () => choose(_TripDestination.packing),
                ),
              if (checklists != null && collaboration != null)
                ListTile(
                  leading: const Icon(Icons.checklist_outlined),
                  title: const Text('Trip checklist'),
                  onTap: () => choose(_TripDestination.checklist),
                ),
              if (recommendations != null &&
                  applications != null &&
                  _showPlanComparison)
                ListTile(
                  leading: const Icon(Icons.compare_arrows_outlined),
                  title: const Text('Plan comparison'),
                  onTap: () => choose(_TripDestination.recommendations),
                ),
              if (media != null)
                ListTile(
                  leading: const Icon(Icons.image_outlined),
                  title: const Text('Trip cover'),
                  onTap: () => choose(_TripDestination.cover),
                ),
              if (tripDeletions != null)
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Delete trip'),
                  onTap: () => choose(_TripDestination.delete),
                ),
            ],
          ),
        ),
      );
    }

    final destination = await showModalBottomSheet<_TripDestination>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final settings = widget.configuration;

        if (settings == null) {
          return buildMenu(sheetContext);
        }

        return ListenableBuilder(
          listenable: settings,
          builder: (context, child) {
            return buildMenu(context);
          },
        );
      },
    );

    if (!mounted || destination == null) {
      return;
    }

    if (destination == _TripDestination.recommendations &&
        !_showPlanComparison) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Plan comparison is currently unavailable.'),
        ),
      );
      return;
    }

    final Widget screen;

    switch (destination) {
      case _TripDestination.itinerary:
        screen = ItineraryScreen(
          uid: widget.user.uid,
          tripId: tripId,
          repository: itineraries,
        );
      case _TripDestination.edit:
        if (tripUpdates == null) {
          return;
        }

        screen = TripEditorScreen(
          uid: widget.user.uid,
          tripId: tripId,
          itineraries: itineraries,
          updates: tripUpdates,
        );
      case _TripDestination.members:
        if (collaboration == null) {
          return;
        }

        screen = TripMembersScreen(
          uid: widget.user.uid,
          tripId: tripId,
          collaboration: collaboration,
          itineraries: itineraries,
        );
      case _TripDestination.packing:
        if (packing == null || collaboration == null) {
          return;
        }

        screen = PackingScreen(
          uid: widget.user.uid,
          tripId: tripId,
          packing: packing,
          itineraries: itineraries,
          collaboration: collaboration,
        );
      case _TripDestination.checklist:
        if (checklists == null || collaboration == null) {
          return;
        }

        screen = ChecklistScreen(
          uid: widget.user.uid,
          tripId: tripId,
          checklists: checklists,
          itineraries: itineraries,
          collaboration: collaboration,
        );
      case _TripDestination.recommendations:
        if (recommendations == null || applications == null) {
          return;
        }

        screen = RecommendationsScreen(
          uid: widget.user.uid,
          tripId: tripId,
          recommendations: recommendations,
          applications: applications,
          itineraries: itineraries,
          telemetry: widget.telemetry,
        );
      case _TripDestination.cover:
        if (media == null) {
          return;
        }

        screen = MediaScreen(
          uid: widget.user.uid,
          tripId: tripId,
          repository: media,
          itineraries: itineraries,
        );
      case _TripDestination.delete:
        if (tripDeletions == null) {
          return;
        }

        screen = TripDeleteScreen(
          uid: widget.user.uid,
          tripId: tripId,
          itineraries: itineraries,
          deletions: tripDeletions,
        );
    }

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => screen),
    );
  }

  @override
  Widget build(BuildContext context) {
    final collaboration = widget.collaboration;
    final deletionRecovery = widget.deletionRecovery;

    return Scaffold(
      body: IndexedStack(
        index: _selected,
        children: [
          Column(
            children: [
              if (deletionRecovery != null &&
                  widget.tripDeletions != null &&
                  widget.itineraries != null)
                TripDeletionRecoveryBanner(
                  uid: widget.user.uid,
                  repository: deletionRecovery,
                  onResume: _resumeTripDeletion,
                ),
              Expanded(
                child: TripsScreen(
                  uid: widget.user.uid,
                  trips: widget.trips,
                  onOpenTrip: widget.itineraries == null ? null : _openTrip,
                  telemetry: widget.telemetry,
                ),
              ),
            ],
          ),
          AccountScreen(
            auth: widget.auth,
            profiles: widget.profiles,
            user: widget.user,
            onSignOut: _signOut,
          ),
          if (collaboration != null)
            InvitationsScreen(
              uid: widget.user.uid,
              repository: collaboration,
            ),
          if (_hasNotifications)
            _notificationsScreen(),
        ],
      ),
      floatingActionButton: _selected == 1 && widget.media != null
          ? FloatingActionButton.extended(
              onPressed: _openProfilePhoto,
              icon: const Icon(Icons.portrait_outlined),
              label: const Text('Profile photo'),
              tooltip: 'View or change your profile photo',
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selected,
        onDestinationSelected: (value) {
          setState(() => _selected = value);
        },
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.luggage_outlined),
            label: 'Trips',
          ),
          const NavigationDestination(
            icon: Icon(Icons.person_outline),
            label: 'Profile',
          ),
          if (collaboration != null)
            const NavigationDestination(
              icon: Icon(Icons.mail_outline),
              label: 'Invitations',
            ),
          if (_hasNotifications)
            const NavigationDestination(
              icon: Icon(Icons.notifications_outlined),
              label: 'Notifications',
            ),
        ],
      ),
    );
  }
}

class StartupFailureApp extends StatefulWidget {
  const StartupFailureApp({super.key});

  @override
  State<StartupFailureApp> createState() => _StartupFailureAppState();
}

class _StartupFailureAppState extends State<StartupFailureApp> {
  bool _busy = false;

  Future<void> _retry() async {
    if (_busy) {
      return;
    }

    setState(() => _busy = true);

    await main();

    if (mounted) {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'TropicaGuide could not start. Check the Firebase '
                  'configuration and try again.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _busy ? null : _retry,
                  child: Text(_busy ? 'Retrying…' : 'Retry'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
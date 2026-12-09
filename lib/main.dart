import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import 'firebase_options.dart';
import 'screens/account_screen.dart';
import 'screens/auth_screen.dart';
import 'screens/checklist_screen.dart';
import 'screens/invitations_screen.dart';
import 'screens/itinerary_screen.dart';
import 'screens/packing_screen.dart';
import 'screens/recommendations_screen.dart';
import 'screens/trip_delete_screen.dart';
import 'screens/trip_editor_screen.dart';
import 'screens/trip_members_screen.dart';
import 'screens/trips_screen.dart';
import 'services/auth_service.dart';
import 'services/checklist_repository.dart';
import 'services/collaboration_repository.dart';
import 'services/itinerary_repository.dart';
import 'services/packing_repository.dart';
import 'services/profile_repository.dart';
import 'services/recommendation_apply_repository.dart';
import 'services/recommendation_repository.dart';
import 'services/trip_delete_repository.dart';
import 'services/trip_repository.dart';
import 'services/trip_update_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }

    final firestore = FirebaseFirestore.instance;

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
      ),
    );
  } catch (_) {
    runApp(const StartupFailureApp());
  }
}

class TropicaGuideApp extends StatelessWidget {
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

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TropicaGuide',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF24594B),
        ),
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(),
        ),
      ),
      home: StreamBuilder<AuthUser?>(
        stream: auth.userChanges,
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
            return AuthScreen(auth: auth);
          }

          return SignedInHome(
            key: ValueKey(user.uid),
            auth: auth,
            profiles: profiles,
            trips: trips,
            itineraries: itineraries,
            collaboration: collaboration,
            packing: packing,
            checklists: checklists,
            recommendations: recommendations,
            recommendationApplications: recommendationApplications,
            tripUpdates: tripUpdates,
            tripDeletions: tripDeletions,
            user: user,
          );
        },
      ),
    );
  }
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
  final AuthUser user;

  @override
  State<SignedInHome> createState() => _SignedInHomeState();
}

class _SignedInHomeState extends State<SignedInHome> {
  int _selected = 0;

  Future<void> _openTrip(String tripId) async {
    final itineraries = widget.itineraries;
    final collaboration = widget.collaboration;
    final packing = widget.packing;
    final checklists = widget.checklists;
    final recommendations = widget.recommendations;
    final applications = widget.recommendationApplications;
    final tripUpdates = widget.tripUpdates;
    final tripDeletions = widget.tripDeletions;

    if (itineraries == null) {
      return;
    }

    String? destination = 'itinerary';

    if (collaboration != null) {
      destination = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (context) {
          return SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: const Icon(Icons.event_note_outlined),
                    title: const Text('Open itinerary'),
                    onTap: () {
                      Navigator.pop(context, 'itinerary');
                    },
                  ),
                  if (tripUpdates != null)
                    ListTile(
                      leading: const Icon(Icons.edit_outlined),
                      title: const Text('Edit trip'),
                      onTap: () {
                        Navigator.pop(context, 'edit');
                      },
                    ),
                  ListTile(
                    leading: const Icon(Icons.group_outlined),
                    title: const Text('Trip members'),
                    onTap: () {
                      Navigator.pop(context, 'members');
                    },
                  ),
                  if (packing != null)
                    ListTile(
                      leading: const Icon(Icons.backpack_outlined),
                      title: const Text('Shared packing'),
                      onTap: () {
                        Navigator.pop(context, 'packing');
                      },
                    ),
                  if (checklists != null)
                    ListTile(
                      leading: const Icon(Icons.checklist_outlined),
                      title: const Text('Trip checklist'),
                      onTap: () {
                        Navigator.pop(context, 'checklist');
                      },
                    ),
                  if (recommendations != null && applications != null)
                    ListTile(
                      leading: const Icon(Icons.auto_awesome_outlined),
                      title: const Text('Plan comparison'),
                      onTap: () {
                        Navigator.pop(context, 'recommendations');
                      },
                    ),
                  if (tripDeletions != null)
                    ListTile(
                      leading: const Icon(Icons.delete_outline),
                      title: const Text('Delete trip'),
                      onTap: () {
                        Navigator.pop(context, 'delete');
                      },
                    ),
                ],
              ),
            ),
          );
        },
      );
    }

    if (!mounted || destination == null) {
      return;
    }

    if (destination == 'edit' && tripUpdates != null) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => TripEditorScreen(
            uid: widget.user.uid,
            tripId: tripId,
            updates: tripUpdates,
            itineraries: itineraries,
          ),
        ),
      );
    } else if (destination == 'delete' && tripDeletions != null) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => TripDeleteScreen(
            uid: widget.user.uid,
            tripId: tripId,
            deletions: tripDeletions,
            itineraries: itineraries,
          ),
        ),
      );
    } else if (destination == 'members' && collaboration != null) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => TripMembersScreen(
            uid: widget.user.uid,
            tripId: tripId,
            collaboration: collaboration,
            itineraries: itineraries,
          ),
        ),
      );
    } else if (destination == 'packing' &&
        packing != null &&
        collaboration != null) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => PackingScreen(
            uid: widget.user.uid,
            tripId: tripId,
            packing: packing,
            itineraries: itineraries,
            collaboration: collaboration,
          ),
        ),
      );
    } else if (destination == 'checklist' &&
        checklists != null &&
        collaboration != null) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => ChecklistScreen(
            uid: widget.user.uid,
            tripId: tripId,
            checklists: checklists,
            itineraries: itineraries,
            collaboration: collaboration,
          ),
        ),
      );
    } else if (destination == 'recommendations' &&
        recommendations != null &&
        applications != null) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => RecommendationsScreen(
            uid: widget.user.uid,
            tripId: tripId,
            recommendations: recommendations,
            applications: applications,
            itineraries: itineraries,
          ),
        ),
      );
    } else {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => ItineraryScreen(
            uid: widget.user.uid,
            tripId: tripId,
            repository: itineraries,
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final collaboration = widget.collaboration;

    return Scaffold(
      body: IndexedStack(
        index: _selected,
        children: [
          TripsScreen(
            uid: widget.user.uid,
            trips: widget.trips,
            onOpenTrip: widget.itineraries == null
                ? null
                : _openTrip,
          ),
          AccountScreen(
            auth: widget.auth,
            profiles: widget.profiles,
            user: widget.user,
          ),
          if (collaboration != null)
            InvitationsScreen(
              uid: widget.user.uid,
              repository: collaboration,
            ),
        ],
      ),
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
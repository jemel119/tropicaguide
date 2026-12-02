import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import 'firebase_options.dart';
import 'screens/account_screen.dart';
import 'screens/auth_screen.dart';
import 'services/auth_service.dart';
import 'services/profile_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }

    runApp(
      TropicaGuideApp(
        auth: FirebaseAuthService(FirebaseAuth.instance),
        profiles: FirestoreProfileRepository(FirebaseFirestore.instance),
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
  });

  final AuthService auth;
  final ProfileRepository profiles;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TropicaGuide',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF24594B)),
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
          if (user == null) return AuthScreen(auth: auth);

          return AccountScreen(
            key: ValueKey(user.uid),
            auth: auth,
            profiles: profiles,
            user: user,
          );
        },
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
    if (_busy) return;
    setState(() => _busy = true);
    await main();
    if (mounted) setState(() => _busy = false);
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

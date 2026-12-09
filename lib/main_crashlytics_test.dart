import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/material.dart';

import 'firebase_options.dart';
import 'main.dart' as normal_app;
import 'services/app_telemetry.dart';

const _testEnabled = bool.fromEnvironment(
  'ENABLE_CRASHLYTICS_TEST',
  defaultValue: false,
);

Future<void> main() async {
  if (!_testEnabled) {
    await normal_app.main();
    return;
  }

  WidgetsFlutterBinding.ensureInitialized();

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }

    final telemetry = FirebaseAppTelemetry(
      analytics: FirebaseAnalytics.instance,
      crashlytics: FirebaseCrashlytics.instance,
    );

    await telemetry.initialize();

    await FirebaseCrashlytics.instance
        .setCrashlyticsCollectionEnabled(true);

    runApp(const CrashlyticsVerificationApp());
  } catch (_) {
    runApp(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Crashlytics verification could not start. '
                'Check the Firebase configuration and reopen the app.',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class CrashlyticsVerificationApp extends StatelessWidget {
  const CrashlyticsVerificationApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TropicaGuide Crashlytics verification',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF24594B),
        ),
      ),
      home: const CrashlyticsVerificationScreen(),
    );
  }
}

class CrashlyticsVerificationScreen extends StatefulWidget {
  const CrashlyticsVerificationScreen({super.key});

  @override
  State<CrashlyticsVerificationScreen> createState() =>
      _CrashlyticsVerificationScreenState();
}

class _CrashlyticsVerificationScreenState
    extends State<CrashlyticsVerificationScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _confirmTest() async {
    if (_busy) {
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Send the test exception?'),
        content: const Text(
          'This deliberately throws a Dart exception so we can '
          'verify its report in Firebase Crashlytics.\n\n'
          'The app may remain open. This does not confirm that '
          'Firebase has received the report.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Send test exception'),
          ),
        ],
      ),
    );

    if (!mounted) {
      return;
    }

    if (confirmed != true) {
      setState(() => _busy = false);
      return;
    }

    try {
      await FirebaseCrashlytics.instance.log(
        'TropicaGuide controlled Dart exception verification.',
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'The test could not be prepared. Please retry.';
        });
      }
      return;
    }

    _throwControlledTestException();
  }

  Never _throwControlledTestException() {
    throw StateError(
      'TropicaGuide controlled Crashlytics verification exception.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Crashlytics verification'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Verification build',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Use this screen to send one deliberate test exception. '
            'Then check the TropicaGuide Android app in '
            'Firebase Console → Crashlytics.',
          ),
          const SizedBox(height: 16),
          const Text(
            'Verify that the report contains a readable stack trace '
            'with _throwControlledTestException in it.',
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _confirmTest,
            child: const Text('Send controlled test exception'),
          ),
          if (_busy) ...[
            const SizedBox(height: 16),
            const Text(
              'If you confirmed the test, check Firebase Crashlytics '
              'for the report. Reopen this verification app if needed.',
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 16),
            Semantics(
              liveRegion: true,
              child: Text(_error!),
            ),
          ],
        ],
      ),
    );
  }
}
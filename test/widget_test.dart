import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tropica_guide/main.dart';
import 'package:tropica_guide/screens/auth_screen.dart';
import 'package:tropica_guide/services/auth_service.dart';
import 'package:tropica_guide/services/profile_repository.dart';

class FakeAuthService implements AuthService {
  final changes = StreamController<AuthUser?>.broadcast();
  int signInCalls = 0;
  int registerCalls = 0;
  int resetCalls = 0;
  String? lastEmail;
  String? lastPassword;
  AuthFailure? failure;
  Completer<void>? pending;

  @override
  Stream<AuthUser?> get userChanges => changes.stream;

  @override
  Future<void> signIn(String email, String password) async {
    signInCalls++;
    lastEmail = email;
    lastPassword = password;
    if (failure != null) throw failure!;
    if (pending != null) await pending!.future;
  }

  @override
  Future<void> register(String email, String password) async {
    registerCalls++;
  }

  @override
  Future<void> resetPassword(String email) async {
    resetCalls++;
    lastEmail = email;
  }

  @override
  Future<void> signInWithGoogle() async {}

  @override
  Future<void> signOut() async {
    changes.add(null);
  }
}

class FakeProfileRepository implements ProfileRepository {
  @override
  Future<TravelerProfile> load(String uid) async => const TravelerProfile();

  @override
  Future<TravelerProfile> save(String uid, TravelerProfile profile) async =>
      profile.withRevision(profile.revision + 1);
}

void main() {
  late FakeAuthService auth;

  setUp(() {
    auth = FakeAuthService();
  });

  tearDown(() async {
    await auth.changes.close();
  });

  Future<void> openForm(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(home: AuthScreen(auth: auth)));
  }

  testWidgets('Invalid email does not request sign-in', (tester) async {
    await openForm(tester);
    await tester.enterText(find.byType(TextFormField).first, 'invalid');
    await tester.enterText(find.byType(TextFormField).at(1), 'password123');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pump();

    expect(auth.signInCalls, 0);
    expect(find.text('Enter a valid email address.'), findsOneWidget);
  });

  testWidgets('Sign-in trims email and preserves password', (tester) async {
    await openForm(tester);
    await tester.enterText(
      find.byType(TextFormField).first,
      ' traveler@example.com ',
    );
    await tester.enterText(find.byType(TextFormField).at(1), ' password123 ');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(auth.lastEmail, 'traveler@example.com');
    expect(auth.lastPassword, ' password123 ');
  });

  testWidgets('Registration rejects mismatched confirmation', (tester) async {
    await openForm(tester);
    await tester.tap(find.text('Create an account'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextFormField).first,
      'traveler@example.com',
    );
    await tester.enterText(find.byType(TextFormField).at(1), 'password123');
    await tester.enterText(find.byType(TextFormField).at(2), 'different');
    await tester.ensureVisible(
      find.widgetWithText(FilledButton, 'Create account'),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await tester.pump();

    expect(auth.registerCalls, 0);
    expect(find.text('The passwords do not match.'), findsOneWidget);
  });

  testWidgets('An unfinished request cannot be submitted twice', (
    tester,
  ) async {
    auth.pending = Completer<void>();
    await openForm(tester);
    await tester.enterText(
      find.byType(TextFormField).first,
      'traveler@example.com',
    );
    await tester.enterText(find.byType(TextFormField).at(1), 'password123');
    final button = find.widgetWithText(FilledButton, 'Sign in');
    await tester.tap(button);
    await tester.pump();
    expect(tester.widget<FilledButton>(button).onPressed, isNull);

    auth.pending!.complete();
    await tester.pumpAndSettle();
    expect(auth.signInCalls, 1);
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
  });

  testWidgets('Failed sign-in shows a recoverable message', (tester) async {
    auth.failure = const AuthFailure(
      'Check your internet connection and try again.',
    );
    await openForm(tester);
    await tester.enterText(
      find.byType(TextFormField).first,
      'traveler@example.com',
    );
    await tester.enterText(find.byType(TextFormField).at(1), 'password123');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(find.text(auth.failure!.message), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Sign in'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('Reset uses email without requiring a password', (tester) async {
    await openForm(tester);
    await tester.tap(find.text('Forgot password?'));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'traveler@example.com');
    await tester.tap(find.widgetWithText(FilledButton, 'Reset password'));
    await tester.pumpAndSettle();

    expect(auth.resetCalls, 1);
    expect(
      find.text(
        'If an account uses this email, password reset instructions will be sent.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Auth state changes open and close the account screen', (
    tester,
  ) async {
    await tester.pumpWidget(
      TropicaGuideApp(auth: auth, profiles: FakeProfileRepository()),
    );
    auth.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.text('Continue with Google'), findsOneWidget);

    auth.changes.add(
      const AuthUser(uid: 'demo-user', email: 'traveler@example.com'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Your account'), findsOneWidget);

    final signOut = find.widgetWithText(OutlinedButton, 'Sign out');
    await tester.scrollUntilVisible(
      signOut,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(signOut.hitTestable(), findsOneWidget);
    await tester.tap(signOut);
    await tester.pumpAndSettle();
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('Your account'), findsNothing);
  });
}

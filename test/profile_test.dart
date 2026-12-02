import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tropica_guide/screens/account_screen.dart';
import 'package:tropica_guide/services/auth_service.dart';
import 'package:tropica_guide/services/profile_repository.dart';

class ProfileTestAuth implements AuthService {
  @override
  Stream<AuthUser?> get userChanges => const Stream.empty();

  @override
  Future<void> signIn(String email, String password) async {}

  @override
  Future<void> register(String email, String password) async {}

  @override
  Future<void> resetPassword(String email) async {}

  @override
  Future<void> signInWithGoogle() async {}

  @override
  Future<void> signOut() async {}
}

class ProfileTestRepository implements ProfileRepository {
  TravelerProfile stored = const TravelerProfile(
    displayName: 'Demo Traveler',
    interests: ['Culture'],
    dailyBudgetCents: 2500,
    revision: 1,
  );
  ProfileFailure? saveFailure;
  int saveCalls = 0;

  @override
  Future<TravelerProfile> load(String uid) async => stored;

  @override
  Future<TravelerProfile> save(String uid, TravelerProfile profile) async {
    saveCalls++;
    if (saveFailure != null) throw saveFailure!;
    stored = profile.withRevision(profile.revision + 1);
    return stored;
  }
}

void main() {
  test('Budget parsing preserves exact cents', () {
    expect(TravelerProfile.parseBudget(' 12.30 '), 1230);
    expect(TravelerProfile.parseBudget('0'), 0);
    expect(TravelerProfile.parseBudget('12.3'), 1230);
    expect(TravelerProfile.parseBudget(''), isNull);
  });

  test('Invalid budget formats are rejected', () {
    for (final input in [
      '-1',
      '1.234',
      'text',
      '1e3',
      List.filled(40, '9').join(),
    ]) {
      expect(
        () => TravelerProfile.parseBudget(input),
        throwsFormatException,
        reason: input,
      );
    }
  });

  test('Invalid profile name and duplicate interests are rejected', () {
    expect(
      () => const TravelerProfile(displayName: ' ').validate(),
      throwsA(isA<ProfileFailure>()),
    );
    expect(
      () => const TravelerProfile(
        displayName: 'Traveler',
        interests: ['Food', 'Food'],
      ).validate(),
      throwsA(isA<ProfileFailure>()),
    );
  });

  Future<void> openProfile(
    WidgetTester tester,
    ProfileTestRepository repository,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AccountScreen(
          auth: ProfileTestAuth(),
          profiles: repository,
          user: const AuthUser(uid: 'demo', email: 'demo@example.com'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapVisible(WidgetTester tester, Finder control) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      control,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(control), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(control.hitTestable(), findsOneWidget);
    await tester.tap(control);
    await tester.pumpAndSettle();
  }

  testWidgets('Saved profile values load into the form', (tester) async {
    await openProfile(tester, ProfileTestRepository());
    final name = tester.widget<TextFormField>(find.byType(TextFormField).first);
    final budget = tester.widget<TextFormField>(
      find.byType(TextFormField).at(1),
    );
    expect(name.controller!.text, 'Demo Traveler');
    expect(budget.controller!.text, '25.00');
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, 'Culture'))
          .selected,
      isTrue,
    );
  });

  testWidgets('Successful save updates the profile revision', (tester) async {
    final repository = ProfileTestRepository();
    await openProfile(tester, repository);
    await tester.enterText(
      find.byType(TextFormField).first,
      'Updated Traveler',
    );
    await tapVisible(tester, find.widgetWithText(FilledButton, 'Save profile'));
    expect(repository.saveCalls, 1);
    expect(repository.stored.displayName, 'Updated Traveler');
    expect(repository.stored.revision, 2);
    expect(find.text('Profile saved.'), findsOneWidget);
  });

  testWidgets('Failed save keeps typed entries available for retry', (
    tester,
  ) async {
    final repository = ProfileTestRepository()
      ..saveFailure = const ProfileFailure(
        'Connect to the internet and retry.',
      );
    await openProfile(tester, repository);
    await tester.enterText(
      find.byType(TextFormField).first,
      'Unsaved Traveler',
    );
    await tapVisible(tester, find.widgetWithText(FilledButton, 'Save profile'));
    expect(repository.saveCalls, 1);
    expect(find.text('Connect to the internet and retry.'), findsOneWidget);
    expect(
      tester
          .widget<TextFormField>(find.byType(TextFormField).first)
          .controller!
          .text,
      'Unsaved Traveler',
    );
    expect(repository.stored.displayName, 'Demo Traveler');
  });

  testWidgets('Conflict requires reload before a second save', (tester) async {
    final repository = ProfileTestRepository()
      ..saveFailure = const ProfileConflict();
    await openProfile(tester, repository);
    await tapVisible(tester, find.widgetWithText(FilledButton, 'Save profile'));
    final button = find.widgetWithText(FilledButton, 'Save profile');
    expect(tester.widget<FilledButton>(button).onPressed, isNull);

    await tapVisible(
      tester,
      find.widgetWithText(TextButton, 'Reload saved profile'),
    );
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    expect(repository.saveCalls, 1);
  });
}

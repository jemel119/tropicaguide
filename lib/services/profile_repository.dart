import 'package:cloud_firestore/cloud_firestore.dart';

class ProfileFailure implements Exception {
  const ProfileFailure(this.message);

  final String message;
}

class ProfileConflict extends ProfileFailure {
  const ProfileConflict()
    : super(
        'This profile changed elsewhere. Reload the saved profile before saving.',
      );
}

class TravelerProfile {
  const TravelerProfile({
    this.displayName = '',
    this.interests = const [],
    this.dailyBudgetCents,
    this.requiresStepFree = false,
    this.sharePlanningPreferences = false,
    this.revision = 0,
  });

  static const interestOptions = [
    'Food',
    'Culture',
    'Nature',
    'Shopping',
    'Entertainment',
  ];

  final String displayName;
  final List<String> interests;
  final int? dailyBudgetCents;
  final bool requiresStepFree;
  final bool sharePlanningPreferences;
  final int revision;

  TravelerProfile withRevision(int value) => TravelerProfile(
    displayName: displayName,
    interests: interests,
    dailyBudgetCents: dailyBudgetCents,
    requiresStepFree: requiresStepFree,
    sharePlanningPreferences: sharePlanningPreferences,
    revision: value,
  );

  static int? parseBudget(String input) {
    final value = input.trim();
    if (value.isEmpty) return null;
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(value)) {
      throw const FormatException(
        'Enter a non-negative amount with up to 2 decimal places.',
      );
    }

    final parts = value.split('.');
    final fraction = parts.length == 2 ? parts[1].padRight(2, '0') : '00';
    final cents = int.tryParse('${parts[0]}$fraction');
    if (cents == null || cents > 9007199254740991) {
      throw const FormatException('This amount is too large.');
    }
    return cents;
  }

  String get budgetText {
    final cents = dailyBudgetCents;
    if (cents == null) return '';
    return '${cents ~/ 100}.${(cents % 100).toString().padLeft(2, '0')}';
  }

  void validate() {
    final name = displayName.trim();
    if (name.length < 2 || name.length > 60) {
      throw const ProfileFailure(
        'Use 2 to 60 characters for your display name.',
      );
    }
    if (dailyBudgetCents != null &&
        (dailyBudgetCents! < 0 || dailyBudgetCents! > 9007199254740991)) {
      throw const ProfileFailure('Enter a valid daily budget.');
    }
    if (interests.toSet().length != interests.length ||
        interests.any((value) => !interestOptions.contains(value))) {
      throw const ProfileFailure(
        'Select interests from the available choices.',
      );
    }
  }
}

abstract class ProfileRepository {
  Future<TravelerProfile> load(String uid);
  Future<TravelerProfile> save(String uid, TravelerProfile profile);
}

class FirestoreProfileRepository implements ProfileRepository {
  FirestoreProfileRepository(this._firestore);

  final FirebaseFirestore _firestore;

  DocumentReference<Map<String, dynamic>> _user(String uid) =>
      _firestore.collection('users').doc(uid);

  @override
  Future<TravelerProfile> load(String uid) => _request(() {
    return _firestore.runTransaction((transaction) async {
      final userRef = _user(uid);
      final user = await transaction.get(userRef);
      final preferences = await transaction.get(
        userRef.collection('private').doc('preferences'),
      );

      if (!user.exists && !preferences.exists) return const TravelerProfile();
      if (!user.exists || !preferences.exists) {
        throw const ProfileFailure(
          'The saved profile is incomplete. Please retry.',
        );
      }

      final data = user.data()!;
      final settings = preferences.data()!;
      if (data['revision'] != settings['revision']) {
        throw const ProfileFailure(
          'The saved profile versions do not match. Please retry.',
        );
      }

      final result = TravelerProfile(
        displayName: data['displayName'] as String,
        interests: List<String>.from(settings['interests'] as List),
        dailyBudgetCents: settings['dailyBudgetCents'] as int?,
        requiresStepFree: settings['requiresStepFree'] as bool,
        sharePlanningPreferences: settings['sharePlanningPreferences'] as bool,
        revision: data['revision'] as int,
      );
      result.validate();
      return result;
    });
  });

  @override
  Future<TravelerProfile> save(
    String uid,
    TravelerProfile profile,
  ) => _request(() async {
    profile.validate();
    final revision = await _firestore.runTransaction((transaction) async {
      final userRef = _user(uid);
      final preferencesRef = userRef.collection('private').doc('preferences');
      final user = await transaction.get(userRef);
      final preferences = await transaction.get(preferencesRef);
      final currentRevision = user.data()?['revision'] ?? 0;

      if (user.exists != preferences.exists ||
          (preferences.exists &&
              preferences.data()?['revision'] != currentRevision)) {
        throw const ProfileFailure(
          'The saved profile is incomplete. Please reload.',
        );
      }
      if (currentRevision != profile.revision) {
        throw const ProfileConflict();
      }

      final nextRevision = profile.revision + 1;
      transaction.set(userRef, {
        'displayName': profile.displayName.trim(),
        'revision': nextRevision,
        'createdAt': user.data()?['createdAt'] ?? FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      transaction.set(preferencesRef, {
        'interests': profile.interests,
        'dailyBudgetCents': profile.dailyBudgetCents,
        'requiresStepFree': profile.requiresStepFree,
        'sharePlanningPreferences': profile.sharePlanningPreferences,
        'revision': nextRevision,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return nextRevision;
    });
    return profile.withRevision(revision);
  });

  Future<T> _request<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on ProfileFailure {
      rethrow;
    } on FirebaseException catch (error) {
      final message = switch (error.code) {
        'permission-denied' =>
          'You do not have permission to access this profile.',
        'unavailable' || 'deadline-exceeded' => 'Connect to the internet and retry. Your entries are still on this screen.',
        'aborted' => 'Another update interrupted this request. Please reload and try again.',
        _ => 'The profile request could not finish. Please retry.',
      };
      throw ProfileFailure(message);
    } catch (_) {
      throw const ProfileFailure(
        'The profile could not be read or saved. Please retry.',
      );
    }
  }
}

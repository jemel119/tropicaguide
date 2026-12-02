import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

class AuthUser {
  const AuthUser({
    required this.uid,
    required this.email,
    this.displayName,
  });

  final String uid;
  final String? email;
  final String? displayName;
}

class AuthFailure implements Exception {
  const AuthFailure(this.message);

  final String message;
}

abstract class AuthService {
  Stream<AuthUser?> get userChanges;

  Future<void> signIn(String email, String password);
  Future<void> register(String email, String password);
  Future<void> resetPassword(String email);
  Future<void> signInWithGoogle();
  Future<void> signOut();
}

class FirebaseAuthService implements AuthService {
  FirebaseAuthService(this._auth);

  final FirebaseAuth _auth;
  bool _googleReady = false;

  @override
  Stream<AuthUser?> get userChanges => _auth.userChanges().map(
    (user) => user == null
        ? null
        : AuthUser(
            uid: user.uid,
            email: user.email,
            displayName: user.displayName,
          ),
  );

  @override
  Future<void> signIn(String email, String password) => _perform(() async {
    await _auth.signInWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
  });

  @override
  Future<void> register(String email, String password) => _perform(() async {
    await _auth.createUserWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
  });

  @override
  Future<void> resetPassword(String email) => _perform(() async {
    try {
      await _auth.sendPasswordResetEmail(email: email.trim());
    } on FirebaseAuthException catch (error) {
      if (error.code != 'user-not-found') rethrow;
    }
  });

  @override
  Future<void> signInWithGoogle() => _perform(() async {
    final google = GoogleSignIn.instance;

    if (!_googleReady) {
      await google.initialize();
      _googleReady = true;
    }

    final account = await google.authenticate();
    final idToken = account.authentication.idToken;

    if (idToken == null) {
      throw const AuthFailure('Google sign-in did not finish. Please retry.');
    }

    await _auth.signInWithCredential(
      GoogleAuthProvider.credential(idToken: idToken),
    );
  });

  @override
  Future<void> signOut() => _perform(_auth.signOut);

  Future<void> _perform(Future<void> Function() action) async {
    try {
      await action();
    } on AuthFailure {
      rethrow;
    } on FirebaseAuthException catch (error) {
      throw AuthFailure(_firebaseMessage(error.code));
    } on GoogleSignInException catch (error) {
      final message = switch (error.code) {
        GoogleSignInExceptionCode.canceled =>
          'Google sign-in was canceled or could not finish.',
        GoogleSignInExceptionCode.clientConfigurationError ||
        GoogleSignInExceptionCode.providerConfigurationError =>
          'Google sign-in is not configured correctly for this build.',
        _ => 'Google sign-in could not finish. Please retry.',
      };
      throw AuthFailure(message);
    } catch (_) {
      throw const AuthFailure('The request could not finish. Please retry.');
    }
  }

  String _firebaseMessage(String code) => switch (code) {
    'invalid-credential' || 'wrong-password' || 'user-not-found' =>
      'The email or password is incorrect.',
    'email-already-in-use' => 'An account already uses this email.',
    'invalid-email' => 'Enter a valid email address.',
    'weak-password' || 'password-does-not-meet-requirements' =>
      'Choose a stronger password that meets the account requirements.',
    'network-request-failed' =>
      'Check your internet connection and try again.',
    'too-many-requests' => 'Too many attempts. Please try again later.',
    'user-disabled' => 'This account is disabled.',
    'operation-not-allowed' => 'This sign-in method is currently unavailable.',
    'account-exists-with-different-credential' =>
      'Sign in using the method already linked to this email.',
    _ => 'The request could not finish. Please retry.',
  };
}

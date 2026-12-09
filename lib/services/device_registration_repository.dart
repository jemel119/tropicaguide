import 'package:cloud_firestore/cloud_firestore.dart';

class DeviceRegistrationFailure implements Exception {
  const DeviceRegistrationFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

abstract class DeviceRegistrationRepository {
  Future<void> register(
    String uid,
    String installationId,
  );

  Future<void> unregister(
    String uid,
    String installationId,
  );
}

class FirestoreDeviceRegistrationRepository
    implements DeviceRegistrationRepository {
  FirestoreDeviceRegistrationRepository(this._firestore);

  final FirebaseFirestore _firestore;

  static bool _validId(String value) {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);
  }

  void _validateIdentifiers(String uid, String installationId) {
    if (!_validId(uid) || !_validId(installationId)) {
      throw const DeviceRegistrationFailure(
        'The notification registration identifiers are invalid.',
      );
    }
  }

  DocumentReference<Map<String, dynamic>> _reference(
    String installationId,
  ) {
    return _firestore
        .collection('pushInstallations')
        .doc(installationId);
  }

  @override
  Future<void> register(
    String uid,
    String installationId,
  ) async {
    _validateIdentifiers(uid, installationId);

    try {
      final reference = _reference(installationId);

      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(reference);
        final existing = snapshot.data();

        if (snapshot.exists) {
          if (existing?['ownerUid'] != uid) {
            throw const DeviceRegistrationFailure(
              'This device registration belongs to another account. '
              'Sign out of that account before registering it here.',
            );
          }

          if (existing?['schemaVersion'] != 1 ||
              existing?['installationId'] != installationId ||
              existing?['platform'] != 'android' ||
              existing?['createdAt'] is! Timestamp) {
            throw const DeviceRegistrationFailure(
              'This notification registration needs review.',
            );
          }
        }

        transaction.set(reference, {
          'schemaVersion': 1,
          'ownerUid': uid,
          'installationId': installationId,
          'platform': 'android',
          'enabled': true,
          'createdAt': existing?['createdAt'] ??
              FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });
    } on DeviceRegistrationFailure {
      rethrow;
    } catch (_) {
      throw const DeviceRegistrationFailure(
        'Device registration could not be confirmed. '
        'Check your connection and retry.',
      );
    }
  }

  @override
  Future<void> unregister(
    String uid,
    String installationId,
  ) async {
    _validateIdentifiers(uid, installationId);

    try {
      final reference = _reference(installationId);

      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(reference);

        if (!snapshot.exists) {
          return;
        }

        if (snapshot.data()?['ownerUid'] != uid) {
          throw const DeviceRegistrationFailure(
            'This account cannot remove another account’s '
            'notification registration.',
          );
        }

        transaction.delete(reference);
      });
    } on DeviceRegistrationFailure {
      rethrow;
    } catch (_) {
      throw const DeviceRegistrationFailure(
        'Device registration removal could not be confirmed. '
        'Check your connection and retry.',
      );
    }
  }
}
import 'dart:typed_data';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';

class MediaFailure implements Exception {
  const MediaFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

class MediaUpload {
  const MediaUpload({
    required this.progress,
    required this.completed,
    required this.cancel,
  });

  final Stream<double> progress;
  final Future<void> completed;
  final Future<bool> Function() cancel;
}

abstract class MediaRepository {
  static const maximumBytes = 5 * 1024 * 1024;

  Future<Uint8List?> loadProfile(String uid);

  Future<Uint8List?> loadTripCover(String tripId);

  MediaUpload uploadProfile(String uid, Uint8List bytes);

  MediaUpload uploadTripCover(
    String uid,
    String tripId,
    Uint8List bytes,
  );

  Future<void> deleteProfile(String uid);

  Future<void> deleteTripCover(String tripId);
}

class CloudStorageMediaRepository implements MediaRepository {
  CloudStorageMediaRepository(this._storage);

  final FirebaseStorage _storage;

  String _profilePath(String uid) {
    _validateId(uid);
    return 'users/$uid/profile/avatar';
  }

  String _tripPath(String tripId) {
    _validateId(tripId);
    return 'trips/$tripId/media/cover';
  }

  static void _validateId(String value) {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value)) {
      throw const MediaFailure('The image location is invalid.');
    }
  }

  static bool _hasBytes(
    Uint8List bytes,
    int offset,
    List<int> expected,
  ) {
    if (bytes.length < offset + expected.length) {
      return false;
    }

    for (var index = 0; index < expected.length; index++) {
      if (bytes[offset + index] != expected[index]) {
        return false;
      }
    }

    return true;
  }

  static String _contentType(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > MediaRepository.maximumBytes) {
      throw const MediaFailure(
        'Choose a nonempty image no larger than 5 MiB.',
      );
    }

    if (_hasBytes(bytes, 0, [0xFF, 0xD8, 0xFF])) {
      return 'image/jpeg';
    }

    if (_hasBytes(
      bytes,
      0,
      [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
    )) {
      return 'image/png';
    }

    if (_hasBytes(bytes, 0, [0x52, 0x49, 0x46, 0x46]) &&
        _hasBytes(bytes, 8, [0x57, 0x45, 0x42, 0x50])) {
      return 'image/webp';
    }

    throw const MediaFailure('Choose a JPEG, PNG, or WebP image.');
  }

  Future<Uint8List?> _load(String path) async {
    try {
      return await _storage.ref(path).getData(
        MediaRepository.maximumBytes,
      );
    } on FirebaseException catch (error) {
      if (error.code == 'object-not-found') {
        return null;
      }

      throw _failure(error);
    } catch (error) {
      throw _failure(error);
    }
  }

  MediaUpload _upload(
    String uid,
    String path,
    Uint8List bytes,
  ) {
    _validateId(uid);

    final contentType = _contentType(bytes);

    try {
      final task = _storage.ref(path).putData(
        bytes,
        SettableMetadata(
          contentType: contentType,
          cacheControl: 'private, no-store, max-age=0',
          customMetadata: {
            'ownerUid': uid,
          },
        ),
      );

      final progress = task.snapshotEvents.map((snapshot) {
        if (snapshot.totalBytes <= 0) {
          return 0.0;
        }

        return (snapshot.bytesTransferred / snapshot.totalBytes)
            .clamp(0.0, 1.0)
            .toDouble();
      }).handleError((Object error, StackTrace stackTrace) {
        throw _failure(error);
      });

      final completed = task.then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          throw _failure(error);
        },
      );

      return MediaUpload(
        progress: progress,
        completed: completed,
        cancel: () async {
          try {
            return await task.cancel();
          } catch (error) {
            throw _failure(error);
          }
        },
      );
    } catch (error) {
      throw _failure(error);
    }
  }

  Future<void> _delete(String path) async {
    try {
      await _storage.ref(path).delete();
    } on FirebaseException catch (error) {
      if (error.code != 'object-not-found') {
        throw _failure(error);
      }
    } catch (error) {
      throw _failure(error);
    }
  }

  @override
  Future<Uint8List?> loadProfile(String uid) {
    return _load(_profilePath(uid));
  }

  @override
  Future<Uint8List?> loadTripCover(String tripId) {
    return _load(_tripPath(tripId));
  }

  @override
  MediaUpload uploadProfile(String uid, Uint8List bytes) {
    return _upload(uid, _profilePath(uid), bytes);
  }

  @override
  MediaUpload uploadTripCover(
    String uid,
    String tripId,
    Uint8List bytes,
  ) {
    return _upload(uid, _tripPath(tripId), bytes);
  }

  @override
  Future<void> deleteProfile(String uid) {
    return _delete(_profilePath(uid));
  }

  @override
  Future<void> deleteTripCover(String tripId) {
    return _delete(_tripPath(tripId));
  }

  static MediaFailure _failure(Object error) {
    if (error is MediaFailure) {
      return error;
    }

    if (error is FirebaseException) {
      switch (error.code) {
        case 'unauthorized':
        case 'unauthenticated':
          return const MediaFailure(
            'Image access was denied. Sign in again or reload trip access.',
          );
        case 'canceled':
          return const MediaFailure(
            'Upload canceled. Reload the image to check its current state.',
          );
        case 'retry-limit-exceeded':
          return const MediaFailure(
            'The image request timed out. Check your connection and retry.',
          );
        case 'bucket-not-found':
        case 'no-default-bucket':
        case 'project-not-found':
          return const MediaFailure(
            'Image storage is not configured for this project.',
          );
        case 'quota-exceeded':
          return const MediaFailure(
            'Image storage is temporarily unavailable. Please retry later.',
          );
        case 'download-size-exceeded':
          return const MediaFailure(
            'The stored image exceeds the supported size.',
          );
      }
    }

    return const MediaFailure(
      'The image operation could not be confirmed. Please retry.',
    );
  }
}
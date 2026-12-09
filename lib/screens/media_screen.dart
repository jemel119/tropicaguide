import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../services/itinerary_repository.dart';
import '../services/media_repository.dart';
import '../services/trip_repository.dart';

class MediaScreen extends StatefulWidget {
  const MediaScreen({
    super.key,
    required this.uid,
    required this.repository,
    this.tripId,
    this.itineraries,
  }) : assert(tripId == null || itineraries != null);

  final String uid;
  final MediaRepository repository;
  final String? tripId;
  final ItineraryRepository? itineraries;

  @override
  State<MediaScreen> createState() => _MediaScreenState();
}

class _MediaScreenState extends State<MediaScreen> {
  final _picker = ImagePicker();

  Uint8List? _storedImage;
  Uint8List? _selectedImage;

  MediaUpload? _activeUpload;
  StreamSubscription<double>? _progressSubscription;

  String _targetLabel = '';
  String? _message;
  String? _error;

  double _progress = 0;

  bool _canEdit = false;
  bool _loading = true;
  bool _picking = false;
  bool _recovering = false;
  bool _uploading = false;
  bool _canceling = false;
  bool _deleting = false;
  bool _confirming = false;

  bool get _isProfile => widget.tripId == null;

  bool get _working {
    return _picking ||
        _recovering ||
        _uploading ||
        _deleting ||
        _confirming;
  }

  bool get _canChange => _canEdit && !_loading && !_working;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void dispose() {
    _progressSubscription?.cancel();

    final upload = _activeUpload;

    if (upload != null) {
      unawaited(_cancelSilently(upload));
    }

    super.dispose();
  }

  Future<void> _cancelSilently(MediaUpload upload) async {
    try {
      await upload.cancel();
    } catch (_) {
      // The completion future is handled by the upload operation.
    }
  }

  Future<void> _initialize() async {
    await _load();

    if (mounted && _canEdit) {
      await _recoverSelection();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _canEdit = false;
      _error = null;
    });

    try {
      Uint8List? bytes;
      var canEdit = true;
      var targetLabel = 'Your profile';

      if (_isProfile) {
        bytes = await widget.repository.loadProfile(widget.uid);
      } else {
        final trip = await widget.itineraries!.load(
          widget.uid,
          widget.tripId!,
        );

        canEdit = trip.canEdit;
        targetLabel = trip.title;

        bytes = await widget.repository.loadTripCover(widget.tripId!);
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _storedImage = bytes;
        _canEdit = canEdit;
        _targetLabel = targetLabel;
      });
    } on MediaFailure catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } on TripFailure catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'The image could not be loaded. Please retry.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<Uint8List> _readSelection(XFile file) async {
    final length = await file.length();

    if (length < 1 || length > MediaRepository.maximumBytes) {
      throw const MediaFailure(
        'Choose a nonempty image no larger than 5 MiB.',
      );
    }

    final bytes = await file.readAsBytes();

    if (bytes.isEmpty || bytes.length > MediaRepository.maximumBytes) {
      throw const MediaFailure(
        'Choose a nonempty image no larger than 5 MiB.',
      );
    }

    ui.Codec? codec;

    try {
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 1024,
        targetHeight: 1024,
        allowUpscaling: false,
      );

      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } catch (_) {
      throw const MediaFailure(
        'The selected file could not be decoded as an image.',
      );
    } finally {
      codec?.dispose();
    }

    return bytes;
  }

  Future<void> _chooseImage() async {
    if (!_canChange) {
      return;
    }

    setState(() {
      _picking = true;
      _error = null;
      _message = null;
    });

    try {
      final file = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 85,
        requestFullMetadata: false,
      );

      if (file == null) {
        return;
      }

      final bytes = await _readSelection(file);

      if (mounted) {
        setState(() {
          _selectedImage = bytes;
          _message =
              'Image selected for $_targetLabel. '
              'Review it before uploading.';
        });
      }
    } on MediaFailure catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } on PlatformException {
      if (mounted) {
        setState(() {
          _error =
              'The photo picker could not be opened. '
              'Check photo access and retry.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'The image could not be selected. Please retry.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _picking = false);
      }
    }
  }

  Future<void> _recoverSelection() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }

    setState(() => _recovering = true);

    try {
      final response = await _picker.retrieveLostData();

      if (response.isEmpty) {
        return;
      }

      final files = response.files;

      if (files == null || files.isEmpty) {
        if (mounted) {
          setState(() {
            _error =
                'An interrupted image selection could not be recovered. '
                'Choose the image again.';
          });
        }
        return;
      }

      final bytes = await _readSelection(files.first);

      if (mounted) {
        setState(() {
          _selectedImage = bytes;
          _message =
              'An interrupted image selection was recovered. '
              'Review the image and destination before uploading.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error =
              'The interrupted image selection could not be recovered. '
              'Choose the image again.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _recovering = false);
      }
    }
  }

  Future<void> _upload() async {
    final bytes = _selectedImage;

    if (!_canChange || bytes == null) {
      return;
    }

    setState(() {
      _uploading = true;
      _progress = 0;
      _error = null;
      _message = null;
    });

    try {
      final upload = _isProfile
          ? widget.repository.uploadProfile(widget.uid, bytes)
          : widget.repository.uploadTripCover(
              widget.uid,
              widget.tripId!,
              bytes,
            );

      _activeUpload = upload;

      _progressSubscription = upload.progress.listen(
        (progress) {
          if (mounted) {
            setState(() => _progress = progress);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (mounted) {
            setState(() {
              _error = error is MediaFailure
                  ? error.message
                  : 'Upload progress could not be updated. '
                        'Waiting for confirmation.';
            });
          }
        },
      );

      await upload.completed;

      if (!mounted) {
        return;
      }

      setState(() {
        _selectedImage = null;
        _message = 'Image upload confirmed.';
      });

      await _load();
    } on MediaFailure catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error =
              'Upload could not be confirmed. '
              'Reload the stored image or retry uploading.';
        });
      }
    } finally {
      await _progressSubscription?.cancel();
      _progressSubscription = null;
      _activeUpload = null;

      if (mounted) {
        setState(() {
          _uploading = false;
          _canceling = false;
        });
      }
    }
  }

  Future<void> _cancelUpload() async {
    final upload = _activeUpload;

    if (upload == null || _canceling) {
      return;
    }

    setState(() => _canceling = true);

    try {
      final canceled = await upload.cancel();

      if (mounted && !canceled) {
        setState(() {
          _message =
              'The upload could not be canceled. '
              'Waiting for its confirmed result.';
        });
      }
    } on MediaFailure catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error =
              'Cancellation could not be confirmed. '
              'Waiting for the upload result.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _canceling = false);
      }
    }
  }

  Future<void> _removeImage() async {
    if (!_canChange || _storedImage == null) {
      return;
    }

    setState(() => _confirming = true);

    bool? confirmed;

    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Remove stored image?'),
          content: Text(
            'Remove the stored image for $_targetLabel?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Remove image'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _confirming = false);
      }
    }

    if (!mounted || confirmed != true || !_canChange) {
      return;
    }

    setState(() {
      _deleting = true;
      _error = null;
      _message = null;
    });

    try {
      if (_isProfile) {
        await widget.repository.deleteProfile(widget.uid);
      } else {
        await widget.repository.deleteTripCover(widget.tripId!);
      }

      if (mounted) {
        setState(() {
          _storedImage = null;
          _message = 'Stored image removed.';
        });
      }
    } on MediaFailure catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error =
              'Image removal could not be confirmed. Reload and retry.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _deleting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _selectedImage ?? _storedImage;

    return PopScope(
      canPop: !_working,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && mounted) {
          setState(() {
            _message = _uploading
                ? 'Wait for upload confirmation or cancel the upload.'
                : 'Wait for the current image operation to finish.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isProfile ? 'Profile image' : 'Trip cover'),
        ),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (_targetLabel.isNotEmpty)
              Text(
                _targetLabel,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            const SizedBox(height: 8),
            const Text('JPEG, PNG, or WebP · Maximum 5 MiB'),
            const SizedBox(height: 16),
            if (_loading || _picking || _recovering || _deleting)
              const LinearProgressIndicator(
                semanticsLabel: 'Processing image',
              ),
            if (_uploading) ...[
              LinearProgressIndicator(
                value: _progress,
                semanticsLabel: 'Upload progress',
              ),
              const SizedBox(height: 8),
              Text(
                '${(_progress * 100).round()}% transferred. '
                'Waiting for upload confirmation.',
              ),
              OutlinedButton(
                onPressed: _canceling ? null : _cancelUpload,
                child: Text(
                  _canceling ? 'Requesting cancellation…' : 'Cancel upload',
                ),
              ),
            ],
            if (preview != null) ...[
              const SizedBox(height: 16),
              Text(
                _selectedImage != null
                    ? 'Selected image preview'
                    : 'Stored image',
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 240,
                child: Image.memory(
                  preview,
                  fit: BoxFit.contain,
                  cacheWidth: 1024,
                  semanticLabel: _isProfile
                      ? 'Profile image preview'
                      : 'Trip cover preview',
                  errorBuilder: (context, error, stackTrace) {
                    return const Center(
                      child: Text(
                        'This image could not be displayed. '
                        'Reload or choose another image.',
                      ),
                    );
                  },
                ),
              ),
            ] else if (!_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text('No image stored yet.'),
              ),
            if (_message != null) ...[
              const SizedBox(height: 12),
              Semantics(liveRegion: true, child: Text(_message!)),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Semantics(liveRegion: true, child: Text(_error!)),
            ],
            const SizedBox(height: 24),
            OutlinedButton(
              onPressed: _canChange ? _chooseImage : null,
              child: const Text('Choose image'),
            ),
            FilledButton(
              onPressed: _canChange && _selectedImage != null
                  ? _upload
                  : null,
              child: const Text('Upload selected image'),
            ),
            if (_selectedImage != null)
              TextButton(
                onPressed: _canChange
                    ? () {
                        setState(() {
                          _selectedImage = null;
                          _message = null;
                          _error = null;
                        });
                      }
                    : null,
                child: const Text('Discard selected image'),
              ),
            TextButton(
              onPressed: _canChange && _storedImage != null
                  ? _removeImage
                  : null,
              child: const Text('Remove stored image'),
            ),
            OutlinedButton(
              onPressed: !_working && !_loading ? _load : null,
              child: const Text('Reload stored image'),
            ),
            if (!_loading && !_canEdit && _error == null)
              const Text(
                'You can view this image. '
                'Only trip owners and editors can change the cover.',
              ),
          ],
        ),
      ),
    );
  }
}
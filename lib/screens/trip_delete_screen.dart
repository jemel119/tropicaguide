import 'package:flutter/material.dart';

import '../services/itinerary_repository.dart';
import '../services/trip_delete_repository.dart';
import '../services/trip_repository.dart';

class TripDeleteScreen extends StatefulWidget {
  const TripDeleteScreen({
    super.key,
    required this.uid,
    required this.tripId,
    required this.deletions,
    required this.itineraries,
  });

  final String uid;
  final String tripId;
  final TripDeleteRepository deletions;
  final ItineraryRepository itineraries;

  @override
  State<TripDeleteScreen> createState() => _TripDeleteScreenState();
}

class _TripDeleteScreenState extends State<TripDeleteScreen> {
  TripItinerary? _trip;
  TripDeleteCommand? _pending;

  bool _loading = true;
  bool _busy = false;
  bool _confirming = false;
  bool _needsReload = false;
  bool _deleted = false;

  String? _message;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });

    try {
      final pending = await widget.deletions.loadPending(
        widget.uid,
        widget.tripId,
      );

      if (!mounted) {
        return;
      }

      if (pending != null) {
        setState(() {
          _pending = pending;
          _trip = null;
          _message =
              'An earlier deletion request is pending. '
              'Trip access may already have been revoked. '
              'Retry the same request to check completion.';
        });
        return;
      }

      final trip = await widget.itineraries.load(
        widget.uid,
        widget.tripId,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = null;
        _trip = trip;
        _needsReload = false;
      });
    } on TripFailure catch (error) {
      if (mounted) {
        setState(() {
          _loadError = error.message;
          _needsReload = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadError = 'The trip could not be loaded. Please retry.';
          _needsReload = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  bool get _canDelete {
    return _trip?.role == 'owner' &&
        !_loading &&
        !_busy &&
        !_confirming &&
        !_needsReload &&
        !_deleted &&
        _pending == null;
  }

  Future<void> _confirmDeletion() async {
    if (!_canDelete) {
      return;
    }

    final trip = _trip!;

    setState(() => _confirming = true);

    bool? confirmed;

    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Permanently delete this trip?'),
          content: SingleChildScrollView(
            child: Text(
              'Delete "${trip.title}"?\n\n'
              'This removes the itinerary, shared packing, '
              'trip checklist, recommendations, and invitations. '
              'Every member loses access.\n\n'
              'This action cannot be undone.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete trip'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _confirming = false);
      }
    }

    if (!mounted || confirmed != true || !_canDelete) {
      return;
    }

    await _submit(
      TripDeleteCommand(
        id: widget.deletions.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: trip.revision,
      ),
    );
  }

  Future<void> _submit(TripDeleteCommand command) async {
    if (_busy || _loading || _confirming) {
      return;
    }

    setState(() {
      _pending = command;
      _busy = true;
      _message = null;
    });

    try {
      await widget.deletions.submit(widget.uid, command);

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = null;
        _trip = null;
        _deleted = true;
        _message = 'Trip deletion confirmed.';
      });
    } on TripFailure catch (error) {
      if (mounted) {
        setState(() {
          _message = error.message;

          if (error.terminal) {
            _pending = null;
            _needsReload = true;
          }
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _message =
              'Deletion could not be confirmed. Retry the same request.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final trip = _trip;

    return PopScope(
      canPop: !_busy && !_confirming && _pending == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && mounted) {
          setState(() {
            _message =
                'Confirm the pending deletion result before leaving.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Delete trip')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (_loading || _busy)
              LinearProgressIndicator(
                semanticsLabel: _busy
                    ? 'Waiting for deletion confirmation'
                    : 'Checking trip access and earlier deletion requests',
              ),
            if (_loadError != null) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(_loadError!),
              ),
            ],
            if (_message != null) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(_message!),
              ),
            ],
            if (trip != null && !_deleted) ...[
              const SizedBox(height: 16),
              Text(
                trip.title,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text('${trip.startDate} to ${trip.endDate}'),
              const SizedBox(height: 16),
              const Text(
                'Only the trip owner can permanently delete this trip.',
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _canDelete ? _confirmDeletion : null,
                child: const Text('Review trip deletion'),
              ),
            ],
            if (_pending != null && !_loading && !_busy) ...[
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => _submit(_pending!),
                child: const Text('Retry same deletion request'),
              ),
            ],
            if (_needsReload &&
                _pending == null &&
                !_loading &&
                !_busy &&
                !_deleted) ...[
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: _load,
                child: const Text('Reload trip'),
              ),
            ],
            if (_deleted) ...[
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Return to trips'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
import 'dart:async';

import 'package:flutter/material.dart';

import '../models/itinerary_stop.dart';
import '../services/itinerary_repository.dart';
import '../services/trip_repository.dart';
import 'activity_editor_screen.dart';

class ItineraryScreen extends StatefulWidget {
  const ItineraryScreen({
    super.key,
    required this.uid,
    required this.tripId,
    required this.repository,
  });

  final String uid;
  final String tripId;
  final ItineraryRepository repository;

  @override
  State<ItineraryScreen> createState() => _ItineraryScreenState();
}

class _ItineraryScreenState extends State<ItineraryScreen> {
  StreamSubscription<TripItinerary>? _subscription;

  TripItinerary? _itinerary;
  ItineraryCommand? _pending;

  bool _loading = true;
  bool _busy = false;
  bool _editing = false;
  bool _checkingRequests = false;
  bool _recoveryReady = false;
  bool _needsReload = false;

  String? _loadError;
  String? _recoveryError;
  String? _message;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  Future<void> _recover() async {
    setState(() {
      _checkingRequests = true;
      _recoveryReady = false;
      _recoveryError = null;
    });

    try {
      final pending = await widget.repository.loadPending(
        widget.uid,
        widget.tripId,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _recoveryReady = true;

        if (pending != null) {
          _pending = pending;
          _message =
              'An earlier ${pending.action} request is pending. '
              'Retry it to check the result.';
        }
      });
    } on TripFailure catch (error) {
      if (mounted) {
        setState(() => _recoveryError = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _recoveryError =
              'Earlier requests could not be checked. '
              'Connect and retry before editing.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _checkingRequests = false);
      }
    }
  }

  Future<void> _listen() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });

    await _subscription?.cancel();

    if (!mounted) {
      return;
    }

    _subscription = widget.repository
        .watch(widget.uid, widget.tripId)
        .listen(
          (itinerary) {
            if (!mounted) {
              return;
            }

            setState(() {
              _itinerary = itinerary;
              _loading = false;
              _loadError = null;
              _needsReload = false;
            });
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!mounted) {
              return;
            }

            setState(() {
              _loading = false;
              _needsReload = true;
              _loadError = error is TripFailure
                  ? error.message
                  : 'The itinerary could not be loaded. Please retry.';
            });
          },
        );
  }

  Future<void> _refresh() async {
    if (_checkingRequests || _editing) {
      return;
    }

    await _recover();

    if (mounted) {
      await _listen();
    }
  }

  bool get _canChange {
    return _itinerary?.canEdit == true &&
        _recoveryReady &&
        !_checkingRequests &&
        !_loading &&
        !_busy &&
        !_editing &&
        !_needsReload &&
        _loadError == null &&
        _pending == null;
  }

  String _money(int cents) {
    return '${cents ~/ 100}.'
        '${(cents % 100).toString().padLeft(2, '0')}';
  }

  Future<void> _submit(ItineraryCommand command) async {
    if (_busy || _checkingRequests) {
      return;
    }

    setState(() {
      _pending = command;
      _busy = true;
      _message = null;
    });

    try {
      await widget.repository.submit(widget.uid, command);

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = null;
        _recoveryReady = false;
        _needsReload = true;
        _message = 'Itinerary updated.';
      });

      await _refresh();
    } on TripFailure catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _message = error.message;

        if (error.terminal) {
          _pending = null;
          _recoveryReady = false;
          _needsReload = true;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _message =
              'The result could not be confirmed. Retry the same request.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openEditor({ItineraryStop? existing}) async {
    if (!_canChange) {
      return;
    }

    final itinerary = _itinerary!;

    if (existing == null && itinerary.stops.length >= 8) {
      setState(() {
        _message = 'The pilot supports up to eight itinerary activities.';
      });
      return;
    }

    final requestId = widget.repository.newRequestId(widget.uid);

    setState(() => _editing = true);

    ItineraryStop? result;

    try {
      result = await Navigator.of(context).push<ItineraryStop>(
        MaterialPageRoute(
          builder: (context) => ActivityEditorScreen(
            itinerary: itinerary,
            activityId: existing?.activityId ?? 'custom-$requestId',
            existing: existing,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _editing = false);
      }
    }

    if (!mounted || result == null) {
      return;
    }

    if (!_canChange) {
      setState(() {
        _message =
            'Your trip access or connection changed. '
            'Reload the itinerary before trying again.';
      });
      return;
    }

    final stop = result;

    await _submit(
      ItineraryCommand(
        id: requestId,
        tripId: widget.tripId,
        expectedRevision: itinerary.revision,
        action: existing == null ? 'add' : 'update',
        payload: {
          if (existing != null) 'stopId': existing.id,
          'stop': {
            'activityId': stop.activityId,
            'title': stop.title,
            'date': stop.date,
            'startMinute': stop.startMinute,
            'durationMinutes': stop.durationMinutes,
            'costCents': stop.costCents,
          },
        },
      ),
    );
  }

  Future<void> _reorder(int oldIndex, int newIndex) async {
    if (!_canChange) {
      return;
    }

    final itinerary = _itinerary!;
    final ids = itinerary.stops.map((stop) => stop.id).toList();

    if (newIndex > oldIndex) {
      newIndex -= 1;
    }

    if (oldIndex == newIndex) {
      return;
    }

    final moved = ids.removeAt(oldIndex);
    ids.insert(newIndex, moved);

    await _submit(
      ItineraryCommand(
        id: widget.repository.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: itinerary.revision,
        action: 'reorder',
        payload: {'orderedStopIds': ids},
      ),
    );
  }

  Future<void> _remove(ItineraryStop stop) async {
    if (!_canChange) {
      return;
    }

    final itinerary = _itinerary!;

    setState(() => _editing = true);

    bool? confirmed;

    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) {
          return AlertDialog(
            title: const Text('Remove activity?'),
            content: Text(
              'Remove "${stop.title}" from this itinerary?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Remove'),
              ),
            ],
          );
        },
      );
    } finally {
      if (mounted) {
        setState(() => _editing = false);
      }
    }

    if (!mounted || confirmed != true || !_canChange) {
      return;
    }

    if (_itinerary!.revision != itinerary.revision) {
      setState(() {
        _message =
            'The trip changed while the confirmation was open. '
            'Review it before removing the activity.';
      });
      return;
    }

    await _submit(
      ItineraryCommand(
        id: widget.repository.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: itinerary.revision,
        action: 'remove',
        payload: {'stopId': stop.id},
      ),
    );
  }

  void _moveOneStep(int index, int direction) {
    final target = index + direction;
    final count = _itinerary!.stops.length;

    if (target < 0 || target >= count) {
      return;
    }

    _reorder(index, direction > 0 ? index + 2 : index - 1);
  }

  Widget _notice(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Semantics(
        liveRegion: true,
        child: Text(text),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final itinerary = _itinerary;
    final working = _loading || _busy || _checkingRequests;

    return PopScope(
      canPop: !_busy && !_editing && _pending == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && mounted) {
          setState(() {
            _message =
                'Confirm the pending change before leaving this screen.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Itinerary'),
          actions: [
            IconButton(
              tooltip: 'Reload itinerary',
              onPressed: working || _editing || _pending != null
                  ? null
                  : _refresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: Column(
          children: [
            if (working)
              LinearProgressIndicator(
                semanticsLabel: _busy
                    ? 'Waiting for itinerary confirmation'
                    : _checkingRequests
                    ? 'Checking earlier itinerary requests'
                    : 'Loading itinerary',
              ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (itinerary != null) ...[
                    Text(
                      itinerary.title,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${itinerary.startDate} to ${itinerary.endDate}',
                    ),
                    const Text('Times use America/New_York.'),
                    const SizedBox(height: 8),
                    Text(
                      'Estimated activities: '
                      'USD ${_money(itinerary.estimatedCostCents)}\n'
                      'Trip budget: USD ${_money(itinerary.budgetCents)}',
                    ),
                    if (itinerary.estimatedCostCents >
                        itinerary.budgetCents)
                      const Text(
                        'Estimated activity costs exceed the trip budget.',
                      ),
                    if (!itinerary.canEdit)
                      const Text('You have view-only access.'),
                    if (itinerary.canEdit) ...[
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed:
                            _canChange && itinerary.stops.length < 8
                            ? () => _openEditor()
                            : null,
                        icon: const Icon(Icons.add),
                        label: const Text('Add activity'),
                      ),
                      if (itinerary.stops.length >= 8)
                        const Text(
                          'The eight-activity pilot limit has been reached.',
                        ),
                    ],
                  ],
                  if (_message != null) _notice(_message!),
                  if (_loadError != null) _notice(_loadError!),
                  if (_recoveryError != null) _notice(_recoveryError!),
                  if (_pending != null && !_busy && !_checkingRequests) ...[
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () => _submit(_pending!),
                      child: const Text('Retry same request'),
                    ),
                  ],
                  if ((!_recoveryReady ||
                          _needsReload ||
                          _loadError != null) &&
                      _pending == null &&
                      !working) ...[
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: _refresh,
                      child: const Text('Reload before editing'),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: itinerary == null
                  ? Center(
                      child: Text(
                        working
                            ? 'Loading itinerary…'
                            : 'Connect and reload to view this itinerary.',
                      ),
                    )
                  : itinerary.stops.isEmpty
                  ? const Center(
                      child: Text('No activities scheduled yet.'),
                    )
                  : ReorderableListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      buildDefaultDragHandles: false,
                      itemCount: itinerary.stops.length,
                      onReorder: _reorder,
                      itemBuilder: (context, index) {
                        final stop = itinerary.stops[index];

                        return Card(
                          key: ValueKey(stop.id),
                          child: ListTile(
                            isThreeLine: true,
                            leading: ReorderableDragStartListener(
                              index: index,
                              enabled: _canChange,
                              child: const Padding(
                                padding: EdgeInsets.all(8),
                                child: Icon(Icons.drag_handle),
                              ),
                            ),
                            title: Text(stop.title),
                            subtitle: Text(
                              '${stop.date} · '
                              '${stop.startLabel}–${stop.endLabel}\n'
                              'Estimated cost: '
                              'USD ${_money(stop.costCents)}',
                            ),
                            trailing: itinerary.canEdit
                                ? PopupMenuButton<String>(
                                    tooltip: 'Activity actions',
                                    enabled: _canChange,
                                    onSelected: (action) {
                                      switch (action) {
                                        case 'edit':
                                          _openEditor(existing: stop);
                                          break;
                                        case 'up':
                                          _moveOneStep(index, -1);
                                          break;
                                        case 'down':
                                          _moveOneStep(index, 1);
                                          break;
                                        case 'remove':
                                          _remove(stop);
                                          break;
                                      }
                                    },
                                    itemBuilder: (context) => [
                                      const PopupMenuItem(
                                        value: 'edit',
                                        child: Text('Edit activity'),
                                      ),
                                      if (index > 0)
                                        const PopupMenuItem(
                                          value: 'up',
                                          child: Text('Move up'),
                                        ),
                                      if (index <
                                          itinerary.stops.length - 1)
                                        const PopupMenuItem(
                                          value: 'down',
                                          child: Text('Move down'),
                                        ),
                                      const PopupMenuItem(
                                        value: 'remove',
                                        child: Text('Remove activity'),
                                      ),
                                    ],
                                  )
                                : null,
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
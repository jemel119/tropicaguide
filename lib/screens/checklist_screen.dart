import 'package:flutter/material.dart';

import '../services/checklist_repository.dart';
import '../services/collaboration_repository.dart';
import '../services/itinerary_repository.dart';
import '../services/trip_repository.dart';

class ChecklistScreen extends StatefulWidget {
  const ChecklistScreen({
    super.key,
    required this.uid,
    required this.tripId,
    required this.checklists,
    required this.itineraries,
    required this.collaboration,
  });

  final String uid;
  final String tripId;
  final ChecklistRepository checklists;
  final ItineraryRepository itineraries;
  final CollaborationRepository collaboration;

  @override
  State<ChecklistScreen> createState() => _ChecklistScreenState();
}

class _ChecklistScreenState extends State<ChecklistScreen> {
  late Stream<TripItinerary> _tripFeed;
  late Stream<ChecklistFeed> _checklistFeed;
  late Stream<MemberFeed> _memberFeed;

  ChecklistCommand? _pending;

  String _templateId = 'travel-preparation';
  String? _message;
  String? _recoveryError;

  bool _checking = true;
  bool _ready = false;
  bool _busy = false;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _setFeeds();
    _recover();
  }

  void _setFeeds() {
    _tripFeed = widget.itineraries.watch(widget.uid, widget.tripId);
    _checklistFeed = widget.checklists.watch(widget.tripId);
    _memberFeed = widget.collaboration.watchMembers(widget.tripId);
  }

  Future<void> _recover() async {
    setState(() {
      _checking = true;
      _ready = false;
      _recoveryError = null;
    });

    try {
      final pending = await widget.checklists.loadPending(
        widget.uid,
        widget.tripId,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = pending;
        _ready = true;

        if (pending != null) {
          _message =
              'An earlier checklist change is pending. '
              'Retry it before making another change.';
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
              'Earlier checklist requests could not be checked.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
  }

  Future<void> _reload() async {
    if (_busy || _checking || _editing || _pending != null) {
      return;
    }

    setState(_setFeeds);
    await _recover();
  }

  bool _canChange(TripItinerary trip, MemberFeed members) {
    return trip.canEdit &&
        !members.fromCache &&
        _ready &&
        !_checking &&
        !_busy &&
        !_editing &&
        _pending == null;
  }

  Future<void> _submit(ChecklistCommand command) async {
    if (_busy || _checking) {
      return;
    }

    setState(() {
      _pending = command;
      _busy = true;
      _ready = false;
      _message = null;
    });

    try {
      final result = await widget.checklists.submit(widget.uid, command);

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = null;
        _message = switch (command.action) {
          'applyTemplate' =>
            '${result.addedCount} new checklist items added. '
                'Existing items were preserved.',
          'add' => result.addedCount == 0
              ? 'This checklist item already exists.'
              : 'Checklist item added.',
          'reset' => 'Completion statuses reset.',
          'restore' => 'Previous completion statuses restored.',
          _ => 'Checklist change confirmed.',
        };
        _setFeeds();
      });

      await _recover();
    } on TripFailure catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _message = error.message;

        if (error.terminal) {
          _pending = null;
          _setFeeds();
        }
      });

      if (error.terminal) {
        await _recover();
      }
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

  void _start(
    String action,
    Map<String, dynamic> payload, {
    int? revision,
  }) {
    if (!_ready || _checking || _busy || _editing || _pending != null) {
      return;
    }

    _submit(
      ChecklistCommand(
        id: widget.checklists.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: revision,
        action: action,
        payload: payload,
      ),
    );
  }

  Future<void> _addItem() async {
    if (!_ready || _checking || _busy || _editing || _pending != null) {
      return;
    }

    setState(() => _editing = true);

    String? label;

    try {
      label = await showDialog<String>(
        context: context,
        builder: (context) => const _ChecklistItemDialog(),
      );
    } finally {
      if (mounted) {
        setState(() => _editing = false);
      }
    }

    if (mounted && label != null) {
      _start('add', {'label': label});
    }
  }

  Future<void> _confirmChange({
    required String title,
    required String description,
    required String action,
    required Map<String, dynamic> payload,
    required int revision,
  }) async {
    if (!_ready || _checking || _busy || _editing || _pending != null) {
      return;
    }

    setState(() => _editing = true);

    bool? confirmed;

    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(description),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _editing = false);
      }
    }

    if (mounted && confirmed == true) {
      _start(action, payload, revision: revision);
    }
  }

  Widget _itemCard(
    ChecklistItem item,
    List<TripMember> accepted,
    bool enabled,
  ) {
    final assignedMemberExists = accepted.any(
      (member) => member.uid == item.assignedTo,
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(item.label),
              value: item.done,
              onChanged: enabled
                  ? (value) {
                      if (value != null) {
                        _start(
                          'setDone',
                          {'itemId': item.id, 'done': value},
                          revision: item.revision,
                        );
                      }
                    }
                  : null,
            ),
            InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Assigned member',
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: item.assignedTo,
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem<String>(
                      value: null,
                      child: Text('Unassigned'),
                    ),
                    for (final member in accepted)
                      DropdownMenuItem(
                        value: member.uid,
                        child: Text(
                          member.uid == widget.uid
                              ? 'You (${member.uid})'
                              : member.uid,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    if (item.assignedTo != null &&
                        !assignedMemberExists)
                      DropdownMenuItem(
                        value: item.assignedTo,
                        enabled: false,
                        child: const Text('Former member'),
                      ),
                  ],
                  onChanged: enabled
                      ? (value) {
                          _start(
                            'assign',
                            {
                              'itemId': item.id,
                              'assignedTo': value,
                            },
                            revision: item.revision,
                          );
                        }
                      : null,
                ),
              ),
            ),
            TextButton(
              onPressed: enabled
                  ? () => _confirmChange(
                      title: 'Remove checklist item?',
                      description: 'Remove "${item.label}"?',
                      action: 'remove',
                      payload: {'itemId': item.id},
                      revision: item.revision,
                    )
                  : null,
              child: const Text('Remove'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list(
    TripItinerary trip,
    ChecklistFeed checklist,
    MemberFeed members,
  ) {
    final enabled = _canChange(trip, members);
    final accepted = members.members
        .where((member) => member.invitationStatus == 'accepted')
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          trip.title,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: Text(
            '${checklist.completedCount} of '
            '${checklist.items.length} tasks completed',
          ),
        ),
        if (checklist.items.isNotEmpty) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: checklist.completedCount / checklist.items.length,
            semanticsLabel: 'Checklist progress',
          ),
        ],
        if (members.fromCache)
          const Text(
            'Showing saved member information. '
            'Connect before changing assignments or tasks.',
          ),
        if (!trip.canEdit)
          const Text('You have view-only access.'),
        if (trip.canEdit) ...[
          const SizedBox(height: 24),
          DropdownButtonFormField<String>(
            initialValue: _templateId,
            decoration: const InputDecoration(
              labelText: 'Reusable template',
            ),
            items: [
              for (final entry in ChecklistRepository.templates.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text(entry.value),
                ),
            ],
            onChanged: enabled
                ? (value) {
                    if (value != null) {
                      setState(() => _templateId = value);
                    }
                  }
                : null,
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: enabled
                ? () => _start(
                    'applyTemplate',
                    {'templateId': _templateId},
                  )
                : null,
            child: const Text('Apply template'),
          ),
          const Text(
            'Applying a template adds missing tasks without '
            'resetting existing tasks or assignments.',
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: enabled && checklist.items.length < 50
                ? _addItem
                : null,
            icon: const Icon(Icons.add),
            label: const Text('Add checklist item'),
          ),
          if (checklist.items.length >= 50)
            const Text('The 50-item limit has been reached.'),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: enabled && checklist.completedCount > 0
                ? () => _confirmChange(
                    title: 'Reset completion?',
                    description:
                        'Mark every task incomplete? '
                        'Tasks and assignments will remain. '
                        'You can restore completion only until '
                        'another checklist change occurs.',
                    action: 'reset',
                    payload: {},
                    revision: checklist.revision,
                  )
                : null,
            child: const Text('Reset completion'),
          ),
          if (checklist.restoreId != null)
            OutlinedButton(
              onPressed: enabled
                  ? () => _confirmChange(
                      title: 'Restore completion?',
                      description:
                          'Restore the completion statuses saved '
                          'immediately before the latest reset?',
                      action: 'restore',
                      payload: {'resetId': checklist.restoreId!},
                      revision: checklist.revision,
                    )
                  : null,
              child: const Text('Restore last reset'),
            ),
        ],
        const SizedBox(height: 24),
        if (checklist.items.isEmpty)
          const Text('No checklist tasks yet.')
        else
          for (final item in checklist.items)
            _itemCard(item, accepted, enabled),
      ],
    );
  }

  Widget _error(Object? error) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          error is TripFailure
              ? error.message
              : 'Checklist information could not be loaded.',
        ),
        OutlinedButton(
          onPressed: _busy || _checking || _editing || _pending != null
              ? null
              : _reload,
          child: const Text('Reload checklist'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy && !_editing && _pending == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && mounted) {
          setState(() {
            _message =
                'Confirm the pending checklist request before leaving.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Trip checklist')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (_checking || _busy)
              LinearProgressIndicator(
                semanticsLabel: _busy
                    ? 'Waiting for checklist confirmation'
                    : 'Checking earlier checklist requests',
              ),
            if (_message != null) ...[
              const SizedBox(height: 12),
              Semantics(liveRegion: true, child: Text(_message!)),
            ],
            if (_recoveryError != null) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(_recoveryError!),
              ),
            ],
            if (_pending != null && !_checking && !_busy) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => _submit(_pending!),
                child: const Text('Retry same request'),
              ),
            ],
            if (!_ready &&
                _pending == null &&
                !_checking &&
                !_busy) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _recover,
                child: const Text('Retry request check'),
              ),
            ],
            const SizedBox(height: 16),
            StreamBuilder<TripItinerary>(
              stream: _tripFeed,
              builder: (context, tripSnapshot) {
                if (tripSnapshot.hasError) {
                  return _error(tripSnapshot.error);
                }

                final trip = tripSnapshot.data;

                if (trip == null) {
                  return const Text('Loading trip access…');
                }

                return StreamBuilder<ChecklistFeed>(
                  stream: _checklistFeed,
                  builder: (context, checklistSnapshot) {
                    if (checklistSnapshot.hasError) {
                      return _error(checklistSnapshot.error);
                    }

                    final checklist = checklistSnapshot.data;

                    if (checklist == null) {
                      return const Text('Loading checklist…');
                    }

                    return StreamBuilder<MemberFeed>(
                      stream: _memberFeed,
                      builder: (context, memberSnapshot) {
                        if (memberSnapshot.hasError) {
                          return _error(memberSnapshot.error);
                        }

                        final members = memberSnapshot.data;

                        if (members == null) {
                          return const Text('Loading assignments…');
                        }

                        return _list(trip, checklist, members);
                      },
                    );
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ChecklistItemDialog extends StatefulWidget {
  const _ChecklistItemDialog();

  @override
  State<_ChecklistItemDialog> createState() =>
      _ChecklistItemDialogState();
}

class _ChecklistItemDialogState extends State<_ChecklistItemDialog> {
  final _form = GlobalKey<FormState>();
  final _label = TextEditingController();

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  void _continue() {
    if (_form.currentState!.validate()) {
      Navigator.of(context).pop<String>(_label.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add checklist item'),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: TextFormField(
            controller: _label,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Task',
            ),
            validator: (value) {
              final label = value?.trim() ?? '';

              return label.isEmpty || (value?.length ?? 0) > 120
                  ? 'Use 1–120 characters.'
                  : null;
            },
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _continue,
          child: const Text('Continue'),
        ),
      ],
    );
  }
}
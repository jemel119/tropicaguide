import 'package:flutter/material.dart';

import '../services/collaboration_repository.dart';
import '../services/itinerary_repository.dart';
import '../services/packing_repository.dart';
import '../services/trip_repository.dart';

class PackingScreen extends StatefulWidget {
  const PackingScreen({
    super.key,
    required this.uid,
    required this.tripId,
    required this.packing,
    required this.itineraries,
    required this.collaboration,
  });

  final String uid;
  final String tripId;
  final PackingRepository packing;
  final ItineraryRepository itineraries;
  final CollaborationRepository collaboration;

  @override
  State<PackingScreen> createState() => _PackingScreenState();
}

class _PackingScreenState extends State<PackingScreen> {
  late Stream<TripItinerary> _tripFeed;
  late Stream<PackingFeed> _packingFeed;
  late Stream<MemberFeed> _memberFeed;

  PackingCommand? _pending;

  bool _checking = true;
  bool _ready = false;
  bool _busy = false;
  bool _editing = false;

  String? _message;
  String? _recoveryError;

  @override
  void initState() {
    super.initState();
    _setFeeds();
    _recover();
  }

  void _setFeeds() {
    _tripFeed = widget.itineraries.watch(widget.uid, widget.tripId);
    _packingFeed = widget.packing.watch(widget.tripId);
    _memberFeed = widget.collaboration.watchMembers(widget.tripId);
  }

  Future<void> _recover() async {
    setState(() {
      _checking = true;
      _ready = false;
      _recoveryError = null;
    });

    try {
      final pending = await widget.packing.loadPending(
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
              'An earlier packing change is pending. '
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
              'Earlier packing requests could not be checked.';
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

  bool _canChange(
    TripItinerary trip,
    PackingFeed packing,
    MemberFeed members,
  ) {
    return trip.canEdit &&
        !packing.fromCache &&
        !members.fromCache &&
        _ready &&
        !_checking &&
        !_busy &&
        !_editing &&
        _pending == null;
  }

  Future<void> _submit(PackingCommand command) async {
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
      final result = await widget.packing.submit(widget.uid, command);

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = null;
        _message = result.duplicate
            ? 'This item already exists. Its quantity was preserved.'
            : 'Packing change confirmed.';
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
      PackingCommand(
        id: widget.packing.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: revision,
        action: action,
        payload: payload,
      ),
    );
  }

  Future<void> _editItem({PackingItem? item}) async {
    if (!_ready || _busy || _checking || _editing || _pending != null) {
      return;
    }

    setState(() => _editing = true);

    (String, int)? result;

    try {
      result = await showDialog<(String, int)>(
        context: context,
        builder: (context) => _PackingItemDialog(item: item),
      );
    } finally {
      if (mounted) {
        setState(() => _editing = false);
      }
    }

    if (!mounted || result == null) {
      return;
    }

    if (item == null) {
      _start('add', {
        'label': result.$1,
        'quantity': result.$2,
      });
    } else {
      _start(
        'setQuantity',
        {
          'itemId': item.id,
          'quantity': result.$2,
        },
        revision: item.revision,
      );
    }
  }

  Future<void> _remove(PackingItem item) async {
    if (!_ready || _busy || _checking || _editing || _pending != null) {
      return;
    }

    setState(() => _editing = true);

    bool? confirmed;

    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Remove packing item?'),
          content: Text('Remove "${item.label}" from the shared list?'),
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
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _editing = false);
      }
    }

    if (!mounted || confirmed != true) {
      return;
    }

    _start(
      'remove',
      {'itemId': item.id},
      revision: item.revision,
    );
  }

  Widget _itemCard(
    PackingItem item,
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
              subtitle: Text('Quantity: ${item.quantity}'),
              value: item.packed,
              onChanged: enabled
                  ? (value) {
                      if (value != null) {
                        _start(
                          'setPacked',
                          {
                            'itemId': item.id,
                            'packed': value,
                          },
                          revision: item.revision,
                        );
                      }
                    }
                  : null,
            ),
            const SizedBox(height: 8),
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
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              children: [
                TextButton(
                  onPressed: enabled ? () => _editItem(item: item) : null,
                  child: const Text('Change quantity'),
                ),
                TextButton(
                  onPressed: enabled ? () => _remove(item) : null,
                  child: const Text('Remove'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _list(
    TripItinerary trip,
    PackingFeed packing,
    MemberFeed members,
  ) {
    final enabled = _canChange(trip, packing, members);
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
            '${packing.packedCount} of ${packing.items.length} items packed',
          ),
        ),
        if (packing.items.isNotEmpty) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: packing.packedCount / packing.items.length,
            semanticsLabel: 'Packing progress',
          ),
        ],
        if (packing.fromCache || members.fromCache) ...[
          const SizedBox(height: 12),
          const Text(
            'Showing saved information. Connect before making changes.',
          ),
        ],
        if (!trip.canEdit)
          const Text('You have view-only access.'),
        if (trip.canEdit) ...[
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: enabled && packing.items.length < 100
                ? () => _editItem()
                : null,
            icon: const Icon(Icons.add),
            label: const Text('Add packing item'),
          ),
          if (packing.items.length >= 100)
            const Text('The 100-item limit has been reached.'),
        ],
        const SizedBox(height: 16),
        if (packing.items.isEmpty)
          const Text('No packing items yet.')
        else
          for (final item in packing.items)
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
              : 'Packing information could not be loaded.',
        ),
        OutlinedButton(
          onPressed: _busy || _checking || _editing || _pending != null
              ? null
              : _reload,
          child: const Text('Reload packing list'),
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
                'Confirm the pending packing request before leaving.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Shared packing')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (_checking || _busy)
              LinearProgressIndicator(
                semanticsLabel: _busy
                    ? 'Waiting for packing confirmation'
                    : 'Checking earlier packing requests',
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

                return StreamBuilder<PackingFeed>(
                  stream: _packingFeed,
                  builder: (context, packingSnapshot) {
                    if (packingSnapshot.hasError) {
                      return _error(packingSnapshot.error);
                    }

                    final packing = packingSnapshot.data;

                    if (packing == null) {
                      return const Text('Loading packing items…');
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

                        return _list(trip, packing, members);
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

class _PackingItemDialog extends StatefulWidget {
  const _PackingItemDialog({this.item});

  final PackingItem? item;

  @override
  State<_PackingItemDialog> createState() => _PackingItemDialogState();
}

class _PackingItemDialogState extends State<_PackingItemDialog> {
  final _form = GlobalKey<FormState>();

  late final TextEditingController _label;
  late final TextEditingController _quantity;

  @override
  void initState() {
    super.initState();
    _label = TextEditingController(text: widget.item?.label ?? '');
    _quantity = TextEditingController(
      text: '${widget.item?.quantity ?? 1}',
    );
  }

  @override
  void dispose() {
    _label.dispose();
    _quantity.dispose();
    super.dispose();
  }

  void _continue() {
    if (!_form.currentState!.validate()) {
      return;
    }

    Navigator.of(context).pop<(String, int)>(
      (
        _label.text.trim(),
        int.parse(_quantity.text.trim()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.item == null ? 'Add packing item' : 'Change quantity',
      ),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _label,
                readOnly: widget.item != null,
                decoration: const InputDecoration(
                  labelText: 'Item name',
                ),
                validator: (value) {
                  final label = value?.trim() ?? '';

                  return label.isEmpty || (value?.length ?? 0) > 120
                      ? 'Use 1–120 characters.'
                      : null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _quantity,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Quantity',
                ),
                validator: (value) {
                  final input = value?.trim() ?? '';
                  final quantity = int.tryParse(input);

                  return !RegExp(r'^\d+$').hasMatch(input) ||
                          quantity == null ||
                          quantity < 1 ||
                          quantity > 999
                      ? 'Enter a whole number from 1 to 999.'
                      : null;
                },
              ),
            ],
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
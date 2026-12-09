import 'package:flutter/material.dart';

import '../services/itinerary_repository.dart';
import '../services/profile_repository.dart';
import '../services/trip_repository.dart';
import '../services/trip_update_repository.dart';

class TripEditorScreen extends StatefulWidget {
  const TripEditorScreen({
    super.key,
    required this.uid,
    required this.tripId,
    required this.updates,
    required this.itineraries,
  });

  final String uid;
  final String tripId;
  final TripUpdateRepository updates;
  final ItineraryRepository itineraries;

  @override
  State<TripEditorScreen> createState() => _TripEditorScreenState();
}

class _TripEditorScreenState extends State<TripEditorScreen> {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _start = TextEditingController();
  final _end = TextEditingController();
  final _budget = TextEditingController();

  TripItinerary? _trip;
  TripUpdateCommand? _pending;

  bool _loading = true;
  bool _busy = false;
  bool _confirming = false;
  bool _needsReload = false;

  String? _message;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _title.dispose();
    _start.dispose();
    _end.dispose();
    _budget.dispose();
    super.dispose();
  }

  String _money(int cents) {
    return '${cents ~/ 100}.'
        '${(cents % 100).toString().padLeft(2, '0')}';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });

    try {
      final pending = await widget.updates.loadPending(
        widget.uid,
        widget.tripId,
      );

      if (!mounted) {
        return;
      }

      setState(() => _pending = pending);

      final trip = await widget.itineraries.load(
        widget.uid,
        widget.tripId,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _trip = trip;
        _needsReload = false;

        _title.text = pending?.draft.title ?? trip.title;
        _start.text = pending?.draft.startDate ?? trip.startDate;
        _end.text = pending?.draft.endDate ?? trip.endDate;
        _budget.text = _money(
          pending?.draft.budgetCents ?? trip.budgetCents,
        );

        if (pending != null) {
          _message =
              'An earlier trip update is pending. '
              'Retry it to confirm the result.';
        }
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

  bool get _editable {
    return _trip?.canEdit == true &&
        !_loading &&
        !_busy &&
        !_confirming &&
        !_needsReload &&
        _pending == null;
  }

  Future<void> _review() async {
    if (!_editable || !_form.currentState!.validate()) {
      return;
    }

    FocusScope.of(context).unfocus();

    final trip = _trip!;
    final draft = TripDraft(
      title: _title.text.trim(),
      startDate: _start.text.trim(),
      endDate: _end.text.trim(),
      budgetCents: TravelerProfile.parseBudget(_budget.text)!,
    );

    try {
      draft.validate();
    } on TripFailure catch (error) {
      setState(() => _message = error.message);
      return;
    }

    final affected = trip.stops.where(
      (stop) =>
          stop.date.compareTo(draft.startDate) < 0 ||
          stop.date.compareTo(draft.endDate) > 0,
    ).toList();

    setState(() => _confirming = true);

    bool? confirmed;

    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Save trip changes?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(draft.title),
                Text('${draft.startDate} to ${draft.endDate}'),
                Text('Budget: USD ${_money(draft.budgetCents)}'),
                if (affected.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Text(
                    'These activities fall outside the new dates '
                    'and will be removed:',
                  ),
                  const SizedBox(height: 8),
                  for (final stop in affected)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text('${stop.title} · ${stop.date}'),
                    ),
                ],
                const SizedBox(height: 12),
                const Text(
                  'Older planning comparisons will need to be regenerated.',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Save changes'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _confirming = false);
      }
    }

    if (!mounted || confirmed != true || !_editable) {
      return;
    }

    await _submit(
      TripUpdateCommand(
        id: widget.updates.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: trip.revision,
        draft: draft,
        removeStopIds: affected.map((stop) => stop.id).toList(),
      ),
    );
  }

  Future<void> _submit(TripUpdateCommand command) async {
    if (_busy || _loading || _confirming) {
      return;
    }

    setState(() {
      _pending = command;
      _busy = true;
      _message = null;
    });

    try {
      await widget.updates.submit(widget.uid, command);

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = null;
        _message = 'Trip updated.';
      });

      await _load();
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
              'The update could not be confirmed. Retry the same request.';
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
    return PopScope(
      canPop: !_busy && !_confirming && _pending == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && mounted) {
          setState(() {
            _message =
                'Confirm the pending trip update before leaving.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Edit trip')),
        body: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              const Text('Atlanta · America/New_York · 1–3 days'),
              const SizedBox(height: 16),
              if (_loading || _busy)
                LinearProgressIndicator(
                  semanticsLabel: _busy
                      ? 'Waiting for trip update confirmation'
                      : 'Loading trip and earlier updates',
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
              if (_trip != null) ...[
                const SizedBox(height: 16),
                TextFormField(
                  controller: _title,
                  enabled: _editable,
                  decoration: const InputDecoration(
                    labelText: 'Trip title',
                  ),
                  validator: (value) {
                    final length = value?.trim().length ?? 0;

                    return length < 2 || length > 80
                        ? 'Use 2–80 characters.'
                        : null;
                  },
                ),
                const SizedBox(height: 16),
                for (final entry in [
                  (_start, 'Start date'),
                  (_end, 'End date'),
                ]) ...[
                  TextFormField(
                    controller: entry.$1,
                    enabled: _editable,
                    keyboardType: TextInputType.datetime,
                    decoration: InputDecoration(
                      labelText: entry.$2,
                      hintText: 'YYYY-MM-DD',
                    ),
                    validator: (value) {
                      return TripDraft.parseDate(
                                value?.trim() ?? '',
                              ) ==
                              null
                          ? 'Enter a valid date as YYYY-MM-DD.'
                          : null;
                    },
                  ),
                  const SizedBox(height: 16),
                ],
                TextFormField(
                  controller: _budget,
                  enabled: _editable,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Total trip budget (USD)',
                  ),
                  validator: (value) {
                    try {
                      return TravelerProfile.parseBudget(
                                value ?? '',
                              ) ==
                              null
                          ? 'Enter a budget, including 0 if appropriate.'
                          : null;
                    } on FormatException catch (error) {
                      return error.message;
                    }
                  },
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _editable ? _review : null,
                  child: const Text('Review changes'),
                ),
                if (!_trip!.canEdit)
                  const Text(
                    'Only accepted owners and editors can edit this trip.',
                  ),
              ],
              if (_pending != null && !_loading && !_busy) ...[
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () => _submit(_pending!),
                  child: const Text('Retry same update'),
                ),
              ],
              if ((_needsReload || _trip == null) &&
                  _pending == null &&
                  !_loading &&
                  !_busy) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _load,
                  child: const Text('Reload trip'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
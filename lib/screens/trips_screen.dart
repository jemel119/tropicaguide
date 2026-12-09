import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../services/app_telemetry.dart';
import '../services/profile_repository.dart';
import '../services/trip_record_repository.dart';
import '../services/trip_repository.dart';
import 'trip_records_screen.dart';

class TripsScreen extends StatefulWidget {
  const TripsScreen({
    super.key,
    required this.uid,
    required this.trips,
    this.onOpenTrip,
    this.telemetry,
    this.records,
  });

  final String uid;
  final TripRepository trips;
  final ValueChanged<String>? onOpenTrip;
  final AppTelemetry? telemetry;
  final TripRecordRepository? records;

  @override
  State<TripsScreen> createState() => _TripsScreenState();
}

class _TripsScreenState extends State<TripsScreen> {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _start = TextEditingController();
  final _end = TextEditingController();
  final _budget = TextEditingController();
  final _reportedCreations = <String>{};

  late Stream<TripFeed> _feed;

  bool _loading = true;
  bool _creating = false;
  bool _busy = false;
  bool _ready = false;

  String? _requestId;
  TripDraft? _submitted;
  String? _message;

  @override
  void initState() {
    super.initState();
    _feed = widget.trips.watchTrips(widget.uid);
    _recover();
  }

  @override
  void dispose() {
    _title.dispose();
    _start.dispose();
    _end.dispose();
    _budget.dispose();
    super.dispose();
  }

  Future<void> _reportCreated() async {
    try {
      await widget.telemetry?.tripCreated();
    } catch (_) {
      // Telemetry must not change the confirmed trip result.
    }
  }

  Future<void> _reportFailure(
    Object error,
    StackTrace stackTrace,
  ) async {
    try {
      await widget.telemetry?.recordFailure(
        operation: TelemetryOperation.tripCreation,
        error: error,
        stackTrace: stackTrace,
      );
    } catch (_) {
      // Reporting must not interfere with retrying the request.
    }
  }

  Future<void> _recover() async {
    setState(() {
      _loading = true;
      _message = null;
    });

    try {
      final pending = await widget.trips.loadPending(widget.uid);

      if (!mounted) {
        return;
      }

      setState(() {
        _ready = true;

        if (pending != null) {
          _requestId = pending.id;
          _submitted = pending.draft;
          _title.text = pending.draft.title;
          _start.text = pending.draft.startDate;
          _end.text = pending.draft.endDate;
          _budget.text = _money(pending.draft.budgetCents);
          _creating = true;
          _message =
              'An earlier request is pending. Retry it to check the result.';
        }
      });
    } on TripFailure catch (error) {
      if (mounted) {
        setState(() {
          _ready = false;
          _message = error.message;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  String _money(int cents) {
    return '${cents ~/ 100}.'
        '${(cents % 100).toString().padLeft(2, '0')}';
  }

  void _openForm() {
    _title.clear();
    _start.clear();
    _end.clear();
    _budget.clear();

    setState(() {
      _requestId = null;
      _submitted = null;
      _message = null;
      _creating = true;
    });
  }

  Future<void> _submit() async {
    if (_busy || !_ready) {
      return;
    }

    if (_submitted == null && !_form.currentState!.validate()) {
      return;
    }

    FocusScope.of(context).unfocus();

    final draft =
        _submitted ??
        TripDraft(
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

    _requestId ??= widget.trips.newRequestId(widget.uid);
    _submitted = draft;

    final requestId = _requestId!;

    setState(() {
      _busy = true;
      _message = null;
    });

    try {
      await widget.trips.submit(widget.uid, requestId, draft);

      if (widget.telemetry != null &&
          _reportedCreations.add(requestId)) {
        unawaited(_reportCreated());
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _creating = false;
        _requestId = null;
        _submitted = null;
        _message = 'Trip created.';
      });
    } on TripFailure catch (error, stackTrace) {
      unawaited(_reportFailure(error, stackTrace));

      if (mounted) {
        setState(() {
          _message = error.message;

          if (error.terminal) {
            _requestId = null;
            _submitted = null;
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openRecords(String tripId) async {
    if (_busy || _submitted != null) {
      return;
    }

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => TripRecordsScreen(
          uid: widget.uid,
          tripId: tripId,
          repository:
              widget.records ??
              FirestoreTripRecordRepository(FirebaseFirestore.instance),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editable = !_busy && _submitted == null;

    return Scaffold(
      appBar: AppBar(title: Text(_creating ? 'Create trip' : 'My trips')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text('Atlanta · America/New_York · 1–3 days'),
          const SizedBox(height: 16),
          if (_loading)
            const LinearProgressIndicator(
              semanticsLabel: 'Checking earlier trip requests',
            )
          else if (!_ready)
            FilledButton(
              onPressed: _recover,
              child: const Text('Retry connection'),
            )
          else if (_creating)
            Form(
              key: _form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    controller: _title,
                    enabled: editable,
                    decoration: const InputDecoration(
                      labelText: 'Trip title',
                    ),
                    validator: (value) {
                      final length = value?.trim().length ?? 0;

                      return length < 2 || length > 80
                          ? 'Use 2 to 80 characters.'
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
                      enabled: editable,
                      keyboardType: TextInputType.datetime,
                      decoration: InputDecoration(
                        labelText: entry.$2,
                        hintText: 'YYYY-MM-DD',
                      ),
                      validator: (value) {
                        return TripDraft.parseDate(value?.trim() ?? '') == null
                            ? 'Enter a valid date as YYYY-MM-DD.'
                            : null;
                      },
                    ),
                    const SizedBox(height: 16),
                  ],
                  TextFormField(
                    controller: _budget,
                    enabled: editable,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Total trip budget (USD)',
                    ),
                    validator: (value) {
                      try {
                        return TravelerProfile.parseBudget(value ?? '') == null
                            ? 'Enter a budget, including 0 if appropriate.'
                            : null;
                      } on FormatException catch (error) {
                        return error.message;
                      }
                    },
                  ),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: Text(
                      _busy
                          ? 'Waiting for confirmation…'
                          : _submitted == null
                          ? 'Create trip'
                          : 'Retry same request',
                    ),
                  ),
                  if (editable)
                    TextButton(
                      onPressed: () {
                        setState(() => _creating = false);
                      },
                      child: const Text('Cancel'),
                    ),
                ],
              ),
            )
          else
            FilledButton(
              onPressed: _openForm,
              child: const Text('New trip'),
            ),
          if (_message != null) ...[
            const SizedBox(height: 16),
            Semantics(liveRegion: true, child: Text(_message!)),
          ],
          const SizedBox(height: 24),
          StreamBuilder<TripFeed>(
            stream: _feed,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return TextButton(
                  onPressed: () {
                    setState(() {
                      _feed = widget.trips.watchTrips(widget.uid);
                    });
                  },
                  child: const Text('Retry loading trips'),
                );
              }

              final feed = snapshot.data;

              if (feed == null) {
                return const Text('Loading trips…');
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (feed.fromCache)
                    const Text('Showing saved trips. Connect to refresh.'),
                  if (feed.trips.isEmpty)
                    const Text('No trips yet.')
                  else ...[
                    const Text('Latest 25 trips'),
                    for (final trip in feed.trips)
                      Card(
                        child: Column(
                          children: [
                            ListTile(
                              title: Text(trip.title),
                              subtitle: Text(
                                '${trip.startDate} to ${trip.endDate}\n'
                                'Budget: USD ${_money(trip.budgetCents)}',
                              ),
                              trailing: widget.onOpenTrip == null
                                  ? null
                                  : const Icon(Icons.chevron_right),
                              onTap:
                                  widget.onOpenTrip == null ||
                                      _busy ||
                                      _submitted != null
                                  ? null
                                  : () => widget.onOpenTrip!(trip.id),
                            ),
                            TextButton(
                              onPressed: _busy || _submitted != null
                                  ? null
                                  : () => _openRecords(trip.id),
                              child: const Text('Browse all trip records'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
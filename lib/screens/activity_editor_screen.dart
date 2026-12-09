import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../models/discovery_activity.dart';
import '../models/itinerary_stop.dart';
import '../services/discovery_repository.dart';
import '../services/itinerary_repository.dart';
import '../services/profile_repository.dart';
import '../services/trip_repository.dart';
import 'discovery_screen.dart';

class ActivityEditorScreen extends StatefulWidget {
  const ActivityEditorScreen({
    super.key,
    required this.itinerary,
    required this.activityId,
    this.existing,
    this.discovery,
  });

  final TripItinerary itinerary;
  final String activityId;
  final ItineraryStop? existing;
  final DiscoveryRepository? discovery;

  @override
  State<ActivityEditorScreen> createState() => _ActivityEditorScreenState();
}

class _ActivityEditorScreenState extends State<ActivityEditorScreen> {
  final _form = GlobalKey<FormState>();

  late final TextEditingController _title;
  late final TextEditingController _date;
  late final TextEditingController _time;
  late final TextEditingController _duration;
  late final TextEditingController _cost;

  DiscoveryActivity? _selectedActivity;
  bool _choosingActivity = false;
  String? _message;

  @override
  void initState() {
    super.initState();

    final existing = widget.existing;

    _title = TextEditingController(text: existing?.title ?? '');
    _date = TextEditingController(
      text: existing?.date ?? widget.itinerary.startDate,
    );
    _time = TextEditingController(text: existing?.startLabel ?? '09:00');
    _duration = TextEditingController(
      text: '${existing?.durationMinutes ?? 60}',
    );
    _cost = TextEditingController(text: _money(existing?.costCents ?? 0));
  }

  @override
  void dispose() {
    _title.dispose();
    _date.dispose();
    _time.dispose();
    _duration.dispose();
    _cost.dispose();
    super.dispose();
  }

  String _money(int cents) {
    return '${cents ~/ 100}.'
        '${(cents % 100).toString().padLeft(2, '0')}';
  }

  int? _parseTime(String value) {
    final input = value.trim();

    if (!RegExp(r'^\d{2}:\d{2}$').hasMatch(input)) {
      return null;
    }

    final hours = int.parse(input.substring(0, 2));
    final minutes = int.parse(input.substring(3, 5));

    if (hours > 23 || minutes > 59) {
      return null;
    }

    return hours * 60 + minutes;
  }

  Future<void> _browseActivities() async {
    if (_choosingActivity || widget.existing != null) {
      return;
    }

    FocusScope.of(context).unfocus();

    setState(() => _choosingActivity = true);

    try {
      final repository =
          widget.discovery ??
          FirestoreDiscoveryRepository(FirebaseFirestore.instance);

      final activity = await Navigator.of(context).push<DiscoveryActivity>(
        MaterialPageRoute(
          builder: (context) =>
              DiscoveryScreen(repository: repository, selectActivity: true),
        ),
      );

      if (!mounted || activity == null) {
        return;
      }

      setState(() {
        _selectedActivity = activity;
        _title.text = activity.title;
        _duration.text = '${activity.durationMinutes}';
        _cost.text = _money(activity.estimatedCostCents);
        _message = null;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _message = 'Activity discovery could not be opened. Please retry.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _choosingActivity = false);
      }
    }
  }

  void _useCustomActivity() {
    setState(() {
      _selectedActivity = null;
      _title.clear();
      _duration.text = '60';
      _cost.text = '0.00';
      _message = null;
    });
  }

  void _continue() {
    if (_choosingActivity || !_form.currentState!.validate()) {
      return;
    }

    FocusScope.of(context).unfocus();

    final existing = widget.existing;
    final selected = _selectedActivity;

    final stop = ItineraryStop(
      id: existing?.id ?? widget.activityId,
      activityId: existing?.activityId ?? selected?.id ?? widget.activityId,
      title: _title.text.trim(),
      date: _date.text.trim(),
      startMinute: _parseTime(_time.text)!,
      durationMinutes: int.parse(_duration.text.trim()),
      costCents: TravelerProfile.parseBudget(_cost.text)!,
      revision: existing?.revision ?? 1,
    );

    try {
      stop.validate(
        tripStartDate: widget.itinerary.startDate,
        tripEndDate: widget.itinerary.endDate,
      );

      for (final other in widget.itinerary.stops) {
        if (other.id != existing?.id && stop.overlaps(other)) {
          setState(() {
            _message =
                'This time overlaps "${other.title}". '
                'Choose another time or date.';
          });
          return;
        }
      }
    } on ItineraryValidationException catch (error) {
      setState(() => _message = error.message);
      return;
    }

    Navigator.of(context).pop<ItineraryStop>(stop);
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;
    final selected = _selectedActivity;

    return Scaffold(
      appBar: AppBar(title: Text(editing ? 'Edit activity' : 'Add activity')),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'Times use America/New_York. '
              'Costs are your planning estimates. The server checks travel '
              'time between consecutive activities. Catalog locations use '
              'simulated walking estimates. Custom or missing locations '
              'use a 15-minute buffer. These are not verified routes.',
            ),
            if (!editing) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _choosingActivity ? null : _browseActivities,
                icon: const Icon(Icons.search),
                label: const Text('Browse activities'),
              ),
              if (selected != null) ...[
                const SizedBox(height: 8),
                Text('Selected from catalog: ${selected.title}'),
                if (!selected.isFreshAt(DateTime.now()))
                  const Text(
                    'The catalog information needs confirmation. '
                    'Check current prices, access, and availability.',
                  ),
                TextButton(
                  onPressed: _useCustomActivity,
                  child: const Text('Use a custom activity instead'),
                ),
              ] else
                const Text(
                  'Choose a catalog activity or enter your own details.',
                ),
            ],
            const SizedBox(height: 16),
            TextFormField(
              controller: _title,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Activity title'),
              validator: (value) {
                final title = value?.trim() ?? '';

                return title.isEmpty || title.length > 120
                    ? 'Use 1–120 characters.'
                    : null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _date,
              keyboardType: TextInputType.datetime,
              decoration: InputDecoration(
                labelText: 'Activity date',
                hintText: 'YYYY-MM-DD',
                helperText:
                    '${widget.itinerary.startDate} to '
                    '${widget.itinerary.endDate}',
              ),
              validator: (value) {
                final date = value?.trim() ?? '';

                if (TripDraft.parseDate(date) == null) {
                  return 'Enter a valid date as YYYY-MM-DD.';
                }

                if (date.compareTo(widget.itinerary.startDate) < 0 ||
                    date.compareTo(widget.itinerary.endDate) > 0) {
                  return 'Choose a date within this trip.';
                }

                return null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _time,
              keyboardType: TextInputType.datetime,
              decoration: const InputDecoration(
                labelText: 'Start time',
                hintText: 'HH:MM',
                helperText: '24-hour time, for example 09:30 or 14:00.',
              ),
              validator: (value) {
                return _parseTime(value ?? '') == null
                    ? 'Enter a time between 00:00 and 23:59.'
                    : null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _duration,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Duration in minutes',
              ),
              validator: (value) {
                final input = value?.trim() ?? '';

                if (!RegExp(r'^\d+$').hasMatch(input)) {
                  return 'Enter a positive whole number.';
                }

                final minutes = int.tryParse(input);

                if (minutes == null || minutes < 1 || minutes > 1440) {
                  return 'Enter a duration from 1 to 1440 minutes.';
                }

                final start = _parseTime(_time.text);

                if (start != null && start + minutes > 1440) {
                  return 'The activity must finish by midnight.';
                }

                return null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _cost,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Estimated cost (USD)',
                helperText: 'Enter 0 for a free activity.',
              ),
              validator: (value) {
                try {
                  return TravelerProfile.parseBudget(value ?? '') == null
                      ? 'Enter an estimated cost.'
                      : null;
                } on FormatException catch (error) {
                  return error.message;
                }
              },
            ),
            if (_message != null) ...[
              const SizedBox(height: 16),
              Semantics(liveRegion: true, child: Text(_message!)),
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _choosingActivity ? null : _continue,
              child: const Text('Continue'),
            ),
            const SizedBox(height: 8),
            const Text(
              'Continue sends these details back to the itinerary '
              'for server confirmation.',
            ),
          ],
        ),
      ),
    );
  }
}

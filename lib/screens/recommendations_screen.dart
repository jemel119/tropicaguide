import 'package:flutter/material.dart';

import '../services/itinerary_repository.dart';
import '../services/recommendation_repository.dart';
import '../services/trip_repository.dart';

class RecommendationsScreen extends StatefulWidget {
  const RecommendationsScreen({
    super.key,
    required this.uid,
    required this.tripId,
    required this.recommendations,
    required this.itineraries,
  });

  final String uid;
  final String tripId;
  final RecommendationRepository recommendations;
  final ItineraryRepository itineraries;

  @override
  State<RecommendationsScreen> createState() =>
      _RecommendationsScreenState();
}

class _RecommendationsScreenState extends State<RecommendationsScreen> {
  final _form = GlobalKey<FormState>();
  final _start = TextEditingController(text: '09:00');
  final _end = TextEditingController(text: '17:00');

  late Stream<TripItinerary> _tripFeed;
  late Stream<RecommendationFeed> _resultFeed;

  RecommendationCommand? _pending;

  bool _checking = true;
  bool _ready = false;
  bool _busy = false;
  bool _simulationAcknowledged = false;

  String? _message;
  String? _recoveryError;

  @override
  void initState() {
    super.initState();
    _setFeeds();
    _recover();
  }

  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  void _setFeeds() {
    _tripFeed = widget.itineraries.watch(widget.uid, widget.tripId);
    _resultFeed = widget.recommendations.watchLatest(widget.tripId);
  }

  String _timeLabel(int minute) {
    return '${(minute ~/ 60).toString().padLeft(2, '0')}:'
        '${(minute % 60).toString().padLeft(2, '0')}';
  }

  int? _parseTime(String value, {bool allowEndOfDay = false}) {
    final input = value.trim();

    if (!RegExp(r'^\d{2}:\d{2}$').hasMatch(input)) {
      return null;
    }

    final hours = int.parse(input.substring(0, 2));
    final minutes = int.parse(input.substring(3, 5));

    if (allowEndOfDay && hours == 24 && minutes == 0) {
      return 1440;
    }

    if (hours > 23 || minutes > 59) {
      return null;
    }

    return hours * 60 + minutes;
  }

  Future<void> _recover() async {
    setState(() {
      _checking = true;
      _ready = false;
      _recoveryError = null;
    });

    try {
      final pending = await widget.recommendations.loadPending(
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
          final options = pending.options;
          final start = options['startMinute'];
          final end = options['endMinute'];

          if (start is int && start >= 0 && start < 1440) {
            _start.text = _timeLabel(start);
          }

          if (end is int && end > 0 && end <= 1440) {
            _end.text = _timeLabel(end);
          }

          _simulationAcknowledged = true;
          _message =
              'An earlier planning request is pending. '
              'Retry it before requesting another comparison.';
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
              'Earlier planning requests could not be checked.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
  }

  Future<void> _submit(RecommendationCommand command) async {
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
      final record = await widget.recommendations.submit(
        widget.uid,
        command,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = null;
        _message = record.status == 'ready'
            ? 'Comparison ready. Review the alternatives below.'
            : 'Comparison finished without a feasible plan. '
                  'Your itinerary has not changed.';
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
              'The comparison could not be confirmed. '
              'Retry the same request.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _generate(TripItinerary trip) {
    if (!trip.canEdit ||
        !_ready ||
        _checking ||
        _busy ||
        _pending != null ||
        !_form.currentState!.validate()) {
      return;
    }

    if (!_simulationAcknowledged) {
      setState(() {
        _message = 'Acknowledge the simulated planning data first.';
      });
      return;
    }

    FocusScope.of(context).unfocus();

    _submit(
      RecommendationCommand(
        id: widget.recommendations.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: trip.revision,
        options: {
          'mode': 'simulated',
          'startMinute': _parseTime(_start.text)!,
          'endMinute': _parseTime(
            _end.text,
            allowEndOfDay: true,
          )!,
          'requiredActivityIds': [],
          'unavailableActivityIds': [],
          'costOverridesCents': {},
        },
      ),
    );
  }

  Map<String, dynamic> _map(dynamic value) {
    return value is Map
        ? Map<String, dynamic>.from(value)
        : <String, dynamic>{};
  }

  List<String> _texts(dynamic value) {
    return value is List ? value.whereType<String>().toList() : [];
  }

  String _percentage(dynamic value) {
    return value is num &&
            value.isFinite &&
            value >= 0 &&
            value <= 1
        ? '${(value * 100).toStringAsFixed(1)}%'
        : 'Unavailable';
  }

  String _money(dynamic value) {
    return value is int && value >= 0
        ? 'USD ${value ~/ 100}.'
              '${(value % 100).toString().padLeft(2, '0')}'
        : 'Unavailable';
  }

  Widget _metrics(Map<String, dynamic> metrics) {
    final score = metrics['objective'];
    final travel = metrics['travelMinutes'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Estimated cost: ${_money(metrics['totalCostCents'])}'),
        Text(
          'Travel: ${travel is int ? '$travel minutes' : 'Unavailable'}',
        ),
        Text(
          'Mean preference coverage: '
          '${_percentage(metrics['meanCoverage'])}',
        ),
        Text(
          'Minimum member coverage: '
          '${_percentage(metrics['minimumCoverage'])}',
        ),
        Text(
          'Coverage gap: ${_percentage(metrics['coverageGap'])}',
        ),
        Text(
          'Objective score: '
          '${score is num && score.isFinite ? score.toStringAsFixed(4) : 'Unavailable'}',
        ),
        ..._texts(metrics['warnings']).map(Text.new),
      ],
    );
  }

  Widget _methodCard(
    String title,
    dynamic value, {
    bool optimizer = false,
  }) {
    final measured = _map(value);
    final result = _map(measured['result']);
    final elapsed = measured['elapsedMs'];
    final alternatives = result['alternatives'];

    final metrics = optimizer
        ? alternatives is List && alternatives.isNotEmpty
              ? _map(_map(alternatives.first)['metrics'])
              : <String, dynamic>{}
        : _map(result['metrics']);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text('Result: ${result['status'] ?? 'Unavailable'}'),
            if (optimizer && result['searchStatus'] == 'partial')
              const Text(
                'Search time expired. This is a partial search result.',
              ),
            if (result['status'] == 'feasible')
              _metrics(metrics),
            if (elapsed is num && elapsed.isFinite)
              Text(
                'Server method runtime: ${elapsed.toStringAsFixed(1)} ms '
                '(one run; excludes network time)',
              ),
            ..._texts(result['reasons']).map(Text.new),
            ..._texts(result['warnings']).map(Text.new),
            ..._texts(result['finalValidationWarnings']).map(Text.new),
          ],
        ),
      ),
    );
  }

  Widget _alternative(
    int index,
    dynamic value,
    RecommendationRecord record,
  ) {
    final alternative = _map(value);
    final stops = alternative['stops'];
    final candidates = record.inputSnapshot['candidates'];

    final titles = <String, String>{};

    if (candidates is List) {
      for (final value in candidates) {
        final candidate = _map(value);

        if (candidate['id'] is String && candidate['title'] is String) {
          titles[candidate['id'] as String] =
              candidate['title'] as String;
        }
      }
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Optimizer alternative ${index + 1}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            ..._texts(alternative['labels']).map(Text.new),
            const SizedBox(height: 8),
            _metrics(_map(alternative['metrics'])),
            const SizedBox(height: 12),
            if (stops is List)
              for (final value in stops)
                Builder(
                  builder: (context) {
                    final stop = _map(value);
                    final minute = stop['startMinute'];
                    final activityId = stop['activityId'];

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '${stop['date'] ?? 'Unknown date'} · '
                        '${minute is int && minute >= 0 && minute < 1440 ? _timeLabel(minute) : 'Unknown time'}\n'
                        '${titles[activityId] ?? activityId ?? 'Unknown activity'}',
                      ),
                    );
                  },
                ),
            ..._texts(alternative['warnings']).map(Text.new),
          ],
        ),
      ),
    );
  }

  Widget _record(
    RecommendationRecord record,
    TripItinerary trip,
  ) {
    final comparison = record.comparison;
    final methods = _map(comparison['methods']);
    final optimizer = _map(_map(methods['optimizer'])['result']);
    final alternatives = optimizer['alternatives'];
    final provenance = _map(record.inputSnapshot['provenance']);

    return ExpansionTile(
      title: Text(
        record.createdAt.toIso8601String(),
      ),
      subtitle: Text(
        record.status == 'ready'
            ? 'Comparison available'
            : 'No validated plan found',
      ),
      initiallyExpanded: true,
      childrenPadding: const EdgeInsets.only(bottom: 24),
      children: [
        if (record.inputRevision != trip.revision)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'This comparison uses an earlier trip revision. '
              'Generate a new comparison before applying a plan.',
            ),
          ),
        const Padding(
          padding: EdgeInsets.all(12),
          child: Text(
            'Simulated planning data. '
            'Nothing in this comparison has been applied to the trip.',
          ),
        ),
        if (comparison['message'] is String)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(comparison['message'] as String),
          ),
        _methodCard('Fixed baseline', methods['fixed']),
        _methodCard('Greedy baseline', methods['greedy']),
        _methodCard(
          'Optimizer: highest-scoring returned alternative',
          methods['optimizer'],
          optimizer: true,
        ),
        if (alternatives is List)
          for (var index = 0; index < alternatives.length; index++)
            _alternative(index, alternatives[index], record),
        ExpansionTile(
          title: const Text('Planning assumptions'),
          childrenPadding: const EdgeInsets.all(12),
          children: [
            for (final key in [
              'openingWindows',
              'travelTimes',
              'availability',
            ])
              if (provenance[key] is String)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(provenance[key] as String),
                ),
            ..._texts(provenance['warnings']).map(Text.new),
          ],
        ),
      ],
    );
  }

  Widget _results(
    AsyncSnapshot<RecommendationFeed> snapshot,
    TripItinerary trip,
  ) {
    if (snapshot.hasError) {
      return _error(snapshot.error);
    }

    final feed = snapshot.data;

    if (feed == null) {
      return const Text('Loading comparisons…');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (feed.fromCache)
          const Text(
            'Showing saved comparisons. Connect to confirm current data.',
          ),
        if (feed.records.isEmpty)
          const Text('No comparisons yet.')
        else ...[
          const Text('Latest five comparisons'),
          for (final record in feed.records) _record(record, trip),
        ],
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
              : 'Planning information could not be loaded.',
        ),
        OutlinedButton(
          onPressed: _busy || _checking || _pending != null
              ? null
              : () {
                  setState(_setFeeds);
                  _recover();
                },
          child: const Text('Reload planning information'),
        ),
      ],
    );
  }

  Widget _planningForm(TripItinerary trip) {
    final enabled =
        trip.canEdit && _ready && !_checking && !_busy && _pending == null;

    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            trip.title,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          const Text(
            'Compare plans using your trip budget and shared preferences. '
            'Daily times use America/New_York.',
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _start,
            enabled: enabled,
            keyboardType: TextInputType.datetime,
            decoration: const InputDecoration(
              labelText: 'Daily available start time',
              hintText: 'HH:MM',
            ),
            validator: (value) {
              return _parseTime(value ?? '') == null
                  ? 'Enter a time between 00:00 and 23:59.'
                  : null;
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _end,
            enabled: enabled,
            keyboardType: TextInputType.datetime,
            decoration: const InputDecoration(
              labelText: 'Daily available end time',
              hintText: 'HH:MM',
            ),
            validator: (value) {
              final end = _parseTime(
                value ?? '',
                allowEndOfDay: true,
              );
              final start = _parseTime(_start.text);

              if (end == null) {
                return 'Enter a time between 00:00 and 24:00.';
              }

              if (start != null && end <= start) {
                return 'The end must be later than the start.';
              }

              return null;
            },
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'I understand that opening windows and travel times '
              'are simulated planning estimates.',
            ),
            value: _simulationAcknowledged,
            onChanged: enabled
                ? (value) {
                    setState(() {
                      _simulationAcknowledged = value ?? false;
                    });
                  }
                : null,
          ),
          FilledButton(
            onPressed: enabled ? () => _generate(trip) : null,
            child: const Text('Compare plans'),
          ),
          if (!trip.canEdit)
            const Text(
              'You can view comparisons. Only owners and editors '
              'can request new ones.',
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy && _pending == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && mounted) {
          setState(() {
            _message =
                'Confirm the pending planning request before leaving.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Plan comparison')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (_checking || _busy)
              LinearProgressIndicator(
                semanticsLabel: _busy
                    ? 'Waiting for recommendation confirmation'
                    : 'Checking earlier planning requests',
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
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return _error(snapshot.error);
                }

                final trip = snapshot.data;

                if (trip == null) {
                  return const Text('Loading trip access…');
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _planningForm(trip),
                    const SizedBox(height: 24),
                    StreamBuilder<RecommendationFeed>(
                      stream: _resultFeed,
                      builder: (context, snapshot) {
                        return _results(snapshot, trip);
                      },
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
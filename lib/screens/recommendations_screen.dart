import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_telemetry.dart';
import '../services/itinerary_repository.dart';
import '../services/recommendation_apply_repository.dart';
import '../services/recommendation_repository.dart';
import '../services/trip_repository.dart';
import '../widgets/planning_weather_panel.dart';
import 'planning_options_screen.dart';

class RecommendationsScreen extends StatefulWidget {
  const RecommendationsScreen({
    super.key,
    required this.uid,
    required this.tripId,
    required this.recommendations,
    required this.applications,
    required this.itineraries,
    this.telemetry,
  });

  final String uid;
  final String tripId;
  final RecommendationRepository recommendations;
  final RecommendationApplyRepository applications;
  final ItineraryRepository itineraries;
  final AppTelemetry? telemetry;

  @override
  State<RecommendationsScreen> createState() =>
      _RecommendationsScreenState();
}

class _RecommendationsScreenState extends State<RecommendationsScreen> {
  final _form = GlobalKey<FormState>();
  final _start = TextEditingController(text: '09:00');
  final _end = TextEditingController(text: '17:00');
  final _scrollController = ScrollController();
  final _resultsKey = GlobalKey();
  final _reportedApplications = <String>{};

  late Stream<TripItinerary> _tripFeed;
  late Stream<RecommendationFeed> _resultFeed;

  RecommendationCommand? _pending;
  RecommendationApplyCommand? _pendingApplication;

  Map<String, dynamic> _planningOptions = {
    'requiredActivityIds': <String>[],
    'unavailableActivityIds': <String>[],
    'costOverridesCents': <String, int>{},
  };

  bool _checking = true;
  bool _ready = false;
  bool _busy = false;
  bool _confirming = false;
  bool _simulationAcknowledged = false;
  bool _viewCheckScheduled = false;
  bool _viewEventSent = false;

  String? _message;
  String? _recoveryError;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_queueViewCheck);
    _setFeeds();
    _recover();
  }

  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _reportViewed() async {
    try {
      await widget.telemetry?.recommendationViewed();
    } catch (_) {
      // Telemetry must not interrupt reviewing the comparison.
    }
  }

  Future<void> _reportApplied(String method) async {
    try {
      await widget.telemetry?.recommendationApplied(method: method);
    } catch (_) {
      // Telemetry must not change a confirmed application result.
    }
  }

  Future<void> _reportFailure(
    TelemetryOperation operation,
    Object error,
    StackTrace stackTrace,
  ) async {
    try {
      await widget.telemetry?.recordFailure(
        operation: operation,
        error: error,
        stackTrace: stackTrace,
      );
    } catch (_) {
      // Reporting must not interfere with retrying a request.
    }
  }

  void _queueViewCheck() {
    if (!mounted ||
        widget.telemetry == null ||
        _viewEventSent ||
        _viewCheckScheduled) {
      return;
    }

    _viewCheckScheduled = true;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewCheckScheduled = false;

      if (!mounted ||
          _viewEventSent ||
          !(ModalRoute.of(context)?.isCurrent ?? true)) {
        return;
      }

      final renderObject = _resultsKey.currentContext?.findRenderObject();

      if (renderObject is! RenderBox || !renderObject.hasSize) {
        return;
      }

      final size = MediaQuery.sizeOf(context);
      final padding = MediaQuery.paddingOf(context);

      final visibleArea = Rect.fromLTRB(
        0,
        padding.top + kToolbarHeight,
        size.width,
        size.height - padding.bottom,
      );

      final resultArea =
          renderObject.localToGlobal(Offset.zero) & renderObject.size;

      if (!resultArea.overlaps(visibleArea)) {
        return;
      }

      _viewEventSent = true;
      unawaited(_reportViewed());
    });
  }

  void _setFeeds() {
    _tripFeed = widget.itineraries.watch(widget.uid, widget.tripId);
    _resultFeed = widget.recommendations.watchLatest(widget.tripId);
  }

  bool _canRequest(TripItinerary trip) {
    return trip.canEdit &&
        _ready &&
        !_checking &&
        !_busy &&
        !_confirming &&
        _pending == null &&
        _pendingApplication == null;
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
      final generation = await widget.recommendations.loadPending(
        widget.uid,
        widget.tripId,
      );

      final application = await widget.applications.loadPending(
        widget.uid,
        widget.tripId,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = generation;
        _pendingApplication = application;
        _ready = true;

        if (generation != null) {
          final options = generation.options;

          _planningOptions = {
            'requiredActivityIds':
                options['requiredActivityIds'] ?? <String>[],
            'unavailableActivityIds':
                options['unavailableActivityIds'] ?? <String>[],
            'costOverridesCents':
                options['costOverridesCents'] ?? <String, int>{},
          };

          final start = options['startMinute'];
          final end = options['endMinute'];

          if (start is int && start >= 0 && start < 1440) {
            _start.text = _timeLabel(start);
          }

          if (end is int && end > 0 && end <= 1440) {
            _end.text = _timeLabel(end);
          }

          _simulationAcknowledged = true;
        }

        if (generation != null || application != null) {
          _message =
              'An earlier planning request is pending. '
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
          _recoveryError = 'Earlier planning requests could not be checked.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
  }

  Future<void> _submit(RecommendationCommand command) async {
    if (_busy || _checking || _confirming) {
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
            : 'No feasible plan was returned. Your itinerary has not changed.';
        _setFeeds();
      });

      await _recover();
    } on TripFailure catch (error, stackTrace) {
      unawaited(
        _reportFailure(
          TelemetryOperation.recommendationLoad,
          error,
          stackTrace,
        ),
      );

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
    } catch (error, stackTrace) {
      unawaited(
        _reportFailure(
          TelemetryOperation.recommendationLoad,
          error,
          stackTrace,
        ),
      );

      if (mounted) {
        setState(() {
          _message =
              'The comparison could not be confirmed. Retry the same request.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _submitApplication(
    RecommendationApplyCommand command,
  ) async {
    if (_busy || _checking || _confirming) {
      return;
    }

    setState(() {
      _pendingApplication = command;
      _busy = true;
      _ready = false;
      _message = null;
    });

    try {
      await widget.applications.submit(widget.uid, command);

      if (widget.telemetry != null &&
          _reportedApplications.add(command.id)) {
        unawaited(_reportApplied(command.method));
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _pendingApplication = null;
        _message = 'Selected plan applied. Open the itinerary to review it.';
        _setFeeds();
      });

      await _recover();
    } on TripFailure catch (error, stackTrace) {
      unawaited(
        _reportFailure(
          TelemetryOperation.recommendationApply,
          error,
          stackTrace,
        ),
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _message = error.message;

        if (error.terminal) {
          _pendingApplication = null;
          _setFeeds();
        }
      });

      if (error.terminal) {
        await _recover();
      }
    } catch (error, stackTrace) {
      unawaited(
        _reportFailure(
          TelemetryOperation.recommendationApply,
          error,
          stackTrace,
        ),
      );

      if (mounted) {
        setState(() {
          _message =
              'Application could not be confirmed. Retry the same request.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openPlanningOptions(TripItinerary trip) async {
    if (!_canRequest(trip)) {
      return;
    }

    setState(() => _confirming = true);

    Map<String, dynamic>? result;

    try {
      result = await Navigator.of(context).push<Map<String, dynamic>>(
        MaterialPageRoute(
          builder: (context) => PlanningOptionsScreen(
            initialOptions: _planningOptions,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _confirming = false);
      }
    }

    if (!mounted || result == null) {
      return;
    }

    final selectedOptions = result;

    setState(() {
      _planningOptions = selectedOptions;
      _message = 'Activity options updated for the next comparison.';
    });
  }

  void _generate(TripItinerary trip) {
    if (!_canRequest(trip) || !_form.currentState!.validate()) {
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
          'requiredActivityIds': _planningOptions['requiredActivityIds'],
          'unavailableActivityIds':
              _planningOptions['unavailableActivityIds'],
          'costOverridesCents': _planningOptions['costOverridesCents'],
        },
      ),
    );
  }

  bool _comparisonIsCurrent(RecommendationRecord record) {
    final provenance = _map(record.inputSnapshot['provenance']);
    final generatedAtValue = provenance['generatedAt'];

    final generatedAt = generatedAtValue is String
        ? DateTime.tryParse(generatedAtValue)
        : null;

    if (generatedAt == null) {
      return false;
    }

    final now = DateTime.now().toUtc();
    final comparisonAge = now.difference(generatedAt.toUtc());

    if (comparisonAge < Duration.zero ||
        comparisonAge >= const Duration(minutes: 30)) {
      return false;
    }

    final weather = _map(provenance['weather']);
    final days = weather['days'];

    final usesAvailableForecast = days is List &&
        days.any(
          (value) => _map(value)['status'] == 'available',
        );

    if (usesAvailableForecast) {
      final checkedAtValue = weather['checkedAt'];

      final checkedAt = checkedAtValue is String
          ? DateTime.tryParse(checkedAtValue)
          : null;

      if (checkedAt == null) {
        return false;
      }

      final weatherAge = now.difference(checkedAt.toUtc());

      if (weatherAge < Duration.zero ||
          weatherAge >= const Duration(minutes: 30)) {
        return false;
      }
    }

    return true;
  }

  Future<void> _confirmApplication(
    TripItinerary trip,
    RecommendationRecord record,
    String method,
    int? alternativeIndex,
  ) async {
    if (!_canRequest(trip) ||
        record.status != 'ready' ||
        record.inputRevision != trip.revision) {
      return;
    }

    if (!_comparisonIsCurrent(record)) {
      setState(() {
        _message =
            'This comparison or its forecast has expired. '
            'Generate a new comparison before applying a plan.';
      });
      return;
    }

    setState(() => _confirming = true);

    bool? confirmed;

    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Replace the itinerary?'),
          content: const Text(
            'This replaces all current itinerary stops with the selected '
            'plan. Stops outside that plan will be removed.\n\n'
            'Opening windows and travel times are simulated estimates. '
            'Confirm real-world details before traveling.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Apply selected plan'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _confirming = false);
      }
    }

    if (!mounted || confirmed != true || !_canRequest(trip)) {
      return;
    }

    await _submitApplication(
      RecommendationApplyCommand(
        id: widget.applications.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: trip.revision,
        recommendationId: record.id,
        method: method,
        alternativeIndex: alternativeIndex,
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
    final coverage = metrics['memberCoverage'];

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
        Text('Coverage gap: ${_percentage(metrics['coverageGap'])}'),
        Text(
          'Objective score: '
          '${score is num && score.isFinite ? score.toStringAsFixed(4) : 'Unavailable'}',
        ),
        PlanningWeatherMetrics(metrics: metrics),
        ..._texts(metrics['warnings']).map(Text.new),
        if (coverage is List)
          ExpansionTile(
            title: const Text('Coverage per traveler'),
            children: [
              for (final value in coverage)
                Builder(
                  builder: (context) {
                    final member = _map(value);
                    final index = member['memberIndex'];

                    return ListTile(
                      title: Text(
                        index is int
                            ? 'Traveler ${index + 1}'
                            : 'Traveler',
                      ),
                      subtitle: Text(
                        member['status'] == 'unknown'
                            ? 'Preferences unavailable; coverage unknown.'
                            : '${_percentage(member['coverage'])}'
                                  '${member['status'] == 'neutral' ? ' (neutral value)' : ''}',
                      ),
                    );
                  },
                ),
            ],
          ),
      ],
    );
  }

  Widget _stops(dynamic value, RecommendationRecord record) {
    if (value is! List) {
      return const Text('Schedule unavailable.');
    }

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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in value)
          Builder(
            builder: (context) {
              final stop = _map(entry);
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
      ],
    );
  }

  Widget _planCard({
    required String title,
    required Map<String, dynamic> plan,
    required RecommendationRecord record,
    required TripItinerary trip,
    required String method,
    required bool allowApply,
    int? alternativeIndex,
  }) {
    final enabled = allowApply &&
        _canRequest(trip) &&
        record.inputRevision == trip.revision &&
        record.status == 'ready' &&
        _comparisonIsCurrent(record);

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
            ..._texts(plan['labels']).map(Text.new),
            const SizedBox(height: 8),
            _metrics(_map(plan['metrics'])),
            const SizedBox(height: 12),
            _stops(plan['stops'], record),
            ..._texts(plan['warnings']).map(Text.new),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: enabled
                  ? () => _confirmApplication(
                      trip,
                      record,
                      method,
                      alternativeIndex,
                    )
                  : null,
              child: const Text('Review and apply this plan'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _method(
    String title,
    dynamic value,
    RecommendationRecord record,
    TripItinerary trip,
    String method,
    bool allowApply,
  ) {
    final measured = _map(value);
    final result = _map(measured['result']);
    final elapsed = measured['elapsedMs'];
    final alternatives = result['alternatives'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '$title: ${result['status'] ?? 'Unavailable'}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (result['searchStatus'] == 'partial')
                const Text(
                  'Search time expired. These are partial search results.',
                ),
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
        if (result['status'] == 'feasible')
          if (method == 'beam')
            if (alternatives is List)
              for (var index = 0; index < alternatives.length; index++)
                _planCard(
                  title: 'Optimizer alternative ${index + 1}',
                  plan: _map(alternatives[index]),
                  record: record,
                  trip: trip,
                  method: method,
                  alternativeIndex: index,
                  allowApply: allowApply,
                )
            else
              const Text('Optimizer alternatives are unavailable.')
          else
            _planCard(
              title: title,
              plan: result,
              record: record,
              trip: trip,
              method: method,
              allowApply: allowApply,
            ),
      ],
    );
  }

  Widget _record(
    RecommendationRecord record,
    TripItinerary trip,
    bool allowApply,
  ) {
    final comparison = record.comparison;
    final methods = _map(comparison['methods']);
    final provenance = _map(record.inputSnapshot['provenance']);

    return ExpansionTile(
      key: ValueKey(record.id),
      title: Text(record.createdAt.toIso8601String()),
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
            'Opening windows and travel times use simulated planning data. '
            'Review the schedule before applying it.',
          ),
        ),
        if (comparison['message'] is String)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(comparison['message'] as String),
          ),
        if (!_comparisonIsCurrent(record))
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'This comparison or its forecast is no longer current. '
              'Generate a new comparison to enable application.',
            ),
          ),
        PlanningWeatherPanel(provenance: provenance),
        _method(
          'Fixed baseline',
          methods['fixed'],
          record,
          trip,
          'fixed',
          allowApply,
        ),
        _method(
          'Greedy baseline',
          methods['greedy'],
          record,
          trip,
          'greedy',
          allowApply,
        ),
        _method(
          'Optimizer',
          methods['optimizer'],
          record,
          trip,
          'beam',
          allowApply,
        ),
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

    if (feed.records.isNotEmpty) {
      _queueViewCheck();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (feed.fromCache)
          const Text(
            'Showing saved comparisons. Connect before applying a plan.',
          ),
        if (feed.records.isEmpty)
          const Text('No comparisons yet.')
        else ...[
          const Text('Latest five comparisons'),
          for (var index = 0; index < feed.records.length; index++)
            if (index == 0)
              Padding(
                key: _resultsKey,
                padding: EdgeInsets.zero,
                child: _record(
                  feed.records[index],
                  trip,
                  !feed.fromCache,
                ),
              )
            else
              _record(
                feed.records[index],
                trip,
                !feed.fromCache,
              ),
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
          onPressed: _busy ||
                  _checking ||
                  _confirming ||
                  _pending != null ||
                  _pendingApplication != null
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
    final enabled = _canRequest(trip);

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
            validator: (value) => _parseTime(value ?? '') == null
                ? 'Enter a time between 00:00 and 23:59.'
                : null,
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

              return start != null && end <= start
                  ? 'The end must be later than the start.'
                  : null;
            },
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: enabled
                ? () => _openPlanningOptions(trip)
                : null,
            icon: const Icon(Icons.tune),
            label: const Text(
              'Activity constraints and simulated changes',
            ),
          ),
          const Text(
            'Choose required activities, simulate closures, '
            'or change estimated costs before comparing plans.',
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
              'can request or apply plans.',
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy &&
          !_confirming &&
          _pending == null &&
          _pendingApplication == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && mounted) {
          setState(() {
            _message = 'Confirm the pending planning request before leaving.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Plan comparison')),
        body: ListView(
          controller: _scrollController,
          padding: const EdgeInsets.all(24),
          children: [
            if (_checking || _busy)
              LinearProgressIndicator(
                semanticsLabel: _busy
                    ? 'Waiting for planning confirmation'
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
                child: const Text('Retry planning request'),
              ),
            ],
            if (_pendingApplication != null &&
                !_checking &&
                !_busy) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => _submitApplication(_pendingApplication!),
                child: const Text('Retry plan application'),
              ),
            ],
            if (!_ready &&
                _pending == null &&
                _pendingApplication == null &&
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
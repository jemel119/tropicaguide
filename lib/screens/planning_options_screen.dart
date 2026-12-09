import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../models/discovery_activity.dart';
import '../services/discovery_repository.dart';
import '../services/profile_repository.dart';

class PlanningOptionsScreen extends StatefulWidget {
  const PlanningOptionsScreen({
    super.key,
    required this.initialOptions,
    this.repository,
  });

  final Map<String, dynamic> initialOptions;
  final DiscoveryRepository? repository;

  @override
  State<PlanningOptionsScreen> createState() =>
      _PlanningOptionsScreenState();
}

class _PlanningOptionsScreenState extends State<PlanningOptionsScreen> {
  final _form = GlobalKey<FormState>();
  final _required = <String>{};
  final _unavailable = <String>{};
  final _costs = <String, TextEditingController>{};
  final _initialCosts = <String, int>{};

  StreamSubscription<DiscoveryFeed>? _subscription;
  DiscoveryFeed? _feed;

  bool _loading = true;
  String? _error;
  String? _message;

  @override
  void initState() {
    super.initState();

    final required = widget.initialOptions['requiredActivityIds'];
    final unavailable = widget.initialOptions['unavailableActivityIds'];
    final costs = widget.initialOptions['costOverridesCents'];

    if (required is List) {
      _required.addAll(required.whereType<String>());
    }

    if (unavailable is List) {
      _unavailable.addAll(unavailable.whereType<String>());
    }

    if (costs is Map) {
      for (final entry in costs.entries) {
        if (entry.key is String &&
            entry.value is int &&
            (entry.value as int) >= 0) {
          _initialCosts[entry.key as String] = entry.value as int;
        }
      }
    }

    _listen();
  }

  @override
  void dispose() {
    _subscription?.cancel();

    for (final controller in _costs.values) {
      controller.dispose();
    }

    super.dispose();
  }

  String _money(int cents) {
    return '${cents ~/ 100}.'
        '${(cents % 100).toString().padLeft(2, '0')}';
  }

  Future<void> _listen() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    await _subscription?.cancel();

    if (!mounted) {
      return;
    }

    final repository =
        widget.repository ??
        FirestoreDiscoveryRepository(FirebaseFirestore.instance);

    _subscription = repository.watchAtlanta().listen(
      (feed) {
        if (!mounted) {
          return;
        }

        for (final activity in feed.activities) {
          _costs.putIfAbsent(
            activity.id,
            () => TextEditingController(
              text: _initialCosts.containsKey(activity.id)
                  ? _money(_initialCosts[activity.id]!)
                  : '',
            ),
          );
        }

        setState(() {
          _feed = feed;
          _loading = false;
          _error = null;
        });
      },
      onError: (Object error, StackTrace stackTrace) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = error is DiscoveryFailure
                ? error.message
                : 'Activity information could not be loaded.';
          });
        }
      },
    );
  }

  bool get _editable {
    return !_loading &&
        _error == null &&
        _feed != null &&
        !_feed!.fromCache &&
        _feed!.invalidRecordCount == 0 &&
        _feed!.activities.isNotEmpty;
  }

  void _save() {
    if (!_editable || !_form.currentState!.validate()) {
      return;
    }

    if (_required.length > 8) {
      setState(() {
        _message = 'At most eight activities can be required.';
      });
      return;
    }

    final currentIds = _feed!.activities
        .map((activity) => activity.id)
        .toSet();

    final costOverrides = <String, int>{};

    for (final entry in _costs.entries) {
      if (entry.value.text.trim().isEmpty) {
        continue;
      }

      costOverrides[entry.key] =
          TravelerProfile.parseBudget(entry.value.text)!;
    }

    final selectedIds = {
      ..._required,
      ..._unavailable,
      ...costOverrides.keys,
    };

    if (selectedIds.any((id) => !currentIds.contains(id))) {
      setState(() {
        _message =
            'A selected activity is no longer in the catalog. '
            'Clear the scenario and choose again.';
      });
      return;
    }

    final required = _required.toList()..sort();
    final unavailable = _unavailable.toList()..sort();

    Navigator.of(context).pop<Map<String, dynamic>>({
      'requiredActivityIds': required,
      'unavailableActivityIds': unavailable,
      'costOverridesCents': costOverrides,
    });
  }

  void _clear() {
    for (final controller in _costs.values) {
      controller.clear();
    }

    _form.currentState?.reset();

    setState(() {
      _required.clear();
      _unavailable.clear();
      _initialCosts.clear();
      _message = null;
    });
  }

  Widget _activity(DiscoveryActivity activity) {
    final required = _required.contains(activity.id);
    final unavailable = _unavailable.contains(activity.id);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              activity.title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              'Catalog estimate: USD '
              '${_money(activity.estimatedCostCents)}',
            ),
            if (!activity.available)
              const Text('The catalog currently marks this unavailable.'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Require this activity'),
              value: required,
              onChanged: _editable
                  ? (value) {
                      setState(() {
                        if (value == true) {
                          _required.add(activity.id);
                        } else {
                          _required.remove(activity.id);
                        }
                      });
                    }
                  : null,
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Simulate closure'),
              value: unavailable,
              onChanged: _editable
                  ? (value) {
                      setState(() {
                        if (value == true) {
                          _unavailable.add(activity.id);
                        } else {
                          _unavailable.remove(activity.id);
                        }
                      });
                    }
                  : null,
            ),
            if (required && (unavailable || !activity.available))
              const Text(
                'This activity is required but unavailable. '
                'The planner must report that it cannot satisfy this request.',
              ),
            TextFormField(
              controller: _costs[activity.id],
              enabled: _editable,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Simulated cost (USD)',
                helperText: 'Leave blank to use the catalog estimate.',
              ),
              validator: (value) {
                try {
                  TravelerProfile.parseBudget(value ?? '');
                  return null;
                } on FormatException catch (error) {
                  return error.message;
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final feed = _feed;

    return Scaffold(
      appBar: AppBar(title: const Text('Activity planning options')),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'These options affect the next planning comparison. '
              'Closures and cost changes entered here are simulated, '
              'not live venue updates.',
            ),
            const SizedBox(height: 16),
            if (_loading)
              const LinearProgressIndicator(
                semanticsLabel: 'Loading planning activities',
              ),
            if (_error != null) ...[
              Text(_error!),
              OutlinedButton(
                onPressed: _listen,
                child: const Text('Retry loading activities'),
              ),
            ],
            if (feed?.fromCache == true)
              const Text(
                'Showing saved activities. Connect before saving options.',
              ),
            if ((feed?.invalidRecordCount ?? 0) > 0)
              const Text(
                'The catalog contains invalid records. '
                'They must be corrected before planning.',
              ),
            if (feed != null && feed.activities.isEmpty)
              const Text('No activities are available in the catalog.'),
            if (feed != null)
              for (final activity in feed.activities)
                _activity(activity),
            if (_message != null) ...[
              const SizedBox(height: 12),
              Semantics(liveRegion: true, child: Text(_message!)),
            ],
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: _editable ? _clear : null,
              child: const Text('Clear scenario options'),
            ),
            FilledButton(
              onPressed: _editable ? _save : null,
              child: const Text('Use these options'),
            ),
          ],
        ),
      ),
    );
  }
}
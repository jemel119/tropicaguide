import 'package:flutter/material.dart';

import '../models/discovery_activity.dart';
import '../services/discovery_repository.dart';
import '../services/profile_repository.dart';

class DiscoveryScreen extends StatefulWidget {
  const DiscoveryScreen({
    super.key,
    required this.repository,
    this.selectActivity = false,
  });

  final DiscoveryRepository repository;
  final bool selectActivity;

  @override
  State<DiscoveryScreen> createState() => _DiscoveryScreenState();
}

class _DiscoveryScreenState extends State<DiscoveryScreen> {
  final _filterForm = GlobalKey<FormState>();
  final _budget = TextEditingController();

  late Stream<DiscoveryFeed> _feed;

  String? _category;
  int? _maximumCostCents;
  bool _requiresStepFree = false;

  @override
  void initState() {
    super.initState();
    _feed = widget.repository.watchAtlanta();
  }

  @override
  void dispose() {
    _budget.dispose();
    super.dispose();
  }

  String _money(int cents) {
    return '${cents ~/ 100}.'
        '${(cents % 100).toString().padLeft(2, '0')}';
  }

  String _date(DateTime value) {
    return value.toUtc().toIso8601String().substring(0, 10);
  }

  void _applyBudget() {
    if (!_filterForm.currentState!.validate()) {
      return;
    }

    FocusScope.of(context).unfocus();

    setState(() {
      _maximumCostCents = TravelerProfile.parseBudget(_budget.text);
    });
  }

  void _clearFilters() {
    _budget.clear();
    _filterForm.currentState?.reset();

    setState(() {
      _category = null;
      _maximumCostCents = null;
      _requiresStepFree = false;
    });
  }

  void _retry() {
    setState(() {
      _feed = widget.repository.watchAtlanta();
    });
  }

  Widget _activityCard(
    DiscoveryActivity activity,
    DateTime now,
  ) {
    final fresh = activity.isFreshAt(now);
    final futureVerification = activity.verifiedAt.isAfter(now.toUtc());

    final accessibility = switch (activity.stepFree) {
      true => 'Step-free access reported',
      false => 'Step-free access not available',
      null => 'Step-free access not confirmed',
    };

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
            const SizedBox(height: 8),
            Text(activity.category),
            const SizedBox(height: 8),
            Text(activity.description),
            const SizedBox(height: 12),
            Text(
              'Estimated cost: USD '
              '${_money(activity.estimatedCostCents)}',
            ),
            Text(
              'Suggested duration: ${activity.durationMinutes} minutes',
            ),
            Text(accessibility),
            const SizedBox(height: 8),
            Text(
              'Location: ${activity.latitude.toStringAsFixed(5)}, '
              '${activity.longitude.toStringAsFixed(5)}',
            ),
            const SizedBox(height: 8),
            Text('Information checked: ${_date(activity.verifiedAt)} UTC'),
            if (!fresh) ...[
              const SizedBox(height: 8),
              Text(
                futureVerification
                    ? 'The recorded verification date is in the future. '
                          'Confirm these details before planning.'
                    : 'These details are more than 30 days old. '
                          'Confirm current prices, access, and availability.',
              ),
            ],
            const SizedBox(height: 8),
            const Text('Source:'),
            SelectableText(activity.sourceUrl),
            if (widget.selectActivity) ...[
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () {
                  Navigator.of(context).pop<DiscoveryActivity>(activity);
                },
                child: const Text('Choose activity'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _results(AsyncSnapshot<DiscoveryFeed> snapshot) {
    if (snapshot.hasError) {
      final error = snapshot.error;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              error is DiscoveryFailure
                  ? error.message
                  : 'Activities could not be loaded.',
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: _retry,
            child: const Text('Retry loading activities'),
          ),
        ],
      );
    }

    final feed = snapshot.data;

    if (feed == null) {
      return const Center(
        child: CircularProgressIndicator(
          semanticsLabel: 'Loading activities',
        ),
      );
    }

    final activities = feed.filtered(
      category: _category,
      maximumCostCents: _maximumCostCents,
      requiresStepFree: _requiresStepFree,
    );

    final unavailableCount = feed.activities
        .where((activity) => !activity.available)
        .length;
    final now = DateTime.now().toUtc();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (feed.fromCache) ...[
          const Text(
            'Showing saved activity information. '
            'Connect to refresh availability and prices.',
          ),
          const SizedBox(height: 12),
        ],
        if (feed.invalidRecordCount > 0) ...[
          Text(
            '${feed.invalidRecordCount} activity record(s) could not '
            'be displayed because their information is invalid.',
          ),
          const SizedBox(height: 12),
        ],
        if (unavailableCount > 0) ...[
          Text(
            '$unavailableCount unavailable activity record(s) '
            'are excluded from the results.',
          ),
          const SizedBox(height: 12),
        ],
        Semantics(
          liveRegion: true,
          child: Text(
            '${activities.length} matching '
            '${activities.length == 1 ? 'activity' : 'activities'}',
          ),
        ),
        const SizedBox(height: 12),
        if (activities.isEmpty)
          Text(
            feed.activities.isEmpty
                ? feed.fromCache
                      ? 'No saved activities are available. '
                            'Connect to load the catalog.'
                      : 'No activity information is currently available.'
                : 'No available activities match these filters. '
                      'Try another category or budget.',
          )
        else
          for (final activity in activities)
            _activityCard(activity, now),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.selectActivity ? 'Choose an activity' : 'Discover Atlanta',
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Explore the Atlanta pilot catalog. '
            'Prices and durations are estimates, not bookings.',
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: _category,
            key: ValueKey(_category),
            decoration: const InputDecoration(
              labelText: 'Category',
            ),
            items: [
              const DropdownMenuItem<String>(
                value: null,
                child: Text('All categories'),
              ),
              for (final category in DiscoveryActivity.categories)
                DropdownMenuItem(
                  value: category,
                  child: Text(category),
                ),
            ],
            onChanged: (value) {
              setState(() => _category = value);
            },
          ),
          const SizedBox(height: 16),
          Form(
            key: _filterForm,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _budget,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Maximum estimated activity cost (USD)',
                    helperText: 'Leave blank for any cost. Enter 0 for free.',
                  ),
                  validator: (value) {
                    try {
                      TravelerProfile.parseBudget(value ?? '');
                      return null;
                    } on FormatException catch (error) {
                      return error.message;
                    }
                  },
                  onFieldSubmitted: (_) => _applyBudget(),
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _applyBudget,
                  child: const Text('Apply budget'),
                ),
              ],
            ),
          ),
          if (_maximumCostCents != null) ...[
            const SizedBox(height: 8),
            Text(
              'Applied maximum: USD ${_money(_maximumCostCents!)}',
            ),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Require confirmed step-free access'),
            subtitle: const Text(
              'Activities with unknown access are excluded when enabled.',
            ),
            value: _requiresStepFree,
            onChanged: (value) {
              setState(() => _requiresStepFree = value);
            },
          ),
          TextButton(
            onPressed: _clearFilters,
            child: const Text('Clear filters'),
          ),
          const SizedBox(height: 24),
          StreamBuilder<DiscoveryFeed>(
            stream: _feed,
            builder: (context, snapshot) => _results(snapshot),
          ),
        ],
      ),
    );
  }
}
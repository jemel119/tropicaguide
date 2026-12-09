import 'package:flutter/material.dart';

class PlanningWeatherPanel extends StatelessWidget {
  const PlanningWeatherPanel({
    super.key,
    required this.provenance,
  });

  final Map<String, dynamic> provenance;

  Map<String, dynamic> _map(dynamic value) {
    return value is Map
        ? Map<String, dynamic>.from(value)
        : <String, dynamic>{};
  }

  @override
  Widget build(BuildContext context) {
    final weather = _map(provenance['weather']);
    final policy = _map(provenance['weatherPolicy']);
    final days = weather['days'];
    final warnings = weather['warnings'];
    final checkedAt = weather['checkedAt'];

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Weather used for this comparison',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text('Source: ${weather['source'] ?? 'Unknown'}'),
            Text(
              'Status when generated: ${weather['status'] ?? 'unknown'}',
            ),
            if (checkedAt is String)
              Text('Forecast checked: $checkedAt'),
            if (weather['fromCache'] == true)
              const Text('The comparison used a cached forecast.'),
            const SizedBox(height: 12),
            if (days is List && days.isNotEmpty)
              for (final value in days)
                Builder(
                  builder: (context) {
                    final day = _map(value);
                    final status = day['status'];
                    final probability =
                        day['precipitationProbabilityPercent'];

                    final validProbability = probability is num &&
                        probability.isFinite &&
                        probability >= 0 &&
                        probability <= 100;

                    final label = status == 'available' && validProbability
                        ? '${probability.toStringAsFixed(0)}% '
                              'maximum daily precipitation probability'
                        : status == 'stale' && validProbability
                        ? '${probability.toStringAsFixed(0)}% '
                              '(stale; not used as a current forecast)'
                        : 'Weather unknown';

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '${day['date'] ?? 'Unknown date'}: $label',
                      ),
                    );
                  },
                )
            else
              const Text('No forecast information was saved.'),
            if (warnings is List)
              for (final warning in warnings.whereType<String>())
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(warning),
                ),
            if (policy['explanation'] is String) ...[
              const SizedBox(height: 8),
              Text(policy['explanation'] as String),
            ],
            const SizedBox(height: 8),
            const Text(
              'This is a saved forecast snapshot. Generate a new comparison '
              'to refresh it. Unknown weather does not mean dry weather.',
            ),
            const SizedBox(height: 8),
            const Text(
              'Opening windows and travel times remain simulated estimates.',
            ),
          ],
        ),
      ),
    );
  }
}

class PlanningWeatherMetrics extends StatelessWidget {
  const PlanningWeatherMetrics({
    super.key,
    required this.metrics,
  });

  final Map<String, dynamic> metrics;

  String _score(dynamic value) {
    return value is num && value.isFinite
        ? value.toStringAsFixed(4)
        : 'Unavailable';
  }

  @override
  Widget build(BuildContext context) {
    final exposure = metrics['rainExposureFraction'];
    final count = metrics['rainyOutdoorCount'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Score before weather: ${_score(metrics['baseObjective'])}',
        ),
        Text(
          'Weather penalty subtracted: '
          '${_score(metrics['weatherPenalty'])}',
        ),
        if (count is int && count >= 0)
          Text('Outdoor activities meeting the rain threshold: $count'),
        if (exposure is num &&
            exposure.isFinite &&
            exposure >= 0 &&
            exposure <= 1)
          Text(
            'Share of activities receiving the penalty: '
            '${(exposure * 100).toStringAsFixed(1)}%',
          ),
      ],
    );
  }
}
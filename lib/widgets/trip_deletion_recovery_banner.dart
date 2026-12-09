import 'package:flutter/material.dart';

import '../services/trip_deletion_recovery_repository.dart';

class TripDeletionRecoveryBanner extends StatefulWidget {
  const TripDeletionRecoveryBanner({
    super.key,
    required this.uid,
    required this.repository,
    required this.onResume,
  });

  final String uid;
  final TripDeletionRecoveryRepository repository;
  final Future<void> Function(String tripId) onResume;

  @override
  State<TripDeletionRecoveryBanner> createState() =>
      _TripDeletionRecoveryBannerState();
}

class _TripDeletionRecoveryBannerState
    extends State<TripDeletionRecoveryBanner> {
  late Stream<TripDeletionRecoveryFeed> _requests;

  bool _opening = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _requests = widget.repository.watchPending(widget.uid);
  }

  @override
  void didUpdateWidget(covariant TripDeletionRecoveryBanner oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.uid != widget.uid ||
        oldWidget.repository != widget.repository) {
      _requests = widget.repository.watchPending(widget.uid);
      _error = null;
    }
  }

  void _retry() {
    setState(() {
      _error = null;
      _requests = widget.repository.watchPending(widget.uid);
    });
  }

  Future<void> _resume(String tripId) async {
    if (_opening) {
      return;
    }

    setState(() {
      _opening = true;
      _error = null;
    });

    try {
      await widget.onResume(tripId);
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'The deletion screen could not be opened. Please retry.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _opening = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<TripDeletionRecoveryFeed>(
      stream: _requests,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Card(
            margin: const EdgeInsets.all(12),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Unfinished trip deletions could not be checked.',
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: _retry,
                    child: const Text('Retry deletion check'),
                  ),
                ],
              ),
            ),
          );
        }

        final feed = snapshot.data;

        if (feed == null) {
          return const LinearProgressIndicator(
            semanticsLabel: 'Checking unfinished trip deletions',
          );
        }

        if (feed.requests.isEmpty) {
          return const SizedBox.shrink();
        }

        return Card(
          margin: const EdgeInsets.all(12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Unfinished trip deletions',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                const Text(
                  'A trip may disappear from your list before its '
                  'cleanup finishes. Open its deletion screen to '
                  'check progress or retry.',
                ),
                if (feed.fromCache) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Showing saved request information. '
                    'An internet connection is needed to confirm progress.',
                  ),
                ],
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: feed.requests.length,
                    separatorBuilder: (context, index) =>
                        const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final request = feed.requests[index];

                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.delete_outline),
                        title: Text('Trip ${request.tripId}'),
                        subtitle: Text(
                          request.cleanupStarted
                              ? 'Cleanup started. Confirmation is pending.'
                              : 'Deletion request is awaiting confirmation.',
                        ),
                        trailing: TextButton(
                          onPressed: _opening
                              ? null
                              : () => _resume(request.tripId),
                          child: const Text('Resume'),
                        ),
                      );
                    },
                  ),
                ),
                if (feed.hasMore) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Showing 25 pending requests. More will appear '
                    'as these requests finish.',
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: true,
                    child: Text(_error!),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
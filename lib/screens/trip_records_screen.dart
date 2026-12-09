import 'package:flutter/material.dart';

import '../services/trip_record_repository.dart';

class TripRecordsScreen extends StatefulWidget {
  const TripRecordsScreen({
    super.key,
    required this.uid,
    required this.tripId,
    required this.repository,
  });

  final String uid;
  final String tripId;
  final TripRecordRepository repository;

  @override
  State<TripRecordsScreen> createState() => _TripRecordsScreenState();
}

class _TripRecordsScreenState extends State<TripRecordsScreen> {
  final _records = <TripRecord>[];

  TripRecordKind _kind = TripRecordKind.stops;
  TripRecordCursor? _cursor;

  bool _loading = false;
  bool _finished = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading) {
      return;
    }

    setState(() {
      _loading = true;
      _error = null;

      if (reset) {
        _records.clear();
        _cursor = null;
        _finished = false;
      }
    });

    try {
      final page = await widget.repository.loadPage(
        widget.uid,
        widget.tripId,
        _kind,
        cursor: _cursor,
      );

      if (!mounted) {
        return;
      }

      final ids = _records.map((record) => record.id).toSet();

      if (page.records.any((record) => !ids.add(record.id))) {
        throw const TripRecordFailure(
          'A repeated record was detected. Reload the records.',
          requiresReload: true,
        );
      }

      setState(() {
        _records.addAll(page.records);
        _cursor = page.nextCursor;
        _finished = page.nextCursor == null;
      });
    } on TripRecordFailure catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;

          if (error.requiresReload) {
            _records.clear();
            _cursor = null;
            _finished = false;
          }
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Records could not be loaded. Please retry.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Browse trip records')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Load up to 25 records at a time. Records are shown by '
            'stable ID, not itinerary display order. The planning '
            'pilot still uses at most eight itinerary stops.',
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<TripRecordKind>(
            initialValue: _kind,
            decoration: const InputDecoration(
              labelText: 'Record collection',
            ),
            items: const [
              DropdownMenuItem(
                value: TripRecordKind.stops,
                child: Text('Stops'),
              ),
              DropdownMenuItem(
                value: TripRecordKind.packing,
                child: Text('Packing'),
              ),
            ],
            onChanged: _loading
                ? null
                : (value) {
                    if (value != null && value != _kind) {
                      setState(() => _kind = value);
                      _load(reset: true);
                    }
                  },
          ),
          const SizedBox(height: 16),
          Text('Loaded records: ${_records.length}'),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(_error!),
              ),
            ),
          for (final record in _records)
            Card(
              child: ListTile(
                title: Text(record.title),
                subtitle: Text(
                  '${record.detail}\nID: ${record.id}',
                ),
              ),
            ),
          if (!_loading && _records.isEmpty && _error == null)
            const Text('No records in this collection.'),
          if (!_finished)
            FilledButton(
              onPressed: _loading ? null : () => _load(),
              child: Text(
                _records.isEmpty ? 'Load records' : 'Load next 25',
              ),
            ),
          OutlinedButton(
            onPressed: _loading ? null : () => _load(reset: true),
            child: const Text('Reload from first page'),
          ),
        ],
      ),
    );
  }
}
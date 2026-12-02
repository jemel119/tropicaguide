import 'package:flutter/material.dart';

import '../services/collaboration_repository.dart';
import '../services/trip_repository.dart';

class InvitationsScreen extends StatefulWidget {
  const InvitationsScreen({
    super.key,
    required this.uid,
    required this.repository,
  });

  final String uid;
  final CollaborationRepository repository;

  @override
  State<InvitationsScreen> createState() =>
      _InvitationsScreenState();
}

class _InvitationsScreenState extends State<InvitationsScreen> {
  late Stream<InvitationFeed> _feed;

  CollaborationCommand? _pending;

  bool _checking = true;
  bool _ready = false;
  bool _busy = false;

  String? _message;
  String? _recoveryError;

  @override
  void initState() {
    super.initState();
    _feed = widget.repository.watchInvitations(widget.uid);
    _recover();
  }

  Future<void> _recover() async {
    setState(() {
      _checking = true;
      _ready = false;
      _recoveryError = null;
    });

    try {
      final pending = await widget.repository.loadPending(widget.uid);

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = pending;
        _ready = true;

        if (pending != null) {
          _message =
              'An earlier ${pending.action} request is pending. '
              'Retry it before making another collaboration change.';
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
              'Earlier requests could not be checked. Connect and retry.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
  }

  Future<void> _submit(CollaborationCommand command) async {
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
      await widget.repository.submit(widget.uid, command);

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = null;
        _message = switch (command.action) {
          'accept' => 'Invitation accepted. The trip will appear in My trips.',
          'decline' => 'Invitation declined.',
          _ => 'Collaboration change confirmed.',
        };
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
        }
      });

      if (error.terminal) {
        await _recover();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _message =
              'The result could not be confirmed. Retry the same request.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _respond(TripInvitation invitation, String action) {
    if (!_ready || _checking || _busy || _pending != null) {
      return;
    }

    if (action == 'accept' && invitation.isExpiredAt(DateTime.now())) {
      setState(() {
        _message = 'This invitation has expired. Ask for a new invitation.';
      });
      return;
    }

    _submit(
      CollaborationCommand(
        id: widget.repository.newRequestId(widget.uid),
        tripId: invitation.tripId,
        expectedRevision: null,
        action: action,
        payload: {},
      ),
    );
  }

  Widget _invitationCard(
    TripInvitation invitation,
    bool fromCache,
  ) {
    final expired = invitation.isExpiredAt(DateTime.now());
    final canRespond =
        _ready && !_checking && !_busy && _pending == null && !fromCache;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              invitation.tripTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text('Invited as: ${invitation.role}'),
            Text(
              'Expires: '
              '${invitation.expiresAt.toUtc().toIso8601String()}',
            ),
            if (expired)
              const Text(
                'This invitation has expired. '
                'You can decline it or ask the owner to replace it.',
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: canRespond && !expired
                      ? () => _respond(invitation, 'accept')
                      : null,
                  child: const Text('Accept'),
                ),
                OutlinedButton(
                  onPressed: canRespond
                      ? () => _respond(invitation, 'decline')
                      : null,
                  child: const Text('Decline'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _results(AsyncSnapshot<InvitationFeed> snapshot) {
    if (snapshot.hasError) {
      final error = snapshot.error;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            error is TripFailure
                ? error.message
                : 'Invitations could not be loaded.',
          ),
          OutlinedButton(
            onPressed: () {
              setState(() {
                _feed = widget.repository.watchInvitations(widget.uid);
              });
            },
            child: const Text('Retry loading invitations'),
          ),
        ],
      );
    }

    final feed = snapshot.data;

    if (feed == null) {
      return const Text('Loading invitations…');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (feed.fromCache) ...[
          const Text(
            'Showing saved invitations. Connect before responding.',
          ),
          const SizedBox(height: 12),
        ],
        if (feed.invitations.isEmpty)
          Text(
            feed.fromCache
                ? 'No saved pending invitations.'
                : 'No pending invitations.',
          )
        else ...[
          const Text('Latest 25 pending invitations'),
          for (final invitation in feed.invitations)
            _invitationCard(invitation, feed.fromCache),
        ],
      ],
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
                'Confirm the pending request before leaving this screen.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Trip invitations')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'Share your account ID with a trip owner '
              'so they can invite you.',
            ),
            const SizedBox(height: 8),
            SelectableText(widget.uid),
            const SizedBox(height: 24),
            if (_checking || _busy)
              LinearProgressIndicator(
                semanticsLabel: _busy
                    ? 'Waiting for collaboration confirmation'
                    : 'Checking earlier collaboration requests',
              ),
            if (_message != null) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(_message!),
              ),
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
            const SizedBox(height: 24),
            StreamBuilder<InvitationFeed>(
              stream: _feed,
              builder: (context, snapshot) => _results(snapshot),
            ),
          ],
        ),
      ),
    );
  }
}
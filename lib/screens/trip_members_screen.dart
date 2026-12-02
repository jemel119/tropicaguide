import 'package:flutter/material.dart';

import '../services/collaboration_repository.dart';
import '../services/itinerary_repository.dart';
import '../services/trip_repository.dart';

class TripMembersScreen extends StatefulWidget {
  const TripMembersScreen({
    super.key,
    required this.uid,
    required this.tripId,
    required this.collaboration,
    required this.itineraries,
  });

  final String uid;
  final String tripId;
  final CollaborationRepository collaboration;
  final ItineraryRepository itineraries;

  @override
  State<TripMembersScreen> createState() =>
      _TripMembersScreenState();
}

class _TripMembersScreenState extends State<TripMembersScreen> {
  final _inviteForm = GlobalKey<FormState>();
  final _targetUid = TextEditingController();

  late Stream<TripItinerary> _tripFeed;
  late Stream<MemberFeed> _memberFeed;

  CollaborationCommand? _pending;

  String _inviteRole = 'viewer';
  String? _message;
  String? _recoveryError;

  bool _checking = true;
  bool _ready = false;
  bool _busy = false;
  bool _confirming = false;

  @override
  void initState() {
    super.initState();
    _setFeeds();
    _recover();
  }

  @override
  void dispose() {
    _targetUid.dispose();
    super.dispose();
  }

  void _setFeeds() {
    _tripFeed = widget.itineraries.watch(widget.uid, widget.tripId);
    _memberFeed = widget.collaboration.watchMembers(widget.tripId);
  }

  Future<void> _recover() async {
    setState(() {
      _checking = true;
      _ready = false;
      _recoveryError = null;
    });

    try {
      final pending = await widget.collaboration.loadPending(widget.uid);

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = pending;
        _ready = true;

        if (pending != null) {
          _message =
              'An earlier ${pending.action} request is pending '
              'for trip ${pending.tripId}. '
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

  Future<void> _reload() async {
    if (_busy || _checking || _confirming || _pending != null) {
      return;
    }

    setState(_setFeeds);
    await _recover();
  }

  bool _canManage(TripItinerary trip, MemberFeed members) {
    return trip.role == 'owner' &&
        !members.fromCache &&
        _ready &&
        !_checking &&
        !_busy &&
        !_confirming &&
        _pending == null;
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
      await widget.collaboration.submit(widget.uid, command);

      if (!mounted) {
        return;
      }

      setState(() {
        _pending = null;
        _message = 'Collaboration change confirmed.';

        if (command.action == 'invite') {
          _targetUid.clear();
        }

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
              'The result could not be confirmed. Retry the same request.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _invite(TripItinerary trip, MemberFeed members) {
    if (!_canManage(trip, members) ||
        !_inviteForm.currentState!.validate()) {
      return;
    }

    FocusScope.of(context).unfocus();

    _submit(
      CollaborationCommand(
        id: widget.collaboration.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: trip.revision,
        action: 'invite',
        payload: {
          'targetUid': _targetUid.text.trim(),
          'role': _inviteRole,
        },
      ),
    );
  }

  Future<void> _memberAction(
    TripItinerary trip,
    MemberFeed members,
    TripMember member,
    String action,
  ) async {
    if (!_canManage(trip, members)) {
      return;
    }

    final removing = action == 'remove';
    final role = member.role == 'editor' ? 'viewer' : 'editor';

    setState(() => _confirming = true);

    bool? confirmed;

    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            removing ? 'Remove access?' : 'Change member role?',
          ),
          content: Text(
            removing
                ? 'Remove this membership or pending invitation?\n\n'
                      '${member.uid}'
                : 'Change this member to $role?\n\n${member.uid}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _confirming = false);
      }
    }

    if (!mounted ||
        confirmed != true ||
        !_canManage(trip, members)) {
      return;
    }

    await _submit(
      CollaborationCommand(
        id: widget.collaboration.newRequestId(widget.uid),
        tripId: widget.tripId,
        expectedRevision: trip.revision,
        action: removing ? 'remove' : 'setRole',
        payload: {
          'targetUid': member.uid,
          if (!removing) 'role': role,
        },
      ),
    );
  }

  Widget _memberCard(
    TripItinerary trip,
    MemberFeed members,
    TripMember member,
  ) {
    final pending = member.invitationStatus == 'pending';
    final expired = pending &&
        member.expiresAt != null &&
        !member.expiresAt!.isAfter(DateTime.now().toUtc());

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SelectableText(member.uid),
            const SizedBox(height: 8),
            Text(
              '${member.role} · '
              '${pending ? 'Invitation pending' : 'Accepted'}',
            ),
            if (member.uid == widget.uid)
              const Text('Your account'),
            if (expired)
              const Text(
                'Invitation expired. The owner can remove it '
                'and send a new invitation.',
              ),
            if (trip.role == 'owner' &&
                member.role != 'owner') ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  if (!pending)
                    OutlinedButton(
                      onPressed: _canManage(trip, members)
                          ? () => _memberAction(
                              trip,
                              members,
                              member,
                              'setRole',
                            )
                          : null,
                      child: Text(
                        member.role == 'editor'
                            ? 'Make viewer'
                            : 'Make editor',
                      ),
                    ),
                  TextButton(
                    onPressed: _canManage(trip, members)
                        ? () => _memberAction(
                            trip,
                            members,
                            member,
                            'remove',
                          )
                        : null,
                    child: Text(
                      pending ? 'Remove invitation' : 'Remove member',
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _members(TripItinerary trip, MemberFeed members) {
    final canManage = _canManage(trip, members);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          trip.title,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text('${members.members.length} of 4 membership slots used'),
        const Text('Pending invitations also use a slot.'),
        if (members.fromCache)
          const Text(
            'Showing saved members. Connect before managing access.',
          ),
        if (trip.role == 'owner') ...[
          const SizedBox(height: 24),
          Form(
            key: _inviteForm,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _targetUid,
                  enabled: canManage,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Recipient account ID',
                    helperText:
                        'Ask them to copy their ID from Trip invitations.',
                  ),
                  validator: (value) {
                    final uid = value?.trim() ?? '';

                    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$')
                        .hasMatch(uid)) {
                      return 'Enter a valid account ID.';
                    }

                    if (uid == widget.uid) {
                      return 'You are already the trip owner.';
                    }

                    if (members.members.any(
                      (member) => member.uid == uid,
                    )) {
                      return 'This account already has a membership '
                          'or invitation.';
                    }

                    return null;
                  },
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: _inviteRole,
                  decoration: const InputDecoration(
                    labelText: 'Invitation role',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'viewer',
                      child: Text('Viewer'),
                    ),
                    DropdownMenuItem(
                      value: 'editor',
                      child: Text('Editor'),
                    ),
                  ],
                  onChanged: canManage
                      ? (value) {
                          if (value != null) {
                            setState(() => _inviteRole = value);
                          }
                        }
                      : null,
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: canManage && members.members.length < 4
                      ? () => _invite(trip, members)
                      : null,
                  child: const Text('Send invitation'),
                ),
              ],
            ),
          ),
        ] else ...[
          const SizedBox(height: 12),
          const Text('Only the owner can manage membership.'),
        ],
        const SizedBox(height: 24),
        for (final member in members.members)
          _memberCard(trip, members, member),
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
              : 'Member information could not be loaded.',
        ),
        OutlinedButton(
          onPressed: _busy ||
                  _checking ||
                  _confirming ||
                  _pending != null
              ? null
              : _reload,
          child: const Text('Reload members'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy && !_confirming && _pending == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && mounted) {
          setState(() {
            _message =
                'Confirm the pending request before leaving this screen.';
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Trip members')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (_checking || _busy)
              LinearProgressIndicator(
                semanticsLabel: _busy
                    ? 'Waiting for collaboration confirmation'
                    : 'Checking earlier collaboration requests',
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
            if (_pending != null && !_busy && !_checking) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => _submit(_pending!),
                child: const Text('Retry same request'),
              ),
            ],
            if (!_ready &&
                _pending == null &&
                !_busy &&
                !_checking) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _recover,
                child: const Text('Retry request check'),
              ),
            ],
            const SizedBox(height: 16),
            StreamBuilder<TripItinerary>(
              stream: _tripFeed,
              builder: (context, tripSnapshot) {
                if (tripSnapshot.hasError) {
                  return _error(tripSnapshot.error);
                }

                final trip = tripSnapshot.data;

                if (trip == null) {
                  return const Text('Loading trip access…');
                }

                return StreamBuilder<MemberFeed>(
                  stream: _memberFeed,
                  builder: (context, memberSnapshot) {
                    if (memberSnapshot.hasError) {
                      return _error(memberSnapshot.error);
                    }

                    final members = memberSnapshot.data;

                    if (members == null) {
                      return const Text('Loading members…');
                    }

                    return _members(trip, members);
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../services/profile_repository.dart';

class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    required this.auth,
    required this.profiles,
    required this.user,
    this.onSignOut,
  });

  final AuthService auth;
  final ProfileRepository profiles;
  final AuthUser user;
  final Future<void> Function()? onSignOut;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _budget = TextEditingController();
  final _interests = <String>{};

  TravelerProfile? _profile;
  bool _loading = true;
  bool _saving = false;
  bool _signingOut = false;
  bool _requiresStepFree = false;
  bool _sharePreferences = false;
  bool _mustReload = false;
  String? _error;
  String? _message;

  bool get _busy => _loading || _saving || _signingOut;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _budget.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _message = null;
    });

    try {
      final profile = await widget.profiles.load(widget.user.uid);

      if (!mounted) {
        return;
      }

      setState(() {
        _profile = profile;
        _name.text = profile.displayName.isEmpty
            ? widget.user.displayName ?? ''
            : profile.displayName;
        _budget.text = profile.budgetText;
        _interests
          ..clear()
          ..addAll(profile.interests);
        _requiresStepFree = profile.requiresStepFree;
        _sharePreferences = profile.sharePlanningPreferences;
        _mustReload = false;
      });
    } on ProfileFailure catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not load your profile. Please retry.');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _save() async {
    if (_busy || _mustReload || !_formKey.currentState!.validate()) {
      return;
    }

    FocusScope.of(context).unfocus();

    final profile = TravelerProfile(
      displayName: _name.text.trim(),
      interests: List.unmodifiable(_interests.toList()..sort()),
      dailyBudgetCents: TravelerProfile.parseBudget(_budget.text),
      requiresStepFree: _requiresStepFree,
      sharePlanningPreferences: _sharePreferences,
      revision: _profile!.revision,
    );

    setState(() {
      _saving = true;
      _error = null;
      _message = null;
    });

    try {
      final saved = await widget.profiles.save(widget.user.uid, profile);

      if (!mounted) {
        return;
      }

      setState(() {
        _profile = saved;
        _message = 'Profile saved.';
      });
    } on ProfileConflict catch (error) {
      if (mounted) {
        setState(() {
          _mustReload = true;
          _error = error.message;
        });
      }
    } on ProfileFailure catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not save your profile. Please retry.');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _signOut() async {
    if (_saving || _signingOut) {
      return;
    }

    setState(() {
      _signingOut = true;
      _error = null;
    });

    try {
      final action = widget.onSignOut;

      if (action != null) {
        await action();
      } else {
        await widget.auth.signOut();
      }
    } on AuthFailure catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not sign out. Please retry.');
      }
    } finally {
      if (mounted) {
        setState(() => _signingOut = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final editable = !_busy && !_mustReload;

    return Scaffold(
      appBar: AppBar(title: const Text('Your account')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(widget.user.email ?? 'Google account'),
          const SizedBox(height: 24),
          if (_loading)
            const Center(
              child: CircularProgressIndicator(
                semanticsLabel: 'Loading profile',
              ),
            )
          else if (_profile != null)
            Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    controller: _name,
                    enabled: editable,
                    maxLength: 60,
                    decoration: const InputDecoration(
                      labelText: 'Display name',
                    ),
                    validator: (value) {
                      final length = value?.trim().length ?? 0;

                      return length < 2 || length > 60
                          ? 'Use 2 to 60 characters.'
                          : null;
                    },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _budget,
                    enabled: editable,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Preferred daily budget (USD)',
                      helperText: 'Leave blank for no budget preference.',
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
                  const SizedBox(height: 24),
                  Text(
                    'Interests',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: TravelerProfile.interestOptions.map((interest) {
                      return FilterChip(
                        label: Text(interest),
                        selected: _interests.contains(interest),
                        onSelected: !editable
                            ? null
                            : (selected) {
                                setState(() {
                                  if (selected) {
                                    _interests.add(interest);
                                  } else {
                                    _interests.remove(interest);
                                  }
                                });
                              },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Require step-free activities'),
                    value: _requiresStepFree,
                    onChanged: editable
                        ? (value) {
                            setState(() => _requiresStepFree = value);
                          }
                        : null,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Allow preferences in shared trip planning',
                    ),
                    subtitle: const Text(
                      'Allow selected interests, budget preference and '
                      'accessibility needs to be used when you join a trip.',
                    ),
                    value: _sharePreferences,
                    onChanged: editable
                        ? (value) {
                            setState(() => _sharePreferences = value);
                          }
                        : null,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: editable ? _save : null,
                    child: Text(_saving ? 'Saving…' : 'Save profile'),
                  ),
                ],
              ),
            ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Semantics(liveRegion: true, child: Text(_error!)),
          ],
          if (_message != null) ...[
            const SizedBox(height: 16),
            Semantics(liveRegion: true, child: Text(_message!)),
          ],
          if (!_loading && (_profile == null || _mustReload))
            TextButton(
              onPressed: _saving || _signingOut ? null : _load,
              child: const Text('Reload saved profile'),
            ),
          const SizedBox(height: 24),
          OutlinedButton(
            onPressed: _saving || _signingOut ? null : _signOut,
            child: Text(_signingOut ? 'Signing out…' : 'Sign out'),
          ),
        ],
      ),
    );
  }
}

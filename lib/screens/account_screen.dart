import 'package:flutter/material.dart';

import '../services/auth_service.dart';

class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key, required this.auth, required this.user});

  final AuthService auth;
  final AuthUser user;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _signOut() async {
    if (_busy) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await widget.auth.signOut();
    } on AuthFailure catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not sign out. Please retry.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('TropicaGuide')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            'Your account',
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 16),
          if (widget.user.displayName?.isNotEmpty ?? false)
            Text(widget.user.displayName!),
          Text(widget.user.email ?? 'Google account'),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _signOut,
            child: Text(_busy ? 'Signing out…' : 'Sign out'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Semantics(liveRegion: true, child: Text(_error!)),
          ],
        ],
      ),
    );
  }
}

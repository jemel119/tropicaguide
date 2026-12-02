import 'package:flutter/material.dart';

import '../services/auth_service.dart';

enum AuthMode { signIn, register, reset }

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, required this.auth});

  final AuthService auth;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();

  AuthMode _mode = AuthMode.signIn;
  bool _busy = false;
  bool _obscure = true;
  String? _message;

  String get _title => switch (_mode) {
    AuthMode.signIn => 'Sign in',
    AuthMode.register => 'Create account',
    AuthMode.reset => 'Reset password',
  };

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  void _changeMode(AuthMode mode) {
    if (_busy) return;

    _formKey.currentState?.reset();
    setState(() {
      _mode = mode;
      _message = null;
      _password.clear();
      _confirmation.clear();
    });
  }

  Future<void> _run(
    Future<void> Function() action, {
    String? successMessage,
  }) async {
    if (_busy) return;

    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _message = null;
    });

    try {
      await action();
      if (!mounted) return;
      setState(() => _message = successMessage);
    } on AuthFailure catch (error) {
      if (!mounted) return;
      setState(() => _message = error.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _message = 'The request could not finish. Please retry.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;

    final email = _email.text.trim();
    final password = _password.text;

    switch (_mode) {
      case AuthMode.signIn:
        await _run(() => widget.auth.signIn(email, password));
      case AuthMode.register:
        await _run(() => widget.auth.register(email, password));
      case AuthMode.reset:
        await _run(
          () => widget.auth.resetPassword(email),
          successMessage:
              'If an account uses this email, password reset instructions '
              'will be sent.',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('TropicaGuide')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: AutofillGroup(
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      _title,
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 24),
                    TextFormField(
                      controller: _email,
                      enabled: !_busy,
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.email],
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'Email'),
                      validator: (value) {
                        final email = value?.trim() ?? '';
                        if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$')
                            .hasMatch(email)) {
                          return 'Enter a valid email address.';
                        }
                        return null;
                      },
                    ),
                    if (_mode != AuthMode.reset) ...[
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _password,
                        enabled: !_busy,
                        obscureText: _obscure,
                        enableSuggestions: false,
                        autocorrect: false,
                        autofillHints: [
                          _mode == AuthMode.register
                              ? AutofillHints.newPassword
                              : AutofillHints.password,
                        ],
                        decoration: InputDecoration(
                          labelText: 'Password',
                          suffixIcon: IconButton(
                            tooltip: _obscure
                                ? 'Show password'
                                : 'Hide password',
                            onPressed: _busy
                                ? null
                                : () => setState(() => _obscure = !_obscure),
                            icon: Icon(
                              _obscure
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                            ),
                          ),
                        ),
                        validator: (value) {
                          if (value == null || value.isEmpty) {
                            return 'Enter your password.';
                          }
                          if (_mode == AuthMode.register && value.length < 6) {
                            return 'Use at least 6 characters.';
                          }
                          return null;
                        },
                      ),
                    ],
                    if (_mode == AuthMode.register) ...[
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _confirmation,
                        enabled: !_busy,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: const InputDecoration(
                          labelText: 'Confirm password',
                        ),
                        validator: (value) => value != _password.text
                            ? 'The passwords do not match.'
                            : null,
                      ),
                    ],
                    if (_message != null) ...[
                      const SizedBox(height: 16),
                      Semantics(liveRegion: true, child: Text(_message!)),
                    ],
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: Text(_title),
                    ),
                    if (_mode == AuthMode.signIn) ...[
                      const SizedBox(height: 8),
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _run(widget.auth.signInWithGoogle),
                        child: const Text('Continue with Google'),
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => _changeMode(AuthMode.register),
                        child: const Text('Create an account'),
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => _changeMode(AuthMode.reset),
                        child: const Text('Forgot password?'),
                      ),
                    ] else
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => _changeMode(AuthMode.signIn),
                        child: const Text('Back to sign in'),
                      ),
                    if (_busy) ...[
                      const SizedBox(height: 16),
                      const LinearProgressIndicator(
                        semanticsLabel: 'Account request in progress',
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

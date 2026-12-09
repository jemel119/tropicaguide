import 'dart:async';

import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/material.dart';

abstract class AppConfiguration extends ChangeNotifier {
  static const defaultSeedColor = Color(0xFF24594B);
  static const defaultPlanComparisonVisible = true;

  bool get planComparisonVisible;

  Color get seedColor;

  bool get isRefreshing;

  String? get error;

  Future<void> initialize();

  Future<void> refresh();
}

class FirebaseAppConfiguration extends AppConfiguration {
  FirebaseAppConfiguration(this._remoteConfig);

  final FirebaseRemoteConfig _remoteConfig;

  StreamSubscription<RemoteConfigUpdate>? _subscription;
  Future<void>? _initialization;

  bool _planComparisonVisible =
      AppConfiguration.defaultPlanComparisonVisible;
  Color _seedColor = AppConfiguration.defaultSeedColor;

  bool _configured = false;
  bool _isRefreshing = false;
  bool _disposed = false;

  String? _error;

  @override
  bool get planComparisonVisible => _planComparisonVisible;

  @override
  Color get seedColor => _seedColor;

  @override
  bool get isRefreshing => _isRefreshing;

  @override
  String? get error => _error;

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  Future<void> initialize() {
    return _initialization ??= _initialize();
  }

  Future<void> _initialize() async {
    try {
      await _remoteConfig.setConfigSettings(
        RemoteConfigSettings(
          fetchTimeout: const Duration(seconds: 10),
          minimumFetchInterval: const Duration(hours: 1),
        ),
      );

      await _remoteConfig.setDefaults({
        'show_plan_comparison':
            AppConfiguration.defaultPlanComparisonVisible,
        'theme_seed_color': '#24594B',
      });

      if (_disposed) {
        return;
      }

      _configured = true;
      _readActivatedValues();
      _notify();

      _subscription = _remoteConfig.onConfigUpdated.listen(
        (_) {
          unawaited(_activateUpdate());
        },
        onError: (Object error, StackTrace stackTrace) {
          if (_disposed) {
            return;
          }

          _error =
              'Live settings could not be updated. '
              'The current settings remain available.';
          _notify();
        },
      );

      await refresh();
    } catch (_) {
      if (_disposed) {
        return;
      }

      _error =
          'Remote settings could not be loaded. '
          'The current settings remain available.';
      _notify();
    }
  }

  @override
  Future<void> refresh() async {
    if (_disposed || _isRefreshing) {
      return;
    }

    if (!_configured) {
      await initialize();
      return;
    }

    _isRefreshing = true;
    _error = null;
    _notify();

    try {
      await _remoteConfig.fetchAndActivate();

      if (_disposed) {
        return;
      }

      _readActivatedValues();
    } catch (_) {
      if (!_disposed) {
        _error =
            'Remote settings could not be refreshed. '
            'The current settings remain available.';
      }
    } finally {
      if (!_disposed) {
        _isRefreshing = false;
        _notify();
      }
    }
  }

  Future<void> _activateUpdate() async {
    if (_disposed) {
      return;
    }

    try {
      await _remoteConfig.activate();

      if (_disposed) {
        return;
      }

      _error = null;
      _readActivatedValues();
      _notify();
    } catch (_) {
      if (!_disposed) {
        _error =
            'The latest settings could not be activated. '
            'The current settings remain available.';
        _notify();
      }
    }
  }

  void _readActivatedValues() {
    final comparisonValue = _remoteConfig
        .getString('show_plan_comparison')
        .trim()
        .toLowerCase();

    final colorValue = _remoteConfig
        .getString('theme_seed_color')
        .trim();

    var invalidValue = false;

    switch (comparisonValue) {
      case 'true':
        _planComparisonVisible = true;
      case 'false':
        _planComparisonVisible = false;
      default:
        _planComparisonVisible =
            AppConfiguration.defaultPlanComparisonVisible;
        invalidValue = true;
    }

    if (RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(colorValue)) {
      final rgb = int.parse(colorValue.substring(1), radix: 16);
      _seedColor = Color(0xFF000000 | rgb);
    } else {
      _seedColor = AppConfiguration.defaultSeedColor;
      invalidValue = true;
    }

    if (invalidValue) {
      _error =
          'An invalid remote setting was replaced with its app default.';
    }
  }

  @override
  void dispose() {
    _disposed = true;

    final subscription = _subscription;

    if (subscription != null) {
      unawaited(subscription.cancel());
    }

    super.dispose();
  }
}
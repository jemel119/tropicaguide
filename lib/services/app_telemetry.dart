import 'dart:async';
import 'dart:ui' as ui;

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

enum TelemetryOperation {
  tripCreation,
  recommendationLoad,
  recommendationApply,
}

abstract class AppTelemetry {
  Future<void> initialize();

  Future<void> tripCreated();

  Future<void> recommendationViewed();

  Future<void> recommendationApplied({
    required String method,
  });

  Future<void> recordFailure({
    required TelemetryOperation operation,
    required Object error,
    required StackTrace stackTrace,
  });
}

class FirebaseAppTelemetry implements AppTelemetry {
  FirebaseAppTelemetry({
    required FirebaseAnalytics analytics,
    required FirebaseCrashlytics crashlytics,
  }) : _analytics = analytics,
       _crashlytics = crashlytics;

  final FirebaseAnalytics _analytics;
  final FirebaseCrashlytics _crashlytics;

  Future<void>? _initialization;
  bool _handlersInstalled = false;

  @override
  Future<void> initialize() {
    return _initialization ??= _initialize();
  }

  Future<void> _initialize() async {
    try {
      await _analytics.setAnalyticsCollectionEnabled(true);
    } catch (_) {
      // Analytics availability must not prevent app startup.
    }

    try {
      await _crashlytics.setCrashlyticsCollectionEnabled(true);
      await _crashlytics.setCustomKey('app_name', 'TropicaGuide');

      _installErrorHandlers();
    } catch (_) {
      // Crash reporting availability must not prevent app startup.
    }
  }

  void _installErrorHandlers() {
    if (_handlersInstalled) {
      return;
    }

    _handlersInstalled = true;

    final previousFlutterHandler = FlutterError.onError;
    final previousPlatformHandler = ui.PlatformDispatcher.instance.onError;

    FlutterError.onError = (details) {
      if (previousFlutterHandler != null) {
        previousFlutterHandler(details);
      } else {
        FlutterError.presentError(details);
      }

      unawaited(
        _recordError(
          operation: 'flutter_framework',
          error: details.exception,
          stackTrace: details.stack ?? StackTrace.current,
          fatal: true,
        ),
      );
    };

    ui.PlatformDispatcher.instance.onError = (error, stackTrace) {
      unawaited(
        _recordError(
          operation: 'unhandled_async',
          error: error,
          stackTrace: stackTrace,
          fatal: true,
        ),
      );

      return previousPlatformHandler?.call(error, stackTrace) ?? true;
    };
  }

  Future<void> _logEvent(
    String name, {
    Map<String, Object>? parameters,
  }) async {
    try {
      await _analytics.logEvent(
        name: name,
        parameters: parameters,
      );
    } catch (_) {
      // Measurement failures must not change a successful user action.
    }
  }

  @override
  Future<void> tripCreated() {
    return _logEvent('trip_created');
  }

  @override
  Future<void> recommendationViewed() {
    return _logEvent('recommendation_viewed');
  }

  @override
  Future<void> recommendationApplied({
    required String method,
  }) async {
    if (!const {'fixed', 'greedy', 'beam'}.contains(method)) {
      return;
    }

    await _logEvent(
      'recommendation_applied',
      parameters: {
        'planner_method': method,
      },
    );
  }

  Future<void> _recordError({
    required String operation,
    required Object error,
    required StackTrace stackTrace,
    required bool fatal,
  }) async {
    try {
      // Keep exception messages and user-entered values out of reports.
      final sanitizedError = StateError(
        'TropicaGuide $operation failed (${error.runtimeType}).',
      );

      await _crashlytics.recordError(
        sanitizedError,
        stackTrace,
        reason: operation,
        fatal: fatal,
      );
    } catch (_) {
      // Reporting failures must not cause another unhandled exception.
    }
  }

  @override
  Future<void> recordFailure({
    required TelemetryOperation operation,
    required Object error,
    required StackTrace stackTrace,
  }) {
    return _recordError(
      operation: operation.name,
      error: error,
      stackTrace: stackTrace,
      fatal: false,
    );
  }
}
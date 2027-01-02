import 'dart:developer';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';

/// App-wide [BlocObserver] that logs state transitions and records bloc errors
/// into an optional local [DiagnosticLogStore].
class AppBlocObserver extends BlocObserver {
  const AppBlocObserver({this.logStore});

  final DiagnosticLogStore? logStore;

  @override
  void onChange(BlocBase<dynamic> bloc, Change<dynamic> change) {
    super.onChange(bloc, change);
    log('onChange(${bloc.runtimeType}, $change)');
  }

  @override
  void onError(BlocBase<dynamic> bloc, Object error, StackTrace stackTrace) {
    super.onError(bloc, error, stackTrace);
    log('onError(${bloc.runtimeType}, $error, $stackTrace)');
    logStore?.record(
      category: DiagnosticCategory.bloc,
      code: '${bloc.runtimeType}:${error.runtimeType}',
      summary: '$error',
      stackPreview: '$stackTrace',
    );
  }
}

/// Installs global Flutter, platform dispatcher, and bloc error hooks backed by
/// [logStore].
void installDiagnosticErrorHandlers(DiagnosticLogStore logStore) {
  FlutterError.onError = (details) {
    log(details.exceptionAsString(), stackTrace: details.stack);
    logStore.record(
      category: DiagnosticCategory.app,
      code: 'flutter_error:${details.exception.runtimeType}',
      summary: details.exceptionAsString(),
      stackPreview: details.stack?.toString(),
    );
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    log('PlatformDispatcher error: $error', stackTrace: stack);
    logStore.record(
      category: DiagnosticCategory.app,
      code: 'platform_error:${error.runtimeType}',
      summary: '$error',
      stackPreview: '$stack',
    );
    return false;
  };
  Bloc.observer = AppBlocObserver(logStore: logStore);
}

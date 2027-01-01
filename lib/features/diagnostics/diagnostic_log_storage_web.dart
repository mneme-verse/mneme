// coverage:ignore-file
import 'dart:js_interop';

import 'package:mneme/features/diagnostics/diagnostic_log_storage_types.dart';

@JS('window.localStorage.getItem')
external JSString? _localStorageGetItem(JSString key);

@JS('window.localStorage.setItem')
external void _localStorageSetItem(JSString key, JSString value);

@JS('window.localStorage.removeItem')
external void _localStorageRemoveItem(JSString key);

/// Browser [DiagnosticLogStorage] backed by `localStorage` with an in-memory
/// fallback when storage is unavailable or blocked.
///
/// Uses `dart:js_interop` directly to match the repository's web interop
/// convention and stay compatible without an extra direct `web` dependency.
class PlatformDiagnosticLogStorage implements DiagnosticLogStorage {
  /// Browser `localStorage` key for diagnostic events.
  static const String storageKey = 'mneme_diagnostics_log_v1';

  String? _memoryFallback;

  @override
  Future<String?> read() async {
    try {
      final value = _localStorageGetItem(storageKey.toJS)?.toDart;
      return value ?? _memoryFallback;
    } on Object {
      return _memoryFallback;
    }
  }

  @override
  Future<void> write(String contents) async {
    try {
      _localStorageSetItem(storageKey.toJS, contents.toJS);
      _memoryFallback = null;
    } on Object {
      _memoryFallback = contents;
    }
  }

  @override
  Future<void> clear() async {
    _memoryFallback = null;
    try {
      _localStorageRemoveItem(storageKey.toJS);
    } on Object {
      // Storage may be unavailable in restricted browsing modes.
    }
  }
}

/// Creates the default platform [DiagnosticLogStorage] implementation.
DiagnosticLogStorage createDiagnosticLogStorage() =>
    PlatformDiagnosticLogStorage();

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/web_session_bridge.dart';
import 'package:mneme/app/web_session_state.dart';

/// Coordinates tab-scoped session state persistence, route restoration, and
/// auto-updater busy locks across the widget tree.
class WebSessionController {
  WebSessionController({WebSessionBridge? bridge})
    : _bridge = bridge ?? createPlatformWebSessionBridge() {
    if (_bridge.isEnabled) {
      _pendingRestore = WebSessionState.tryDecode(_bridge.read());
      if (_pendingRestore != null) {
        _state = _pendingRestore!;
      }
      _bridge.setBeforeReloadHandler(flush);
    }
  }

  final WebSessionBridge _bridge;
  final List<_RouteEntry> _routes = <_RouteEntry>[];
  final Set<String> _busyReasons = <String>{};
  final Set<VoidCallback> _flushCallbacks = <VoidCallback>{};
  WebSessionState _state = const WebSessionState();
  WebSessionState? _pendingRestore;
  bool _restoring = false;
  bool _disposed = false;

  /// True when running with an active browser session bridge.
  bool get isEnabled => _bridge.isEnabled;

  /// True while at least one busy reason holds a reload lock.
  bool get isBusy => _busyReasons.isNotEmpty;

  /// Current in-memory session snapshot.
  WebSessionState get state => _state;

  /// Returns the decoded snapshot pending restoration, or `null`.
  WebSessionState? peekPendingRestore() => _pendingRestore;

  /// Suppresses writes while routes and home state are being replayed.
  void beginRestore() {
    _restoring = true;
    _pendingRestore = null;
  }

  /// Re-enables writes and persists the reconciled snapshot.
  void finishRestore() {
    _restoring = false;
    _persist();
  }

  /// Updates the persisted home state using [transform].
  void updateHome(
    HomeSessionState Function(HomeSessionState current) transform,
  ) {
    final nextHome = transform(_state.home);
    if (nextHome == _state.home) return;
    _state = _state.copyWith(home: nextHome);
    _persist();
  }

  /// Registers a pushed route and returns an opaque token for updates/removal.
  Object registerRoute(SavedRouteState route) {
    final entry = _RouteEntry(route);
    _routes.add(entry);
    _syncRoutes();
    return entry;
  }

  /// Replaces the saved state for an already registered route [token].
  void updateRoute(Object token, SavedRouteState route) {
    final idx = _routes.indexWhere((e) => identical(e, token));
    if (idx == -1) return;
    if (_routes[idx].state == route) return;
    _routes[idx].state = route;
    _syncRoutes();
  }

  /// Unregisters a previously registered route [token] on dispose.
  void unregisterRoute(Object token) {
    final before = _routes.length;
    _routes.removeWhere((e) => identical(e, token));
    if (_routes.length != before) {
      _syncRoutes();
    }
  }

  /// Registers a synchronous callback invoked before reload or navigation.
  void registerFlushCallback(VoidCallback callback) {
    _flushCallbacks.add(callback);
  }

  /// Unregisters a previously registered flush callback.
  void unregisterFlushCallback(VoidCallback callback) {
    _flushCallbacks.remove(callback);
  }

  /// Runs all flush callbacks and synchronously writes the snapshot.
  void flush() {
    if (_disposed || !_bridge.isEnabled || _restoring) return;
    for (final callback in List<VoidCallback>.of(_flushCallbacks)) {
      callback();
    }
    _persistNow();
  }

  /// Acquires or releases a named busy lock preventing automatic reload.
  void setBusy(String reason, {required bool busy}) {
    if (_disposed) return;
    final wasBusy = _busyReasons.isNotEmpty;
    if (busy) {
      _busyReasons.add(reason);
    } else {
      _busyReasons.remove(reason);
    }
    final nowBusy = _busyReasons.isNotEmpty;
    if (wasBusy != nowBusy && _bridge.isEnabled) {
      _bridge.setBusy(busy: nowBusy);
    }
  }

  /// Clears callbacks and releases the bridge reload handler.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _flushCallbacks.clear();
    if (_bridge.isEnabled) {
      _bridge.setBeforeReloadHandler(null);
      if (_busyReasons.isNotEmpty) {
        _busyReasons.clear();
        _bridge.setBusy(busy: false);
      }
    }
  }

  void _syncRoutes() {
    if (_pendingRestore != null) return;
    _state = _state.copyWith(
      routes: [for (final entry in _routes) entry.state],
    );
    _persist();
  }

  void _persist() {
    if (_disposed || !_bridge.isEnabled || _restoring) return;
    _persistNow();
  }

  void _persistNow() {
    _bridge.write(_state.encode());
  }
}

class _RouteEntry {
  _RouteEntry(this.state);

  SavedRouteState state;
}

/// Reads the optional [WebSessionController] from [context].
WebSessionController? maybeReadWebSession(BuildContext context) {
  try {
    return context.read<WebSessionController>();
  } on ProviderNotFoundException {
    return null;
  }
}

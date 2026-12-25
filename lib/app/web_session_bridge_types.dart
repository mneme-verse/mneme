/// `sessionStorage` key holding the tab-scoped Mneme web session snapshot.
const String webSessionStorageKey = 'mneme.web_session_state.v1';

/// Platform abstraction connecting `WebSessionController` to browser
/// `sessionStorage` and `window.MnemeWebUpdater`.
abstract class WebSessionBridge {
  /// Whether this platform persists tab session state across reloads.
  bool get isEnabled;

  /// Reads the serialized session JSON, or `null` when absent/unavailable.
  String? read();

  /// Writes the serialized session JSON.
  void write(String json);

  /// Updates the auto-updater busy flag so reloads defer during active work.
  void setBusy({required bool busy});

  /// Registers a synchronous flush callback run right before reload/pagehide.
  void setBeforeReloadHandler(void Function()? handler);
}

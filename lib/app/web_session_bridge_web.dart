// coverage:ignore-file
import 'dart:js_interop';

import 'package:mneme/app/web_session_bridge_types.dart';

@JS('window.sessionStorage.getItem')
external JSString? _jsGetSessionItem(JSString key);

@JS('window.sessionStorage.setItem')
external void _jsSetSessionItem(JSString key, JSString value);

@JS('MnemeWebUpdater.setBusy')
external void _jsSetUpdaterBusy(JSBoolean busy);

@JS('MnemeWebUpdater.setBeforeReloadHandler')
external void _jsSetBeforeReloadHandler(JSFunction? handler);

/// Browser bridge backed by `window.sessionStorage` and `MnemeWebUpdater`.
class BrowserWebSessionBridge implements WebSessionBridge {
  const BrowserWebSessionBridge();

  @override
  bool get isEnabled => true;

  @override
  String? read() {
    try {
      return _jsGetSessionItem(webSessionStorageKey.toJS)?.toDart;
    } on Object catch (_) {
      return null;
    }
  }

  @override
  void write(String json) {
    try {
      _jsSetSessionItem(webSessionStorageKey.toJS, json.toJS);
    } on Object catch (_) {
      // Ignore quota or restricted privacy mode storage failures.
    }
  }

  @override
  void setBusy({required bool busy}) {
    try {
      _jsSetUpdaterBusy(busy.toJS);
    } on Object catch (_) {
      // Ignore when updater script is not loaded.
    }
  }

  @override
  void setBeforeReloadHandler(void Function()? handler) {
    try {
      _jsSetBeforeReloadHandler(handler?.toJS);
    } on Object catch (_) {
      // Ignore when updater script is not loaded.
    }
  }
}

WebSessionBridge createPlatformWebSessionBridge() =>
    const BrowserWebSessionBridge();

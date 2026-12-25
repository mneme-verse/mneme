import 'package:mneme/app/web_session_bridge_types.dart';

/// No-op bridge used on non-web platforms where reloads do not occur.
class NoopWebSessionBridge implements WebSessionBridge {
  const NoopWebSessionBridge();

  @override
  bool get isEnabled => false;

  @override
  String? read() => null;

  @override
  void write(String json) {}

  @override
  void setBusy({required bool busy}) {}

  @override
  void setBeforeReloadHandler(void Function()? handler) {}
}

WebSessionBridge createPlatformWebSessionBridge() =>
    const NoopWebSessionBridge();

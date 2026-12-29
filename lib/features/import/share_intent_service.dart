import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// Payload received from Android `ACTION_SEND` or `ACTION_VIEW` intents.
sealed class IncomingShare {
  const IncomingShare();
}

/// Shared plain text or URL received from another app.
class SharedText extends IncomingShare {
  const SharedText({required this.text, this.subject});

  final String text;
  final String? subject;
}

/// Shared `.txt` or `.md` file received from another app.
class SharedFile extends IncomingShare {
  const SharedFile({required this.fileName, required this.bytes});

  final String fileName;
  final Uint8List bytes;
}

/// Receives incoming Android share/open intents via
/// `MethodChannel('io.github.mneme_verse.mneme/import')`.
///
/// Safe no-op on Web, Linux, and widget tests without a platform handler.
class ShareIntentService {
  ShareIntentService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName) {
    if (!kIsWeb) {
      _channel.setMethodCallHandler(_handleMethodCall);
    }
  }

  static const _channelName = 'io.github.mneme_verse.mneme/import';

  final MethodChannel _channel;
  final StreamController<IncomingShare> _controller =
      StreamController<IncomingShare>.broadcast();

  /// Stream of share payloads delivered while the app is already running.
  Stream<IncomingShare> get shares => _controller.stream;

  /// Consumes any share payload that launched the app cold.
  Future<IncomingShare?> consumeInitialShare() async {
    if (kIsWeb) return null;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getInitialShare',
      );
      return _parsePayload(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> _handleMethodCall(MethodCall call) async {
    if (call.method != 'onShareReceived') return;
    final raw = call.arguments;
    if (raw is Map<Object?, Object?>) {
      final parsed = _parsePayload(raw);
      if (parsed != null && !_controller.isClosed) {
        _controller.add(parsed);
      }
    }
  }

  IncomingShare? _parsePayload(Map<Object?, Object?>? raw) {
    if (raw == null) return null;
    final kind = raw['kind'] as String?;
    if (kind == 'text') {
      final text = raw['text'] as String?;
      if (text == null || text.trim().isEmpty) return null;
      return SharedText(text: text, subject: raw['subject'] as String?);
    }
    if (kind == 'file') {
      final name = raw['name'] as String?;
      final bytes = raw['bytes'] as Uint8List?;
      if (name == null || bytes == null) return null;
      return SharedFile(fileName: name, bytes: bytes);
    }
    return null;
  }

  void dispose() {
    if (!kIsWeb) {
      _channel.setMethodCallHandler(null);
    }
    unawaited(_controller.close());
  }
}

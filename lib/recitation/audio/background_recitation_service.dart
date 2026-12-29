import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps live recitation audio capture and speech recognition alive when
/// the screen dims, locks, or the user switches apps.
///
/// On Android, backs the take with a `microphone` foreground service and a
/// partial CPU wake lock so the OS does not silence the microphone or
/// suspend transcription workers when the screen turns off. On other
/// platforms (web, desktop, tests) calls are safe no-ops.
abstract class BackgroundRecitationService {
  /// Starts the background recitation session. Idempotent.
  Future<void> start({required String title, required String text});

  /// Stops the background recitation session. Idempotent.
  Future<void> stop();
}

/// [BackgroundRecitationService] backed by Android's
/// `RecitationForegroundService` over a [MethodChannel].
// coverage:ignore-start
class PlatformBackgroundRecitationService
    implements BackgroundRecitationService {
  /// Creates the platform-channel-backed recitation service.
  const PlatformBackgroundRecitationService();

  static const _channel = MethodChannel(
    'io.github.mneme_verse.mneme/recitation_service',
  );

  bool get _isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<void> start({required String title, required String text}) async {
    if (!_isSupported) return;
    await _invoke('start', {'title': title, 'text': text});
  }

  @override
  Future<void> stop() async {
    if (!_isSupported) return;
    await _invoke('stop');
  }

  Future<void> _invoke(String method, [Map<String, Object>? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException catch (_) {
      // Tests or targets without the Android plugin implementation.
    } on PlatformException catch (_) {
      // Best-effort: never fail recitation because the OS rejected FGS.
      // ignore: avoid_catching_errors -- pure Dart tests may lack a Flutter binding.
    } on FlutterError catch (_) {
      // Pure Dart tests without an initialized Flutter binding.
    }
  }
}
// coverage:ignore-end

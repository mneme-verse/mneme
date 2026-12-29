import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps long resource downloads alive when the user switches apps.
///
/// On Android, backs the download session with a `dataSync` foreground
/// service so the OS does not freeze the process or close active TCP
/// sockets when the activity moves to the background. On other platforms
/// (web, desktop, tests) calls are safe no-ops.
abstract class BackgroundDownloadService {
  /// Starts the background download session. Idempotent.
  Future<void> start({
    required String title,
    required String text,
    int receivedBytes = 0,
    int totalBytes = 0,
  });

  /// Updates the ongoing progress notification while the session is active.
  Future<void> updateProgress({
    required String title,
    required String text,
    required int receivedBytes,
    required int totalBytes,
  });

  /// Stops the background download session. Idempotent.
  Future<void> stop();
}

/// [BackgroundDownloadService] backed by Android's `DownloadForegroundService`
/// over a [MethodChannel].
// coverage:ignore-start
class PlatformBackgroundDownloadService implements BackgroundDownloadService {
  /// Creates the platform-channel-backed download service for [owner].
  const PlatformBackgroundDownloadService({this.owner = 'default'});

  /// Logical owner sharing the single Android foreground download service.
  final String owner;

  static const _channel = MethodChannel(
    'io.github.mneme_verse.mneme/download_service',
  );
  static final Set<String> _activeOwners = <String>{};

  bool get _isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<void> start({
    required String title,
    required String text,
    int receivedBytes = 0,
    int totalBytes = 0,
  }) async {
    if (!_isSupported) return;
    _activeOwners.add(owner);
    final method = _activeOwners.length == 1 ? 'start' : 'update';
    await _invoke(method, {
      'title': title,
      'text': text,
      'receivedBytes': receivedBytes,
      'totalBytes': totalBytes,
    });
  }

  @override
  Future<void> updateProgress({
    required String title,
    required String text,
    required int receivedBytes,
    required int totalBytes,
  }) async {
    if (!_isSupported || !_activeOwners.contains(owner)) return;
    await _invoke('update', {
      'title': title,
      'text': text,
      'receivedBytes': receivedBytes,
      'totalBytes': totalBytes,
    });
  }

  @override
  Future<void> stop() async {
    if (!_isSupported) return;
    _activeOwners.remove(owner);
    if (_activeOwners.isEmpty) {
      await _invoke('stop');
    }
  }

  Future<void> _invoke(String method, [Map<String, Object>? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException catch (_) {
      // Tests or targets without the Android plugin implementation.
    } on PlatformException catch (_) {
      // Best-effort: never fail a download because the OS rejected FGS.
      // ignore: avoid_catching_errors -- pure Dart tests may lack a Flutter binding.
    } on FlutterError catch (_) {
      // Pure Dart tests without an initialized Flutter binding.
    }
  }
}
// coverage:ignore-end

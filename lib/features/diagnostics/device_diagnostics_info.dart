import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mneme/resources/app_settings_launcher.dart';

/// Non-identifying device metadata included in user-previewed diagnostic
/// reports.
@immutable
class DeviceDiagnosticsInfo {
  /// Creates device metadata for diagnostics.
  const DeviceDiagnosticsInfo({
    required this.appVersion,
    required this.platform,
    required this.osVersion,
    required this.deviceModel,
    required this.timeZoneId,
    this.supportedAbis = const <String>[],
  });

  /// Application version string (e.g. `0.1.0+1`).
  final String appVersion;

  /// Platform label (e.g. `android`, `web`, `linux`).
  final String platform;

  /// OS version string reported by the platform, or `'unknown'`.
  final String osVersion;

  /// Device model label reported by the platform, or `'unknown'`.
  final String deviceModel;

  /// CPU ABIs reported by Android, empty on other platforms.
  final List<String> supportedAbis;

  /// Device time zone identifier (e.g. `Europe/Helsinki`).
  final String timeZoneId;
}

/// Reads device diagnostic metadata via [defaultAppSettingsChannel] on Android
/// and falls back gracefully on errors or other platforms.
Future<DeviceDiagnosticsInfo> loadDeviceDiagnosticsInfo({
  String appVersion = '0.1.0+1',
  MethodChannel? channel,
  bool isWeb = kIsWeb,
  TargetPlatform? platform,
}) async {
  final resolvedPlatform = platform ?? defaultTargetPlatform;
  final fallback = DeviceDiagnosticsInfo(
    appVersion: appVersion,
    platform: isWeb ? 'web' : resolvedPlatform.name,
    osVersion: 'unknown',
    deviceModel: 'unknown',
    timeZoneId: DateTime.now().timeZoneName,
  );
  if (isWeb || resolvedPlatform != TargetPlatform.android) {
    return fallback;
  }

  final target = channel ?? defaultAppSettingsChannel;
  try {
    final raw = await target.invokeMethod<Map<Object?, Object?>>(
      'getDeviceDiagnosticsInfo',
    );
    if (raw == null) return fallback;
    final osVersion = _nonEmptyString(raw['osVersion']) ?? fallback.osVersion;
    final deviceModel =
        _nonEmptyString(raw['deviceModel']) ?? fallback.deviceModel;
    final timeZoneId =
        _nonEmptyString(raw['timeZoneId']) ?? fallback.timeZoneId;
    final rawAbis = raw['supportedAbis'];
    final supportedAbis = rawAbis is List
        ? rawAbis
              .whereType<String>()
              .map((abi) => abi.trim())
              .where((abi) => abi.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    return DeviceDiagnosticsInfo(
      appVersion: appVersion,
      platform: 'android',
      osVersion: osVersion,
      deviceModel: deviceModel,
      supportedAbis: supportedAbis,
      timeZoneId: timeZoneId,
    );
  } on PlatformException {
    return fallback;
  } on MissingPluginException {
    return fallback;
  }
}

String? _nonEmptyString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

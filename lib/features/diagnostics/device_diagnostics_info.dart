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

const String _envAppVersion = String.fromEnvironment('MNEME_APP_VERSION');
const String _envGitCommit = String.fromEnvironment('MNEME_GIT_COMMIT');

/// Fallback application version when neither platform metadata nor
/// `MNEME_APP_VERSION` is supplied.
const String defaultFallbackAppVersion = '0.1.0+1';

/// Formats [version] with a short git commit suffix when [gitCommit] is
/// provided and not already present in the version string.
String formatAppVersionWithCommit({
  String? version,
  String? gitCommit,
  String fallbackVersion = defaultFallbackAppVersion,
}) {
  final base = _nonEmptyString(version) ?? fallbackVersion;
  final rawCommit = _nonEmptyString(gitCommit);
  if (rawCommit == null) return base;
  final shortCommit = rawCommit.length > 7
      ? rawCommit.substring(0, 7)
      : rawCommit;
  if (base.toLowerCase().contains(shortCommit.toLowerCase())) {
    return base;
  }
  return '$base ($shortCommit)';
}

/// Resolves the default application version label from compile-time defines
/// (`MNEME_APP_VERSION`, `MNEME_GIT_COMMIT`) or explicit overrides.
String resolveDefaultAppVersion({
  String? appVersion,
  String? gitCommit,
}) {
  return formatAppVersionWithCommit(
    version: appVersion ?? _envAppVersion,
    gitCommit: gitCommit ?? _envGitCommit,
  );
}

/// Reads device diagnostic metadata via [defaultAppSettingsChannel] on Android
/// and falls back gracefully on errors or other platforms.
Future<DeviceDiagnosticsInfo> loadDeviceDiagnosticsInfo({
  String? appVersion,
  String? gitCommit,
  MethodChannel? channel,
  bool isWeb = kIsWeb,
  TargetPlatform? platform,
}) async {
  final resolvedPlatform = platform ?? defaultTargetPlatform;
  final effectiveCommit = gitCommit ?? _envGitCommit;
  final fallback = DeviceDiagnosticsInfo(
    appVersion: formatAppVersionWithCommit(
      version: appVersion ?? _envAppVersion,
      gitCommit: effectiveCommit,
    ),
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
    final resolvedVersion = formatAppVersionWithCommit(
      version:
          appVersion ?? _nonEmptyString(raw['appVersion']) ?? _envAppVersion,
      gitCommit: effectiveCommit,
    );
    final osVersion = _parseOsVersion(raw) ?? fallback.osVersion;
    final deviceModel = _parseDeviceModel(raw) ?? fallback.deviceModel;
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
      appVersion: resolvedVersion,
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

String? _parseOsVersion(Map<Object?, Object?> raw) {
  final direct = _nonEmptyString(raw['osVersion']);
  if (direct != null) return direct;
  final release = _nonEmptyString(raw['androidVersion']);
  final sdkRaw = raw['sdkInt'];
  final sdkInt = sdkRaw is int && sdkRaw > 0 ? sdkRaw : null;
  if (release != null && sdkInt != null) {
    return 'Android $release (API $sdkInt)';
  }
  if (release != null) return 'Android $release';
  if (sdkInt != null) return 'Android (API $sdkInt)';
  return null;
}

String? _parseDeviceModel(Map<Object?, Object?> raw) {
  final direct = _nonEmptyString(raw['deviceModel']);
  if (direct != null) return direct;
  final vendor =
      _nonEmptyString(raw['manufacturer']) ?? _nonEmptyString(raw['brand']);
  final model = _nonEmptyString(raw['model']);
  if (vendor == null && model == null) return null;
  if (vendor == null) return model;
  if (model == null) return vendor;
  if (model.toLowerCase().startsWith(vendor.toLowerCase())) return model;
  return '$vendor $model';
}

String? _nonEmptyString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

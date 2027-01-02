import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/diagnostics/device_diagnostics_info.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test/diagnostics_device_info');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('returns parsed device diagnostics metadata on Android', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getDeviceDiagnosticsInfo');
          return <Object?, Object?>{
            'osVersion': ' Android 14 (API 34) ',
            'deviceModel': 'Pixel 8',
            'supportedAbis': <Object?>['arm64-v8a', '  ', 123, 'armeabi-v7a'],
            'timeZoneId': 'Europe/Helsinki',
          };
        });

    final info = await loadDeviceDiagnosticsInfo(
      appVersion: '1.2.3+4',
      channel: channel,
      isWeb: false,
      platform: TargetPlatform.android,
    );

    expect(info.appVersion, '1.2.3+4');
    expect(info.platform, 'android');
    expect(info.osVersion, 'Android 14 (API 34)');
    expect(info.deviceModel, 'Pixel 8');
    expect(info.supportedAbis, ['arm64-v8a', 'armeabi-v7a']);
    expect(info.timeZoneId, 'Europe/Helsinki');
  });

  test(
    'falls back gracefully for null, missing, and invalid Android fields',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => null);

      final nullInfo = await loadDeviceDiagnosticsInfo(
        channel: channel,
        isWeb: false,
        platform: TargetPlatform.android,
      );
      expect(nullInfo.osVersion, 'unknown');
      expect(nullInfo.deviceModel, 'unknown');
      expect(nullInfo.supportedAbis, isEmpty);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            return <Object?, Object?>{
              'osVersion': '   ',
              'deviceModel': 42,
              'supportedAbis': 'not-a-list',
              'timeZoneId': null,
            };
          });

      final malformedInfo = await loadDeviceDiagnosticsInfo(
        channel: channel,
        isWeb: false,
        platform: TargetPlatform.android,
      );
      expect(malformedInfo.osVersion, 'unknown');
      expect(malformedInfo.deviceModel, 'unknown');
      expect(malformedInfo.supportedAbis, isEmpty);
      expect(malformedInfo.timeZoneId, isNotEmpty);
    },
  );

  test('falls back on PlatformException and MissingPluginException', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(code: 'ERR'),
        );

    final platformErr = await loadDeviceDiagnosticsInfo(
      channel: channel,
      isWeb: false,
      platform: TargetPlatform.android,
    );
    expect(platformErr.platform, 'android');
    expect(platformErr.osVersion, 'unknown');

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (_) async => throw MissingPluginException('missing'),
        );

    final missingPlugin = await loadDeviceDiagnosticsInfo(
      channel: channel,
      isWeb: false,
      platform: TargetPlatform.android,
    );
    expect(missingPlugin.platform, 'android');
    expect(missingPlugin.deviceModel, 'unknown');
  });

  test('skips method channel on web and non-Android platforms', () async {
    var invoked = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
          invoked = true;
          return <Object?, Object?>{};
        });

    final webInfo = await loadDeviceDiagnosticsInfo(
      channel: channel,
      isWeb: true,
      platform: TargetPlatform.android,
    );
    expect(webInfo.platform, 'web');
    expect(invoked, isFalse);

    final linuxInfo = await loadDeviceDiagnosticsInfo(
      channel: channel,
      isWeb: false,
      platform: TargetPlatform.linux,
    );
    expect(linuxInfo.platform, 'linux');
    expect(invoked, isFalse);

    final defaultInfo = await loadDeviceDiagnosticsInfo(isWeb: false);
    expect(defaultInfo.platform, isNotEmpty);
  });

  test('formats app version with short commit without duplicating', () {
    expect(formatAppVersionWithCommit(), defaultFallbackAppVersion);
    expect(
      formatAppVersionWithCommit(version: '   ', gitCommit: '   '),
      defaultFallbackAppVersion,
    );
    expect(
      formatAppVersionWithCommit(
        version: '0.1.0+42',
        gitCommit: 'abcdef1234567890',
      ),
      '0.1.0+42 (abcdef1)',
    );
    expect(
      formatAppVersionWithCommit(
        version: '0.0.0-dev.ABCDEF1+42',
        gitCommit: 'abcdef1234567890',
      ),
      '0.0.0-dev.ABCDEF1+42',
    );
    expect(
      formatAppVersionWithCommit(
        version: '1.0.0+10',
        gitCommit: 'abc12',
      ),
      '1.0.0+10 (abc12)',
    );
    expect(
      resolveDefaultAppVersion(
        appVersion: '2.0.0+5',
        gitCommit: '1234567890',
      ),
      '2.0.0+5 (1234567)',
    );
  });

  test(
    'parses appVersion and legacy MainActivity Android metadata keys',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            return <Object?, Object?>{
              'appVersion': '0.1.0+123',
              'manufacturer': 'Google',
              'brand': 'google',
              'model': 'Pixel 9a',
              'androidVersion': '15',
              'sdkInt': 35,
              'supportedAbis': <Object?>['arm64-v8a'],
              'timeZoneId': 'Europe/Helsinki',
            };
          });

      final pixel = await loadDeviceDiagnosticsInfo(
        gitCommit: '782f2970d1b695',
        channel: channel,
        isWeb: false,
        platform: TargetPlatform.android,
      );
      expect(pixel.appVersion, '0.1.0+123 (782f297)');
      expect(pixel.osVersion, 'Android 15 (API 35)');
      expect(pixel.deviceModel, 'Google Pixel 9a');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            return <Object?, Object?>{
              'manufacturer': 'Google',
              'model': 'Google Pixel 9a',
              'androidVersion': '15',
              'sdkInt': 0,
            };
          });

      final prefixed = await loadDeviceDiagnosticsInfo(
        channel: channel,
        isWeb: false,
        platform: TargetPlatform.android,
      );
      expect(prefixed.deviceModel, 'Google Pixel 9a');
      expect(prefixed.osVersion, 'Android 15');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            return <Object?, Object?>{
              'brand': 'google',
              'sdkInt': 35,
            };
          });

      final brandOnly = await loadDeviceDiagnosticsInfo(
        channel: channel,
        isWeb: false,
        platform: TargetPlatform.android,
      );
      expect(brandOnly.deviceModel, 'google');
      expect(brandOnly.osVersion, 'Android (API 35)');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            return <Object?, Object?>{
              'model': 'Pixel 9a',
            };
          });

      final modelOnly = await loadDeviceDiagnosticsInfo(
        channel: channel,
        isWeb: false,
        platform: TargetPlatform.android,
      );
      expect(modelOnly.deviceModel, 'Pixel 9a');
      expect(modelOnly.osVersion, 'unknown');
    },
  );
}

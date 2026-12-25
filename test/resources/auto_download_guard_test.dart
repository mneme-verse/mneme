import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('defaultNetworkTypeChecker', () {
    const channel = MethodChannel('dev.fluttercommunity.plus/connectivity');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'maps wifi, ethernet, mobile, none, empty, other, and errors',
      () async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              ..setMockMethodCallHandler(channel, (_) async => ['wifi']);
        expect(
          await defaultNetworkTypeChecker(),
          NetworkConnectionType.unmetered,
        );

        messenger.setMockMethodCallHandler(channel, (_) async => ['ethernet']);
        expect(
          await defaultNetworkTypeChecker(),
          NetworkConnectionType.unmetered,
        );

        messenger.setMockMethodCallHandler(channel, (_) async => ['mobile']);
        expect(
          await defaultNetworkTypeChecker(),
          NetworkConnectionType.cellular,
        );

        messenger.setMockMethodCallHandler(channel, (_) async => ['none']);
        expect(
          await defaultNetworkTypeChecker(),
          NetworkConnectionType.offline,
        );

        messenger.setMockMethodCallHandler(channel, (_) async => <String>[]);
        expect(
          await defaultNetworkTypeChecker(),
          NetworkConnectionType.offline,
        );

        messenger.setMockMethodCallHandler(channel, (_) async => ['vpn']);
        expect(
          await defaultNetworkTypeChecker(),
          NetworkConnectionType.unmetered,
        );

        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(code: 'ERR'),
        );
        expect(
          await defaultNetworkTypeChecker(),
          NetworkConnectionType.unknown,
        );
      },
    );
  });

  group('defaultAutoDownloadPolicy', () {
    test('returns wifiOnly on mobile and always on desktop/web', () {
      expect(
        defaultAutoDownloadPolicy(
          isWeb: false,
          platform: TargetPlatform.android,
        ),
        AutoDownloadPolicy.wifiOnly,
      );
      expect(
        defaultAutoDownloadPolicy(isWeb: false, platform: TargetPlatform.iOS),
        AutoDownloadPolicy.wifiOnly,
      );
      expect(
        defaultAutoDownloadPolicy(isWeb: false, platform: TargetPlatform.linux),
        AutoDownloadPolicy.always,
      );
      expect(
        defaultAutoDownloadPolicy(isWeb: false, platform: TargetPlatform.macOS),
        AutoDownloadPolicy.always,
      );
      expect(
        defaultAutoDownloadPolicy(
          isWeb: false,
          platform: TargetPlatform.windows,
        ),
        AutoDownloadPolicy.always,
      );
      expect(
        defaultAutoDownloadPolicy(
          isWeb: true,
          platform: TargetPlatform.android,
        ),
        AutoDownloadPolicy.always,
      );
    });
  });

  group('AutoDownloadGuard', () {
    test('enforces policy x network matrix', () async {
      final prefs = AppPreferencesCubit(
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      addTearDown(prefs.close);
      await prefs.load();

      var network = NetworkConnectionType.unmetered;
      final guard = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => network,
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );

      // Default mobile policy is wifiOnly.
      expect(await guard.checkPermission(), AutoDownloadCheckResult.allowed);
      network = NetworkConnectionType.cellular;
      expect(
        await guard.checkPermission(),
        AutoDownloadCheckResult.blockedCellular,
      );
      network = NetworkConnectionType.offline;
      expect(await guard.checkPermission(), AutoDownloadCheckResult.offline);
      network = NetworkConnectionType.unknown;
      expect(await guard.checkPermission(), AutoDownloadCheckResult.allowed);

      // Switching to always permits cellular.
      await prefs.setAutoDownloadPolicy(AutoDownloadPolicy.always);
      network = NetworkConnectionType.cellular;
      expect(await guard.checkPermission(), AutoDownloadCheckResult.allowed);

      // Switching to off blocks even unmetered.
      await prefs.setAutoDownloadPolicy(AutoDownloadPolicy.off);
      network = NetworkConnectionType.unmetered;
      expect(await guard.checkPermission(), AutoDownloadCheckResult.blockedOff);

      // Web always allows regardless of policy or network.
      final webGuard = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => NetworkConnectionType.offline,
        isWeb: true,
      );
      expect(await webGuard.checkPermission(), AutoDownloadCheckResult.allowed);
    });

    test('tracks failed shards and single-flight speculative slot', () {
      final guard = AutoDownloadGuard(isWeb: false);
      expect(guard.isShardFailed('ru/s1'), isFalse);
      guard.markShardFailed('ru/s1');
      expect(guard.isShardFailed('ru/s1'), isTrue);
      guard.clearFailedShard('ru/s1');
      expect(guard.isShardFailed('ru/s1'), isFalse);

      expect(guard.tryAcquireSpeculativeSlot(), isTrue);
      expect(guard.isSpeculativeInFlight, isTrue);
      expect(guard.tryAcquireSpeculativeSlot(), isFalse);
      guard.releaseSpeculativeSlot();
      expect(guard.isSpeculativeInFlight, isFalse);
      expect(guard.tryAcquireSpeculativeSlot(), isTrue);
    });

    testWidgets('shows cellular SnackBar only once and Allow always switches', (
      tester,
    ) async {
      final prefs = AppPreferencesCubit(
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );
      addTearDown(prefs.close);
      await prefs.load();

      final guard = AutoDownloadGuard(
        preferences: prefs,
        checkNetwork: () async => NetworkConnectionType.cellular,
        isWeb: false,
        targetPlatform: TargetPlatform.android,
      );

      var callbackCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => guard.maybeNotifyCellularBlocked(
                  context,
                  onAllowAlways: () => callbackCount++,
                ),
                child: const Text('Trigger'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Trigger'));
      await tester.pumpAndSettle();
      expect(
        find.text('Auto-download is available on Wi-Fi only'),
        findsOneWidget,
      );
      await tester.tap(find.text('Allow always'));
      await tester.pumpAndSettle();
      expect(callbackCount, 1);
      expect(prefs.state.autoDownloadPolicy, AutoDownloadPolicy.always);
      expect(prefs.state.cellularAutoDownloadPromptShown, isTrue);

      // Second trigger does not show SnackBar again.
      await tester.tap(find.text('Trigger'));
      await tester.pumpAndSettle();
      expect(
        find.text('Auto-download is available on Wi-Fi only'),
        findsNothing,
      );
    });
  });
}

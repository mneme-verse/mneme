import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/diagnostics/audio_diagnostics_runner.dart';
import 'package:mneme/features/diagnostics/device_diagnostics_info.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/features/diagnostics/view/diagnostics_page.dart';
import 'package:mneme/recitation/audio/audio_input.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/resources/app_settings_launcher.dart';

class _MemoryStorage implements DiagnosticLogStorage {
  @override
  Future<void> clear() async {}

  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String contents) async {}
}

class _FakeAudioInput implements AudioInput {
  _FakeAudioInput();

  bool permission = true;
  final StreamController<Uint8List> controller =
      StreamController<Uint8List>.broadcast();

  int starts = 0;

  @override
  Future<bool> ensurePermission() async => permission;

  @override
  Future<Stream<Uint8List>> startPcm16() async {
    starts++;
    return controller.stream;
  }

  @override
  Future<void> stop() async {}

  @override
  void dispose() {
    unawaited(controller.close());
  }
}

class _FakeEngine implements TranscribeEngine {
  _FakeEngine({this.finalText = ''});

  final String finalText;

  @override
  void Function(String text)? onText;

  @override
  void Function(Object error)? onError;

  @override
  String get version => 'fake';

  @override
  Future<void> prepare({
    void Function(TranscribePrepareProgress progress)? onProgress,
  }) async {}

  @override
  void begin() {}

  @override
  void feed(Float32List pcm) {}

  @override
  String text() => '';

  @override
  Future<String> finalize() async => finalText;

  @override
  void setVocabulary(List<String> vocabulary) {}

  @override
  List<TimedToken> get lastTokens => const [];

  @override
  Future<AcousticRescoreResult?> rescoreSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) async => null;

  @override
  Future<String?> redecodeSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async => null;

  @override
  void dispose() {}
}

Uint8List _pcm(int frames, int value) {
  final out = Uint8List(frames * 2);
  final data = ByteData.sublistView(out);
  for (var i = 0; i < frames; i++) {
    data.setInt16(i * 2, value, Endian.little);
  }
  return out;
}

class _StubAudioDiagnosticsRunner extends AudioDiagnosticsRunner {
  _StubAudioDiagnosticsRunner(this._result) : super(audio: _FakeAudioInput());

  final AudioDiagnosticResult _result;

  @override
  Future<AudioDiagnosticResult> run({
    String? modelPath,
    String? vadModelPath,
    String? language,
  }) async {
    return _result;
  }
}

Widget _wrap(Widget child) {
  return MaterialApp(home: child);
}

Future<void> _waitForRunnerStop(
  WidgetTester tester,
  AudioDiagnosticsRunner runner,
) async {
  for (var i = 0; i < 40 && runner.isRunning; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? copiedText;

  setUp(() {
    copiedText = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<Object?, Object?>;
            copiedText = args['text'] as String?;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(defaultAppSettingsChannel, null);
  });

  const sampleDevice = DeviceDiagnosticsInfo(
    appVersion: '0.1.0+1',
    platform: 'android',
    osVersion: 'Android 14',
    deviceModel: 'Pixel 8',
    supportedAbis: <String>['arm64-v8a'],
    timeZoneId: 'Europe/Helsinki',
  );

  testWidgets('renders defaults, creates own store, and loads device info', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        const DiagnosticsPage(
          platform: TargetPlatform.linux,
          isWeb: false,
          initialFocusReport: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Diagnostics & Feedback'), findsOneWidget);
    expect(
      find.textContaining('No speech model is installed'),
      findsOneWidget,
    );
    expect(find.text('0 / 50'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('diagnostics-audio-meter')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('diagnostics-report-preview')),
      findsOneWidget,
    );
    final clearBtn = tester.widget<TextButton>(
      find.byKey(const ValueKey('diagnostics-clear-log')),
    );
    expect(clearBtn.onPressed, isNull);
  });

  testWidgets('runs mic + speech check, shows ephemeral text only in UI', (
    tester,
  ) async {
    final audio = _FakeAudioInput();
    final telemetry = StreamController<AudioFormatTelemetry>.broadcast();
    final logStore = DiagnosticLogStore(storage: _MemoryStorage());
    final runner = AudioDiagnosticsRunner(
      audio: audio,
      formatTelemetry: telemetry.stream,
      engineFactory: (_) => _FakeEngine(finalText: 'ephemeral verse text'),
      testDuration: const Duration(seconds: 5),
    );
    addTearDown(() async {
      runner.dispose();
      await telemetry.close();
    });

    await tester.pumpWidget(
      _wrap(
        DiagnosticsPage(
          logStore: logStore,
          audioRunner: runner,
          deviceInfo: sampleDevice,
          activeLanguages: const <String>['en', 'ru'],
          installedModulesByLanguage: const <String, List<String>>{
            'en': <String>['corpus', 'fts'],
            'ru': <String>[],
          },
          selectedSpeechModelsByLanguage: const <String, String>{
            'en': 'nemotron',
          },
          installedSpeechModels: const <String>['nemotron', 'silero-vad'],
          activeModelPath: 'nemotron',
          platform: TargetPlatform.android,
          isWeb: false,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('en, ru'), findsOneWidget);
    expect(find.text('en: corpus, fts · ru: none'), findsOneWidget);
    expect(find.text('arm64-v8a'), findsOneWidget);

    final runBtn = find.byKey(const ValueKey('diagnostics-run-mic-test'));
    await tester.ensureVisible(runBtn);
    await tester.tap(runBtn);
    for (var i = 0; i < 10 && audio.starts == 0; i++) {
      await tester.pump();
    }
    await tester.pump();
    expect(audio.starts, 1);
    expect(find.text('Stop check'), findsOneWidget);

    telemetry.add(
      const AudioFormatTelemetry(
        declaredSampleRate: 48000,
        effectiveSampleRate: 48000,
        numChannels: 2,
      ),
    );
    audio.controller.add(_pcm(800, 10000));
    await tester.pump();

    // Tap again to stop early.
    await tester.tap(runBtn);
    await _waitForRunnerStop(tester, runner);

    expect(find.text('48000 Hz → 48000 Hz (resampled)'), findsOneWidget);
    expect(find.text('ephemeral verse text'), findsOneWidget);
    expect(
      find.text('Shown on screen only — never included in logs or reports.'),
      findsOneWidget,
    );

    final preview = tester.widget<SelectableText>(
      find.byKey(const ValueKey('diagnostics-report-preview')),
    );
    expect(preview.data, isNot(contains('ephemeral verse text')));
  });

  testWidgets('shows near-silent warning and error states', (tester) async {
    final audio = _FakeAudioInput();
    final logStore = DiagnosticLogStore(storage: _MemoryStorage());
    final runner = AudioDiagnosticsRunner(
      audio: audio,
      engineFactory: (_) => _FakeEngine(),
      testDuration: const Duration(milliseconds: 20),
    );
    addTearDown(runner.dispose);

    await tester.pumpWidget(
      _wrap(
        DiagnosticsPage(
          logStore: logStore,
          audioRunner: runner,
          loadDeviceInfo: () async => sampleDevice,
          activeModelPath: 'nemotron',
          platform: TargetPlatform.android,
          isWeb: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Pixel 8 · Android 14 (0.1.0+1)'), findsOneWidget);

    final runBtn = find.byKey(const ValueKey('diagnostics-run-mic-test'));
    await tester.ensureVisible(runBtn);
    await tester.tap(runBtn);
    await _waitForRunnerStop(tester, runner);

    expect(find.textContaining('Audio signal was near silent'), findsOneWidget);
    expect(
      find.text('No speech text recognized during this check.'),
      findsOneWidget,
    );
    expect(find.text('none'), findsWidgets);

    // Permission denied opens system settings on Android (success and failure).
    audio.permission = false;
    await tester.ensureVisible(runBtn);
    await tester.tap(runBtn);
    await tester.pumpAndSettle();

    final openSettingsBtn = find.byKey(
      const ValueKey('diagnostics-open-app-settings'),
    );
    expect(openSettingsBtn, findsOneWidget);

    var openCalled = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(defaultAppSettingsChannel, (call) async {
          if (call.method == 'openAppSettings') {
            openCalled = true;
            return false;
          }
          return null;
        });

    await tester.ensureVisible(openSettingsBtn);
    await tester.tap(openSettingsBtn);
    await tester.pumpAndSettle();
    expect(openCalled, isTrue);
    expect(
      find.text('Could not open app settings on this device.'),
      findsOneWidget,
    );
  });

  testWidgets('displays error banner when audio check fails', (tester) async {
    final audio = _FakeAudioInput();
    final logStore = DiagnosticLogStore(storage: _MemoryStorage());
    final runner = AudioDiagnosticsRunner(
      audio: audio,
      logStore: logStore,
      engineFactory: (_) => throw StateError('missing weights'),
    );
    addTearDown(runner.dispose);

    await tester.pumpWidget(
      _wrap(
        DiagnosticsPage(
          logStore: logStore,
          audioRunner: runner,
          deviceInfo: sampleDevice,
          activeModelPath: 'nemotron',
          platform: TargetPlatform.linux,
          isWeb: false,
        ),
      ),
    );
    await tester.pump();

    final runBtn = find.byKey(const ValueKey('diagnostics-run-mic-test'));
    await tester.ensureVisible(runBtn);
    await tester.tap(runBtn);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Check error: model_load_failed'),
      findsOneWidget,
    );
  });

  testWidgets('displays error code cleanly when errorSummary is omitted', (
    tester,
  ) async {
    final runner = _StubAudioDiagnosticsRunner(
      const AudioDiagnosticResult(
        permissionGranted: true,
        captureDuration: Duration.zero,
        peakLevel: 0,
        receivedBytes: 0,
        wasResampled: false,
        speechModelInstalled: false,
        speechDetected: false,
        errorCode: 'bare_error',
      ),
    );
    addTearDown(runner.dispose);

    await tester.pumpWidget(
      _wrap(
        DiagnosticsPage(
          audioRunner: runner,
          deviceInfo: sampleDevice,
          platform: TargetPlatform.linux,
          isWeb: false,
        ),
      ),
    );
    await tester.pump();

    final runBtn = find.byKey(const ValueKey('diagnostics-run-mic-test'));
    await tester.ensureVisible(runBtn);
    await tester.tap(runBtn);
    await tester.pumpAndSettle();

    expect(find.text('Check error: bare_error'), findsOneWidget);
  });

  testWidgets('expands log entries, updates live, and clears log', (
    tester,
  ) async {
    final logStore = DiagnosticLogStore(storage: _MemoryStorage());
    await tester.pumpWidget(
      _wrap(
        DiagnosticsPage(
          logStore: logStore,
          deviceInfo: sampleDevice,
          platform: TargetPlatform.android,
          isWeb: false,
        ),
      ),
    );
    await tester.pump();

    logStore.record(
      category: DiagnosticCategory.download,
      code: 'http_500',
      summary: 'server error',
      stackPreview: '#0 main',
    );
    await tester.pumpAndSettle();

    expect(find.text('1 / 50'), findsOneWidget);
    await tester.ensureVisible(find.text('1 event'));
    await tester.tap(find.text('1 event'));
    await tester.pumpAndSettle();

    expect(find.text('download / http_500'), findsOneWidget);
    expect(find.text('server error'), findsOneWidget);
    expect(find.text('Stack excerpt: #0 main'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('diagnostics-clear-log')),
    );
    await tester.tap(find.byKey(const ValueKey('diagnostics-clear-log')));
    await tester.pumpAndSettle();

    expect(find.text('0 / 50'), findsOneWidget);
    expect(find.text('Local technical log cleared.'), findsOneWidget);
  });

  testWidgets('handles email, GitHub issue, and copy actions with fallbacks', (
    tester,
  ) async {
    final openedUrls = <String>[];
    var shouldSucceed = true;

    await tester.pumpWidget(
      _wrap(
        DiagnosticsPage(
          deviceInfo: sampleDevice,
          onOpenExternalUrl: (url) async {
            openedUrls.add(url);
            return shouldSucceed;
          },
          platform: TargetPlatform.android,
          isWeb: false,
        ),
      ),
    );
    await tester.pump();

    // Success paths
    await tester.ensureVisible(
      find.byKey(const ValueKey('diagnostics-send-email')),
    );
    await tester.tap(find.byKey(const ValueKey('diagnostics-send-email')));
    await tester.pumpAndSettle();
    expect(openedUrls.last, startsWith('mailto:mneme-verse@proton.me?'));

    await tester.tap(find.byKey(const ValueKey('diagnostics-open-github')));
    await tester.pumpAndSettle();
    expect(
      openedUrls.last,
      startsWith('https://github.com/mneme-verse/mneme/issues/new?'),
    );

    // Fallback paths
    shouldSucceed = false;
    await tester.tap(find.byKey(const ValueKey('diagnostics-send-email')));
    await tester.pumpAndSettle();
    expect(
      find.text('Could not open an email app. Report copied to clipboard.'),
      findsOneWidget,
    );
    expect(copiedText, contains('Mneme Diagnostic Report'));

    await tester.tap(find.byKey(const ValueKey('diagnostics-open-github')));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Could not open GitHub in a browser. Report copied to clipboard.',
      ),
      findsOneWidget,
    );

    final copyBtn = find.byKey(const ValueKey('diagnostics-copy-report'));
    ScaffoldMessenger.of(tester.element(copyBtn)).removeCurrentSnackBar();
    await tester.pump();
    await tester.ensureVisible(copyBtn);
    await tester.tap(copyBtn);
    await tester.pumpAndSettle();
    expect(find.text('Diagnostic report copied to clipboard.'), findsOneWidget);
  });

  testWidgets('handles default mailto platform channel fallback on Android', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        const DiagnosticsPage(
          deviceInfo: sampleDevice,
          platform: TargetPlatform.android,
          isWeb: false,
        ),
      ),
    );
    await tester.pump();

    final emailBtn = find.byKey(const ValueKey('diagnostics-send-email'));
    await tester.ensureVisible(emailBtn);

    // Returns true
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(defaultAppSettingsChannel, (_) async => true);
    await tester.tap(emailBtn);
    await tester.pumpAndSettle();
    expect(copiedText, isNull);

    // Throws PlatformException -> copies fallback
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          defaultAppSettingsChannel,
          (_) async => throw PlatformException(code: 'ERR'),
        );
    await tester.tap(emailBtn);
    await tester.pumpAndSettle();
    expect(copiedText, contains('Mneme Diagnostic Report'));

    // Throws MissingPluginException -> copies fallback
    copiedText = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          defaultAppSettingsChannel,
          (_) async => throw MissingPluginException('missing'),
        );
    await tester.tap(emailBtn);
    await tester.pumpAndSettle();
    expect(copiedText, contains('Mneme Diagnostic Report'));
  });
}

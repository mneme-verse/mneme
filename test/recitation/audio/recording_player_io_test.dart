import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/audio/recording_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late List<MethodCall> calls;
  late int nativeDurationMs;
  late bool nativeIsPlaying;
  late int nativePositionMs;
  Object? loadError;
  Exception? playError;
  Exception? pauseError;
  Exception? seekError;
  Object? releaseError;

  void throwObject(Object error) {
    if (error is Exception) throw error;
    if (error is Error) throw error;
    throw StateError('$error');
  }

  RecordedAudio sampleAudio({int bytes = 32000}) {
    return RecordedAudio(pcm16Bytes: Uint8List(bytes));
  }

  MethodChannel makeChannel(String name) {
    final channel = MethodChannel(name);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'load':
              if (loadError != null) throwObject(loadError!);
              return nativeDurationMs;
            case 'play':
              if (playError != null) throw playError!;
              nativeIsPlaying = true;
              return null;
            case 'pause':
              if (pauseError != null) throw pauseError!;
              nativeIsPlaying = false;
              return null;
            case 'seek':
              if (seekError != null) throw seekError!;
              final args = call.arguments as Map<Object?, Object?>;
              nativePositionMs = args['positionMs']! as int;
              return null;
            case 'position':
              return <String, Object?>{
                'isPlaying': nativeIsPlaying,
                'positionMs': nativePositionMs,
                'durationMs': nativeDurationMs,
              };
            case 'release':
              if (releaseError != null) throwObject(releaseError!);
              nativeIsPlaying = false;
              return null;
            default:
              return null;
          }
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    return channel;
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mneme_audio_test_');
    calls = [];
    nativeDurationMs = 1500;
    nativeIsPlaying = false;
    nativePositionMs = 0;
    loadError = null;
    playError = null;
    pauseError = null;
    seekError = null;
    releaseError = null;
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('RecordingPlaybackState', () {
    test('supports equality, hashCode, status getters, and copyWith', () {
      const idle = RecordingPlaybackState();
      expect(idle.isPlaying, isFalse);
      expect(idle.isPaused, isFalse);
      expect(idle, const RecordingPlaybackState());
      expect(idle.hashCode, const RecordingPlaybackState().hashCode);

      final playing = idle.copyWith(
        status: RecordingPlaybackStatus.playing,
        position: const Duration(milliseconds: 250),
        duration: const Duration(seconds: 2),
        hasRecording: true,
        error: 'oops',
      );
      expect(playing.isPlaying, isTrue);
      expect(playing.isPaused, isFalse);
      expect(playing.error, 'oops');

      final paused = playing.copyWith(
        status: RecordingPlaybackStatus.paused,
        clearError: true,
      );
      expect(paused.isPaused, isTrue);
      expect(paused.error, isNull);
      expect(paused, isNot(equals(playing)));
    });
  });

  group('PlatformRecordingPlayer', () {
    test(
      'createRecordingPlayer returns PlatformRecordingPlayer and exercises '
      'load, play, poll, pause, seek, clear, and dispose',
      () async {
        expect(createRecordingPlayer(), isA<PlatformRecordingPlayer>());

        final channel = makeChannel('mneme.test/audio_main');
        final player = PlatformRecordingPlayer(
          channel: channel,
          tempDirectory: () async => tempDir,
          pollInterval: const Duration(milliseconds: 15),
          supported: true,
        );

        await player.load(sampleAudio());
        expect(player.state.value.hasRecording, isTrue);
        expect(
          player.state.value.duration,
          const Duration(milliseconds: 1500),
        );
        final loadCall = calls.singleWhere((c) => c.method == 'load');
        final wavPath =
            (loadCall.arguments as Map<Object?, Object?>)['path']! as String;
        expect(File(wavPath).existsSync(), isTrue);

        // Play and poll position updates (including zero duration fallback).
        nativePositionMs = 400;
        await player.play();
        expect(player.state.value.isPlaying, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 45));
        expect(
          player.state.value.position,
          const Duration(milliseconds: 400),
        );
        nativeDurationMs = 0;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          player.state.value.duration,
          const Duration(milliseconds: 1500),
        );
        nativeDurationMs = 1500;

        // Seek clamps negative and over-duration positions. A poll tick that
        // was already in flight may still report the old position, so let the
        // next poll observe the seeked position before asserting.
        await player.seek(const Duration(seconds: -1));
        await Future<void>.delayed(const Duration(milliseconds: 45));
        expect(player.state.value.position, Duration.zero);
        await player.seek(const Duration(seconds: 9));
        await Future<void>.delayed(const Duration(milliseconds: 45));
        expect(
          player.state.value.position,
          const Duration(milliseconds: 1500),
        );

        // Pause transitions cleanly.
        await player.pause();
        expect(player.state.value.isPaused, isTrue);
        await player.pause(); // no-op when not playing

        // Resume and let poll detect completion.
        await player.play();
        nativeIsPlaying = false;
        await Future<void>.delayed(const Duration(milliseconds: 45));
        expect(player.state.value.status, RecordingPlaybackStatus.idle);
        expect(player.state.value.position, Duration.zero);

        // Clear releases native player and removes temp file.
        await player.clear();
        expect(player.state.value.hasRecording, isFalse);
        expect(File(wavPath).existsSync(), isFalse);

        // Empty recording resets state without creating files.
        await player.load(sampleAudio(bytes: 0));
        expect(player.state.value.hasRecording, isFalse);

        // Dispose is idempotent.
        await player.dispose();
        await player.dispose();
        await player.play();
        await player.pause();
        await player.seek(const Duration(milliseconds: 100));
        await player.load(sampleAudio());
        await player.clear();
      },
    );

    test('default channel dispatches onComplete to matching player', () async {
      const defaultChannel = MethodChannel(
        'io.github.mneme_verse.mneme/audio_player',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(defaultChannel, (call) async {
            calls.add(call);
            if (call.method == 'load') return 1000;
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(defaultChannel, null);
      });

      final first = PlatformRecordingPlayer(
        tempDirectory: () async => tempDir,
        pollInterval: const Duration(seconds: 10),
        supported: true,
      );
      final second = PlatformRecordingPlayer(
        tempDirectory: () async => tempDir,
        pollInterval: const Duration(seconds: 10),
        supported: true,
      );
      addTearDown(first.dispose);
      addTearDown(second.dispose);

      await first.load(sampleAudio());
      await second.load(sampleAudio());
      final firstArgs =
          calls.where((c) => c.method == 'load').first.arguments
              as Map<Object?, Object?>;
      final firstId = firstArgs['playerId']! as int;
      await first.play();
      await second.play();

      final encoded = const StandardMethodCodec().encodeMethodCall(
        MethodCall('onComplete', <String, Object?>{'playerId': firstId}),
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            defaultChannel.name,
            encoded,
            (_) {},
          );

      expect(first.state.value.status, RecordingPlaybackStatus.idle);
      expect(first.state.value.position, Duration.zero);
      expect(second.state.value.isPlaying, isTrue);
    });

    test('handles unsupported platform and missing temp directory', () async {
      final channel = makeChannel('mneme.test/audio_unsupported');
      final unsupported = PlatformRecordingPlayer(
        channel: channel,
        tempDirectory: () async => tempDir,
        supported: false,
      );
      addTearDown(unsupported.dispose);

      await unsupported.load(sampleAudio());
      expect(unsupported.state.value.hasRecording, isTrue);
      expect(unsupported.state.value.error, isNull);
      await unsupported.seek(const Duration(milliseconds: 200));
      expect(
        unsupported.state.value.position,
        const Duration(milliseconds: 200),
      );
      await unsupported.play();
      expect(unsupported.state.value.error, isNotNull);

      final missingDir = PlatformRecordingPlayer(
        channel: channel,
        tempDirectory: () async => throw MissingPluginException('no dir'),
        supported: true,
      );
      addTearDown(missingDir.dispose);
      await missingDir.load(sampleAudio());
      expect(missingDir.state.value.hasRecording, isTrue);
      expect(missingDir.state.value.error, isNull);

      final flutterErrDir = PlatformRecordingPlayer(
        channel: channel,
        tempDirectory: () async => throw FlutterError('no binding'),
        supported: true,
      );
      addTearDown(flutterErrDir.dispose);
      await flutterErrDir.load(sampleAudio());
      expect(flutterErrDir.state.value.hasRecording, isTrue);
      expect(flutterErrDir.state.value.error, isNull);
    });

    test(
      'handles MissingPluginException, FlutterError, and PlatformException',
      () async {
        final channel = makeChannel('mneme.test/audio_errors');
        final player = PlatformRecordingPlayer(
          channel: channel,
          tempDirectory: () async => tempDir,
          pollInterval: const Duration(milliseconds: 20),
          supported: true,
        );
        addTearDown(player.dispose);

        // MissingPluginException on load leaves recording visible cleanly.
        loadError = MissingPluginException('no player');
        await player.load(sampleAudio());
        expect(player.state.value.hasRecording, isTrue);
        expect(player.state.value.error, isNull);

        // PlatformException on load surfaces message.
        loadError = PlatformException(code: 'LOAD', message: 'bad wav');
        await player.load(sampleAudio());
        expect(player.state.value.error, 'bad wav');

        // Successful load, then errors on play, pause, seek, release.
        loadError = null;
        await player.load(sampleAudio());
        expect(player.state.value.error, isNull);

        playError = PlatformException(code: 'PLAY', message: 'play fail');
        await player.play();
        expect(player.state.value.status, RecordingPlaybackStatus.idle);
        expect(player.state.value.error, 'play fail');

        playError = MissingPluginException('play missing');
        await player.play();
        expect(player.state.value.status, RecordingPlaybackStatus.idle);
        expect(player.state.value.error, contains('MissingPluginException'));

        playError = null;
        await player.play();
        expect(player.state.value.isPlaying, isTrue);

        seekError = PlatformException(code: 'SEEK', message: 'seek fail');
        await player.seek(const Duration(milliseconds: 100));
        expect(player.state.value.error, 'seek fail');

        seekError = MissingPluginException('seek missing');
        await player.seek(const Duration(milliseconds: 100));
        expect(player.state.value.error, contains('MissingPluginException'));

        pauseError = PlatformException(code: 'PAUSE', message: 'pause fail');
        await player.pause();
        expect(player.state.value.isPaused, isTrue);
        expect(player.state.value.error, 'pause fail');

        await player.play();
        pauseError = MissingPluginException('pause missing');
        await player.pause();
        expect(player.state.value.isPaused, isTrue);
        expect(player.state.value.error, contains('MissingPluginException'));

        releaseError = PlatformException(code: 'REL', message: 'rel fail');
        await player.clear();
        expect(player.state.value.hasRecording, isFalse);

        // Exercise MissingPluginException and FlutterError on release.
        releaseError = null;
        await player.load(sampleAudio());
        releaseError = MissingPluginException('rel missing');
        await player.clear();

        releaseError = null;
        await player.load(sampleAudio());
        releaseError = FlutterError('rel flutter error');
        await player.clear();
      },
    );

    test('poll error is ignored and stale load deletes its file', () async {
      const channel = MethodChannel('mneme.test/audio_stale');
      var loadCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'load') {
              loadCalls++;
              return 500;
            }
            if (call.method == 'position') {
              throw PlatformException(code: 'POS', message: 'poll boom');
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      late PlatformRecordingPlayer player;
      var cancelAfterDir = true;
      player = PlatformRecordingPlayer(
        channel: channel,
        tempDirectory: () async {
          if (cancelAfterDir) {
            cancelAfterDir = false;
            unawaited(
              Future<void>(() async {
                await Future<void>.delayed(Duration.zero);
                await player.clear();
              }),
            );
          }
          return tempDir;
        },
        pollInterval: const Duration(milliseconds: 15),
        supported: true,
      );

      // Clear runs during writeAsBytes (line 120).
      await player.load(sampleAudio(bytes: 2 * 1024 * 1024));
      expect(player.state.value.hasRecording, isFalse);
      expect(loadCalls, 0);

      await player.load(sampleAudio());
      await player.play();
      await Future<void>.delayed(const Duration(milliseconds: 35));
      expect(player.state.value.isPlaying, isTrue);

      await player.dispose();
    });

    test(
      'disposing during pending load releases native player and deletes temp '
      'file',
      () async {
        const channel = MethodChannel('mneme.test/audio_dispose_load');
        final loadStarted = Completer<void>();
        final loadResult = Completer<int>();
        final recordedMethods = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              recordedMethods.add(call.method);
              if (call.method == 'load') {
                loadStarted.complete();
                return loadResult.future;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final player = PlatformRecordingPlayer(
          channel: channel,
          tempDirectory: () async => tempDir,
          supported: true,
        );

        final loading = player.load(sampleAudio());
        await loadStarted.future;
        await player.dispose();
        loadResult.complete(500);
        await loading;
        expect(recordedMethods, ['load', 'release']);
        expect(tempDir.listSync(), isEmpty);
      },
    );
  });
}

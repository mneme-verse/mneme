import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/recitation/view/recitation_playback_bar.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/audio/recording_player.dart';

class _FakePlayer implements RecordingPlayer {
  _FakePlayer([RecordingPlaybackState? initial])
    : _state = ValueNotifier<RecordingPlaybackState>(
        initial ?? const RecordingPlaybackState(),
      );

  final ValueNotifier<RecordingPlaybackState> _state;
  int plays = 0;
  int pauses = 0;
  final List<Duration> seeks = [];

  @override
  ValueListenable<RecordingPlaybackState> get state => _state;

  RecordingPlaybackState get nextState => _state.value;
  set nextState(RecordingPlaybackState next) => _state.value = next;

  @override
  Future<void> load(RecordedAudio recording) async {}

  @override
  Future<void> play() async {
    plays++;
    _state.value = _state.value.copyWith(
      status: RecordingPlaybackStatus.playing,
    );
  }

  @override
  Future<void> pause() async {
    pauses++;
    _state.value = _state.value.copyWith(
      status: RecordingPlaybackStatus.paused,
    );
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    _state.value = _state.value.copyWith(position: position);
  }

  @override
  Future<void> clear() async {
    _state.value = const RecordingPlaybackState();
  }

  @override
  Future<void> dispose() async {
    _state.dispose();
  }
}

void main() {
  Widget wrap(Widget child) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: Center(child: child)),
  );

  group('formatRecordingDuration', () {
    test('formats negative, zero, seconds, minutes, and hours', () {
      expect(formatRecordingDuration(const Duration(seconds: -5)), '0:00');
      expect(formatRecordingDuration(Duration.zero), '0:00');
      expect(formatRecordingDuration(const Duration(seconds: 7)), '0:07');
      expect(
        formatRecordingDuration(const Duration(minutes: 2, seconds: 34)),
        '2:34',
      );
      expect(
        formatRecordingDuration(
          const Duration(hours: 1, minutes: 3, seconds: 5),
        ),
        '1:03:05',
      );
    });
  });

  group('RecitationPlaybackBar', () {
    testWidgets('hides when no recording is loaded', (tester) async {
      final player = _FakePlayer();
      addTearDown(player.dispose);

      await tester.pumpWidget(wrap(RecitationPlaybackBar(player: player)));
      expect(
        find.byKey(const ValueKey('recitation-playback-bar')),
        findsNothing,
      );
    });

    testWidgets('toggles play/pause, seeks via slider, and shows error', (
      tester,
    ) async {
      final player = _FakePlayer(
        const RecordingPlaybackState(
          hasRecording: true,
          duration: Duration(seconds: 10),
        ),
      );
      addTearDown(player.dispose);

      await tester.pumpWidget(wrap(RecitationPlaybackBar(player: player)));
      expect(
        find.byKey(const ValueKey('recitation-playback-bar')),
        findsOneWidget,
      );
      expect(find.text('0:00 / 0:10'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('recitation-playback-toggle')),
      );
      await tester.pump();
      expect(player.plays, 1);
      expect(find.byIcon(Icons.pause), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('recitation-playback-toggle')),
      );
      await tester.pump();
      expect(player.pauses, 1);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);

      // Drag slider to seek.
      final sliderFinder = find.byKey(
        const ValueKey('recitation-playback-slider'),
      );
      final slider = tester.widget<Slider>(sliderFinder);
      slider.onChanged!(5000);
      await tester.pump();
      expect(find.text('0:05 / 0:10'), findsOneWidget);
      slider.onChangeEnd!(5000);
      await tester.pump();
      expect(player.seeks, [const Duration(milliseconds: 5000)]);

      // Error displays below transport controls.
      player.nextState = player.state.value.copyWith(error: 'Playback failed');
      await tester.pump();
      expect(find.text('Playback failed'), findsOneWidget);

      // Zero-duration disables slider.
      player.nextState = const RecordingPlaybackState(hasRecording: true);
      await tester.pump();
      final disabled = tester.widget<Slider>(sliderFinder);
      expect(disabled.onChanged, isNull);
    });
  });
}

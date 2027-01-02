import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/recitation_driver.dart';
import 'package:mneme/features/search/voice/voice_recording_widgets.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/engine/transcribe_engine.dart';
import 'package:mneme/recitation/matcher.dart';

/// Reads an optional [Phonemizer] provided by the widget tree.
Phonemizer? maybeReadPhonemizer(BuildContext context) {
  try {
    return context.read<Phonemizer>();
  } on ProviderNotFoundException {
    return null;
  }
}

/// Reads an optional [NumberNormalizer] provided by the widget tree.
NumberNormalizer? maybeReadNumberNormalizer(BuildContext context) {
  try {
    return context.read<NumberNormalizer>();
  } on ProviderNotFoundException {
    return null;
  }
}

/// Live recitation resources handed off seamlessly from voice search so the
/// microphone, engine session, recorded PCM buffer, and located state stay
/// uninterrupted during escalation.
class RecitationHandoff {
  const RecitationHandoff({
    required this.driver,
    required this.cubit,
    this.initialQuery = '',
  });

  final RecitationDriver driver;
  final RecitationCubit cubit;
  final String initialQuery;
}

/// Bridges an embedded recitation view with a host page's [VoiceSearchBar] so
/// inline recitation keeps using the exact same search/recording pill without
/// pushing a new route.
class RecitationSessionController extends ChangeNotifier {
  final ValueNotifier<double> audioLevel = ValueNotifier<double>(0);
  bool _isListening = false;
  bool _isFinalizing = false;
  bool _isPreparing = false;
  VoidCallback? _onToggle;
  VoidCallback? _onCancel;

  bool get isFinalizing => _isFinalizing;

  VoiceButtonVisualState get voiceState {
    if (_isPreparing || _isFinalizing) return VoiceButtonVisualState.busy;
    if (_isListening) return VoiceButtonVisualState.listening;
    return VoiceButtonVisualState.idle;
  }

  /// Initializes state synchronously before mounting the embedded view inside
  /// a host `setState` call.
  void prepareForHandoff({required bool isListening}) {
    _isListening = isListening;
    _isFinalizing = false;
    _isPreparing = false;
    audioLevel.value = 0;
  }

  /// Clears state and callbacks synchronously when the host unmounts the
  /// embedded view.
  void reset() {
    _isListening = false;
    _isFinalizing = false;
    _isPreparing = false;
    _onToggle = null;
    _onCancel = null;
    audioLevel.value = 0;
  }

  void toggle() => _onToggle?.call();
  void cancel() => _onCancel?.call();

  /// Attaches host callbacks from the active embedded recitation view.
  void attach({
    required VoidCallback onToggle,
    required VoidCallback onCancel,
  }) {
    _onToggle = onToggle;
    _onCancel = onCancel;
  }

  /// Detaches callbacks when the embedded recitation view unmounts.
  void detach() {
    _onToggle = null;
    _onCancel = null;
  }

  /// Updates the visual state mirrored to the host search bar.
  void update({
    required bool isListening,
    required bool isFinalizing,
    required bool isPreparing,
  }) {
    if (_isListening == isListening &&
        _isFinalizing == isFinalizing &&
        _isPreparing == isPreparing) {
      return;
    }
    _isListening = isListening;
    _isFinalizing = isFinalizing;
    _isPreparing = isPreparing;
    notifyListeners();
  }

  @override
  void dispose() {
    audioLevel.dispose();
    super.dispose();
  }
}

/// Formats a user-facing label for an active [TranscribePrepareProgress].
String formatPrepareLabel(
  AppLocalizations l10n,
  TranscribePrepareProgress progress,
) {
  if (progress.stage == TranscribePrepareStage.downloading) {
    if (progress.totalBytes > 0) {
      const bytesPerMb = 1024 * 1024;
      final totalMb = (progress.totalBytes / bytesPerMb).ceil().clamp(
        1,
        1 << 30,
      );
      final receivedMb = (progress.receivedBytes / bytesPerMb).round().clamp(
        0,
        totalMb,
      );
      return l10n.downloadingSpeechModelProgress(receivedMb, totalMb);
    }
    return l10n.downloadingSpeechModel;
  }
  return l10n.preparingSpeechModel;
}

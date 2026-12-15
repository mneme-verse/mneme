/// Failure to use the transcription engine.
class TranscribeEngineException implements Exception {
  /// Creates a failure with a human-readable [message].
  const TranscribeEngineException(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => 'TranscribeEngineException($message)';
}

/// The transcription runtime or model is absent on this platform.
class TranscribeEngineUnavailable extends TranscribeEngineException {
  /// Creates an unavailability notice.
  const TranscribeEngineUnavailable(super.message);
}

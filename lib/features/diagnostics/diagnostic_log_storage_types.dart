/// Persistence interface for `DiagnosticLogStore`.
abstract class DiagnosticLogStorage {
  /// Reads the serialized JSON log string, or `null` if none exists.
  Future<String?> read();

  /// Writes the serialized JSON log string.
  Future<void> write(String contents);

  /// Removes any persisted log entries.
  Future<void> clear();
}

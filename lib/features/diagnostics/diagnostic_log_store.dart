import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_storage.dart';

export 'package:mneme/features/diagnostics/diagnostic_log_storage.dart';

/// Subsystem category for a locally recorded [DiagnosticEvent].
enum DiagnosticCategory { app, bloc, audio, speech, download, reminder }

final RegExp _urlQueryPattern = RegExp(
  r'''(https?://[^\s?#"'<>()\[\]]+)\?[^\s#"'<>()\[\]]*(?:#[^\s"'<>()\[\]]*)?''',
  caseSensitive: false,
);
final RegExp _urlFragmentPattern = RegExp(
  r'''(https?://[^\s?#"'<>()\[\]]+)#[^\s"'<>()\[\]]*''',
  caseSensitive: false,
);
final RegExp _fileUriPattern = RegExp(
  r'''file://[^\s"'<>()\[\],;]+''',
  caseSensitive: false,
);
final RegExp _windowsBackslashPathPattern = RegExp(
  r'''(?<![A-Za-z0-9_])[A-Za-z]:\\(?:[^\s"'<>()\[\],;:]+\\?)*''',
);
final RegExp _windowsSlashPathPattern = RegExp(
  r'''(?<![A-Za-z0-9_])[A-Za-z]:/(?:[^\s"'<>()\[\],;:]+/?)*''',
);
final RegExp _knownUnixPathPattern = RegExp(
  r'''(?<![A-Za-z0-9_:/.-])/(?:data|home|storage|Users|var|tmp|mnt|sdcard|opt|proc|etc|root|private)(?:/[^\s"'<>()\[\],;:]*)?''',
);
final RegExp _genericUnixPathPattern = RegExp(
  r'''(?<![A-Za-z0-9_:/.-])/(?:[^\s/"'<>()\[\],;:]+/)+[^\s/"'<>()\[\],;:]*''',
);
final RegExp _doubleQuotedLongPattern = RegExp('"[^"]{31,}"');
final RegExp _singleQuotedLongPattern = RegExp(
  "(?<![A-Za-z0-9_])'[^']{31,}'(?![A-Za-z0-9_])",
);
final RegExp _guillemetLongPattern = RegExp('«[^»]{31,}»');
final RegExp _whitespacePattern = RegExp(r'\s+');

/// Strips query strings, fragments, filesystem paths, and long quoted strings
/// from [raw], collapses whitespace, and truncates cleanly to [maxLength].
String sanitizeDiagnosticText(String raw, {int maxLength = 240}) {
  if (maxLength <= 0) return '';
  var text = raw;
  text = text.replaceAllMapped(_urlQueryPattern, (m) => '${m[1]}?<redacted>');
  text = text.replaceAllMapped(
    _urlFragmentPattern,
    (m) => '${m[1]}#<redacted>',
  );
  text = text.replaceAll(_fileUriPattern, '<path>');
  text = text.replaceAll(_windowsBackslashPathPattern, '<path>');
  text = text.replaceAll(_windowsSlashPathPattern, '<path>');
  text = text.replaceAll(_knownUnixPathPattern, '<path>');
  text = text.replaceAll(_genericUnixPathPattern, '<path>');
  text = text.replaceAll(_doubleQuotedLongPattern, '<redacted>');
  text = text.replaceAll(_singleQuotedLongPattern, '<redacted>');
  text = text.replaceAll(_guillemetLongPattern, '<redacted>');
  text = text.replaceAll(_whitespacePattern, ' ').trim();
  if (text.length <= maxLength) return text;
  if (maxLength == 1) return '…';
  return '${text.substring(0, maxLength - 1).trimRight()}…';
}

/// Sanitized, local-only diagnostic event.
///
/// Events never contain poem text, titles, audio samples, transcripts, or user
/// filesystem paths.
@immutable
class DiagnosticEvent {
  /// Creates a diagnostic event.
  const DiagnosticEvent({
    required this.timestampUtc,
    required this.category,
    required this.code,
    required this.summary,
    this.stackPreview,
  });

  /// Event timestamp normalized to UTC.
  final DateTime timestampUtc;

  /// Subsystem that recorded the event.
  final DiagnosticCategory category;

  /// Short machine-readable error or state code.
  final String code;

  /// Sanitized single-line human-readable summary.
  final String summary;

  /// Optional sanitized stack trace excerpt.
  final String? stackPreview;

  /// Serializes this event to a JSON-compatible map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'timestampUtc': timestampUtc.toUtc().toIso8601String(),
      'category': category.name,
      'code': code,
      'summary': summary,
      if (stackPreview != null) 'stackPreview': stackPreview,
    };
  }

  /// Defensively parses a [DiagnosticEvent] from decoded JSON.
  ///
  /// Returns `null` when required fields are missing or malformed. Unknown
  /// category names fall back to [DiagnosticCategory.app].
  static DiagnosticEvent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final rawTime = raw['timestampUtc'];
    final rawCode = raw['code'];
    final rawSummary = raw['summary'];
    if (rawTime is! String || rawCode is! String || rawSummary is! String) {
      return null;
    }
    final parsedTime = DateTime.tryParse(rawTime);
    if (parsedTime == null) return null;
    final rawCategory = raw['category'];
    final category = _parseCategory(rawCategory is String ? rawCategory : null);
    final code = sanitizeDiagnosticText(rawCode, maxLength: 64);
    final summary = sanitizeDiagnosticText(rawSummary);
    final rawStack = raw['stackPreview'];
    final stack = rawStack is String
        ? sanitizeDiagnosticText(rawStack, maxLength: 600)
        : null;
    return DiagnosticEvent(
      timestampUtc: parsedTime.toUtc(),
      category: category,
      code: code.isEmpty ? 'unknown' : code,
      summary: summary,
      stackPreview: (stack == null || stack.isEmpty) ? null : stack,
    );
  }

  static DiagnosticCategory _parseCategory(String? name) {
    for (final value in DiagnosticCategory.values) {
      if (value.name == name) return value;
    }
    return DiagnosticCategory.app;
  }
}

/// Bounded local ring buffer of sanitized [DiagnosticEvent]s.
///
/// Nothing in this store is ever transmitted automatically.
class DiagnosticLogStore extends ChangeNotifier {
  /// Creates a diagnostic log store.
  DiagnosticLogStore({
    DiagnosticLogStorage? storage,
    DateTime Function()? clock,
  }) : _storage = storage ?? createDiagnosticLogStorage(),
       _clock = clock ?? DateTime.now;

  /// Maximum number of recent events kept locally.
  static const int maxEntries = 50;

  final DiagnosticLogStorage _storage;
  final DateTime Function() _clock;
  final List<DiagnosticEvent> _entries = <DiagnosticEvent>[];
  Future<void> _pendingWrite = Future<void>.value();

  /// Unmodifiable snapshot of events ordered newest first.
  List<DiagnosticEvent> get entries => List<DiagnosticEvent>.unmodifiable(
    _entries,
  );

  /// Loads persisted events from storage, ignoring corrupt or invalid data.
  Future<void> load() async {
    String? raw;
    try {
      raw = await _storage.read();
    } on Object {
      return;
    }
    if (raw == null || raw.trim().isEmpty) return;

    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (decoded is! List) return;

    final loaded = <DiagnosticEvent>[];
    for (final item in decoded) {
      final event = DiagnosticEvent.fromJson(item);
      if (event != null) loaded.add(event);
    }

    final merged = <DiagnosticEvent>[..._entries, ...loaded]
      ..sort((a, b) => b.timestampUtc.compareTo(a.timestampUtc));
    _entries
      ..clear()
      ..addAll(merged.take(maxEntries));
    notifyListeners();
  }

  /// Records a sanitized diagnostic event and persists best-effort.
  void record({
    required DiagnosticCategory category,
    required String code,
    required String summary,
    String? stackPreview,
  }) {
    final sanitizedCode = sanitizeDiagnosticText(code, maxLength: 64);
    final sanitizedSummary = sanitizeDiagnosticText(summary);
    final sanitizedStack = stackPreview == null
        ? null
        : sanitizeDiagnosticText(stackPreview, maxLength: 600);
    final event = DiagnosticEvent(
      timestampUtc: _clock().toUtc(),
      category: category,
      code: sanitizedCode.isEmpty ? 'unknown' : sanitizedCode,
      summary: sanitizedSummary,
      stackPreview: (sanitizedStack == null || sanitizedStack.isEmpty)
          ? null
          : sanitizedStack,
    );
    _entries.insert(0, event);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    notifyListeners();
    _schedulePersist();
  }

  /// Removes all in-memory and persisted diagnostic events.
  Future<void> clear() async {
    _entries.clear();
    notifyListeners();
    final previous = _pendingWrite;
    final next = previous.then((_) async {
      try {
        await _storage.clear();
      } on Object {
        // Clearing diagnostics is best-effort.
      }
    });
    _pendingWrite = next;
    await next;
  }

  /// Waits for any queued persistence operation to finish.
  Future<void> flush() => _pendingWrite;

  void _schedulePersist() {
    final payload = jsonEncode(
      _entries.map((event) => event.toJson()).toList(growable: false),
    );
    final previous = _pendingWrite;
    _pendingWrite = previous.then((_) async {
      try {
        await _storage.write(payload);
      } on Object {
        // Diagnostic persistence must never crash the app.
      }
    });
  }
}

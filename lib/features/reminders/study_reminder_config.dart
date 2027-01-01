import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Persisted configuration for optional local study reminders on Android.
@immutable
class StudyReminderConfig {
  const StudyReminderConfig({
    this.enabled = false,
    this.hour = defaultHour,
    this.minute = defaultMinute,
    this.weekdays = defaultWeekdays,
    this.promptDismissed = false,
  }) : assert(hour >= 0 && hour <= 23, 'hour must be between 0 and 23'),
       assert(minute >= 0 && minute <= 59, 'minute must be between 0 and 59');

  /// Parses a JSON map defensively, clamping out-of-range values and ignoring
  /// malformed fields.
  factory StudyReminderConfig.fromJson(Map<Object?, Object?> json) {
    final rawEnabled = json['enabled'];
    final rawHour = json['hour'];
    final rawMinute = json['minute'];
    final rawWeekdays = json['weekdays'];
    final rawDismissed = json['promptDismissed'];

    return StudyReminderConfig(
      enabled: rawEnabled is bool && rawEnabled,
      hour: rawHour is int ? rawHour.clamp(0, 23) : defaultHour,
      minute: rawMinute is int ? rawMinute.clamp(0, 59) : defaultMinute,
      weekdays: _parseWeekdays(rawWeekdays),
      promptDismissed: rawDismissed is bool && rawDismissed,
    );
  }

  /// Decodes a JSON string produced by [encodeJson], falling back to defaults
  /// when [raw] is null, empty, malformed, or not a JSON object.
  factory StudyReminderConfig.decodeJson(String? raw) {
    if (raw == null || raw.isEmpty) return const StudyReminderConfig();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        return StudyReminderConfig.fromJson(decoded);
      }
    } on FormatException {
      return const StudyReminderConfig();
    }
    return const StudyReminderConfig();
  }

  /// Default local reminder hour (20:00).
  static const int defaultHour = 20;

  /// Default local reminder minute (20:00).
  static const int defaultMinute = 0;

  /// All ISO weekdays (Monday = 1 through Sunday = 7).
  static const Set<int> defaultWeekdays = <int>{1, 2, 3, 4, 5, 6, 7};

  final bool enabled;
  final int hour;
  final int minute;
  final Set<int> weekdays;
  final bool promptDismissed;

  /// Returns a copy with updated fields, clamping [hour] and [minute] and
  /// filtering [weekdays] to valid ISO weekday values (`1..7`).
  StudyReminderConfig copyWith({
    bool? enabled,
    int? hour,
    int? minute,
    Set<int>? weekdays,
    bool? promptDismissed,
  }) {
    return StudyReminderConfig(
      enabled: enabled ?? this.enabled,
      hour: (hour ?? this.hour).clamp(0, 23),
      minute: (minute ?? this.minute).clamp(0, 59),
      weekdays: weekdays == null
          ? this.weekdays
          : Set<int>.unmodifiable(
              weekdays.where((day) => day >= 1 && day <= 7),
            ),
      promptDismissed: promptDismissed ?? this.promptDismissed,
    );
  }

  /// Serializes this configuration into a deterministic JSON map.
  Map<String, Object?> toJson() => <String, Object?>{
    'enabled': enabled,
    'hour': hour,
    'minute': minute,
    'weekdays': weekdays.toList()..sort(),
    'promptDismissed': promptDismissed,
  };

  /// Encodes this configuration as a JSON string.
  String encodeJson() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is StudyReminderConfig &&
            other.enabled == enabled &&
            other.hour == hour &&
            other.minute == minute &&
            other.promptDismissed == promptDismissed &&
            setEquals(other.weekdays, weekdays);
  }

  @override
  int get hashCode => Object.hash(
    enabled,
    hour,
    minute,
    promptDismissed,
    Object.hashAllUnordered(weekdays),
  );

  static Set<int> _parseWeekdays(Object? raw) {
    if (raw is! List<Object?>) return defaultWeekdays;
    final parsed = <int>{
      for (final entry in raw)
        if (entry is int && entry >= 1 && entry <= 7) entry,
    };
    if (parsed.isEmpty) return defaultWeekdays;
    return Set<int>.unmodifiable(parsed);
  }
}

/// Whether local study reminders are supported on the current platform.
///
/// Currently Android-only (never web, desktop, or iOS).
bool canUseStudyReminders({bool isWeb = kIsWeb, TargetPlatform? platform}) {
  if (isWeb) return false;
  return (platform ?? defaultTargetPlatform) == TargetPlatform.android;
}

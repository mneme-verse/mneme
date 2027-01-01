import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/reminders/study_reminder_planner.dart';
import 'package:mneme/resources/app_settings_launcher.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Android notification channel identifier for study reminders.
const String studyReminderChannelId = 'mneme_study_reminders';

/// Android monochrome drawable icon used for study reminder notifications.
const String studyReminderNotificationIcon = '@drawable/ic_notification_lyre';

/// Supplies study state and built-in corpus titles to [StudyReminderService].
abstract class StudyReminderDataSource {
  Future<List<StudyChunk>> loadChunks();
  Future<List<StudyCard>> loadCards();
  Future<int> loadNewLearnedToday(DateTime now);
  Future<String?> loadCorpusPoemTitle(String poemKey);
}

/// Platform notification adapter wrapped by [StudyReminderService].
abstract class StudyReminderBackend {
  Future<void> initialize(void Function(String? payload) onTap);
  Future<bool> requestPermission();
  Future<bool> areNotificationsEnabled();
  Future<String?> consumeLaunchPayload();
  Future<void> cancelIds(List<int> ids);
  Future<void> schedule(
    PlannedStudyReminder reminder, {
    required String channelName,
    required String channelDescription,
    String? timeZoneId,
  });
}

// coverage:ignore-start
/// Queries Android for the device's IANA time zone ID via the shared channel.
Future<String?> defaultResolveLocalTimeZone({MethodChannel? channel}) async {
  final target = channel ?? defaultAppSettingsChannel;
  try {
    return await target.invokeMethod<String>('getLocalTimeZone');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// Production [StudyReminderBackend] backed by `flutter_local_notifications`.
class FlutterLocalNotificationsReminderBackend implements StudyReminderBackend {
  FlutterLocalNotificationsReminderBackend({
    FlutterLocalNotificationsPlugin? plugin,
  }) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  static bool _timeZonesInitialized = false;

  void _ensureTimeZonesInitialized() {
    if (_timeZonesInitialized) return;
    tzdata.initializeTimeZones();
    _timeZonesInitialized = true;
  }

  AndroidFlutterLocalNotificationsPlugin? get _androidPlugin => _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();

  @override
  Future<void> initialize(void Function(String? payload) onTap) async {
    _ensureTimeZonesInitialized();
    const settings = InitializationSettings(
      android: AndroidInitializationSettings(studyReminderNotificationIcon),
    );
    await _plugin.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (response) => onTap(response.payload),
    );
  }

  @override
  Future<bool> requestPermission() async {
    return await _androidPlugin?.requestNotificationsPermission() ?? false;
  }

  @override
  Future<bool> areNotificationsEnabled() async {
    return await _androidPlugin?.areNotificationsEnabled() ?? false;
  }

  @override
  Future<String?> consumeLaunchPayload() async {
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details?.didNotificationLaunchApp != true) return null;
    return details?.notificationResponse?.payload;
  }

  @override
  Future<void> cancelIds(List<int> ids) async {
    for (final id in ids) {
      await _plugin.cancel(id: id);
    }
  }

  @override
  Future<void> schedule(
    PlannedStudyReminder reminder, {
    required String channelName,
    required String channelDescription,
    String? timeZoneId,
  }) async {
    _ensureTimeZonesInitialized();
    final location = _resolveLocation(timeZoneId);
    final scheduledDate = tz.TZDateTime.from(
      reminder.scheduledAt.toUtc(),
      location,
    );
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        studyReminderChannelId,
        channelName,
        channelDescription: channelDescription,
        icon: studyReminderNotificationIcon,
        visibility: NotificationVisibility.private,
      ),
    );
    await _plugin.zonedSchedule(
      id: reminder.id,
      title: reminder.title,
      body: reminder.body,
      scheduledDate: scheduledDate,
      notificationDetails: details,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: reminder.payload,
    );
  }

  tz.Location _resolveLocation(String? timeZoneId) {
    if (timeZoneId == null || timeZoneId.isEmpty) return tz.UTC;
    try {
      return tz.getLocation(timeZoneId);
    } on tz.LocationNotFoundException {
      return tz.UTC;
    }
  }
}
// coverage:ignore-end

/// Orchestrates local study reminder initialization, permissions, launch
/// deep links, and non-destructive rolling-slot rescheduling.
class StudyReminderService {
  StudyReminderService({
    required this._backend,
    this.onDiagnosticError,
    bool Function()? isSupported,
    Future<String?> Function()? timeZoneResolver,
  }) : _isSupported = isSupported ?? canUseStudyReminders,
       _timeZoneResolver = timeZoneResolver ?? defaultResolveLocalTimeZone;

  final StudyReminderBackend _backend;
  final void Function(String code, Object error, StackTrace stackTrace)?
  onDiagnosticError;
  final bool Function() _isSupported;
  final Future<String?> Function() _timeZoneResolver;

  final StreamController<void> _openDueController =
      StreamController<void>.broadcast();
  bool _initialized = false;
  bool _disposed = false;
  bool _launchPayloadConsumed = false;

  /// Broadcast stream firing when a user taps a reminder notification.
  Stream<void> get onOpenDue => _openDueController.stream;

  /// Initializes the underlying notification backend once on supported
  /// platforms.
  Future<void> initialize() async {
    if (!_isSupported() || _initialized || _disposed) return;
    try {
      await _backend.initialize(_handleNotificationTap);
      _initialized = true;
    } on Object catch (error, stackTrace) {
      onDiagnosticError?.call('reminder_init_failed', error, stackTrace);
    }
  }

  /// Checks once per service lifetime whether the app was launched from a
  /// reminder notification targeting due items.
  Future<bool> consumeLaunchOpenDue() async {
    if (!_isSupported() || _disposed || _launchPayloadConsumed) return false;
    _launchPayloadConsumed = true;
    try {
      final payload = await _backend.consumeLaunchPayload();
      return payload == studyReminderPayloadOpenDue;
    } on Object catch (error, stackTrace) {
      onDiagnosticError?.call(
        'reminder_launch_payload_failed',
        error,
        stackTrace,
      );
      return false;
    }
  }

  /// Requests OS notification permission when supported.
  Future<bool> requestPermission() async {
    if (!_isSupported() || _disposed) return false;
    try {
      return await _backend.requestPermission();
    } on Object catch (error, stackTrace) {
      onDiagnosticError?.call(
        'reminder_permission_request_failed',
        error,
        stackTrace,
      );
      return false;
    }
  }

  /// Returns whether OS notifications are currently enabled for this app.
  Future<bool> areNotificationsEnabled() async {
    if (!_isSupported() || _disposed) return false;
    try {
      return await _backend.areNotificationsEnabled();
    } on Object catch (error, stackTrace) {
      onDiagnosticError?.call(
        'reminder_permission_check_failed',
        error,
        stackTrace,
      );
      return false;
    }
  }

  /// Cancels all rolling reminder slots.
  Future<void> cancelAll() async {
    if (!_isSupported() || _disposed) return;
    try {
      await _backend.cancelIds(studyReminderNotificationIds);
    } on Object catch (error, stackTrace) {
      onDiagnosticError?.call('reminder_cancel_failed', error, stackTrace);
    }
  }

  /// Recomputes and syncs the rolling 3-slot reminder window.
  ///
  /// Overwrites active notification IDs in place and cancels only unused tail
  /// slots so a transient failure never leaves all reminders cleared.
  Future<void> sync({
    required StudyReminderConfig config,
    required StudyReminderDataSource dataSource,
    required int dailyNewChunkLimit,
    required StudyReminderStrings strings,
    DateTime? now,
  }) async {
    if (!_isSupported() || _disposed) return;
    if (!config.enabled || config.weekdays.isEmpty) {
      await cancelAll();
      return;
    }

    try {
      final effectiveNow = now ?? DateTime.now();
      final chunks = await dataSource.loadChunks();
      final cards = await dataSource.loadCards();
      final newLearnedToday = await dataSource.loadNewLearnedToday(
        effectiveNow,
      );

      final corpusKeys = <String>{
        for (final chunk in chunks)
          if (!isUserPoemKey(chunk.poemKey)) chunk.poemKey,
        for (final card in cards)
          if (!isUserPoemKey(card.poemKey)) card.poemKey,
      };
      final titlesByKey = <String, String>{};
      for (final key in corpusKeys) {
        final title = await dataSource.loadCorpusPoemTitle(key);
        final trimmed = title?.trim();
        if (trimmed != null && trimmed.isNotEmpty) {
          titlesByKey[key] = trimmed;
        }
      }

      final planned = planUpcomingReminders(
        config: config,
        chunks: chunks,
        wholePoemCards: cards,
        corpusPoemTitlesByKey: titlesByKey,
        dailyNewChunkLimit: dailyNewChunkLimit,
        newLearnedToday: newLearnedToday,
        strings: strings,
        now: effectiveNow,
      );
      if (planned.isEmpty) {
        await _backend.cancelIds(studyReminderNotificationIds);
        return;
      }

      final timeZoneId = await _timeZoneResolver();
      for (final reminder in planned) {
        await _backend.schedule(
          reminder,
          channelName: strings.channelName,
          channelDescription: strings.channelDescription,
          timeZoneId: timeZoneId,
        );
      }

      final activeIds = <int>{for (final reminder in planned) reminder.id};
      final unusedIds = <int>[
        for (final id in studyReminderNotificationIds)
          if (!activeIds.contains(id)) id,
      ];
      if (unusedIds.isNotEmpty) {
        await _backend.cancelIds(unusedIds);
      }
    } on Object catch (error, stackTrace) {
      onDiagnosticError?.call('reminder_sync_failed', error, stackTrace);
    }
  }

  /// Releases the notification tap stream controller.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_openDueController.close());
  }

  void _handleNotificationTap(String? payload) {
    if (_disposed || payload != studyReminderPayloadOpenDue) return;
    _openDueController.add(null);
  }
}

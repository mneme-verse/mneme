import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/reminders/study_reminder_planner.dart';
import 'package:mneme/features/reminders/study_reminder_service.dart';

class _FakeBackend implements StudyReminderBackend {
  final List<String> events = <String>[];
  final List<PlannedStudyReminder> scheduled = <PlannedStudyReminder>[];
  final List<List<int>> canceledBatches = <List<int>>[];
  final List<String?> timeZones = <String?>[];
  final List<String> channelNames = <String>[];
  final List<String> channelDescriptions = <String>[];

  void Function(String? payload)? onTap;
  String? launchPayload;
  bool permissionGranted = true;
  bool notificationsEnabled = true;
  bool exactAlarmsAllowed = false;
  int pendingCount = 0;
  int testNotificationCalls = 0;

  Error? initError;
  Error? launchError;
  Error? requestPermissionError;
  Error? checkEnabledError;
  Error? checkExactError;
  Error? requestExactError;
  Error? pendingCountError;
  Error? testNotificationError;
  Error? cancelError;
  Error? scheduleError;

  @override
  Future<void> initialize(void Function(String? payload) onTap) async {
    events.add('initialize');
    if (initError != null) throw initError!;
    this.onTap = onTap;
  }

  @override
  Future<bool> requestPermission() async {
    events.add('requestPermission');
    if (requestPermissionError != null) throw requestPermissionError!;
    return permissionGranted;
  }

  @override
  Future<bool> areNotificationsEnabled() async {
    events.add('areNotificationsEnabled');
    if (checkEnabledError != null) throw checkEnabledError!;
    return notificationsEnabled;
  }

  @override
  Future<bool> canScheduleExactAlarms() async {
    events.add('canScheduleExactAlarms');
    if (checkExactError != null) throw checkExactError!;
    return exactAlarmsAllowed;
  }

  @override
  Future<bool> requestExactAlarmsPermission() async {
    events.add('requestExactAlarmsPermission');
    if (requestExactError != null) throw requestExactError!;
    return exactAlarmsAllowed;
  }

  @override
  Future<int> pendingNotificationCount() async {
    events.add('pendingNotificationCount');
    if (pendingCountError != null) throw pendingCountError!;
    return pendingCount;
  }

  @override
  Future<String?> consumeLaunchPayload() async {
    events.add('consumeLaunchPayload');
    if (launchError != null) throw launchError!;
    return launchPayload;
  }

  @override
  Future<void> cancelIds(List<int> ids) async {
    events.add('cancel:${ids.join(",")}');
    if (cancelError != null) throw cancelError!;
    canceledBatches.add(List<int>.from(ids));
  }

  @override
  Future<void> schedule(
    PlannedStudyReminder reminder, {
    required String channelName,
    required String channelDescription,
    String? timeZoneId,
  }) async {
    events.add('schedule:${reminder.id}');
    if (scheduleError != null) throw scheduleError!;
    scheduled.add(reminder);
    channelNames.add(channelName);
    channelDescriptions.add(channelDescription);
    timeZones.add(timeZoneId);
  }

  @override
  Future<void> showTestNotification({
    required String title,
    required String body,
    required String channelName,
    required String channelDescription,
  }) async {
    events.add('showTestNotification');
    if (testNotificationError != null) throw testNotificationError!;
    testNotificationCalls++;
  }
}

class _FakeDataSource implements StudyReminderDataSource {
  _FakeDataSource({
    this.chunks = const <StudyChunk>[],
    this.cards = const <StudyCard>[],
    this.titles = const <String, String?>{},
  });

  final List<StudyChunk> chunks;
  final List<StudyCard> cards;
  final Map<String, String?> titles;
  final List<String> titleLookups = <String>[];
  int loadChunksCalls = 0;

  @override
  Future<List<StudyChunk>> loadChunks() async {
    loadChunksCalls++;
    return chunks;
  }

  @override
  Future<List<StudyCard>> loadCards() async => cards;

  @override
  Future<int> loadNewLearnedToday(DateTime now) async => 0;

  @override
  Future<String?> loadCorpusPoemTitle(String poemKey) async {
    titleLookups.add(poemKey);
    return titles[poemKey];
  }
}

StudyChunk _chunk(String poemKey, DateTime dueAt) => StudyChunk(
  id: 1,
  poemKey: poemKey,
  chunkIndex: 0,
  startToken: 0,
  endToken: 4,
  startLine: 0,
  endLine: 0,
  excerpt: 'Line',
  status: 'mastered',
  wrongWordsCount: 0,
  totalWordsCount: 4,
  lastScore: 1,
  state: 1,
  dueMillis: dueAt.millisecondsSinceEpoch,
  lastReviewMillis: 1,
  updatedAtMillis: dueAt.millisecondsSinceEpoch,
);

StudyCard _card(String poemKey, DateTime dueAt) => StudyCard(
  id: 1,
  poemKey: poemKey,
  state: 1,
  dueMillis: dueAt.millisecondsSinceEpoch,
);

const _strings = StudyReminderStrings(
  channelName: 'Reminders',
  channelDescription: 'Due study items',
  title: 'Practice',
  bodyWithPoem: _bodyWithPoem,
  bodyNeutral: _bodyNeutral,
);

String _bodyWithPoem(int count, String title) => '$count: $title';
String _bodyNeutral(int count) => '$count due';

void main() {
  final now = DateTime(2026, 12, 29, 10); // Tue

  group('StudyReminderService', () {
    test('is a safe no-op when platform is unsupported', () async {
      final backend = _FakeBackend();
      final dataSource = _FakeDataSource();
      final service = StudyReminderService(
        backend: backend,
        isSupported: () => false,
        timeZoneResolver: () async => 'Europe/Helsinki',
      );
      addTearDown(service.dispose);

      await service.initialize();
      expect(await service.consumeLaunchOpenDue(), isFalse);
      expect(await service.requestPermission(), isFalse);
      expect(await service.areNotificationsEnabled(), isFalse);
      await service.cancelAll();
      await service.sync(
        config: const StudyReminderConfig(enabled: true),
        dataSource: dataSource,
        dailyNewChunkLimit: 3,
        strings: _strings,
        now: now,
      );

      expect(backend.events, isEmpty);
      expect(dataSource.loadChunksCalls, 0);
    });

    test('initializes once and emits only for open_due taps', () async {
      final backend = _FakeBackend();
      final service = StudyReminderService(
        backend: backend,
        isSupported: () => true,
        timeZoneResolver: () async => 'Europe/Helsinki',
      );
      var taps = 0;
      final sub = service.onOpenDue.listen((_) => taps++);
      addTearDown(() async {
        await sub.cancel();
        service.dispose();
      });

      await service.initialize();
      await service.initialize();
      expect(backend.events, <String>['initialize']);

      backend.onTap?.call(null);
      backend.onTap?.call('other');
      backend.onTap?.call(studyReminderPayloadOpenDue);
      await pumpEventQueue();
      expect(taps, 1);

      service
        ..dispose()
        ..dispose();
      backend.onTap?.call(studyReminderPayloadOpenDue);
      await pumpEventQueue();
      expect(taps, 1);
    });

    test('deduplicates consumeLaunchOpenDue and checks payload', () async {
      final openBackend = _FakeBackend()
        ..launchPayload = studyReminderPayloadOpenDue;
      final openService = StudyReminderService(
        backend: openBackend,
        isSupported: () => true,
        timeZoneResolver: () async => 'UTC',
      );
      addTearDown(openService.dispose);

      expect(await openService.consumeLaunchOpenDue(), isTrue);
      expect(await openService.consumeLaunchOpenDue(), isFalse);
      expect(openBackend.events, <String>['consumeLaunchPayload']);

      final otherBackend = _FakeBackend()..launchPayload = 'unrelated';
      final otherService = StudyReminderService(
        backend: otherBackend,
        isSupported: () => true,
        timeZoneResolver: () async => 'UTC',
      );
      addTearDown(otherService.dispose);

      expect(await otherService.consumeLaunchOpenDue(), isFalse);
    });

    test('forwards permission checks and cancelAll to backend', () async {
      final backend = _FakeBackend()
        ..permissionGranted = true
        ..notificationsEnabled = false;
      final service = StudyReminderService(
        backend: backend,
        isSupported: () => true,
        timeZoneResolver: () async => 'UTC',
      );
      addTearDown(service.dispose);

      expect(await service.requestPermission(), isTrue);
      expect(await service.areNotificationsEnabled(), isFalse);
      await service.cancelAll();

      expect(backend.events, <String>[
        'requestPermission',
        'areNotificationsEnabled',
        'cancel:2101,2102,2103',
      ]);
    });

    test(
      'cancels all when disabled or weekdays empty without loading',
      () async {
        final backend = _FakeBackend();
        final dataSource = _FakeDataSource();
        final service = StudyReminderService(
          backend: backend,
          isSupported: () => true,
          timeZoneResolver: () async => 'UTC',
        );
        addTearDown(service.dispose);

        await service.sync(
          config: const StudyReminderConfig(),
          dataSource: dataSource,
          dailyNewChunkLimit: 3,
          strings: _strings,
          now: now,
        );
        await service.sync(
          config: const StudyReminderConfig(enabled: true, weekdays: <int>{}),
          dataSource: dataSource,
          dailyNewChunkLimit: 3,
          strings: _strings,
          now: now,
        );

        expect(dataSource.loadChunksCalls, 0);
        expect(backend.canceledBatches, <List<int>>[
          studyReminderNotificationIds,
          studyReminderNotificationIds,
        ]);
      },
    );

    test('cancels all when nothing is due across scan window', () async {
      final backend = _FakeBackend();
      final dataSource = _FakeDataSource();
      final service = StudyReminderService(
        backend: backend,
        isSupported: () => true,
        timeZoneResolver: () async => 'UTC',
      );
      addTearDown(service.dispose);

      await service.sync(
        config: const StudyReminderConfig(enabled: true),
        dataSource: dataSource,
        dailyNewChunkLimit: 3,
        strings: _strings,
        now: now,
      );

      expect(backend.scheduled, isEmpty);
      expect(backend.events, <String>[
        'initialize',
        'canScheduleExactAlarms',
        'cancel:2101,2102,2103',
      ]);
    });

    test(
      'overwrites active slots first, cancels tail only, and skips user keys',
      () async {
        final backend = _FakeBackend();
        final dataSource = _FakeDataSource(
          chunks: <StudyChunk>[
            _chunk('user:private_chunk', now),
            _chunk('ru:public', now),
          ],
          cards: <StudyCard>[
            _card('user:private_card', now),
            _card('en:card_blank', now),
          ],
          titles: const <String, String?>{
            'user:private_chunk': 'Secret Chunk',
            'user:private_card': 'Secret Card',
            'ru:public': '  Public Verse  ',
            'en:card_blank': '   ',
          },
        );
        final service = StudyReminderService(
          backend: backend,
          isSupported: () => true,
          timeZoneResolver: () async => 'Europe/Helsinki',
        );
        addTearDown(service.dispose);

        await service.sync(
          config: const StudyReminderConfig(
            enabled: true,
            weekdays: <int>{2, 3}, // Tue, Wed -> 2 slots in 14d? No, 4 -> cap 3
          ),
          dataSource: dataSource,
          dailyNewChunkLimit: 3,
          strings: _strings,
          now: now,
        );

        // Full 3-slot window skips cancel completely.
        expect(backend.events, <String>[
          'initialize',
          'canScheduleExactAlarms',
          'schedule:2101',
          'schedule:2102',
          'schedule:2103',
        ]);
        expect(backend.timeZones, <String?>[
          'Europe/Helsinki',
          'Europe/Helsinki',
          'Europe/Helsinki',
        ]);
        expect(backend.channelNames.first, 'Reminders');
        expect(backend.channelDescriptions.first, 'Due study items');
        expect(backend.scheduled.first.body, '4: Public Verse');
        expect(
          dataSource.titleLookups,
          isNot(contains('user:private_chunk')),
        );
        expect(
          dataSource.titleLookups,
          isNot(contains('user:private_card')),
        );
        expect(
          dataSource.titleLookups,
          containsAll(<String>[
            'ru:public',
            'en:card_blank',
          ]),
        );

        // Single matching weekday in 14 days yields 2 slots -> tail 2103 only.
        final tailBackend = _FakeBackend();
        final tailService = StudyReminderService(
          backend: tailBackend,
          isSupported: () => true,
          timeZoneResolver: () async => 'UTC',
        );
        addTearDown(tailService.dispose);

        await tailService.sync(
          config: const StudyReminderConfig(
            enabled: true,
            weekdays: <int>{2},
          ),
          dataSource: dataSource,
          dailyNewChunkLimit: 3,
          strings: _strings,
          now: now,
        );

        expect(tailBackend.events, <String>[
          'initialize',
          'canScheduleExactAlarms',
          'schedule:2101',
          'schedule:2102',
          'cancel:2103',
        ]);
      },
    );

    test('sync supports default now parameter', () async {
      final backend = _FakeBackend();
      final dataSource = _FakeDataSource(
        chunks: <StudyChunk>[
          _chunk('ru:now', DateTime.now().subtract(const Duration(days: 1))),
        ],
        titles: const <String, String?>{'ru:now': 'Now Poem'},
      );
      final service = StudyReminderService(
        backend: backend,
        isSupported: () => true,
        timeZoneResolver: () async => null,
      );
      addTearDown(service.dispose);

      await service.sync(
        config: const StudyReminderConfig(enabled: true),
        dataSource: dataSource,
        dailyNewChunkLimit: 3,
        strings: _strings,
      );

      expect(backend.scheduled, hasLength(3));
      expect(backend.timeZones.first, isNull);
    });

    test(
      'forwards backend errors to onDiagnosticError without crashing',
      () async {
        final recorded = <String>[];
        final backend = _FakeBackend()
          ..initError = StateError('init')
          ..launchError = StateError('launch')
          ..requestPermissionError = StateError('perm')
          ..checkEnabledError = StateError('check')
          ..checkExactError = StateError('exact_check')
          ..requestExactError = StateError('exact_req')
          ..pendingCountError = StateError('pending')
          ..testNotificationError = StateError('test')
          ..cancelError = StateError('cancel')
          ..scheduleError = StateError('schedule');
        final service = StudyReminderService(
          backend: backend,
          isSupported: () => true,
          timeZoneResolver: () async => 'UTC',
          onDiagnosticError: (code, _, _) => recorded.add(code),
        );
        addTearDown(service.dispose);

        await service.initialize();
        expect(await service.consumeLaunchOpenDue(), isFalse);
        expect(await service.requestPermission(), isFalse);
        expect(await service.areNotificationsEnabled(), isFalse);
        expect(await service.canScheduleExactAlarms(), isFalse);
        expect(await service.requestExactAlarmsPermission(), isFalse);
        expect(await service.pendingNotificationCount(), isNull);
        expect(
          await service.sendTestNotification(
            strings: _strings,
            body: 'Test body',
          ),
          isFalse,
        );
        await service.cancelAll();
        await service.sync(
          config: const StudyReminderConfig(enabled: true),
          dataSource: _FakeDataSource(
            chunks: <StudyChunk>[_chunk('ru:1', now)],
          ),
          dailyNewChunkLimit: 3,
          strings: _strings,
          now: now,
        );

        expect(recorded, <String>[
          'reminder_init_failed',
          'reminder_launch_payload_failed',
          'reminder_permission_request_failed',
          'reminder_permission_check_failed',
          'reminder_exact_alarm_check_failed',
          'reminder_exact_alarm_request_failed',
          'reminder_pending_count_failed',
          'reminder_init_failed',
          'reminder_test_failed',
          'reminder_cancel_failed',
          'reminder_init_failed',
          'reminder_exact_alarm_check_failed',
          'reminder_sync_failed',
        ]);
      },
    );

    test(
      'tracks status, exact alarms, pending count, and test notification',
      () async {
        final backend = _FakeBackend()
          ..exactAlarmsAllowed = true
          ..pendingCount = 2;
        final service = StudyReminderService(
          backend: backend,
          isSupported: () => true,
          timeZoneResolver: () async => 'Europe/Helsinki',
        );
        addTearDown(service.dispose);

        expect(service.status.value.hasSynced, isFalse);
        expect(service.status.value.nextScheduledAt, isNull);
        expect(await service.canScheduleExactAlarms(), isTrue);
        expect(await service.requestExactAlarmsPermission(), isTrue);
        expect(await service.pendingNotificationCount(), 2);
        expect(
          await service.sendTestNotification(
            strings: _strings,
            body: 'Notifications work',
          ),
          isTrue,
        );
        expect(backend.testNotificationCalls, 1);

        await service.sync(
          config: const StudyReminderConfig(enabled: true),
          dataSource: _FakeDataSource(
            chunks: <StudyChunk>[_chunk('ru:1', now)],
          ),
          dailyNewChunkLimit: 3,
          strings: _strings,
          now: now,
        );
        expect(service.status.value.hasSynced, isTrue);
        expect(service.status.value.exactAlarmsAllowed, isTrue);
        expect(service.status.value.nextScheduledAt, isNotNull);

        await service.sync(
          config: const StudyReminderConfig(enabled: true),
          dataSource: _FakeDataSource(),
          dailyNewChunkLimit: 3,
          strings: _strings,
          now: now,
        );
        expect(service.status.value.hasSynced, isTrue);
        expect(service.status.value.nextScheduledAt, isNull);

        await service.cancelAll();
        expect(service.status.value.nextScheduledAt, isNull);
        expect(studyReminderNotificationIcon, 'ic_notification_lyre');

        final unsupported = StudyReminderService(
          backend: backend,
          isSupported: () => false,
        );
        addTearDown(unsupported.dispose);
        expect(await unsupported.canScheduleExactAlarms(), isFalse);
        expect(await unsupported.requestExactAlarmsPermission(), isFalse);
        expect(await unsupported.pendingNotificationCount(), isNull);
        expect(
          await unsupported.sendTestNotification(
            strings: _strings,
            body: 'noop',
          ),
          isFalse,
        );
      },
    );
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';

class _MemoryStorage implements DiagnosticLogStorage {
  _MemoryStorage({this.initial});

  String? initial;
  String? lastWritten;
  int clearCalls = 0;
  bool throwOnRead = false;
  bool throwOnWrite = false;
  bool throwOnClear = false;
  Completer<String?>? readCompleter;

  @override
  Future<String?> read() async {
    if (throwOnRead) throw StateError('read failed');
    if (readCompleter != null) return readCompleter!.future;
    return initial;
  }

  @override
  Future<void> write(String contents) async {
    if (throwOnWrite) throw StateError('write failed');
    lastWritten = contents;
    initial = contents;
  }

  @override
  Future<void> clear() async {
    clearCalls++;
    if (throwOnClear) throw StateError('clear failed');
    initial = null;
    lastWritten = null;
  }
}

void main() {
  group('PlatformDiagnosticLogStorage', () {
    test('reads null when missing, writes, reads back, and clears', () async {
      final tempDir = await Directory.systemTemp.createTemp('mneme_diag_test_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final storage = PlatformDiagnosticLogStorage(
        directoryProvider: () async => Directory('${tempDir.path}/nested'),
      );

      expect(await storage.read(), isNull);
      await storage.write('[{"code":"ok"}]');
      expect(await storage.read(), '[{"code":"ok"}]');

      final file = File(
        '${tempDir.path}/nested/${PlatformDiagnosticLogStorage.fileName}',
      );
      expect(file.existsSync(), isTrue);

      await storage.clear();
      expect(file.existsSync(), isFalse);
      expect(await storage.read(), isNull);

      // Clearing again when absent is a safe no-op.
      await storage.clear();
    });

    test('returns null on FileSystemException during read', () async {
      final tempDir = await Directory.systemTemp.createTemp('mneme_diag_fs_');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });
      // Create an unreadable file so existsSync() is true and readAsString()
      // throws FileSystemException.
      final unreadable = File(
        '${tempDir.path}/${PlatformDiagnosticLogStorage.fileName}',
      )..writeAsStringSync('[]');
      await Process.run('chmod', <String>['000', unreadable.path]);
      addTearDown(() async {
        await Process.run('chmod', <String>['600', unreadable.path]);
      });

      final storage = PlatformDiagnosticLogStorage(
        directoryProvider: () async => tempDir,
      );
      expect(await storage.read(), isNull);
    });

    test('createDiagnosticLogStorage returns IO implementation', () {
      expect(createDiagnosticLogStorage(), isA<PlatformDiagnosticLogStorage>());
    });
  });

  group('sanitizeDiagnosticText', () {
    test('redacts URL query strings and fragments', () {
      expect(
        sanitizeDiagnosticText(
          'GET https://example.com/api/v1?token=secret&a=1#frag failed',
        ),
        'GET https://example.com/api/v1?<redacted> failed',
      );
      expect(
        sanitizeDiagnosticText(
          'Open https://example.com/docs#private-section now',
        ),
        'Open https://example.com/docs#<redacted> now',
      );
    });

    test('redacts Unix, Android, file URI, and Windows paths', () {
      expect(
        sanitizeDiagnosticText(
          'missing /data/user/0/io.github.mneme/files/model.gguf',
        ),
        'missing <path>',
      );
      expect(
        sanitizeDiagnosticText('at /home/alice/poems/secret.txt'),
        'at <path>',
      );
      expect(
        sanitizeDiagnosticText('dir /storage/emulated/0/Download/a.bin'),
        'dir <path>',
      );
      expect(
        sanitizeDiagnosticText('custom /opt/custom/sub/file.dat'),
        'custom <path>',
      );
      expect(
        sanitizeDiagnosticText('uri file:///home/alice/secret.txt'),
        'uri <path>',
      );
      expect(
        sanitizeDiagnosticText(r'win C:\Users\Alice\Documents\poem.txt'),
        'win <path>',
      );
      expect(
        sanitizeDiagnosticText('win2 C:/Users/Alice/Documents/poem.txt'),
        'win2 <path>',
      );
    });

    test(
      'redacts long quoted text while keeping short quotes and contractions',
      () {
        const longLine =
            'Two roads diverged in a yellow wood and sorry I could';
        expect(
          sanitizeDiagnosticText('line "$longLine" error'),
          'line <redacted> error',
        );
        expect(
          sanitizeDiagnosticText("line '$longLine' error"),
          'line <redacted> error',
        );
        expect(
          sanitizeDiagnosticText('line «$longLine» error'),
          'line <redacted> error',
        );
        expect(
          sanitizeDiagnosticText(
            'short "ok" and can\'t fail because it didn\'t load',
          ),
          'short "ok" and can\'t fail because it didn\'t load',
        );
      },
    );

    test('collapses whitespace and truncates cleanly', () {
      expect(sanitizeDiagnosticText('  hello \n\t  world  '), 'hello world');
      expect(sanitizeDiagnosticText('abcdef', maxLength: 0), '');
      expect(sanitizeDiagnosticText('abcdef', maxLength: 1), '…');
      expect(sanitizeDiagnosticText('hello world', maxLength: 8), 'hello w…');
      expect(sanitizeDiagnosticText('exact', maxLength: 5), 'exact');
    });
  });

  group('DiagnosticEvent', () {
    test('round-trips JSON with and without stackPreview', () {
      final ts = DateTime.utc(2026, 12, 29, 12);
      final withStack = DiagnosticEvent(
        timestampUtc: ts,
        category: DiagnosticCategory.speech,
        code: 'load_failed',
        summary: 'model load failed',
        stackPreview: '#0 foo',
      );
      final decoded = DiagnosticEvent.fromJson(withStack.toJson());
      expect(decoded, isNotNull);
      expect(decoded!.timestampUtc, ts);
      expect(decoded.category, DiagnosticCategory.speech);
      expect(decoded.code, 'load_failed');
      expect(decoded.summary, 'model load failed');
      expect(decoded.stackPreview, '#0 foo');

      final withoutStack = DiagnosticEvent(
        timestampUtc: ts,
        category: DiagnosticCategory.reminder,
        code: 'scheduled',
        summary: 'ok',
      );
      final json = withoutStack.toJson();
      expect(json.containsKey('stackPreview'), isFalse);
      final decoded2 = DiagnosticEvent.fromJson(json);
      expect(decoded2!.stackPreview, isNull);
    });

    test('defensively rejects malformed JSON and sanitizes valid fields', () {
      expect(DiagnosticEvent.fromJson('not-a-map'), isNull);
      expect(DiagnosticEvent.fromJson(<String, Object?>{}), isNull);
      expect(
        DiagnosticEvent.fromJson(<String, Object?>{
          'timestampUtc': 'not-a-date',
          'category': 'audio',
          'code': 'x',
          'summary': 'y',
        }),
        isNull,
      );

      final parsed = DiagnosticEvent.fromJson(<String, Object?>{
        'timestampUtc': '2026-12-29T12:00:00Z',
        'category': 'future_category',
        'code': '   ',
        'summary': 'failed /home/bob/secret.txt',
        'stackPreview': '   ',
      });
      expect(parsed, isNotNull);
      expect(parsed!.category, DiagnosticCategory.app);
      expect(parsed.code, 'unknown');
      expect(parsed.summary, 'failed <path>');
      expect(parsed.stackPreview, isNull);
    });
  });

  group('DiagnosticLogStore', () {
    test('records newest first, sanitizes, notifies, and caps at 50', () async {
      var tick = 0;
      final storage = _MemoryStorage();
      final store = DiagnosticLogStore(
        storage: storage,
        clock: () => DateTime.utc(2026, 12, 29, 10, 0, tick++),
      );
      var notifications = 0;
      store.addListener(() => notifications++);

      expect(store.entries, isEmpty);
      expect(
        () => store.entries.add(
          DiagnosticEvent(
            timestampUtc: DateTime.utc(2026),
            category: DiagnosticCategory.app,
            code: 'x',
            summary: 'y',
          ),
        ),
        throwsUnsupportedError,
      );

      for (var i = 0; i < DiagnosticLogStore.maxEntries + 5; i++) {
        store.record(
          category: DiagnosticCategory.audio,
          code: i == 0 ? '   ' : 'err_$i',
          summary: 'detail /data/user/0/app/f$i.bin',
          stackPreview: i == 1
              ? '   '
              : (i == 2 ? 'frame /home/u/a.dart' : null),
        );
      }
      await store.flush();

      expect(store.entries.length, DiagnosticLogStore.maxEntries);
      expect(store.entries.first.code, 'err_54');
      expect(store.entries.first.summary, 'detail <path>');
      expect(notifications, DiagnosticLogStore.maxEntries + 5);
      expect(storage.lastWritten, isNotNull);
      expect(storage.lastWritten, isNot(contains('/data/user/0')));
      expect(storage.lastWritten, isNot(contains('/home/u')));

      // Verify empty code / stack normalization directly.
      store.record(
        category: DiagnosticCategory.bloc,
        code: '',
        summary: 'empty code test',
        stackPreview: '   ',
      );
      expect(store.entries.first.code, 'unknown');
      expect(store.entries.first.stackPreview, isNull);
    });

    test('loads valid entries, ignores corrupt payloads, and merges', () async {
      final t1 = DateTime.utc(2026, 12, 29, 9);
      final t2 = DateTime.utc(2026, 12, 29, 10);
      final t3 = DateTime.utc(2026, 12, 29, 11);
      final encoded = jsonEncode(<Object?>[
        DiagnosticEvent(
          timestampUtc: t1,
          category: DiagnosticCategory.download,
          code: 'old',
          summary: 'older',
        ).toJson(),
        'bad-entry',
        DiagnosticEvent(
          timestampUtc: t3,
          category: DiagnosticCategory.app,
          code: 'newest',
          summary: 'newest event',
        ).toJson(),
      ]);

      final readCompleter = Completer<String?>();
      final storage = _MemoryStorage()..readCompleter = readCompleter;
      final store = DiagnosticLogStore(
        storage: storage,
        clock: () => t2,
      );

      final loadFuture = store.load();
      store.record(
        category: DiagnosticCategory.speech,
        code: 'mid',
        summary: 'recorded during load',
      );
      readCompleter.complete(encoded);
      await loadFuture;
      await store.flush();

      expect(store.entries.map((e) => e.code).toList(), [
        'newest',
        'mid',
        'old',
      ]);

      // Empty, corrupt JSON, non-list JSON, and read failure are ignored.
      for (final badStorage in <_MemoryStorage>[
        _MemoryStorage(initial: '   '),
        _MemoryStorage(initial: '{not-json'),
        _MemoryStorage(initial: '{"not":"a-list"}'),
        _MemoryStorage()..throwOnRead = true,
      ]) {
        final s = DiagnosticLogStore(storage: badStorage);
        await s.load();
        expect(s.entries, isEmpty);
      }
    });

    test(
      'clears memory and storage and swallows persistence failures',
      () async {
        final storage = _MemoryStorage()..throwOnWrite = true;
        final store = DiagnosticLogStore(storage: storage);
        var notifications = 0;
        store
          ..addListener(() => notifications++)
          ..record(
            category: DiagnosticCategory.reminder,
            code: 'boom',
            summary: 'write will fail',
          );
        await store.flush();
        expect(store.entries, hasLength(1));

        storage.throwOnClear = true;
        await store.clear();
        expect(store.entries, isEmpty);
        expect(storage.clearCalls, 1);
        expect(notifications, 2);
      },
    );
  });
}

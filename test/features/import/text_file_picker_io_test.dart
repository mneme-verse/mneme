import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/import/text_file_picker_io.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('io.github.mneme_verse.mneme/picker_test');
  TestDefaultBinaryMessenger getMessenger() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    getMessenger().setMockMethodCallHandler(channel, null);
  });

  group('pickTextFileImpl', () {
    test('handles Android SAF responses', () async {
      Object? reply;
      getMessenger().setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'pickTextFile');
        return reply;
      });

      reply = null;
      expect(
        await pickTextFileImpl(
          isAndroid: true,
          isLinux: false,
          channel: channel,
        ),
        isNull,
      );

      reply = {'name': 'a.txt'};
      expect(
        await pickTextFileImpl(
          isAndroid: true,
          isLinux: false,
          channel: channel,
        ),
        isNull,
      );

      final bytes = Uint8List.fromList([72, 105]);
      reply = {'name': 'poem.txt', 'bytes': bytes};
      final picked = await pickTextFileImpl(
        isAndroid: true,
        isLinux: false,
        channel: channel,
      );
      expect(picked?.fileName, 'poem.txt');
      expect(picked?.bytes, bytes);
    });

    test(
      'handles Linux zenity, kdialog fallback, size limit, and errors',
      () async {
        final dir = await Directory.systemTemp.createTemp('mneme_picker_test_');
        addTearDown(() => dir.delete(recursive: true));

        final small = File('${dir.path}/poem.txt')..writeAsStringSync('hello');
        final pickedZenity = await pickTextFileImpl(
          isAndroid: false,
          isLinux: true,
          runProcess: (exe, args) async {
            expect(exe, 'zenity');
            return ProcessResult(0, 0, '${small.path}\n', '');
          },
        );
        expect(pickedZenity?.fileName, 'poem.txt');
        expect(String.fromCharCodes(pickedZenity!.bytes), 'hello');

        final cancelledZenity = await pickTextFileImpl(
          isAndroid: false,
          isLinux: true,
          runProcess: (exe, args) async => ProcessResult(0, 1, '', ''),
        );
        expect(cancelledZenity, isNull);

        final huge = File('${dir.path}/huge.txt');
        final raf = await huge.open(mode: FileMode.write);
        await raf.truncate(maxImportedFileBytes + 1);
        await raf.close();
        await expectLater(
          pickTextFileImpl(
            isAndroid: false,
            isLinux: true,
            runProcess: (exe, args) async => ProcessResult(0, 0, huge.path, ''),
          ),
          throwsFormatException,
        );

        final pickedKdialog = await pickTextFileImpl(
          isAndroid: false,
          isLinux: true,
          runProcess: (exe, args) async {
            if (exe == 'zenity') {
              throw const ProcessException('zenity', [], 'not found');
            }
            expect(exe, 'kdialog');
            return ProcessResult(0, 0, '${small.path}\n', '');
          },
        );
        expect(pickedKdialog?.fileName, 'poem.txt');

        final cancelledKdialog = await pickTextFileImpl(
          isAndroid: false,
          isLinux: true,
          runProcess: (exe, args) async {
            if (exe == 'zenity') {
              throw const ProcessException('zenity', [], 'not found');
            }
            return ProcessResult(0, 1, '', '');
          },
        );
        expect(cancelledKdialog, isNull);

        await expectLater(
          pickTextFileImpl(
            isAndroid: false,
            isLinux: true,
            runProcess: (exe, args) async {
              throw ProcessException(exe, args, 'not found');
            },
          ),
          throwsA(isA<FileSystemException>()),
        );
      },
    );

    test('throws UnsupportedError on unsupported platforms', () async {
      await expectLater(
        pickTextFileImpl(isAndroid: false, isLinux: false),
        throwsUnsupportedError,
      );
    });

    test('uses default host platform detection', () async {
      if (Platform.isLinux) {
        final result = await pickTextFileImpl(
          runProcess: (exe, args) async => ProcessResult(0, 1, '', ''),
        );
        expect(result, isNull);
      }
    });
  });
}

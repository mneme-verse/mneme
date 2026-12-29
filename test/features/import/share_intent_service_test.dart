import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/features/import/share_intent_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName = 'io.github.mneme_verse.mneme/import.test';
  const channel = MethodChannel(channelName);
  const codec = StandardMethodCodec();

  TestDefaultBinaryMessenger getMessenger() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    getMessenger().setMockMethodCallHandler(channel, null);
  });

  group('ShareIntentService', () {
    test(
      'consumeInitialShare parses text, file, and invalid payloads',
      () async {
        final service = ShareIntentService(channel: channel);
        addTearDown(service.dispose);

        // MissingPluginException when no handler is registered.
        expect(await service.consumeInitialShare(), isNull);

        Object? nextResponse;
        var throwPlatform = false;
        getMessenger().setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'getInitialShare') return null;
          if (throwPlatform) throw PlatformException(code: 'ERR');
          return nextResponse;
        });

        nextResponse = {'kind': 'text', 'text': 'Hello world', 'subject': 'Hi'};
        final textShare = await service.consumeInitialShare();
        expect(textShare, isA<SharedText>());
        final sharedText = textShare! as SharedText;
        expect(sharedText.text, 'Hello world');
        expect(sharedText.subject, 'Hi');

        nextResponse = {'kind': 'text', 'text': '   '};
        expect(await service.consumeInitialShare(), isNull);

        nextResponse = {'kind': 'text', 'text': null};
        expect(await service.consumeInitialShare(), isNull);

        final bytes = Uint8List.fromList([1, 2, 3]);
        nextResponse = {'kind': 'file', 'name': 'poem.txt', 'bytes': bytes};
        final fileShare = await service.consumeInitialShare();
        expect(fileShare, isA<SharedFile>());
        final sharedFile = fileShare! as SharedFile;
        expect(sharedFile.fileName, 'poem.txt');
        expect(sharedFile.bytes, bytes);

        nextResponse = {'kind': 'file', 'name': 'poem.txt'};
        expect(await service.consumeInitialShare(), isNull);

        nextResponse = {'kind': 'unknown'};
        expect(await service.consumeInitialShare(), isNull);

        nextResponse = null;
        expect(await service.consumeInitialShare(), isNull);

        throwPlatform = true;
        expect(await service.consumeInitialShare(), isNull);
      },
    );

    test(
      'streams incoming onShareReceived payloads and ignores others',
      () async {
        final service = ShareIntentService(channel: channel);
        addTearDown(service.dispose);

        final received = <IncomingShare>[];
        final sub = service.shares.listen(received.add);
        addTearDown(sub.cancel);

        Future<void> send(String method, Object? args) async {
          final data = codec.encodeMethodCall(MethodCall(method, args));
          await getMessenger().handlePlatformMessage(channelName, data, (_) {});
        }

        await send('otherMethod', {'kind': 'text', 'text': 'Ignored'});
        await send('onShareReceived', 'not-a-map');
        await send('onShareReceived', {'kind': 'text', 'text': '   '});
        await send('onShareReceived', {
          'kind': 'text',
          'text': 'Line one',
          'subject': 'Title',
        });
        final bytes = Uint8List.fromList([65, 66]);
        await send('onShareReceived', {
          'kind': 'file',
          'name': 'a.md',
          'bytes': bytes,
        });

        expect(received, hasLength(2));
        expect(received[0], isA<SharedText>());
        expect((received[0] as SharedText).text, 'Line one');
        expect(received[1], isA<SharedFile>());
        expect((received[1] as SharedFile).fileName, 'a.md');
      },
    );
  });
}

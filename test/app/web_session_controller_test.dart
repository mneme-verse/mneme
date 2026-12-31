import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/web_session_bridge.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';

class _FakeWebSessionBridge implements WebSessionBridge {
  _FakeWebSessionBridge({this.stored});

  String? stored;
  int writeCount = 0;
  final List<bool> busyEvents = <bool>[];
  void Function()? beforeReloadHandler;

  @override
  bool get isEnabled => true;

  @override
  String? read() => stored;

  @override
  void write(String json) {
    stored = json;
    writeCount++;
  }

  @override
  void setBusy({required bool busy}) {
    busyEvents.add(busy);
  }

  @override
  void setBeforeReloadHandler(void Function()? handler) {
    beforeReloadHandler = handler;
  }
}

void main() {
  test('NoopWebSessionBridge and platform factory are safe on IO', () {
    final bridge = createPlatformWebSessionBridge();
    expect(bridge, isA<NoopWebSessionBridge>());
    expect(bridge.isEnabled, isFalse);
    expect(bridge.read(), isNull);
    bridge
      ..write('{}')
      ..setBusy(busy: true)
      ..setBeforeReloadHandler(() {});

    final controller = WebSessionController();
    expect(controller.isEnabled, isFalse);
    expect(controller.peekPendingRestore(), isNull);
    controller
      ..updateHome((h) => h.copyWith(searchQuery: 'x'))
      ..flush()
      ..setBusy('download', busy: true)
      ..dispose();
  });

  test(
    'loads pending snapshot, suppresses writes during restore, and flushes',
    () {
      const initial = WebSessionState(
        home: HomeSessionState(searchQuery: 'poe', studyTab: 'mistakes'),
        routes: [SavedSettingsRoute()],
      );
      final bridge = _FakeWebSessionBridge(stored: initial.encode());
      final controller = WebSessionController(bridge: bridge);

      expect(controller.isEnabled, isTrue);
      expect(controller.peekPendingRestore(), equals(initial));
      expect(controller.state, equals(initial));
      expect(bridge.beforeReloadHandler, isNotNull);

      controller.beginRestore();
      expect(controller.peekPendingRestore(), isNull);

      // Writes are suppressed while restoring.
      final writesBefore = bridge.writeCount;
      controller
        ..updateHome((h) => h.copyWith(searchQuery: 'updated'))
        ..flush();
      expect(bridge.writeCount, writesBefore);

      controller.finishRestore();
      expect(bridge.writeCount, writesBefore + 1);
      expect(
        WebSessionState.tryDecode(bridge.stored)?.home.searchQuery,
        'updated',
      );

      // Dedup skips redundant writes.
      final writesAfterFinish = bridge.writeCount;
      controller.updateHome((h) => h);
      expect(bridge.writeCount, writesAfterFinish);

      var flushCalls = 0;
      void onFlush() => flushCalls++;
      controller.registerFlushCallback(onFlush);
      bridge.beforeReloadHandler!.call();
      expect(flushCalls, 1);

      controller
        ..unregisterFlushCallback(onFlush)
        ..flush();
      expect(flushCalls, 1);

      controller.dispose();
      expect(bridge.beforeReloadHandler, isNull);
      // Double dispose is a safe no-op.
      controller.dispose();
    },
  );

  test('manages route tokens cleanly', () {
    final bridge = _FakeWebSessionBridge();
    final controller = WebSessionController(bridge: bridge);

    final tokenA = controller.registerRoute(const SavedSettingsRoute());
    final tokenB = controller.registerRoute(
      const SavedReaderRoute(poemId: 1, poemKey: 'en:1', language: 'en'),
    );
    expect(controller.state.routes, hasLength(2));

    // Identical update is ignored.
    final writesBefore = bridge.writeCount;
    controller.updateRoute(tokenA, const SavedSettingsRoute());
    expect(bridge.writeCount, writesBefore);

    // Updating an unknown token is ignored.
    controller.updateRoute(Object(), const SavedSettingsRoute());
    expect(bridge.writeCount, writesBefore);

    // Mutating tokenB persists updated state.
    controller.updateRoute(
      tokenB,
      const SavedReaderRoute(
        poemId: 1,
        poemKey: 'en:1',
        language: 'en',
        reviewMode: true,
      ),
    );
    expect(
      (controller.state.routes[1] as SavedReaderRoute).reviewMode,
      isTrue,
    );

    controller.unregisterRoute(tokenA);
    expect(controller.state.routes, hasLength(1));
    controller.unregisterRoute(tokenA);
    expect(controller.state.routes, hasLength(1));

    controller.dispose();
  });

  test('pre-restore registerRoute does not overwrite saved routes', () {
    const initial = WebSessionState(
      home: HomeSessionState(searchQuery: 'raven'),
      routes: [SavedSettingsRoute()],
    );
    final bridge = _FakeWebSessionBridge(stored: initial.encode());
    final controller = WebSessionController(bridge: bridge);

    final writesBefore = bridge.writeCount;
    controller.registerRoute(
      const SavedReaderRoute(poemId: 1, poemKey: 'en:1', language: 'en'),
    );
    expect(bridge.writeCount, writesBefore);
    expect(controller.state.routes, const [SavedSettingsRoute()]);
    expect(controller.peekPendingRestore()?.routes, const [
      SavedSettingsRoute(),
    ]);

    controller
      ..beginRestore()
      ..finishRestore();
    expect(
      WebSessionState.tryDecode(bridge.stored)?.routes,
      const [SavedSettingsRoute()],
    );
    controller.dispose();
  });

  test('refcounts busy reasons and clears on dispose', () {
    final bridge = _FakeWebSessionBridge();
    final controller = WebSessionController(bridge: bridge)
      ..setBusy('a', busy: true);
    expect(controller.isBusy, isTrue);
    controller.setBusy('b', busy: true);
    expect(bridge.busyEvents, [true]);

    controller.setBusy('a', busy: false);
    expect(controller.isBusy, isTrue);
    expect(bridge.busyEvents, [true]);

    controller.setBusy('b', busy: false);
    expect(controller.isBusy, isFalse);
    expect(bridge.busyEvents, [true, false]);

    // Disposing while busy sends busy: false.
    controller
      ..setBusy('c', busy: true)
      ..dispose();
    expect(bridge.busyEvents, [true, false, true, false]);

    // Calling setBusy after dispose is ignored.
    controller.setBusy('d', busy: true);
    expect(bridge.busyEvents, [true, false, true, false]);
  });

  testWidgets('maybeReadWebSession returns null when absent', (tester) async {
    WebSessionController? found;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            found = maybeReadWebSession(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(found, isNull);
  });
}

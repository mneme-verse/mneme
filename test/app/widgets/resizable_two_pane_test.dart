import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/widgets/resizable_two_pane.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Widget wrap(
    Widget child, {
    double width = 1000,
    double height = 600,
    TextDirection textDirection = TextDirection.ltr,
    Locale locale = const Locale('en'),
  }) {
    return MaterialApp(
      theme: MnemeTheme.light(),
      locale: locale,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Directionality(
        textDirection: textDirection,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: height,
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  group('ResizableTwoPane.clampLeftWidth', () {
    test('keeps valid widths within bounds', () {
      expect(
        ResizableTwoPane.clampLeftWidth(
          desiredWidth: 420,
          totalWidth: 1200,
          minLeftWidth: 280,
          maxLeftWidth: 720,
          minRightWidth: 360,
        ),
        420,
      );
    });

    test('clamps below min and above max', () {
      expect(
        ResizableTwoPane.clampLeftWidth(
          desiredWidth: 100,
          totalWidth: 1200,
          minLeftWidth: 280,
          maxLeftWidth: 720,
          minRightWidth: 360,
        ),
        280,
      );
      expect(
        ResizableTwoPane.clampLeftWidth(
          desiredWidth: 900,
          totalWidth: 1200,
          minLeftWidth: 280,
          maxLeftWidth: 720,
          minRightWidth: 360,
        ),
        720,
      );
    });

    test('caps width to reserve minRightWidth and dividerWidth', () {
      expect(
        ResizableTwoPane.clampLeftWidth(
          desiredWidth: 700,
          totalWidth: 840,
          minLeftWidth: 280,
          maxLeftWidth: 720,
          minRightWidth: 360,
        ),
        479,
      );
    });

    test('falls back to minLeftWidth on tiny viewport or non-finite input', () {
      expect(
        ResizableTwoPane.clampLeftWidth(
          desiredWidth: 400,
          totalWidth: 500,
          minLeftWidth: 280,
          maxLeftWidth: 720,
          minRightWidth: 360,
        ),
        280,
      );
      expect(
        ResizableTwoPane.clampLeftWidth(
          desiredWidth: double.nan,
          totalWidth: 1200,
          minLeftWidth: 280,
          maxLeftWidth: 720,
          minRightWidth: 360,
        ),
        280,
      );
      expect(
        ResizableTwoPane.clampLeftWidth(
          desiredWidth: double.infinity,
          totalWidth: 1200,
          minLeftWidth: 280,
          maxLeftWidth: 720,
          minRightWidth: 360,
        ),
        280,
      );
    });
  });

  group('ResizableTwoPane widget', () {
    const leftKey = ValueKey('test-left');
    const rightKey = ValueKey('test-right');
    const handleKey = ValueKey('pane-resize-handle');

    void testPane(String name, WidgetTesterCallback body) {
      testWidgets(name, (tester) async {
        tester.view.physicalSize = const Size(1400, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await body(tester);
      });
    }

    testPane('uses default width 396 and fills right pane remainder', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          const ResizableTwoPane(
            leftPaneKey: leftKey,
            left: ColoredBox(color: Colors.red),
            right: ColoredBox(key: rightKey, color: Colors.blue),
          ),
        ),
      );

      expect(tester.getSize(find.byKey(leftKey)).width, 396);
      expect(
        tester.getSize(find.byKey(rightKey)).width,
        1000 - 396 - ResizableTwoPane.dividerWidth,
      );
    });

    testPane(
      'drag widens, narrows, clamps without dead-zone, and commits on end',
      (tester) async {
        final committed = <double>[];
        await tester.pumpWidget(
          wrap(
            ResizableTwoPane(
              leftPaneKey: leftKey,
              onWidthChangeEnd: committed.add,
              left: const SizedBox.expand(),
              right: const SizedBox.expand(),
            ),
            width: 1200,
          ),
        );

        final handle = find.byKey(handleKey);
        final gesture = await tester.startGesture(tester.getCenter(handle));
        await gesture.moveBy(const Offset(104, 0));
        await tester.pump();
        expect(tester.getSize(find.byKey(leftKey)).width, 500);
        expect(committed, isEmpty);

        // Overshoot past maxLeftWidth (720) to cover clamping and no-op branch.
        await gesture.moveBy(const Offset(300, 0));
        await tester.pump();
        expect(tester.getSize(find.byKey(leftKey)).width, 720);
        await gesture.moveBy(const Offset(40, 0));
        await tester.pump();
        expect(tester.getSize(find.byKey(leftKey)).width, 720);

        await gesture.up();
        await tester.pumpAndSettle();
        expect(committed, [720]);

        // Drag left below minLeftWidth (280).
        await tester.drag(handle, const Offset(-500, 0));
        await tester.pumpAndSettle();
        expect(tester.getSize(find.byKey(leftKey)).width, 280);
        expect(committed, [720, 280]);
      },
    );

    testPane('handles cancel before drag start and cancel mid-drag', (
      tester,
    ) async {
      final committed = <double>[];
      await tester.pumpWidget(
        wrap(
          ResizableTwoPane(
            leftPaneKey: leftKey,
            onWidthChangeEnd: committed.add,
            left: const SizedBox.expand(),
            right: const SizedBox.expand(),
          ),
        ),
      );

      final detector = tester.widget<GestureDetector>(find.byKey(handleKey));
      detector.onHorizontalDragCancel?.call();
      expect(committed, isEmpty);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(handleKey)),
      );
      await gesture.moveBy(const Offset(50, 0));
      await tester.pump();
      expect(tester.getSize(find.byKey(leftKey)).width, 446);
      tester
          .widget<GestureDetector>(find.byKey(handleKey))
          .onHorizontalDragCancel
          ?.call();
      await tester.pumpAndSettle();
      expect(committed, [446]);
      await gesture.up();
    });

    testPane('double-tap resets width to defaultWidth', (tester) async {
      final committed = <double>[];
      await tester.pumpWidget(
        wrap(
          ResizableTwoPane(
            leftPaneKey: leftKey,
            width: 520,
            defaultWidth: 396,
            onWidthChangeEnd: committed.add,
            left: const SizedBox.expand(),
            right: const SizedBox.expand(),
          ),
        ),
      );

      expect(tester.getSize(find.byKey(leftKey)).width, 520);
      final handle = find.byKey(handleKey);
      await tester.tap(handle);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(handle);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(leftKey)).width, 396);
      expect(committed, [396]);
    });

    testPane('mouse hover sets resizeColumn cursor and highlights handle', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          const ResizableTwoPane(
            leftPaneKey: leftKey,
            left: SizedBox.expand(),
            right: SizedBox.expand(),
          ),
        ),
      );

      final mouseRegion = tester.widget<MouseRegion>(
        find
            .ancestor(
              of: find.byKey(handleKey),
              matching: find.byType(MouseRegion),
            )
            .first,
      );
      expect(mouseRegion.cursor, SystemMouseCursors.resizeColumn);

      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(pointer.removePointer);
      await pointer.addPointer(location: Offset.zero);
      await tester.pump();
      await pointer.moveTo(tester.getCenter(find.byKey(handleKey)));
      await tester.pumpAndSettle();
      await pointer.moveTo(Offset.zero);
      await tester.pumpAndSettle();
    });

    testPane('supports focus, arrow keys, repeat, and ignored keys', (
      tester,
    ) async {
      final committed = <double>[];
      await tester.pumpWidget(
        wrap(
          ResizableTwoPane(
            leftPaneKey: leftKey,
            onWidthChangeEnd: committed.add,
            left: const SizedBox.expand(),
            right: const SizedBox.expand(),
          ),
        ),
      );

      final element = tester.element(find.byKey(handleKey));
      final focusNode = Focus.of(element)..requestFocus();
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(tester.getSize(find.byKey(leftKey)).width, 420);

      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(tester.getSize(find.byKey(leftKey)).width, 444);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(tester.getSize(find.byKey(leftKey)).width, 420);

      // Unhandled key returns ignored and does not alter width.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(tester.getSize(find.byKey(leftKey)).width, 420);
      expect(committed, [420, 444, 420]);

      focusNode.unfocus();
      await tester.pumpAndSettle();
    });

    testPane('inverts drag and keyboard direction in RTL', (tester) async {
      final committed = <double>[];
      await tester.pumpWidget(
        wrap(
          ResizableTwoPane(
            leftPaneKey: leftKey,
            onWidthChangeEnd: committed.add,
            left: const SizedBox.expand(),
            right: const SizedBox.expand(),
          ),
          textDirection: TextDirection.rtl,
        ),
      );

      await tester.drag(find.byKey(handleKey), const Offset(-60, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(leftKey)).width, 456);
      expect(committed, [456]);

      Focus.of(tester.element(find.byKey(handleKey))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(tester.getSize(find.byKey(leftKey)).width, 480);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(tester.getSize(find.byKey(leftKey)).width, 456);
    });

    testPane(
      'exposes localized slider semantics (EN and RU) and handles boundaries',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final committed = <double>[];
          await tester.pumpWidget(
            wrap(
              ResizableTwoPane(
                leftPaneKey: leftKey,
                width: 280,
                onWidthChangeEnd: committed.add,
                left: const SizedBox.expand(),
                right: const SizedBox.expand(),
              ),
            ),
          );

          final enNode = tester.getSemantics(
            find.bySemanticsLabel(
              'Resize left panel',
            ),
          );
          expect(enNode.value, '280');
          expect(enNode.increasedValue, '312');
          expect(enNode.decreasedValue, '280');

          // Decreasing at min bound is a no-op.
          enNode.owner!.performAction(
            enNode.id,
            SemanticsAction.decrease,
          );
          await tester.pump();
          expect(tester.getSize(find.byKey(leftKey)).width, 280);
          expect(committed, isEmpty);

          // Increasing moves by semanticsStep (32).
          enNode.owner!.performAction(
            enNode.id,
            SemanticsAction.increase,
          );
          await tester.pump();
          expect(tester.getSize(find.byKey(leftKey)).width, 312);
          expect(committed, [312]);

          // Russian locale label.
          await tester.pumpWidget(
            wrap(
              ResizableTwoPane(
                leftPaneKey: leftKey,
                width: 312,
                onWidthChangeEnd: committed.add,
                left: const SizedBox.expand(),
                right: const SizedBox.expand(),
              ),
              locale: const Locale('ru'),
            ),
          );
          await tester.pumpAndSettle();
          final ruNode = tester.getSemantics(
            find.bySemanticsLabel('Изменить размер левой панели'),
          );
          expect(ruNode.value, '312');
          expect(ruNode.increasedValue, '344');
          expect(ruNode.decreasedValue, '280');

          ruNode.owner!.performAction(
            ruNode.id,
            SemanticsAction.decrease,
          );
          await tester.pump();
          expect(tester.getSize(find.byKey(leftKey)).width, 280);
          expect(committed, [312, 280]);
        } finally {
          semantics.dispose();
        }
      },
    );

    testPane(
      'dynamically clamps when viewport shrinks, restores on expand, '
      'and starts drag from clamped width',
      (tester) async {
        final committed = <double>[];
        Widget buildAt(double totalWidth) => wrap(
          ResizableTwoPane(
            leftPaneKey: leftKey,
            width: 600,
            onWidthChangeEnd: committed.add,
            left: const SizedBox.expand(),
            right: const SizedBox.expand(),
          ),
          width: totalWidth,
        );

        await tester.pumpWidget(buildAt(1200));
        expect(tester.getSize(find.byKey(leftKey)).width, 600);

        // Shrink to 840 -> max allowed is 840 - 360 - 1 = 479.
        await tester.pumpWidget(buildAt(840));
        expect(tester.getSize(find.byKey(leftKey)).width, 479);
        expect(committed, isEmpty);

        // Re-expand to 1200 -> restores 600 without losing preference.
        await tester.pumpWidget(buildAt(1200));
        expect(tester.getSize(find.byKey(leftKey)).width, 600);

        // Shrink again and drag left 20dp -> starts from 479, lands on 459.
        await tester.pumpWidget(buildAt(840));
        await tester.drag(find.byKey(handleKey), const Offset(-20, 0));
        await tester.pumpAndSettle();
        expect(tester.getSize(find.byKey(leftKey)).width, 459);
        expect(committed, [459]);
      },
    );

    testPane(
      'syncs external width via didUpdateWidget and works uncontrolled',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const ResizableTwoPane(
              leftPaneKey: leftKey,
              width: 350,
              left: SizedBox.expand(),
              right: SizedBox.expand(),
            ),
          ),
        );
        expect(tester.getSize(find.byKey(leftKey)).width, 350);

        await tester.pumpWidget(
          wrap(
            const ResizableTwoPane(
              leftPaneKey: leftKey,
              width: 480,
              left: SizedBox.expand(),
              right: SizedBox.expand(),
            ),
          ),
        );
        expect(tester.getSize(find.byKey(leftKey)).width, 480);

        // Same width rebuild preserves local uncontrolled drag result.
        await tester.drag(find.byKey(handleKey), const Offset(-40, 0));
        await tester.pumpAndSettle();
        expect(tester.getSize(find.byKey(leftKey)).width, 440);

        await tester.pumpWidget(
          wrap(
            const ResizableTwoPane(
              leftPaneKey: leftKey,
              width: 480,
              left: SizedBox.expand(),
              right: SizedBox.expand(),
            ),
          ),
        );
        expect(tester.getSize(find.byKey(leftKey)).width, 440);
      },
    );
  });

  group('AppPreferencesCubit leftPaneWidth', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    test('defaults, clamps, ignores non-finite values, and persists', () async {
      final prefs = await SharedPreferences.getInstance();
      final cubit = AppPreferencesCubit(prefs: Future.value(prefs));
      addTearDown(cubit.close);

      expect(
        cubit.state.leftPaneWidth,
        AppPreferencesCubit.defaultLeftPaneWidth,
      );

      await cubit.setLeftPaneWidth(double.nan);
      await cubit.setLeftPaneWidth(double.infinity);
      expect(
        cubit.state.leftPaneWidth,
        AppPreferencesCubit.defaultLeftPaneWidth,
      );

      await cubit.setLeftPaneWidth(100);
      expect(
        cubit.state.leftPaneWidth,
        AppPreferencesCubit.minLeftPaneWidth,
      );

      await cubit.setLeftPaneWidth(999);
      expect(
        cubit.state.leftPaneWidth,
        AppPreferencesCubit.maxLeftPaneWidth,
      );

      await cubit.setLeftPaneWidth(512);
      expect(cubit.state.leftPaneWidth, 512);
      expect(prefs.getDouble(AppPreferencesCubit.leftPaneWidthKey), 512);

      final reloaded = AppPreferencesCubit(prefs: Future.value(prefs));
      addTearDown(reloaded.close);
      await reloaded.load();
      expect(reloaded.state.leftPaneWidth, 512);
    });

    test(
      'load falls back to default when stored value is non-finite',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          AppPreferencesCubit.leftPaneWidthKey: double.nan,
        });
        final prefs = await SharedPreferences.getInstance();
        final cubit = AppPreferencesCubit(prefs: Future.value(prefs));
        addTearDown(cubit.close);
        await cubit.load();
        expect(
          cubit.state.leftPaneWidth,
          AppPreferencesCubit.defaultLeftPaneWidth,
        );
      },
    );

    test('AppPreferencesState copyWith, equality, and hashCode', () {
      const a = AppPreferencesState();
      final b = a.copyWith(leftPaneWidth: 480);
      final c = a.copyWith(leftPaneWidth: 480);

      expect(b.leftPaneWidth, 480);
      expect(a == b, isFalse);
      expect(b == c, isTrue);
      expect(b.hashCode, c.hashCode);
      expect(b.hashCode, isNot(a.hashCode));
    });
  });
}

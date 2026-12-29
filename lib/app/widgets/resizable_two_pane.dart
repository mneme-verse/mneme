import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/l10n/l10n.dart';

/// Responsive two-pane split layout with a draggable, keyboard- and
/// screen-reader-accessible divider between [left] and [right].
class ResizableTwoPane extends StatefulWidget {
  const ResizableTwoPane({
    required this.left,
    required this.right,
    this.width = defaultLeftWidth,
    this.defaultWidth = defaultLeftWidth,
    this.minLeftWidth = defaultMinLeftWidth,
    this.maxLeftWidth = defaultMaxLeftWidth,
    this.minRightWidth = defaultMinRightWidth,
    this.onWidthChangeEnd,
    this.handleKey = const ValueKey('pane-resize-handle'),
    this.leftPaneKey,
    super.key,
  });

  /// Default left pane width in logical pixels.
  static const double defaultLeftWidth = 396;

  /// Default minimum left pane width in logical pixels.
  static const double defaultMinLeftWidth = 280;

  /// Default maximum left pane width in logical pixels.
  static const double defaultMaxLeftWidth = 720;

  /// Default minimum width reserved for the right pane in logical pixels.
  static const double defaultMinRightWidth = 360;

  /// Width of the visible hairline divider between panes.
  static const double dividerWidth = 1;

  /// Interactive grab target width centered on the divider seam.
  static const double hitTargetWidth = 21;

  /// Width adjustment per arrow key press in logical pixels.
  static const double keyboardStep = 24;

  /// Width adjustment per accessibility slider step in logical pixels.
  static const double semanticsStep = 32;

  /// Clamps [desiredWidth] to fit inside [totalWidth] while respecting
  /// [minLeftWidth], [maxLeftWidth], and [minRightWidth].
  static double clampLeftWidth({
    required double desiredWidth,
    required double totalWidth,
    required double minLeftWidth,
    required double maxLeftWidth,
    required double minRightWidth,
  }) {
    final availableMax = math.min(
      maxLeftWidth,
      totalWidth - minRightWidth - dividerWidth,
    );
    final effectiveMax = math.max(minLeftWidth, availableMax);
    final safeDesired = desiredWidth.isFinite ? desiredWidth : minLeftWidth;
    return safeDesired.clamp(minLeftWidth, effectiveMax);
  }

  final Widget left;
  final Widget right;
  final double width;
  final double defaultWidth;
  final double minLeftWidth;
  final double maxLeftWidth;
  final double minRightWidth;
  final ValueChanged<double>? onWidthChangeEnd;
  final Key handleKey;
  final Key? leftPaneKey;

  @override
  State<ResizableTwoPane> createState() => _ResizableTwoPaneState();
}

class _ResizableTwoPaneState extends State<ResizableTwoPane> {
  late double _width;
  bool _isDragging = false;
  bool _isHovered = false;
  bool _isFocused = false;
  double _dragStartWidth = 0;
  double _dragDelta = 0;

  @override
  void initState() {
    super.initState();
    _width = widget.width;
  }

  @override
  void didUpdateWidget(ResizableTwoPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isDragging && widget.width != oldWidget.width) {
      _width = widget.width;
    }
  }

  double _clamp(double desiredWidth, double totalWidth) {
    return ResizableTwoPane.clampLeftWidth(
      desiredWidth: desiredWidth,
      totalWidth: totalWidth,
      minLeftWidth: widget.minLeftWidth,
      maxLeftWidth: widget.maxLeftWidth,
      minRightWidth: widget.minRightWidth,
    );
  }

  void _startDrag(double effectiveWidth) {
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      _isDragging = true;
      _dragStartWidth = effectiveWidth;
      _dragDelta = 0;
    });
  }

  void _updateDrag(
    DragUpdateDetails details,
    double directionSign,
    double totalWidth,
  ) {
    _dragDelta += details.delta.dx * directionSign;
    final next = _clamp(_dragStartWidth + _dragDelta, totalWidth);
    if (next != _width) {
      setState(() => _width = next);
    }
  }

  void _finishDrag(double totalWidth) {
    if (!_isDragging) return;
    final committed = _clamp(_width, totalWidth);
    setState(() {
      _isDragging = false;
      _width = committed;
    });
    widget.onWidthChangeEnd?.call(committed);
  }

  void _resetWidth(double totalWidth) {
    final reset = _clamp(widget.defaultWidth, totalWidth);
    unawaited(HapticFeedback.selectionClick());
    setState(() => _width = reset);
    widget.onWidthChangeEnd?.call(reset);
  }

  void _nudgeWidth(double delta, double totalWidth) {
    final base = _clamp(_width, totalWidth);
    final next = _clamp(base + delta, totalWidth);
    if (next == base) return;
    setState(() => _width = next);
    widget.onWidthChangeEnd?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textDirection = Directionality.of(context);
    final directionSign = textDirection == TextDirection.rtl ? -1.0 : 1.0;
    final isHighlighted = _isHovered || _isFocused;
    final isActive = _isDragging || isHighlighted;

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalWidth = constraints.maxWidth;
        final effectiveWidth = _clamp(_width, totalWidth);
        final increasedWidth = _clamp(
          effectiveWidth + ResizableTwoPane.semanticsStep,
          totalWidth,
        );
        final decreasedWidth = _clamp(
          effectiveWidth - ResizableTwoPane.semanticsStep,
          totalWidth,
        );
        const handleOverlap =
            (ResizableTwoPane.hitTargetWidth - ResizableTwoPane.dividerWidth) /
            2;

        return Stack(
          fit: StackFit.expand,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  key: widget.leftPaneKey,
                  width: effectiveWidth,
                  child: widget.left,
                ),
                SizedBox(
                  width: ResizableTwoPane.dividerWidth,
                  child: ColoredBox(color: scheme.outlineVariant),
                ),
                Expanded(child: widget.right),
              ],
            ),
            Positioned.directional(
              textDirection: textDirection,
              start: effectiveWidth - handleOverlap,
              top: 0,
              bottom: 0,
              width: ResizableTwoPane.hitTargetWidth,
              child: Semantics(
                container: true,
                slider: true,
                label: context.l10n.resizeLeftPanel,
                value: '${effectiveWidth.round()}',
                increasedValue: '${increasedWidth.round()}',
                decreasedValue: '${decreasedWidth.round()}',
                onIncrease: () => _nudgeWidth(
                  ResizableTwoPane.semanticsStep,
                  totalWidth,
                ),
                onDecrease: () => _nudgeWidth(
                  -ResizableTwoPane.semanticsStep,
                  totalWidth,
                ),
                child: Focus(
                  onFocusChange: (focused) =>
                      setState(() => _isFocused = focused),
                  onKeyEvent: (node, event) {
                    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                      return KeyEventResult.ignored;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                      _nudgeWidth(
                        ResizableTwoPane.keyboardStep * directionSign,
                        totalWidth,
                      );
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                      _nudgeWidth(
                        -ResizableTwoPane.keyboardStep * directionSign,
                        totalWidth,
                      );
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeColumn,
                    onEnter: (_) => setState(() => _isHovered = true),
                    onExit: (_) => setState(() => _isHovered = false),
                    child: GestureDetector(
                      key: widget.handleKey,
                      behavior: HitTestBehavior.opaque,
                      dragStartBehavior: DragStartBehavior.down,
                      onHorizontalDragStart: (_) => _startDrag(effectiveWidth),
                      onHorizontalDragUpdate: (details) =>
                          _updateDrag(details, directionSign, totalWidth),
                      onHorizontalDragEnd: (_) => _finishDrag(totalWidth),
                      onHorizontalDragCancel: () => _finishDrag(totalWidth),
                      onDoubleTap: () => _resetWidth(totalWidth),
                      child: Center(
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 120),
                              width: _isDragging ? 3 : (isHighlighted ? 2 : 0),
                              height: double.infinity,
                              color: isActive
                                  ? scheme.primary.withValues(
                                      alpha: _isDragging ? 1 : 0.6,
                                    )
                                  : Colors.transparent,
                            ),
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 120),
                              width: _isDragging ? 5 : 4,
                              height: _isDragging
                                  ? 60
                                  : (isHighlighted ? 52 : 44),
                              decoration: BoxDecoration(
                                color: _isDragging
                                    ? scheme.primary
                                    : (isHighlighted
                                          ? scheme.primary.withValues(
                                              alpha: 0.85,
                                            )
                                          : scheme.outline.withValues(
                                              alpha: 0.45,
                                            )),
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

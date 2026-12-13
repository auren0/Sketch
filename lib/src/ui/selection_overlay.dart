import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../editor/canvas_viewport.dart';
import '../editor/selection.dart';
import '../editor/selection_controller.dart';
import '../editor/snapping.dart';
import '../models/boxed_item.dart';

/// Radius around a handle that grabs it, sized for fingers.
const double _handleReach = 24;

/// Edge handles need this much room along their side and across the box.
const double _edgeHandleSide = 60;
const double _edgeHandleDepth = 40;

/// A thinner box, such as a single line, is padded to be draggable.
const double _minMoveSide = 44;

const double _rotateStem = 36;

/// Screen positions of the handles for the current view.
Map<SelectionHandle, Offset> selectionHandles(
  SelectionController selection,
  CanvasViewport viewport,
) {
  final c = [for (final p in selection.corners) viewport.toScreen(p)];
  final top = (c[0] + c[1]) / 2;
  final bottom = (c[2] + c[3]) / 2;
  final width = (c[1] - c[0]).distance;
  final height = (c[3] - c[0]).distance;
  final up = top - bottom;
  final outward = up.distance < 0.01 ? const Offset(0, -1) : up / up.distance;
  return {
    SelectionHandle.rotate: top + outward * _rotateStem,
    SelectionHandle.topLeft: c[0],
    SelectionHandle.topRight: c[1],
    SelectionHandle.bottomRight: c[2],
    SelectionHandle.bottomLeft: c[3],
    if (width >= _edgeHandleSide && height >= _edgeHandleDepth) ...{
      SelectionHandle.top: top,
      SelectionHandle.bottom: bottom,
    },
    if (height >= _edgeHandleSide && width >= _edgeHandleDepth) ...{
      SelectionHandle.left: (c[0] + c[3]) / 2,
      SelectionHandle.right: (c[1] + c[2]) / 2,
    },
  };
}

/// A one-pointer drag on the canvas that edits an overlay, in screen
/// coordinates.
abstract interface class CanvasDrag {
  void start(Offset screen);
  void update(Offset screen);
  void end(Offset screen);
  void cancel();
}

/// One pointer's drag with the selection tool: draws a rectangle or lasso, or
/// drags a handle of the box. Points are in screen coordinates, so it works at
/// any zoom and view rotation.
class SelectionGesture extends ChangeNotifier implements CanvasDrag {
  SelectionGesture(this.selection);

  final SelectionController selection;

  final List<Offset> _trail = [];
  SelectionHandle? _handle;
  BoxTransform _startTransform = BoxTransform.identity;
  Offset _from = Offset.zero;
  SelectionMode _mode = SelectionMode.replace;
  bool _moved = false;
  Snapper? _snapper;

  bool get _shift => HardwareKeyboard.instance.isShiftPressed;

  CanvasViewport get _viewport => selection.editor.viewport;

  /// The rectangle or lasso being drawn, in screen coordinates.
  List<Offset> get region {
    if (_handle != null || !_moved || _trail.isEmpty) return const [];
    if (selection.shape == SelectionShape.lasso) return _trail;
    final rect = Rect.fromPoints(_trail.first, _trail.last);
    return [rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft];
  }

  @override
  void start(Offset screen) {
    _trail
      ..clear()
      ..add(screen);
    _moved = false;
    final held = _shift
        ? SelectionMode.add
        : HardwareKeyboard.instance.isControlPressed
        ? SelectionMode.subtract
        : null;
    _mode = held ?? selection.mode;
    // Adding and subtracting need to start a region anywhere, even inside the
    // box. A held key still leaves the handles, where Shift constrains.
    final handle = selection.mode == SelectionMode.replace
        ? _handleAt(screen)
        : null;
    _handle = held != null && handle == SelectionHandle.move ? null : handle;
    _startTransform = selection.transform;
    _from = _viewport.toDocument(screen);
    final editor = selection.editor;
    _snapper = _handle != null && editor.snap.enabled
        ? Snapper.forDocument(
            editor.document,
            scale: _viewport.scale,
            symmetry: editor.symmetry,
            exclude: Set.identity()..addAll(selection.selectedItems),
          )
        : null;
  }

  SelectionHandle? _handleAt(Offset screen) {
    if (!selection.hasSelection) return null;
    final corners = [for (final p in selection.corners) _viewport.toScreen(p)];
    final inside = polygonContains(corners, screen);
    final side = math.min(
      (corners[1] - corners[0]).distance,
      (corners[3] - corners[0]).distance,
    );
    // Inside a small box, leave room to grab it and move.
    final reach = inside ? math.min(side / 3, _handleReach) : _handleReach;
    SelectionHandle? best;
    var bestDistance = reach;
    for (final entry in selectionHandles(selection, _viewport).entries) {
      final distance = (entry.value - screen).distance;
      if (distance <= bestDistance) {
        best = entry.key;
        bestDistance = distance;
      }
    }
    if (best != null) return best;
    final padding = math.max(0.0, (_minMoveSide - side) / 2);
    var near = inside;
    for (var i = 0; i < 4 && !near && padding > 0; i++) {
      near =
          distanceToSegment(screen, corners[i], corners[(i + 1) % 4]) <=
          padding;
    }
    return near ? SelectionHandle.move : null;
  }

  @override
  void update(Offset screen) {
    if (_trail.isEmpty) return;
    if (!_moved && (screen - _trail.first).distance <= kTouchSlop / 3) return;
    _moved = true;
    final handle = _handle;
    if (handle != null) {
      var transform = dragTransform(
        box: selection.box,
        start: _startTransform,
        handle: handle,
        from: _from,
        to: _viewport.toDocument(screen),
        // Shift inverts the toggle.
        proportional:
            selection.requiresProportional || selection.proportional != _shift,
        snap: _shift,
      );
      final snapper = _snapper;
      var guides = const <SnapGuide>[];
      // Shift already rotates in exact steps.
      if (snapper != null &&
          !HardwareKeyboard.instance.isAltPressed &&
          !(_shift && handle == SelectionHandle.rotate)) {
        final items = selection.selectedItems.take(2).toList();
        final only = items.length == 1 ? items.first : null;
        final snapped = snapper.transform(
          transform,
          handle: handle,
          box: selection.box,
          single: only is BoxedItem ? only : null,
        );
        transform = snapped.transform;
        guides = snapped.guides;
      }
      selection.editor.snap.show(guides);
      selection.setTransform(transform);
      return;
    }
    if ((screen - _trail.last).distance >= 3) _trail.add(screen);
    notifyListeners();
  }

  @override
  void end(Offset screen) {
    if (_trail.isEmpty) return;
    update(screen);
    if (_handle == null) {
      if (_moved) {
        selection.selectRegion([
          for (final p in region) _viewport.toDocument(p),
        ], mode: _mode);
      } else {
        selection.selectAt(
          _viewport.toDocument(screen),
          10 / _viewport.scale,
          mode: _mode,
        );
      }
    }
    _reset();
  }

  /// Abandons the drag, for example when a second finger starts a pinch.
  @override
  void cancel() {
    if (_handle != null && _moved) selection.setTransform(_startTransform);
    _reset();
  }

  void _reset() {
    _trail.clear();
    _handle = null;
    _moved = false;
    _snapper = null;
    selection.editor.snap.clear();
    notifyListeners();
  }
}

/// Outlines of the selected items, the box with its handles and the region
/// being drawn.
class SelectionPainter extends CustomPainter {
  SelectionPainter({required this.gesture, required this.color})
    : super(
        repaint: Listenable.merge([
          gesture,
          gesture.selection,
          gesture.selection.editor.canvasTick,
        ]),
      );

  final SelectionGesture gesture;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final selection = gesture.selection;
    final viewport = selection.editor.viewport;
    if (!selection.editor.selectActive) return;

    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = color;
    final halo = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = Colors.white;

    if (selection.hasSelection) {
      final view = Matrix4.identity()
        ..translateByDouble(viewport.origin.dx, viewport.origin.dy, 0, 1)
        ..rotateZ(viewport.rotation)
        ..scaleByDouble(viewport.scale, viewport.scale, 1, 1);
      var path = selection.outline;
      if (selection.isPending) {
        path = path.transform(selection.transform.matrix(selection.box.center));
      }
      canvas.drawPath(
        path.transform(view.storage),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = color.withValues(alpha: 0.75),
      );

      final box = Path()
        ..addPolygon([
          for (final p in selection.corners) viewport.toScreen(p),
        ], true);
      canvas.drawPath(box, halo);
      _dashed(canvas, box, stroke);

      if (selection.mode == SelectionMode.replace) {
        final handles = selectionHandles(selection, viewport);
        final rotate = handles[SelectionHandle.rotate]!;
        final topMiddle =
            (viewport.toScreen(selection.corners[0]) +
                viewport.toScreen(selection.corners[1])) /
            2;
        canvas.drawLine(topMiddle, rotate, stroke);
        for (final entry in handles.entries) {
          final radius = entry.key == SelectionHandle.rotate ? 9.0 : 7.0;
          canvas.drawCircle(entry.value, radius, Paint()..color = Colors.white);
          canvas.drawCircle(entry.value, radius, stroke);
        }
      }
    }

    final region = gesture.region;
    if (region.length > 1) {
      final path = Path()..addPolygon(region, true);
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.08));
      canvas.drawPath(path, halo);
      _dashed(canvas, path, stroke);
    }
  }

  void _dashed(Canvas canvas, Path path, Paint paint) {
    const dash = 6.0, gap = 4.0;
    for (final metric in path.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += dash + gap) {
        canvas.drawPath(metric.extractPath(at, at + dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant SelectionPainter oldDelegate) {
    return oldDelegate.gesture != gesture || oldDelegate.color != color;
  }
}

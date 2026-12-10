import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../editor/canvas_ops.dart';
import '../editor/drawing_controller.dart';
import '../editor/selection.dart';
import 'selection_overlay.dart';

/// Radius around a handle that grabs it, sized for fingers.
const double _handleReach = 28;

/// The crop rectangle after dragging [handle] by [delta] (document pixels).
/// The result has whole pixel edges inside [canvas].
Rect dragCrop(Rect start, SelectionHandle handle, Offset delta, Size canvas) {
  final minW = math.min(kMinCanvasSide.toDouble(), canvas.width);
  final minH = math.min(kMinCanvasSide.toDouble(), canvas.height);
  final dx = delta.dx.roundToDouble();
  final dy = delta.dy.roundToDouble();
  if (handle == SelectionHandle.move) {
    return Rect.fromLTWH(
      (start.left + dx).clamp(0.0, canvas.width - start.width),
      (start.top + dy).clamp(0.0, canvas.height - start.height),
      start.width,
      start.height,
    );
  }
  return Rect.fromLTRB(
    handle.x < 0
        ? (start.left + dx).clamp(0.0, start.right - minW)
        : start.left,
    handle.y < 0 ? (start.top + dy).clamp(0.0, start.bottom - minH) : start.top,
    handle.x > 0
        ? (start.right + dx).clamp(start.left + minW, canvas.width)
        : start.right,
    handle.y > 0
        ? (start.bottom + dy).clamp(start.top + minH, canvas.height)
        : start.bottom,
  );
}

/// State of the interactive crop. The document is untouched until applied.
class CropController extends ChangeNotifier implements CanvasDrag {
  CropController(this.editor);

  final DrawingController editor;

  Rect? _rect;
  Rect _start = Rect.zero;
  Offset _from = Offset.zero;
  SelectionHandle? _handle;

  bool get active => _rect != null;
  Rect get rect => _rect ?? Rect.zero;

  Size get _canvas =>
      Size(editor.document.width.toDouble(), editor.document.height.toDouble());

  void begin() {
    _rect = Offset.zero & _canvas;
    _handle = null;
    notifyListeners();
  }

  void stop() {
    if (!active) return;
    _rect = null;
    _handle = null;
    notifyListeners();
  }

  /// Numeric input; values are clamped into the canvas.
  void setRect(int left, int top, int width, int height) {
    if (!active) return;
    final canvas = _canvas;
    final double w = width.toDouble().clamp(
      math.min(kMinCanvasSide.toDouble(), canvas.width),
      canvas.width,
    );
    final double h = height.toDouble().clamp(
      math.min(kMinCanvasSide.toDouble(), canvas.height),
      canvas.height,
    );
    _rect = Rect.fromLTWH(
      left.toDouble().clamp(0.0, canvas.width - w),
      top.toDouble().clamp(0.0, canvas.height - h),
      w,
      h,
    );
    notifyListeners();
  }

  /// Screen positions of the corner and edge handles.
  Map<SelectionHandle, Offset> handles() {
    final viewport = editor.viewport;
    final r = rect;
    return {
      for (final handle in SelectionHandle.values)
        if (handle.isScale)
          handle: viewport.toScreen(
            r.center + Offset(handle.x * r.width / 2, handle.y * r.height / 2),
          ),
    };
  }

  @override
  void start(Offset screen) {
    if (!active) return;
    _handle = null;
    var best = _handleReach;
    for (final entry in handles().entries) {
      final distance = (entry.value - screen).distance;
      if (distance <= best) {
        _handle = entry.key;
        best = distance;
      }
    }
    _from = editor.viewport.toDocument(screen);
    if (_handle == null && rect.contains(_from)) _handle = SelectionHandle.move;
    _start = rect;
  }

  @override
  void update(Offset screen) {
    final handle = _handle;
    if (!active || handle == null) return;
    _rect = dragCrop(
      _start,
      handle,
      editor.viewport.toDocument(screen) - _from,
      _canvas,
    );
    notifyListeners();
  }

  @override
  void end(Offset screen) {
    update(screen);
    _handle = null;
  }

  @override
  void cancel() {
    if (!active || _handle == null) return;
    _rect = _start;
    _handle = null;
    notifyListeners();
  }
}

/// Dims what will be cut off and draws the crop frame.
class CropPainter extends CustomPainter {
  CropPainter({required this.crop, required this.color})
    : super(repaint: Listenable.merge([crop, crop.editor.canvasTick]));

  final CropController crop;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (!crop.active) return;
    final viewport = crop.editor.viewport;
    Path quad(Rect r) => Path()
      ..addPolygon([
        for (final p in [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft])
          viewport.toScreen(p),
      ], true);

    final frame = quad(crop.rect);
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        quad(crop.editor.document.bounds),
        frame,
      ),
      Paint()..color = const Color(0x99000000),
    );
    canvas.drawPath(
      frame,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Colors.white,
    );
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = color;
    canvas.drawPath(frame, line);
    for (final point in crop.handles().values) {
      canvas.drawCircle(point, 8, Paint()..color = Colors.white);
      canvas.drawCircle(point, 8, line);
    }
  }

  @override
  bool shouldRepaint(covariant CropPainter oldDelegate) =>
      oldDelegate.crop != crop || oldDelegate.color != color;
}

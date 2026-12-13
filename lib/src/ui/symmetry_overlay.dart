import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../editor/drawing_controller.dart';
import '../editor/symmetry.dart';
import 'selection_overlay.dart';

/// Moves the symmetry center with one drag. [onDone] receives the final
/// settings, so they are persisted once and not on every pointer sample.
class SymmetryAxisDrag implements CanvasDrag {
  SymmetryAxisDrag(this.controller, {required this.onDone});

  final DrawingController controller;
  final ValueChanged<SymmetrySettings> onDone;

  SymmetrySettings? _before;

  @override
  void start(Offset screen) {
    _before = controller.symmetry;
    update(screen);
  }

  @override
  void update(Offset screen) {
    final point = controller.viewport.toDocument(screen);
    final bounds = controller.document.bounds;
    // Half-pixel steps keep mirrored pixel-brush strokes on the grid.
    double snap(double v, double max) => (v.clamp(0, max) * 2).round() / 2;
    controller.setSymmetry(
      controller.symmetry.copyWith(
        center: Offset(
          snap(point.dx, bounds.width),
          snap(point.dy, bounds.height),
        ),
      ),
    );
  }

  @override
  void end(Offset screen) {
    update(screen);
    _before = null;
    controller.axisMoving = false;
    onDone(controller.symmetry);
  }

  @override
  void cancel() {
    final before = _before;
    _before = null;
    if (before != null) controller.setSymmetry(before);
  }
}

/// Guide lines of the symmetry axes. A view overlay only: never part of the
/// document or of an export.
class SymmetryGuidePainter extends CustomPainter {
  SymmetryGuidePainter({required this.controller, required this.color})
    : super(repaint: Listenable.merge([controller, controller.canvasTick]));

  final DrawingController controller;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final settings = controller.symmetry;
    if (!settings.isActive || size.isEmpty) return;

    final viewport = controller.viewport;
    final bounds = controller.document.bounds;
    final center = settings.centerFor(bounds.size);
    final line = Paint()
      ..isAntiAlias = true
      ..strokeWidth = 1 / viewport.scale
      ..color = color.withValues(alpha: 0.45);

    canvas.save();
    canvas.translate(viewport.origin.dx, viewport.origin.dy);
    canvas.rotate(viewport.rotation);
    canvas.scale(viewport.scale);
    canvas.save();
    canvas.clipRect(bounds);

    final mode = settings.mode;
    if (mode == SymmetryMode.vertical || mode == SymmetryMode.quad) {
      canvas.drawLine(
        Offset(center.dx, 0),
        Offset(center.dx, bounds.height),
        line,
      );
    }
    if (mode == SymmetryMode.horizontal || mode == SymmetryMode.quad) {
      canvas.drawLine(
        Offset(0, center.dy),
        Offset(bounds.width, center.dy),
        line,
      );
    }
    if (mode == SymmetryMode.radial) {
      final rays = settings.effectiveSegments * (settings.mirror ? 2 : 1);
      final length = bounds.width + bounds.height;
      for (var i = 0; i < rays; i++) {
        final angle = -math.pi / 2 + 2 * math.pi * i / rays;
        canvas.drawLine(
          center,
          center + Offset(math.cos(angle), math.sin(angle)) * length,
          line,
        );
      }
    }
    canvas.restore();

    // The center; larger while it can be dragged.
    final radius = (controller.axisMoving ? 14 : 4) / viewport.scale;
    canvas.drawCircle(
      center,
      radius,
      line
        ..style = PaintingStyle.stroke
        ..strokeWidth = (controller.axisMoving ? 2 : 1) / viewport.scale
        ..color = color.withValues(alpha: controller.axisMoving ? 0.9 : 0.6),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(SymmetryGuidePainter oldDelegate) =>
      oldDelegate.controller != controller || oldDelegate.color != color;
}

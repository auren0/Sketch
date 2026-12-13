import 'package:flutter/material.dart';

import '../editor/drawing_controller.dart';

/// Thin lines shown while a shape or selection is snapped.
class SnapGuidePainter extends CustomPainter {
  SnapGuidePainter({required this.controller, required this.color})
    : super(
        repaint: Listenable.merge([controller.snap, controller.canvasTick]),
      );

  final DrawingController controller;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final viewport = controller.viewport;
    final halo = Paint()
      ..strokeWidth = 3
      ..color = const Color(0x99FFFFFF);
    final line = Paint()
      ..strokeWidth = 1
      ..color = color;
    for (final guide in controller.snap.guides) {
      final from = viewport.toScreen(guide.from);
      final to = viewport.toScreen(guide.to);
      canvas.drawLine(from, to, halo);
      canvas.drawLine(from, to, line);
    }
  }

  @override
  bool shouldRepaint(covariant SnapGuidePainter oldDelegate) =>
      oldDelegate.controller != controller || oldDelegate.color != color;
}

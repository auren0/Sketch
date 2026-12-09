import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/canvas_viewport.dart';

void main() {
  group('CanvasViewport', () {
    test('fits and centers a document without upscaling', () {
      final viewport = CanvasViewport()
        ..setDocumentSize(800, 600)
        ..setViewSize(const Size(400, 400));

      expect(viewport.scale, closeTo(0.42, 0.0001));
      expect(viewport.hasFit, isTrue);
      expect(viewport.documentScreenRect.center, const Offset(200, 200));

      final center = viewport.toDocument(viewport.viewSize.center(Offset.zero));
      expect(center.dx, closeTo(400, 0.001));
      expect(center.dy, closeTo(300, 0.001));
    });

    test('screen/document conversion round-trips', () {
      final viewport = CanvasViewport()
        ..setDocumentSize(1000, 700)
        ..setViewSize(const Size(600, 500))
        ..zoomAt(const Offset(250, 180), 2.3)
        ..panBy(const Offset(30, -12));

      const documentPoint = Offset(321.5, 198.25);
      final roundTrip = viewport.toDocument(viewport.toScreen(documentPoint));
      expect(roundTrip.dx, closeTo(documentPoint.dx, 0.0001));
      expect(roundTrip.dy, closeTo(documentPoint.dy, 0.0001));
    });

    test('zoom keeps the focal document point pinned', () {
      final viewport = CanvasViewport()
        ..setDocumentSize(1600, 1200)
        ..setViewSize(const Size(800, 600));
      const focal = Offset(310, 240);
      final before = viewport.toDocument(focal);

      viewport.zoomAt(focal, 3);
      final after = viewport.toDocument(focal);

      expect(after.dx, closeTo(before.dx, 0.001));
      expect(after.dy, closeTo(before.dy, 0.001));
      expect(viewport.zoomPercent, greaterThan(100));
    });

    test('zoom is clamped to configured limits', () {
      final viewport = CanvasViewport()
        ..setDocumentSize(1000, 1000)
        ..setViewSize(const Size(500, 500));

      viewport.zoomAt(const Offset(250, 250), 100000);
      expect(viewport.scale, 32);

      viewport.zoomAt(const Offset(250, 250), 0.0000001);
      expect(viewport.scale, 0.02);
    });

    test('resize preserves the document point at the viewport center', () {
      final viewport = CanvasViewport()
        ..setDocumentSize(1000, 800)
        ..setViewSize(const Size(800, 600));
      final before = viewport.toDocument(const Offset(400, 300));

      viewport.setViewSize(const Size(1000, 700));
      final after = viewport.toDocument(const Offset(500, 350));

      expect(after.dx, closeTo(before.dx, 0.001));
      expect(after.dy, closeTo(before.dy, 0.001));
    });

    test('reset zoom uses one document pixel per logical pixel', () {
      final viewport = CanvasViewport()
        ..setDocumentSize(400, 300)
        ..setViewSize(const Size(800, 600))
        ..fit()
        ..resetZoom();

      expect(viewport.scale, 1);
      expect(viewport.documentScreenRect.center, const Offset(400, 300));
    });

    test('rotation keeps screen/document mapping consistent and pins the focal point', () {
      final viewport = CanvasViewport()
        ..setDocumentSize(1000, 700)
        ..setViewSize(const Size(600, 500))
        ..zoomAt(const Offset(250, 180), 1.7);

      const focal = Offset(300, 250);
      final before = viewport.toDocument(focal);
      viewport.rotateAt(focal, 0.9);
      expect(viewport.rotation, closeTo(0.9, 1e-9));
      final after = viewport.toDocument(focal);
      expect(after.dx, closeTo(before.dx, 1e-6));
      expect(after.dy, closeTo(before.dy, 1e-6));

      for (final point in const [Offset(0, 0), Offset(321.5, 198.25), Offset(999, 699)]) {
        final back = viewport.toDocument(viewport.toScreen(point));
        expect(back.dx, closeTo(point.dx, 1e-6));
        expect(back.dy, closeTo(point.dy, 1e-6));
      }

      // 90 degrees: a document-space step along +x moves screen-down.
      final v = CanvasViewport()
        ..setDocumentSize(1000, 700)
        ..setViewSize(const Size(600, 500))
        ..rotateAt(const Offset(300, 250), 3.14159265358979 / 2);
      final a = v.toScreen(const Offset(100, 100));
      final b = v.toScreen(const Offset(200, 100));
      expect(b.dx - a.dx, closeTo(0, 1e-6));
      expect(b.dy - a.dy, closeTo(100 * v.scale, 1e-6));

      // Zoom under rotation still pins the focal point.
      final z = viewport.toDocument(const Offset(120, 90));
      viewport.zoomAt(const Offset(120, 90), 1.4);
      final z2 = viewport.toDocument(const Offset(120, 90));
      expect(z2.dx, closeTo(z.dx, 1e-6));
      expect(z2.dy, closeTo(z.dy, 1e-6));
    });

    test('rotation snaps to zero near 0 deg, slow twists can leave the snap zone, reset works', () {
      final viewport = CanvasViewport()
        ..setDocumentSize(800, 600)
        ..setViewSize(const Size(400, 400));
      const focal = Offset(200, 200);
      viewport.rotateAt(focal, 0.02); // 1.1 deg: snapped
      expect(viewport.rotation, 0);
      for (var i = 0; i < 10; i++) {
        viewport.rotateAt(focal, 0.02); // accumulates to 0.2 rad
      }
      expect(viewport.rotation, closeTo(0.22, 1e-9));
      viewport.resetRotation();
      expect(viewport.rotation, 0);
      expect(viewport.isRotated, isFalse);
    });
  });
}

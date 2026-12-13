import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/selection.dart';
import 'package:sketch/src/editor/shape_geometry.dart';
import 'package:sketch/src/editor/snapping.dart';
import 'package:sketch/src/editor/symmetry.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/text_item.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/ui/widgets/sketch_panel.dart';

SketchDocument _blank() =>
    SketchDocument.blank(name: 'S', width: 800, height: 600);

Snapper _snapper({double scale = 1}) =>
    Snapper.forDocument(_blank(), scale: scale);

void _close(Offset actual, Offset expected) {
  expect(actual.dx, closeTo(expected.dx, 0.01));
  expect(actual.dy, closeTo(expected.dy, 0.01));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('lines snap to multiples of 45 degrees', () {
    const start = Offset(100, 100);
    final snapper = _snapper();
    Offset end(double degrees) => snapper
        .shape(
          ShapeKind.line,
          start,
          start + Offset.fromDirection(degrees * math.pi / 180, 150),
        )
        .point;

    expect(end(3).dy, closeTo(100, 0.01));
    expect(end(88).dx, closeTo(100, 0.01));
    final diagonal = end(43) - start;
    expect(diagonal.dx, closeTo(diagonal.dy, 0.01));
    expect(end(20).dy, greaterThan(140));
  });

  test('rectangles and ellipses snap to equal sides', () {
    final snapper = _snapper();
    for (final kind in [ShapeKind.rectangle, ShapeKind.ellipse]) {
      final end = snapper
          .shape(kind, const Offset(100, 100), const Offset(250, 244))
          .point;
      expect(end.dx - 100, closeTo(end.dy - 100, 0.01));
    }
    expect(
      snapper
          .shape(
            ShapeKind.rectangle,
            const Offset(100, 100),
            const Offset(250, 200),
          )
          .point,
      const Offset(250, 200),
    );
  });

  test('points and boxes snap to canvas lines, in screen pixels', () {
    expect(_snapper().point(const Offset(395, 150)).point.dx, 400);
    // Zoomed in the same document distance is too far away on screen.
    expect(_snapper(scale: 4).point(const Offset(395, 150)).point.dx, 395);
    expect(_snapper(scale: 0.25).point(const Offset(380, 150)).point.dx, 400);

    final snapped = _snapper().box(const Rect.fromLTWH(5, 266, 100, 62));
    expect(snapped.point, const Offset(-5, 3));
    expect(snapped.guides, hasLength(2));
  });

  test('the symmetry axis and other objects are targets', () {
    final item = TextItem.at(
      const Offset(200, 120),
      text: 'Hi',
      look: const TextLook(),
    );
    final doc = _blank();
    final withText = doc.withLayer(doc.layers.single.copyWith(strokes: [item]));
    final left = itemBox(item).left;

    expect(
      Snapper.forDocument(
        withText,
        scale: 1,
      ).point(Offset(left + 3, 450)).point.dx,
      left,
    );
    expect(
      Snapper.forDocument(
        withText,
        scale: 1,
        exclude: {item},
      ).point(Offset(left + 3, 450)).point.dx,
      left + 3,
    );
    expect(
      Snapper.forDocument(
        doc,
        scale: 1,
        symmetry: const SymmetrySettings(
          mode: SymmetryMode.vertical,
          center: Offset(300, 300),
        ),
      ).point(const Offset(303, 450)).point.dx,
      300,
    );
  });

  test('transforms snap their position, angle and size', () {
    const box = Rect.fromLTWH(100, 100, 200, 100);
    final snapper = _snapper();

    final moved = snapper.transform(
      const BoxTransform(offset: Offset(196, 0)),
      handle: SelectionHandle.move,
      box: box,
    );
    expect(moved.transform.offset.dx, 200);

    final turned = snapper.transform(
      const BoxTransform(rotation: 0.78),
      handle: SelectionHandle.rotate,
      box: box,
    );
    expect(turned.transform.rotation, closeTo(math.pi / 4, 1e-9));

    final raw = dragTransform(
      box: box,
      start: BoxTransform.identity,
      handle: SelectionHandle.bottomRight,
      from: box.bottomRight,
      to: box.bottomRight + const Offset(4, 2),
      proportional: true,
    );
    final scaled = snapper.transform(
      raw,
      handle: SelectionHandle.bottomRight,
      box: box,
    );
    expect(scaled.transform.scaleX, 1);
    _close(scaled.transform.apply(box.topLeft, box.center), box.topLeft);
  });

  test('shapes snap on the canvas at any view, unless turned off', () {
    Rect draw(DrawingController controller, {bool snapping = true}) {
      controller.setShapeKind(ShapeKind.rectangle);
      controller.beginStroke(const Offset(3, 2));
      controller.extendStroke(const Offset(397, 205), snapping: snapping);
      controller.endStroke(
        documentPoint: const Offset(397, 205),
        snapping: snapping,
      );
      return itemBox(controller.activeLayer!.strokes.last);
    }

    final controller = DrawingController(document: _blank())
      ..setViewSize(const Size(800, 600));
    controller.rotateAt(const Offset(400, 300), 0.7);
    var drawn = draw(controller).deflate(controller.shapeSettings.width / 2);
    _close(drawn.topLeft, Offset.zero);
    expect(drawn.right, closeTo(400, 0.5));
    expect(controller.snap.guides, isEmpty);
    final snappedJson = controller.document.toJson();
    expect(snappedJson['version'], _blank().toJson()['version']);

    drawn = draw(
      controller,
      snapping: false,
    ).deflate(controller.shapeSettings.width / 2);
    _close(drawn.topLeft, const Offset(3, 2));

    controller.setSnapping(false);
    drawn = draw(controller).deflate(controller.shapeSettings.width / 2);
    _close(drawn.bottomRight, const Offset(397, 205));
    controller.dispose();
  });

  test('the snapping preference is remembered', () async {
    final settings = AppSettings();
    expect(settings.snapping, isTrue);
    await settings.setSnapping(false);
    final restored = AppSettings();
    await Future<void>.delayed(Duration.zero);
    expect(restored.snapping, isFalse);
  });

  testWidgets('panel padding includes the system inset', (tester) async {
    late EdgeInsets padding;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(viewPadding: EdgeInsets.only(bottom: 48)),
        child: Builder(
          builder: (context) {
            padding = panelScrollPadding(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(padding.top, 12);
    expect(padding.bottom, 64);
  });
}

import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/selection.dart';
import 'package:sketch/src/editor/selection_controller.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/raster.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/ui/selection_overlay.dart';

var _ids = 0;

Stroke _stroke(
  List<Offset> points, {
  double size = 4,
  EditorTool tool = EditorTool.ink,
}) => Stroke.fromBrush(
  id: 's${_ids++}',
  brush: BrushSpec.defaults(tool).copyWith(size: size),
  seed: 7,
  points: [
    for (final p in points) StrokePoint(position: p, pressure: 1, tilt: 0),
  ],
);

RasterItem _image({double rotation = 0, double scaleX = 1}) => RasterItem(
  id: 'r${_ids++}',
  asset: RasterAsset.fromBytes(Uint8List.fromList([1, 2, 3])),
  width: 40,
  height: 20,
  position: const Offset(100, 100),
  rotation: rotation,
  scaleX: scaleX,
);

List<Offset> _rect(double l, double t, double r, double b) => [
  Offset(l, t),
  Offset(r, t),
  Offset(r, b),
  Offset(l, b),
];

bool _hits(Stroke item, List<Offset> polygon) =>
    itemIntersects(item, polygon, boundsOfPoints(polygon));

void _expectNear(Offset actual, Offset expected) {
  expect(actual.dx, closeTo(expected.dx, 1e-6));
  expect(actual.dy, closeTo(expected.dy, 1e-6));
}

SketchDocument _document(List<Stroke> strokes) {
  final blank = SketchDocument.blank(name: 'sel', width: 300, height: 200);
  return blank.withLayer(blank.layers.single.copyWith(strokes: strokes));
}

({DrawingController editor, SelectionController selection}) _open(
  List<Stroke> strokes,
) {
  final editor = DrawingController(document: _document(strokes))
    ..setViewSize(const Size(300, 200))
    ..selectSelectionTool();
  final selection = SelectionController(editor);
  addTearDown(() {
    selection.dispose();
    editor.dispose();
  });
  return (editor: editor, selection: selection);
}

Future<Uint8List> _pixels(void Function(Canvas) paint) async {
  final recorder = PictureRecorder();
  paint(Canvas(recorder));
  final image = await recorder.endRecording().toImage(300, 200);
  final data = (await image.toByteData())!;
  return data.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(SelectionController.clearClipboard);

  group('hit testing', () {
    final line = _stroke(const [Offset(10, 50), Offset(200, 50)]);

    test('a stroke is hit by crossing, by its width, not by its bounds', () {
      // No sample point inside the region, only the segment passes through.
      expect(_hits(line, _rect(80, 40, 120, 60)), isTrue);
      // The edge of the ink reaches y = 52.
      expect(_hits(line, _rect(80, 51.5, 120, 70)), isTrue);
      expect(_hits(line, _rect(80, 55, 120, 70)), isFalse);
      // A U-shaped lasso whose notch holds the stroke.
      expect(
        _hits(line, const [
          Offset(0, 0),
          Offset(5, 0),
          Offset(5, 80),
          Offset(220, 80),
          Offset(220, 0),
          Offset(230, 0),
          Offset(230, 100),
          Offset(0, 100),
        ]),
        isFalse,
      );
    });

    test('a turned image is hit by its quad, not its bounding box', () {
      final item = _image(rotation: math.pi / 4);
      expect(_hits(item, _rect(115, 105, 125, 115)), isTrue);
      expect(_hits(item, _rect(0, 0, 300, 200)), isTrue);
      final corner = item.bounds.topLeft;
      expect(
        _hits(item, _rect(corner.dx, corner.dy, corner.dx + 3, corner.dy + 3)),
        isFalse,
      );
    });

    test('a tap takes the line above an under-fill', () {
      final fill = RasterItem(
        id: 'f',
        asset: RasterAsset.fromBytes(Uint8List.fromList([9])),
        width: 100,
        height: 100,
        position: Offset.zero,
        behind: true,
      );
      final stroke = _stroke(const [Offset(10, 10), Offset(90, 10)]);
      expect(itemAt([stroke, fill], const Offset(50, 13), 4), stroke);
      expect(itemAt([stroke, fill], const Offset(50, 60), 4), fill);
      expect(itemAt([stroke, fill], const Offset(150, 60), 4), isNull);
    });

    test('erasures travel with what they cut', () {
      final first = _stroke(const [Offset(10, 20), Offset(100, 20)]);
      final second = _stroke(const [Offset(10, 80), Offset(100, 80)]);
      final own = _stroke(const [
        Offset(30, 10),
        Offset(30, 30),
      ], tool: EditorTool.eraser);
      final shared = _stroke(const [
        Offset(60, 10),
        Offset(60, 90),
      ], tool: EditorTool.eraser);
      final runs = planRuns([
        first,
        second,
        own,
        shared,
      ], Set.identity()..add(first));
      final moving = [
        for (final run in runs)
          if (run.selected) ...run.items,
      ];
      final staying = [
        for (final run in runs)
          if (!run.selected) ...run.items,
      ];
      expect(staying, [second, shared]);
      expect(moving, contains(own));
      expect(moving.last.id, isNot(shared.id));
      expect(moving.last.points, shared.points);
    });
  });

  group('transform math', () {
    const center = Offset(50, 50);
    const transform = BoxTransform(
      offset: Offset(10, 20),
      rotation: math.pi / 2,
      scaleX: 2,
      scaleY: 3,
    );

    test('scales, then rotates, then moves; the matrix agrees', () {
      _expectNear(
        transform.apply(const Offset(60, 50), center),
        const Offset(60, 90),
      );
      final m = transform.matrix(center);
      const p = Offset(13, 77);
      _expectNear(
        Offset(
          m[0] * p.dx + m[4] * p.dy + m[12],
          m[1] * p.dx + m[5] * p.dy + m[13],
        ),
        transform.apply(p, center),
      );
    });

    test('strokes bake points and scale their width', () {
      final stroke = _stroke(const [Offset(40, 50), Offset(60, 50)]);
      final result = transformItem(stroke, transform, center);
      _expectNear(result.points.first.position, const Offset(60, 50));
      _expectNear(result.points.last.position, const Offset(60, 90));
      expect(result.size, closeTo(4 * math.sqrt(6), 1e-9));
      expect((result.id, result.seed), (stroke.id, stroke.seed));
    });

    test('images keep their pixels and only change placement', () {
      void check(RasterItem item, BoxTransform t) {
        final result = transformItem(item, t, center) as RasterItem;
        expect(identical(result.asset, item.asset), isTrue);
        final expected = [
          for (final c in rasterCorners(item)) t.apply(c, center),
        ];
        // Mirroring may relabel corners, so compare them as a set.
        for (final corner in rasterCorners(result)) {
          expect(
            expected.map((e) => (e - corner).distance).reduce(math.min),
            lessThan(1e-6),
          );
        }
      }

      const even = BoxTransform(rotation: 0.7, scaleX: 1.5, scaleY: 1.5);
      check(_image(rotation: 0.3), even);
      check(_image(rotation: 0.3, scaleX: -1), even.flipped(horizontal: true));
      // Right angles survive uneven scaling.
      check(_image(rotation: math.pi / 2), transform);
      expect(allowsFreeScale(_image(rotation: math.pi / 2)), isTrue);
      expect(allowsFreeScale(_image(rotation: 0.3)), isFalse);
    });

    test('handles anchor the far side and snap rotation', () {
      const box = Rect.fromLTWH(0, 0, 100, 50);
      var result = dragTransform(
        box: box,
        start: BoxTransform.identity,
        handle: SelectionHandle.bottomRight,
        from: box.bottomRight,
        to: const Offset(200, 100),
        proportional: true,
      );
      expect((result.scaleX, result.scaleY), (2, 2));
      _expectNear(result.apply(box.topLeft, box.center), box.topLeft);

      result = dragTransform(
        box: box,
        start: const BoxTransform(rotation: math.pi / 2),
        handle: SelectionHandle.right,
        // The right side points down after a quarter turn.
        from: const Offset(50, 75),
        to: const Offset(50, 125),
      );
      expect(result.scaleX, closeTo(1.5, 1e-9));
      expect(result.scaleY, 1);
      _expectNear(
        result.apply(box.centerLeft, box.center),
        const Offset(50, -25),
      );

      result = dragTransform(
        box: box,
        start: BoxTransform.identity,
        handle: SelectionHandle.rotate,
        from: box.center + const Offset(0, -60),
        to: box.center + const Offset(55, -60),
        snap: true,
      );
      expect(result.rotation, closeTo(math.pi / 4, 1e-9));
    });
  });

  group('controller', () {
    Stroke a() => _stroke(const [Offset(20, 20), Offset(60, 20)]);
    Stroke b() => _stroke(const [Offset(20, 100), Offset(60, 100)]);

    test('replace, add, subtract, invert and all layers', () {
      final first = a(), second = b();
      final (:editor, :selection) = _open([first, second]);
      selection.selectRegion(_rect(0, 0, 100, 50));
      expect(selection.selectedItems, [first]);
      selection.selectRegion(_rect(0, 80, 100, 120), mode: SelectionMode.add);
      expect(selection.selectedItems, hasLength(2));
      selection.selectRegion(
        _rect(0, 0, 100, 50),
        mode: SelectionMode.subtract,
      );
      expect(selection.selectedItems, [second]);
      selection.invert();
      expect(selection.selectedItems, [first]);

      editor.addLayer();
      expect(selection.hasSelection, isFalse);
      selection.selectAll();
      expect(selection.hasSelection, isFalse);
      selection
        ..setAllLayers(true)
        ..selectAll();
      expect(selection.selectedItems, hasLength(2));
      expect(editor.canUndo, isTrue);
      editor.undo();
      expect(editor.canUndo, isFalse, reason: 'selecting is not an edit');
    });

    test('a pending transform edits nothing until applied, once', () {
      final first = a(), second = b();
      final (:editor, :selection) = _open([first, second]);
      final before = editor.document;
      selection.selectRegion(_rect(0, 0, 100, 50));
      selection.setTransform(const BoxTransform(offset: Offset(30, 0)));
      selection.setTransform(const BoxTransform(offset: Offset(50, 5)));
      expect(identical(editor.document, before), isTrue);
      selection.cancel();
      expect(selection.isPending, isFalse);

      selection.setTransform(const BoxTransform(offset: Offset(50, 5)));
      selection.apply();
      final strokes = editor.document.layers.single.strokes;
      expect(strokes.first.points.first.position, const Offset(70, 25));
      expect(identical(strokes.last, second), isTrue);
      expect(selection.selectedItems, [strokes.first]);
      editor.undo();
      expect(editor.document.layers.single.strokes.first, same(first));
      expect(editor.canUndo, isFalse);
      expect(selection.hasSelection, isFalse);
      editor.redo();
      expect(
        editor.document.layers.single.strokes.first.points.first.position,
        const Offset(70, 25),
      );
    });

    test('switching the tool applies the preview', () {
      final (:editor, :selection) = _open([a()]);
      selection.selectAll();
      selection.setTransform(const BoxTransform(offset: Offset(0, 10)));
      editor.setTool(EditorTool.pencil);
      expect(selection.hasSelection, isFalse);
      expect(
        editor.document.layers.single.strokes.single.points.first.position,
        const Offset(20, 30),
      );
    });

    test('cut, paste, duplicate and delete are single undo steps', () async {
      final (:editor, :selection) = _open([a(), b()]);
      int count() => editor.document.totalStrokes;

      selection.selectRegion(_rect(0, 0, 100, 50));
      expect(await selection.cut(), isTrue);
      expect(count(), 1);
      expect(selection.paste(), PasteResult.success);
      expect(count(), 2);
      expect(selection.duplicate(), PasteResult.success);
      expect(count(), 3);
      expect(editor.document.layers, hasLength(1));
      final ids = editor.document.layers.single.strokes.map((s) => s.id);
      expect(ids.toSet(), hasLength(3));
      selection.delete();
      expect(count(), 2);
      for (final expected in [3, 2, 1, 2]) {
        editor.undo();
        expect(count(), expected);
      }
      expect(editor.canUndo, isFalse);
    });

    test('copies with erasures get their own layer', () {
      final eraser = _stroke(const [
        Offset(40, 10),
        Offset(40, 30),
      ], tool: EditorTool.eraser);
      final (:editor, :selection) = _open([a(), eraser]);
      selection.selectAll();
      expect(selection.duplicate(), PasteResult.success);
      expect(editor.document.layers, hasLength(2));
      expect(editor.document.layers.first.strokes, hasLength(2));
      expect(editor.document.layers.last.strokes, hasLength(2));
      expect(editor.document.activeLayerId, editor.document.layers.last.id);
      expect(selection.selectedItems, hasLength(1));
    });

    test('locked layers cannot be selected', () {
      final (:editor, :selection) = _open([a()]);
      editor.toggleLayerLock(editor.document.layers.single.id);
      selection.selectAll();
      expect(selection.hasSelection, isFalse);
    });

    test('vector projects stay v3 and round trip', () {
      final (:editor, :selection) = _open([a(), b()]);
      selection.selectAll();
      selection.setTransform(
        const BoxTransform(rotation: 0.4, scaleX: 1.7, scaleY: -0.8),
      );
      selection.apply();
      final json = editor.document.toJson();
      expect(json['version'], kVectorFormatVersion);
      final back = SketchDocument.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );
      final written = editor.document.layers.single.strokes;
      final read = back.layers.single.strokes;
      expect(read.length, written.length);
      for (var i = 0; i < read.length; i++) {
        expect(read[i].size, closeTo(written[i].size, 1e-9));
        expect(
          (read[i].points.first.position - written[i].points.first.position)
              .distance,
          lessThan(0.01),
        );
      }
    });

    test('gestures map through zoom and view rotation', () async {
      final first = a(), second = b();
      final (:editor, :selection) = _open([first, second]);
      editor
        ..rotateAt(const Offset(150, 100), 1.1)
        ..zoomAt(const Offset(150, 100), 2.5);
      final viewport = editor.viewport;
      final gesture = SelectionGesture(selection)
        ..selection.setShape(SelectionShape.lasso);
      Offset screen(double x, double y) => viewport.toScreen(Offset(x, y));

      gesture.start(screen(0, 0));
      for (final p in _rect(0, 0, 100, 50).skip(1)) {
        gesture.update(screen(p.dx, p.dy));
      }
      gesture.end(screen(0, 50));
      expect(selection.selectedItems, [first]);

      // Dragging inside the box moves by the same amount in the document.
      gesture
        ..start(screen(40, 20))
        ..update(screen(50, 45))
        ..end(screen(50, 45));
      _expectNear(selection.transform.offset, const Offset(10, 25));

      // Shift on a handle scales evenly instead of adding to the selection.
      selection
        ..cancel()
        ..setProportional(false);
      await simulateKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      final corner = viewport.toScreen(selection.corners[2]);
      gesture
        ..start(corner)
        ..update(corner + const Offset(40, 10))
        ..end(corner + const Offset(40, 10));
      await simulateKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      final scaled = selection.transform;
      expect(scaled.scaleX, isNot(1));
      expect(scaled.scaleX, closeTo(scaled.scaleY, 1e-9));
      gesture.dispose();
    });

    test('the preview looks exactly like the applied result', () async {
      final eraser = _stroke(
        const [Offset(40, 0), Offset(40, 130)],
        size: 10,
        tool: EditorTool.eraser,
      );
      final (:editor, :selection) = _open([a(), b(), eraser]);
      selection.selectRegion(_rect(0, 0, 100, 50));
      selection.setTransform(
        const BoxTransform(offset: Offset(100, 60), rotation: math.pi / 2),
      );
      final preview = await _pixels((canvas) {
        expect(
          selection.paintLayer(canvas, editor.document.layers.single),
          isTrue,
        );
      });
      selection.apply();
      final applied = await _pixels(
        (canvas) => editor.paintLayer(canvas, editor.document.layers.single),
      );
      var different = 0;
      for (var i = 3; i < preview.length; i += 4) {
        if ((preview[i] - applied[i]).abs() > 96) different++;
      }
      expect(different, lessThan(20));
      expect(preview.where((v) => v != 0), isNotEmpty);
    });
  });
}

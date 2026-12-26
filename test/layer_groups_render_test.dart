import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/debug_perf_metrics.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/render_budget.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/layer_mask.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';

const _red = ui.Color(0xFFFF0000);
const _blue = ui.Color(0xFF0000FF);
const _yellow = ui.Color(0xFFFFFF00);
const _view = ui.Size(320, 240);

/// A horizontal bar of 40 px around [y].
Stroke _bar(
  ui.Color color, {
  double y = 50,
  double from = -30,
  double to = 130,
  EditorTool tool = EditorTool.ink,
}) => Stroke.fromBrush(
  id: '$color$y$from$tool',
  brush: BrushSpec.defaults(tool)
      .copyWith(size: 40, color: color, opacity: 1, hardness: 1),
  seed: 3,
  points: [
    StrokePoint(position: ui.Offset(from, y), pressure: 1, tilt: 0),
    StrokePoint(position: ui.Offset(to, y), pressure: 1, tilt: 0),
  ],
);

SketchLayer _layer(
  String id,
  List<Stroke> strokes, {
  String? parent,
  double opacity = 1,
  LayerBlendMode blend = LayerBlendMode.normal,
  LayerMask? mask,
  bool clipped = false,
  bool visible = true,
  bool group = false,
}) => SketchLayer(
  id: id,
  name: id,
  visible: visible,
  locked: false,
  opacity: opacity,
  strokes: strokes,
  blendMode: blend,
  parentId: parent,
  mask: mask,
  clipped: clipped,
  isGroup: group,
);

SketchDocument _doc(
  List<SketchLayer> layers, {
  int size = 100,
  String? active,
  bool transparent = false,
}) {
  final doc = SketchDocument.blank(name: 'D', width: size, height: size);
  return doc.copyWith(
    layers: layers,
    activeLayerId: active ?? layers.first.id,
    background: transparent
        ? const CanvasBackground(transparent: true, color: ui.Color(0xFFFFFFFF))
        : null,
  );
}

Future<ui.Color> _pixel(SketchDocument doc, double x, double y) async {
  final image = await DocumentRenderer.renderToImage(doc);
  final data = (await image.toByteData())!;
  image.dispose();
  final i = (y.toInt() * doc.width + x.toInt()) * 4;
  return ui.Color.fromARGB(
    data.getUint8(i + 3),
    data.getUint8(i),
    data.getUint8(i + 1),
    data.getUint8(i + 2),
  );
}

Matcher _near(int r, int g, int b, [int a = 255]) => predicate<ui.Color>(
  (c) =>
      (c.r * 255 - r).abs() < 3 &&
      (c.g * 255 - g).abs() < 3 &&
      (c.b * 255 - b).abs() < 3 &&
      (c.a * 255 - a).abs() < 3,
  'about ($r, $g, $b, $a)',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('groups', () {
    test('opacity applies to the group as a unit', () async {
      final doc = _doc([
        _layer('a', [_bar(_red)], parent: 'g'),
        _layer('b', [_bar(_blue)], parent: 'g'),
        _layer('g', const [], group: true, opacity: 0.5),
      ]);
      // The red below is covered, not shining through.
      expect(await _pixel(doc, 50, 50), _near(128, 128, 255));
    });

    test('blend mode applies to the result of the group', () async {
      final doc = _doc([
        _layer('back', [_bar(_yellow)]),
        _layer('a', [_bar(_red)], parent: 'g'),
        _layer('b', [_bar(const ui.Color(0xFF00FFFF))], parent: 'g'),
        _layer('g', const [], group: true, blend: LayerBlendMode.multiply),
      ]);
      // Cyan times yellow; the covered red would have made it black.
      expect(await _pixel(doc, 50, 50), _near(0, 255, 0));
    });

    test('a plain group changes nothing, a hidden one hides all', () async {
      final members = [
        _layer('back', [_bar(_yellow)]),
        _layer('a', [
          _bar(const ui.Color(0xFF00FFFF)),
        ], parent: 'g').copyWith(blendMode: LayerBlendMode.multiply),
        _layer('g', const [], group: true),
      ];
      expect(await _pixel(_doc(members), 50, 50), _near(0, 255, 0));
      final hidden = _doc([
        ...members.take(2),
        members.last.copyWith(visible: false),
      ]);
      expect(await _pixel(hidden, 50, 50), _near(255, 255, 0));
    });

    test('a group of one looks like the layer itself', () async {
      for (final mode in LayerBlendMode.values) {
        final back = _layer('back', [_bar(const ui.Color(0xFF4080C0))]);
        const paint = ui.Color(0xFFC06020);
        final layer = await _pixel(
          _doc([
            back,
            _layer('a', [_bar(paint)], opacity: 0.6, blend: mode),
          ]),
          50,
          50,
        );
        final group = await _pixel(
          _doc([
            back,
            _layer('a', [_bar(paint)], parent: 'g'),
            _layer('g', const [], group: true, opacity: 0.6, blend: mode),
          ]),
          50,
          50,
        );
        expect(group, layer, reason: mode.name);
      }
    });
  });

  group('masks', () {
    SketchDocument masked(LayerMask mask) => _doc([
      _layer('a', [_bar(_red)], mask: mask),
    ], transparent: true);

    test('reveal, hide and gray', () async {
      expect(
        await _pixel(masked(LayerMask.revealAll), 50, 50),
        _near(255, 0, 0),
      );
      expect(
        await _pixel(masked(LayerMask.hideAll), 50, 50),
        _near(0, 0, 0, 0),
      );
      final gray = await _pixel(masked(const LayerMask(base: 128)), 50, 50);
      expect(gray.a * 255, closeTo(128, 2));
      final painted = masked(
        LayerMask(
          strokes: [_bar(const ui.Color(0xFF000000), from: 60, to: 130)],
        ),
      );
      expect(await _pixel(painted, 20, 50), _near(255, 0, 0));
      expect(await _pixel(painted, 80, 50), _near(0, 0, 0, 0));
    });

    test('invert and disable', () async {
      const half = LayerMask(base: 64);
      final inverted = await _pixel(
        masked(half.copyWith(inverted: true)),
        50,
        50,
      );
      expect(inverted.a * 255, closeTo(191, 2));
      expect(
        await _pixel(
          masked(LayerMask.hideAll.copyWith(enabled: false)),
          50,
          50,
        ),
        _near(255, 0, 0),
      );
    });

    test('a group mask hides all members, nothing below', () async {
      final doc = _doc([
        _layer('back', [_bar(_yellow)]),
        _layer('a', [_bar(_red)], parent: 'g'),
        _layer('b', [_bar(_blue, from: 60)], parent: 'g'),
        _layer(
          'g',
          const [],
          group: true,
          mask: LayerMask(
            strokes: [_bar(const ui.Color(0xFF000000), from: 60)],
          ),
        ),
      ]);
      expect(await _pixel(doc, 20, 50), _near(255, 0, 0));
      expect(await _pixel(doc, 90, 50), _near(255, 255, 0));
    });
  });

  group('clipping', () {
    test('stays within the layer below and follows its opacity', () async {
      final doc = _doc([
        _layer('base', [_bar(_red, y: 30)], opacity: 0.5),
        _layer('clip', [_bar(_blue, y: 50)], clipped: true),
      ]);
      expect(await _pixel(doc, 50, 40), _near(128, 128, 255));
      expect(await _pixel(doc, 50, 65), _near(255, 255, 255));
    });

    test('blend modes do not change the alpha of the base', () async {
      const half = ui.Color(0x80FFFF00);
      final base = Stroke.fromBrush(
        id: 'half',
        brush: BrushSpec.defaults(EditorTool.highlighter)
            .copyWith(size: 60, color: half, opacity: 1),
        seed: 1,
        points: _bar(half).points,
      );
      final alone = await _pixel(
        _doc([
          _layer('base', [base]),
        ], transparent: true),
        50,
        50,
      );
      final doc = _doc([
        _layer('base', [base]),
        _layer(
          'clip',
          [_bar(const ui.Color(0xFF00FFFF))],
          clipped: true,
          blend: LayerBlendMode.multiply,
        ),
      ], transparent: true);
      final result = await _pixel(doc, 50, 50);
      expect(result.a, closeTo(alone.a, 0.01));
      expect(result.g * 255, closeTo(result.a * 255, 3));
      expect(result.r * 255, lessThan(3));
      expect(result.b * 255, lessThan(3));
    });

    test('a hidden base hides what is clipped to it', () async {
      final doc = _doc([
        _layer('base', [_bar(_red)], visible: false),
        _layer('clip', [_bar(_blue)], clipped: true),
      ]);
      expect(await _pixel(doc, 50, 50), _near(255, 255, 255));
    });
  });

  group('editor', () {
    Future<Uint8List> render(
      DrawingController controller,
      void Function(ui.Canvas canvas) content,
    ) async {
      final viewport = controller.viewport;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)
        ..drawColor(const ui.Color(0xFFFFFFFF), ui.BlendMode.src)
        ..translate(viewport.origin.dx, viewport.origin.dy)
        ..rotate(viewport.rotation)
        ..scale(viewport.scale)
        ..clipRect(controller.document.bounds);
      content(canvas);
      final picture = recorder.endRecording();
      final image = await picture.toImage(
        _view.width.round(),
        _view.height.round(),
      );
      picture.dispose();
      final data = await image.toByteData();
      image.dispose();
      return data!.buffer.asUint8List();
    }

    Future<Uint8List> shown(DrawingController controller) =>
        render(controller, controller.paintDocumentLayers);

    Future<Uint8List> direct(DrawingController controller, bool triangles) =>
        render(
          controller,
          (canvas) => DocumentRenderer.paintDocument(
            canvas,
            controller.document,
            paintLayerContent: DocumentRenderer.strokePainter(
              triangles ? controller.viewport.scale : null,
            ),
          ),
        );

    double difference(Uint8List a, Uint8List b) {
      var count = 0;
      for (var i = 0; i < a.length; i++) {
        if ((a[i] - b[i]).abs() > 10) count++;
      }
      return count / a.length;
    }

    Future<void> settle(DrawingController controller) async {
      final clock = Stopwatch()..start();
      while (!controller.isViewSettled) {
        expect(clock.elapsed, lessThan(const Duration(seconds: 20)));
        await shown(controller);
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    }

    List<Stroke> scribbles(int seed, [int count = 40]) {
      final random = math.Random(seed);
      return List.unmodifiable([
        for (var i = 0; i < count; i++)
          Stroke.fromBrush(
            id: '$seed-$i',
            brush:
                BrushSpec.defaults(
                  i % 9 == 8 ? EditorTool.eraser : EditorTool.ink,
                ).copyWith(
                  size: 24,
                  color: ui.Color(0xFF000000 | random.nextInt(0xFFFFFF)),
                ),
            seed: i,
            points: [
              for (var p = 0; p < 12; p++)
                StrokePoint(
                  position: ui.Offset(
                    random.nextDouble() * 900,
                    random.nextDouble() * 900,
                  ),
                  pressure: 0.8,
                  tilt: 0,
                ),
            ].take(3).toList(),
          ),
      ]);
    }

    Stroke gray(int value, double y) => Stroke.fromBrush(
      id: 'gray$value$y',
      brush: BrushSpec.defaults(
        EditorTool.ink,
      ).copyWith(size: 220, color: ui.Color.fromARGB(255, value, value, value)),
      seed: 1,
      points: [
        StrokePoint(position: ui.Offset(100, y), pressure: 1, tilt: 0),
        StrokePoint(position: ui.Offset(800, y + 90), pressure: 1, tilt: 0),
      ],
    );

    /// Everything at once: nested groups, masks at two levels and clipping.
    SketchDocument rich(int strokes, String active) => _doc(
      [
        _layer('back', scribbles(1, strokes)),
        _layer('a', scribbles(2, strokes), parent: 'inner'),
        _layer(
          'b',
          scribbles(3, strokes),
          parent: 'inner',
          opacity: 0.7,
          blend: LayerBlendMode.multiply,
          mask: LayerMask(strokes: [gray(0, 200), gray(120, 600)]),
        ),
        _layer('inner', const [], group: true, parent: 'outer', opacity: 0.8),
        _layer('c', scribbles(4, strokes), parent: 'outer'),
        _layer(
          'd',
          scribbles(5, strokes),
          parent: 'outer',
          clipped: true,
          blend: LayerBlendMode.screen,
        ),
        _layer(
          'e',
          scribbles(6, strokes),
          parent: 'outer',
          clipped: true,
          mask: LayerMask(base: 0, strokes: [gray(255, 400)]),
        ),
        _layer(
          'outer',
          const [],
          group: true,
          opacity: 0.9,
          blend: LayerBlendMode.hardLight,
          mask: LayerMask(inverted: true, base: 60, strokes: [gray(200, 300)]),
        ),
        _layer('top', scribbles(7, strokes ~/ 3), opacity: 0.6),
      ],
      size: 900,
      active: active,
    );

    DrawingController open(SketchDocument doc, {RenderBudget? budget}) {
      final controller = DrawingController(document: doc, budget: budget)
        ..setViewSize(_view);
      addTearDown(controller.dispose);
      return controller;
    }

    test('a change of a mask repaints only the tiles it touches', () async {
      final controller = open(rich(40, 'b'))..resetZoom();
      await settle(controller);
      Future<int> baked(void Function() change) async {
        final before = RenderCounters.tilesBaked;
        change();
        await settle(controller);
        return RenderCounters.tilesBaked - before;
      }

      final all = await baked(() => controller.setActiveLayer('top'));
      controller.setActiveLayer('b');
      await settle(controller);
      controller
        ..setEditingMask(true)
        ..setBrushSize(10)
        ..beginStroke(const ui.Offset(120, 120))
        ..extendStroke(const ui.Offset(125, 125))
        ..endStroke();
      await settle(controller);
      final undone = await baked(controller.undo);
      expect(undone, greaterThan(0));
      expect(undone, lessThan(all / 2));
      expect(
        difference(await shown(controller), await direct(controller, true)),
        lessThan(0.004),
      );
    }, skip: !kPerfDiagnostics);

    for (final (name, strokes, budget) in [
      ('desktop tiles', 40, null),
      ('web tiles', 6, RenderBudget.select(web: true)),
      ('vectors', 5, null),
    ]) {
      test('$name show the same as the export', () async {
        for (final active in ['back', 'a', 'b', 'e', 'outer', 'top']) {
          final controller = open(rich(strokes, active), budget: budget);
          await settle(controller);
          expect(
            difference(
              await shown(controller),
              await direct(controller, controller.tileCacheCount > 0),
            ),
            lessThan(0.004),
            reason: '$active active',
          );
          // Zoomed and turned, and with another layer active.
          controller
            ..zoomAt(_view.center(ui.Offset.zero), 2.3)
            ..rotateAt(_view.center(ui.Offset.zero), 0.4)
            ..setActiveLayer('c');
          await Future<void>.delayed(const Duration(milliseconds: 180));
          await settle(controller);
          expect(
            difference(
              await shown(controller),
              await direct(controller, controller.tileCacheCount > 0),
            ),
            lessThan(0.01),
            reason: '$active, zoomed',
          );
        }
      });

      test('$name follow painting on a masked layer and its mask', () async {
        final controller = open(rich(strokes, 'b'), budget: budget)
          ..setTool(EditorTool.ink)
          ..setBrushSize(60);
        await settle(controller);
        for (final mask in [false, true]) {
          final before = controller.document.layerById('b')!;
          controller
            ..setEditingMask(mask)
            ..setColor(mask ? const ui.Color(0xFFFFFFFF) : _red)
            ..beginStroke(const ui.Offset(150, 150));
          for (var x = 180.0; x < 700; x += 30) {
            controller.extendStroke(ui.Offset(x, 150 + x / 3));
          }
          final during = await shown(controller);
          controller.endStroke();
          await settle(controller);
          final after = await shown(controller);
          expect(difference(during, after), lessThan(0.01));
          expect(
            difference(
              after,
              await direct(controller, controller.tileCacheCount > 0),
            ),
            lessThan(0.004),
          );
          final layer = controller.document.layerById('b')!;
          expect(identical(layer.strokes, before.strokes), mask);
          expect(identical(layer.mask!.strokes, before.mask!.strokes), !mask);
        }
      });
    }
  });
}

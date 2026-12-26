import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/canvas_ops.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/selection_controller.dart';
import 'package:sketch/src/export/document_exporter.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/layer_mask.dart';
import 'package:sketch/src/models/layer_tree.dart';
import 'package:sketch/src/models/raster.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/models/text_item.dart';
import 'package:sketch/src/rendering/document_renderer.dart';

const _white = ui.Color(0xFFFFFFFF);
const _black = ui.Color(0xFF000000);

Stroke _bar(ui.Color color, double y, {double from = -30, double to = 230}) =>
    Stroke.fromBrush(
      id: '$color$y$from$to',
      brush: BrushSpec.defaults(EditorTool.ink)
          .copyWith(size: 50, color: color, opacity: 1, hardness: 1),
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
  bool group = false,
}) => SketchLayer(
  id: id,
  name: id,
  visible: true,
  locked: false,
  opacity: opacity,
  strokes: strokes,
  blendMode: blend,
  parentId: parent,
  mask: mask,
  clipped: clipped,
  isGroup: group,
);

DrawingController _open(List<SketchLayer> layers, {String? active}) {
  final controller = DrawingController(
    document: SketchDocument.blank(
      name: 'D',
      width: 200,
      height: 200,
    ).copyWith(layers: layers, activeLayerId: active ?? layers.first.id),
  )..setViewSize(const ui.Size(200, 200));
  addTearDown(controller.dispose);
  return controller;
}

/// `a (g: b (h: c)) d`, bottom to top.
DrawingController _tree({String active = 'c'}) => _open([
  _layer('a', [_bar(const ui.Color(0xFFFFCC00), 40)]),
  _layer('b', [_bar(const ui.Color(0xFFFF0000), 70)], parent: 'g'),
  _layer('c', [_bar(const ui.Color(0xFF0000FF), 100)], parent: 'h'),
  _layer('h', const [], parent: 'g', group: true),
  _layer('g', const [], group: true),
  _layer('d', [_bar(const ui.Color(0xFF00CC00), 150)]),
], active: active);

String _show(DrawingController controller) => controller.document.layers
    .map(
      (l) => l.parentId == null
          ? l.name
          : '${l.name}/${_parentName(controller, l)}',
    )
    .join(' ');

String _parentName(DrawingController controller, SketchLayer layer) =>
    controller.document.layerById(layer.parentId!)!.name;

String _content(SketchDocument document) {
  final json = document.toJson()['document'] as Map<String, dynamic>;
  return jsonEncode(json..remove('updatedAt'));
}

Future<Uint8List> _pixels(SketchDocument document) async {
  final image = await DocumentRenderer.renderToImage(document);
  final data = (await image.toByteData())!;
  image.dispose();
  return data.buffer.asUint8List();
}

ui.Color _at(Uint8List pixels, int x, int y) {
  final i = (y * 200 + x) * 4;
  return ui.Color.fromARGB(
    pixels[i + 3],
    pixels[i],
    pixels[i + 1],
    pixels[i + 2],
  );
}

/// Share of colour components that are off by more than 6.
double _difference(Uint8List a, Uint8List b) {
  var count = 0;
  for (var i = 0; i < a.length; i++) {
    if ((a[i] - b[i]).abs() > 6) count++;
  }
  return count / a.length;
}

void _draw(DrawingController controller, double y) {
  controller
    ..beginStroke(ui.Offset(10, y))
    ..extendStroke(ui.Offset(100, y))
    ..extendStroke(ui.Offset(190, y))
    ..endStroke();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every action is one step to undo and redo', () async {
    final actions = <String, Future<Object?> Function(DrawingController)>{
      'add group': (c) async => c.addGroup(name: 'N'),
      'group': (c) async => c.groupLayers({'a', 'd'}, name: 'N'),
      'ungroup': (c) async => c.ungroupLayer('g'),
      'move in': (c) async => c.moveLayerTo('d', 'g', LayerDrop.into),
      'move out': (c) async => c.moveOutOfGroup('c'),
      'duplicate': (c) async => c.duplicateLayer('g'),
      'delete': (c) async => c.deleteLayer('g'),
      'hide': (c) async => c.toggleLayerVisibility('g'),
      'lock': (c) async => c.toggleLayerLock('g'),
      'opacity': (c) async => c.setLayerOpacity('g', 0.4),
      'blend': (c) async => c.setLayerBlendMode('g', LayerBlendMode.screen),
      'rename': (c) async => c.renameLayer('g', 'Other'),
      'merge group': (c) => c.mergeGroup('g'),
      'merge down': (c) => c.mergeDown('d'),
      'merge visible': (c) => c.mergeVisible(),
      'merge to a copy': (c) => c.mergeVisible(copyName: 'Copy'),
      'add mask': (c) async => c.addMask('b', LayerMask.hideAll),
      'group mask': (c) async => c.addMask('g', LayerMask.revealAll),
      'clip': (c) async => c.toggleLayerClipped('d'),
    };
    final maskActions = <String, Future<Object?> Function(DrawingController)>{
      'paint': (c) async => _draw(c, 60),
      'fill': (c) => c.bucketFill(const ui.Offset(20, 180)),
      'invert': (c) async => c.invertMask('c'),
      'disable': (c) async => c.toggleMaskEnabled('c'),
      'delete mask': (c) async => c.deleteMask('c'),
      'apply': (c) => c.applyMask('c'),
    };
    Future<void> check(
      String name,
      DrawingController controller,
      Future<Object?> Function(DrawingController) action,
    ) async {
      final before = _content(controller.document);
      await action(controller);
      final after = _content(controller.document);
      expect(after, isNot(before), reason: name);
      controller.undo();
      expect(_content(controller.document), before, reason: 'undo $name');
      controller.redo();
      expect(_content(controller.document), after, reason: 'redo $name');
      expect(
        LayerTree.repaired(controller.document.layers).map((l) => l.id),
        controller.document.layers.map((l) => l.id),
        reason: 'order after $name',
      );
    }

    for (final MapEntry(key: name, value: action) in actions.entries) {
      await check(name, _tree(), action);
    }
    for (final MapEntry(key: name, value: action) in maskActions.entries) {
      final controller = _tree()
        ..addMask('c', const LayerMask(base: 200))
        ..setColor(_black);
      await check(name, controller, action);
    }
  });

  group('groups', () {
    test('new layers go where the active one is', () {
      final controller = _tree()..addLayer(name: 'N');
      expect(_show(controller), 'a b/g c/h N/h h/g g d');
      controller
        ..setActiveLayer('g')
        ..addLayer(name: 'O');
      expect(_show(controller), 'a b/g c/h N/h h/g O/g g d');
      // A closed group would hide the new layer.
      controller
        ..setGroupCollapsed('g', true)
        ..setActiveLayer('g')
        ..addLayer(name: 'P');
      expect(_show(controller), 'a b/g c/h N/h h/g O/g g P d');
    });

    test('duplicating a group copies its contents', () {
      final controller = _tree()..duplicateLayer('g');
      expect(
        _show(controller),
        'a b/g c/h h/g g b/g copy c/h h/g copy g copy d',
      );
      final ids = controller.document.layers.map((l) => l.id);
      expect(ids.toSet(), hasLength(ids.length));
      expect(controller.activeLayer!.name, 'g copy');
    });

    test('the last layer cannot be deleted with its group', () {
      final controller = _open([
        _layer('a', const [], parent: 'g'),
        _layer('g', const [], group: true),
      ]);
      expect(controller.deleteLayer('g'), isFalse);
      expect(controller.ungroupLayer('g'), isTrue);
      expect(_show(controller), 'a');
    });

    test('moving step by step leaves the group at its end', () {
      final controller = _tree()..moveLayer('b', 1);
      expect(_show(controller), 'a c/h h/g b/g g d');
      controller.moveLayer('b', 1);
      expect(_show(controller), 'a c/h h/g g b d');
      controller
        ..moveLayer('b', -1)
        ..moveLayer('b', -1);
      expect(_show(controller), 'a b c/h h/g g d'.replaceFirst('a b', 'b a'));
    });

    test('hidden and locked groups block their layers', () {
      final controller = _tree();
      expect(controller.canDrawOnActiveLayer, isTrue);
      controller.toggleLayerLock('g');
      expect(controller.drawingBlock, DrawingBlock.locked);
      controller
        ..toggleLayerLock('g')
        ..toggleLayerVisibility('g');
      expect(controller.drawingBlock, DrawingBlock.hidden);
      expect(controller.beginStroke(ui.Offset.zero), isFalse);
      controller
        ..toggleLayerVisibility('g')
        ..setActiveLayer('g');
      expect(controller.drawingBlock, DrawingBlock.group);
    });

    test('merging keeps the look', () async {
      List<SketchLayer> layers() => [
        _layer('back', [_bar(const ui.Color(0xFF66AADD), 60)]),
        _layer('a', [_bar(const ui.Color(0xFFDD8844), 80)], parent: 'g'),
        _layer(
          'b',
          [_bar(const ui.Color(0xFF55DD66), 100)],
          parent: 'g',
          opacity: 0.7,
          blend: LayerBlendMode.multiply,
        ),
        _layer(
          'g',
          const [],
          group: true,
          mask: LayerMask(strokes: [_bar(const ui.Color(0xFF606060), 90)]),
          opacity: 0.8,
          blend: LayerBlendMode.overlay,
        ),
        _layer('e', [_bar(const ui.Color(0xFF8833CC), 130)]),
        _layer(
          'f',
          [_bar(const ui.Color(0xFFEEEE22), 150)],
          clipped: true,
          blend: LayerBlendMode.difference,
        ),
      ];
      final actions =
          <String, Future<LayerMergeResult> Function(DrawingController)>{
            'group': (c) => c.mergeGroup('g'),
            'group onto back': (c) => c.mergeDown('g'),
            'in the group': (c) => c.mergeDown('b'),
            'clipped': (c) => c.mergeDown('f'),
            'base with clipped': (c) => c.mergeDown('e'),
            'apply group mask': (c) => c.applyMask('g'),
            'visible': (c) => c.mergeVisible(),
            'copy': (c) => c.mergeVisible(copyName: 'Copy'),
            'plain group': (c) {
              c
                ..deleteMask('g')
                ..setLayerOpacity('g', 1)
                ..setLayerBlendMode('g', LayerBlendMode.normal);
              return c.mergeGroup('g');
            },
          };
      for (final MapEntry(key: name, value: action) in actions.entries) {
        final controller = _open(layers());
        final expected = name == 'plain group' ? null : controller.document;
        final running = action(controller);
        final before = await _pixels(expected ?? controller.document);
        expect(await running, LayerMergeResult.success, reason: name);
        expect(
          _difference(await _pixels(controller.document), before),
          lessThan(0.001),
          reason: name,
        );
      }
    });

    test('merging visible layers keeps hidden ones in their groups', () async {
      final controller = _tree()..toggleLayerVisibility('c');
      expect(await controller.mergeVisible(), LayerMergeResult.success);
      expect(_show(controller), 'c/h h/g g d');
      expect(controller.document.layerById('c')!.visible, isFalse);
    });

    test('canvas operations and clearing reach into groups', () {
      final controller = _tree()..addMask('c', LayerMask.hideAll);
      _draw(controller..setColor(_white), 60);
      controller.applyCanvas(
        cropCanvas(
          controller.document,
          const ui.Rect.fromLTWH(0, 20, 200, 160),
        ),
      );
      final layer = controller.document.layerById('c')!;
      expect(layer.strokes.single.points.first.position.dy, 80);
      expect(layer.mask!.strokes.single.points.first.position.dy, 40);
      controller
        ..toggleLayerLock('h')
        ..clearCanvas();
      expect(controller.document.layerById('b')!.isEmpty, isTrue);
      expect(controller.document.layerById('c')!.isEmpty, isFalse);
    });

    test('selecting on all layers respects locked groups', () {
      final controller = _tree();
      final selection = SelectionController(controller)..setAllLayers(true);
      addTearDown(selection.dispose);
      selection.selectAll();
      expect(selection.selectedItems, hasLength(4));
      controller.toggleLayerLock('g');
      selection
        ..setAllLayers(true)
        ..selectAll();
      expect(selection.selectedItems, hasLength(2));
    });
  });

  group('masks', () {
    test('painting changes the mask and nothing else', () async {
      final controller = _open([
        _layer('a', [_bar(const ui.Color(0xFFFF0000), 100)]),
      ])..addMask('a', LayerMask.revealAll);
      expect(controller.editingMask, isTrue);
      final strokes = controller.activeLayer!.strokes;
      controller
        ..setTool(EditorTool.ink)
        ..setBrushSize(80)
        ..setColor(_black)
        ..beginStroke(const ui.Offset(150, 60))
        ..extendStroke(const ui.Offset(150, 140))
        ..endStroke();
      expect(identical(controller.activeLayer!.strokes, strokes), isTrue);
      var pixels = await _pixels(controller.document);
      expect(_at(pixels, 150, 100), _white);
      expect(_at(pixels, 40, 100), const ui.Color(0xFFFF0000));

      // The eraser hides, white brings back.
      controller
        ..setTool(EditorTool.eraser)
        ..setBrushSize(80)
        ..beginStroke(const ui.Offset(40, 60))
        ..extendStroke(const ui.Offset(40, 140))
        ..endStroke()
        ..setTool(EditorTool.ink)
        ..setColor(_white)
        ..beginStroke(const ui.Offset(150, 60))
        ..extendStroke(const ui.Offset(150, 140))
        ..endStroke();
      expect(
        controller.activeLayer!.mask!.strokes.any((s) => s.isEraser),
        isFalse,
      );
      pixels = await _pixels(controller.document);
      expect(_at(pixels, 40, 100), _white);
      expect(_at(pixels, 150, 100), const ui.Color(0xFFFF0000));
      expect(controller.currentColor, _white);

      controller
        ..setEditingMask(false)
        ..setColor(const ui.Color(0xFF00FF00));
      _draw(controller, 180);
      expect(controller.activeLayer!.strokes, hasLength(2));
    });

    test('painting looks the same on an inverted mask', () async {
      for (final inverted in [false, true]) {
        final controller =
            _open([
                _layer('a', [_bar(const ui.Color(0xFFFF0000), 100)]),
              ])
              ..addMask(
                'a',
                LayerMask(base: inverted ? 0 : 255, inverted: inverted),
              )
              ..setTool(EditorTool.ink)
              ..setBrushSize(60)
              ..setColor(_black);
        _draw(controller, 100);
        final pixels = await _pixels(controller.document);
        expect(_at(pixels, 100, 100), _white, reason: '$inverted');
      }
    });

    test('filling floods the mask', () async {
      final controller =
          _open([
              _layer('a', [
                _bar(const ui.Color(0xFFFF0000), 40),
                _bar(const ui.Color(0xFF0000FF), 160),
              ]),
            ])
            ..addMask('a', LayerMask(strokes: [_bar(_black, 100)]))
            ..setColor(_black);
      expect(
        await controller.bucketFill(const ui.Offset(20, 20)),
        RasterResult.success,
      );
      expect(controller.activeLayer!.strokes, hasLength(2));
      final pixels = await _pixels(controller.document);
      expect(_at(pixels, 100, 40), _white);
      expect(_at(pixels, 100, 160), const ui.Color(0xFF0000FF));
    });

    test('text goes into the mask in gray', () {
      final controller = _open([_layer('a', const [])])
        ..addMask('a', LayerMask.hideAll);
      final item = TextItem.at(
        const ui.Offset(100, 100),
        text: 'Hi',
        look: const TextLook(color: ui.Color(0xFFFF0000)),
      );
      expect(controller.addText(item), isTrue);
      final placed = controller.textAt(const ui.Offset(100, 100))!;
      final color = placed.item.look.color;
      expect(color.r, color.g);
      expect(controller.replaceText(placed.layerId, placed.item, null), isTrue);
      expect(controller.activeLayer!.mask!.strokes, isEmpty);
    });

    test('applying keeps the look and removes the mask', () async {
      final controller = _open([
        _layer(
          'a',
          [_bar(const ui.Color(0xFFFF0000), 100)],
          opacity: 0.6,
          mask: LayerMask(strokes: [_bar(const ui.Color(0xFF707070), 110)]),
        ),
      ]);
      final before = await _pixels(controller.document);
      expect(await controller.applyMask('a'), LayerMergeResult.success);
      final layer = controller.activeLayer!;
      expect(layer.mask, isNull);
      expect(layer.opacity, 0.6);
      expect(layer.strokes.single, isA<RasterItem>());
      expect(
        _difference(await _pixels(controller.document), before),
        lessThan(0.001),
      );
    });

    test('a mask from the selection reveals the chosen area', () async {
      final controller = _open([
        _layer('a', [_bar(const ui.Color(0xFFFF0000), 100)]),
      ]);
      final selection = SelectionController(controller);
      addTearDown(selection.dispose);
      controller.selectSelectionTool();
      expect(await controller.addMaskFromSelection('a'), isFalse);
      selection.selectRegion(const [
        ui.Offset(20, 60),
        ui.Offset(100, 60),
        ui.Offset(100, 140),
        ui.Offset(20, 140),
      ]);
      expect(await controller.addMaskFromSelection('a'), isTrue);
      expect(controller.editingMask, isTrue);
      expect(controller.selectChosen, isFalse);
      final pixels = await _pixels(controller.document);
      expect(_at(pixels, 60, 100), const ui.Color(0xFFFF0000));
      expect(_at(pixels, 150, 100), _white);
    });

    test('the mask stays the target only on its layer', () {
      final controller = _tree()..addMask('c', LayerMask.revealAll);
      controller
        ..setActiveLayer('a')
        ..setActiveLayer('c');
      expect(controller.editingMask, isFalse);
      controller
        ..setEditingMask(true)
        ..toggleMaskEnabled('c');
      expect(controller.drawingBlock, DrawingBlock.maskOff);
      controller.selectSelectionTool();
      expect(controller.editingMask, isFalse);
    });
  });

  test('exported files show groups and masks', () async {
    final controller = _tree()
      ..setLayerOpacity('g', 0.5)
      ..addMask('b', LayerMask.hideAll);
    final document = controller.document;
    final bytes = await DocumentExporter.encodePng(document);
    final codec = await ui.instantiateImageCodec(bytes);
    final image = (await codec.getNextFrame()).image;
    final data = (await image.toByteData())!.buffer.asUint8List();
    image.dispose();
    expect(_difference(data, await _pixels(document)), 0);
    expect(_at(data, 100, 70), isNot(const ui.Color(0xFFFF0000)));
  });
}

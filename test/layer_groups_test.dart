import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/layer_mask.dart';
import 'package:sketch/src/models/layer_tree.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/storage/project_store.dart';
import 'package:sketch/src/sync/project_codec.dart';

SketchLayer _layer(String id, {String? parent, bool group = false}) =>
    SketchLayer(
      id: id,
      name: id,
      visible: true,
      locked: false,
      opacity: 1,
      strokes: const [],
      isGroup: group,
      parentId: parent,
    );

/// `a (g: b (h: c)) d`, bottom to top.
List<SketchLayer> _tree() => [
  _layer('a'),
  _layer('b', parent: 'g'),
  _layer('c', parent: 'h'),
  _layer('h', parent: 'g', group: true),
  _layer('g', group: true),
  _layer('d'),
];

/// Reads like the panel from bottom to top, with the parent behind the slash.
String _show(List<SketchLayer>? layers) => layers == null
    ? 'null'
    : layers
          .map((l) => l.parentId == null ? l.id : '${l.id}/${l.parentId}')
          .join(' ');

Stroke _stroke(String id, Color color) => Stroke.fromBrush(
  id: id,
  brush: BrushSpec.defaults(EditorTool.ink).copyWith(color: color, size: 12),
  seed: 1,
  points: const [
    StrokePoint(position: Offset(10, 20), pressure: 1, tilt: 0),
    StrokePoint(position: Offset(60, 25), pressure: 1, tilt: 0),
  ],
);
SketchDocument _document(List<SketchLayer> layers) => SketchDocument.blank(
  name: 'G',
  width: 100,
  height: 80,
).copyWith(layers: layers, activeLayerId: layers.first.id);

SketchDocument _rich() => _document([
  for (final layer in _tree())
    switch (layer.id) {
      'c' => layer.copyWith(
        strokes: [_stroke('s', Colors.red)],
        mask: LayerMask(
          base: 0,
          inverted: true,
          enabled: false,
          strokes: [_stroke('m', const Color(0xFF808080))],
        ),
      ),
      'g' => layer.copyWith(
        opacity: 0.5,
        blendMode: LayerBlendMode.multiply,
        collapsed: true,
        mask: LayerMask.revealAll,
      ),
      'd' => layer.copyWith(clipped: true),
      _ => layer,
    },
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('tree', () {
    test('knows blocks, depth and neighbours', () {
      final t = _tree();
      expect(LayerTree.block(t, 4).map((l) => l.id), ['b', 'c', 'h', 'g']);
      expect(LayerTree.depthOf(t, t[2]), 2);
      expect(LayerTree.siblingBelow(t, 'g')?.id, 'a');
      expect(LayerTree.siblingBelow(t, 'h')?.id, 'b');
      expect(LayerTree.siblingBelow(t, 'b'), isNull);
      expect(LayerTree.siblingAbove(t, 'a')?.id, 'g');
      expect(LayerTree.siblingAbove(t, 'h'), isNull);
    });

    test('moves layers and whole groups in, out and next to others', () {
      final t = _tree();
      String move(String id, String to, LayerDrop place) =>
          _show(LayerTree.move(t, id, to, place));
      expect(move('d', 'g', LayerDrop.into), 'a b/g c/h h/g d/g g');
      expect(move('c', 'g', LayerDrop.above), 'a b/g h/g g c d');
      expect(move('c', 'g', LayerDrop.below), 'a c b/g h/g g d');
      expect(move('g', 'a', LayerDrop.below), 'b/g c/h h/g g a d');
      expect(move('h', 'd', LayerDrop.above), 'a b/g g d c/h h');
      expect(move('a', 'c', LayerDrop.above), 'b/g c/h a/h h/g g d');
    });

    test('refuses moves into itself, into layers and without effect', () {
      final t = _tree();
      expect(LayerTree.move(t, 'g', 'h', LayerDrop.into), isNull);
      expect(LayerTree.move(t, 'g', 'c', LayerDrop.above), isNull);
      expect(LayerTree.move(t, 'a', 'd', LayerDrop.into), isNull);
      expect(LayerTree.move(t, 'd', 'g', LayerDrop.above), isNull);
      expect(LayerTree.move(t, 'g', 'g', LayerDrop.above), isNull);
    });

    test('groups and ungroups', () {
      final t = _tree();
      final group = _layer('n', group: true);
      expect(
        _show(LayerTree.group(t, {'a', 'd'}, group)),
        'b/g c/h h/g g a/n d/n n',
      );
      // A chosen member of a chosen group stays where it is.
      expect(
        _show(LayerTree.group(t, {'g', 'c', 'a'}, group)),
        'a/n b/g c/h h/g g/n n d',
      );
      expect(_show(LayerTree.group(t, {'c'}, group)), 'a b/g c/n n/h h/g g d');
      expect(_show(LayerTree.ungroup(t, 'g')), 'a b c/h h d');
      expect(_show(LayerTree.ungroup(t, 'h')), 'a b/g c/g g d');
      expect(LayerTree.ungroup(t, 'a'), isNull);
    });

    test('nesting stops at the limit', () {
      var layers = [_layer('x'), _layer('y')];
      for (var i = 0; i < kMaxGroupDepth; i++) {
        layers = LayerTree.group(layers, {
          i == 0 ? 'x' : 'g${i - 1}',
        }, _layer('g$i', group: true))!;
      }
      final top = 'g${kMaxGroupDepth - 1}';
      expect(LayerTree.depthOf(layers, layers.first), kMaxGroupDepth);
      expect(LayerTree.group(layers, {top}, _layer('z', group: true)), isNull);
      expect(LayerTree.group(layers, {'x'}, _layer('z', group: true)), isNull);
      expect(LayerTree.accepts(layers, 'g0', 'y'), isTrue);

      final two = LayerTree.group(layers, {'y'}, _layer('z', group: true))!;
      expect(LayerTree.accepts(two, 'g0', 'z'), isFalse);
      expect(LayerTree.move(two, 'z', 'g0', LayerDrop.into), isNull);
      expect(LayerTree.accepts(two, 'g1', 'z'), isTrue);
    });

    test('adds next to the anchor, in its group', () {
      final t = _tree();
      final added = [_layer('n')];
      expect(
        _show(LayerTree.insertAbove(t, 'b', added)),
        'a b/g n/g c/h h/g g d',
      );
      expect(
        _show(LayerTree.insertAbove(t, 'h', added)),
        'a b/g c/h n/h h/g g d',
      );
    });

    test('repairs damaged lists without losing layers', () {
      final broken = [
        _layer('h', parent: 'g', group: true),
        _layer('a', parent: 'nowhere'),
        _layer('b', parent: 'g'),
        _layer('g', parent: 'h', group: true),
        _layer('c', parent: 'a'),
      ];
      final fixed = LayerTree.repaired(broken);
      expect(fixed.map((l) => l.id).toSet(), {'a', 'b', 'c', 'g', 'h'});
      expect(fixed, hasLength(5));
      for (final (i, layer) in fixed.indexed) {
        expect(
          LayerTree.depthOf(fixed, layer),
          lessThanOrEqualTo(kMaxGroupDepth),
        );
        if (layer.parentId != null) {
          expect(LayerTree.indexOf(fixed, layer.parentId!), greaterThan(i));
        }
      }
      final whole = _tree();
      expect(_show(LayerTree.repaired(whole)), _show(whole));
    });
  });

  group('format', () {
    test('groups, masks and clipping survive saving', () {
      final doc = _rich();
      expect(doc.formatVersion, kProjectFormatVersion);
      final json = jsonDecode(doc.toJsonString()) as Map<String, dynamic>;
      final read = SketchDocument.fromJson(json);
      expect(jsonEncode(read.toJson()), jsonEncode(doc.toJson()));

      final mask = read.layerById('c')!.mask!;
      expect(
        (mask.base, mask.inverted, mask.enabled, mask.strokes.length),
        (0, true, false, 1),
      );
      final group = read.layerById('g')!;
      expect(group.isGroup && group.collapsed, isTrue);
      expect(read.layerById('h')!.parentId, 'g');
      expect(read.layerById('d')!.clipped, isTrue);
    });

    test('documents without them are written as before', () {
      final doc = _document([
        _layer('a').copyWith(strokes: [_stroke('s', Colors.red)]),
      ]);
      expect(doc.formatVersion, kVectorFormatVersion);
      final content = doc.toJson()['document'] as Map;
      expect((content['layers'] as List).single.keys, [
        'id',
        'name',
        'visible',
        'locked',
        'opacity',
        'strokes',
      ]);
      expect(
        doc
            .withLayer(doc.layers.single.copyWith(alphaLock: true))
            .formatVersion,
        kImageFormatVersion,
      );
    });

    test('a file with nothing but groups gets a layer', () {
      final json = _document([_layer('g', group: true)]).toJson();
      expect(SketchDocument.fromJson(json).layers.single.isGroup, isFalse);
    });

    test('visibility and lock are inherited', () {
      final doc = _rich();
      final hidden = doc.withLayer(
        doc.layerById('g')!.copyWith(visible: false),
      );
      expect(hidden.isShown(hidden.layerById('c')!), isFalse);
      expect(hidden.isShown(hidden.layerById('d')!), isTrue);
      final locked = doc.withLayer(doc.layerById('h')!.copyWith(locked: true));
      expect(locked.isLocked(locked.layerById('c')!), isTrue);
      expect(locked.isLocked(locked.layerById('b')!), isFalse);
    });

    test('the cloud file carries everything', () async {
      final doc = _rich();
      final back = await ProjectCodec.decode(await ProjectCodec.encode(doc));
      expect(jsonEncode(back.toJson()), jsonEncode(doc.toJson()));
    });

    test('live in .sketch6 and keep the older file', () async {
      final dir = await Directory.systemTemp.createTemp('sketch_groups_');
      addTearDown(() => dir.delete(recursive: true));
      final store = ProjectStore(directory: dir);
      final plain = _document([_layer('a')]);
      File file(String suffix) => File('${dir.path}/${plain.id}.$suffix');
      SketchDocument stamped(SketchDocument doc, int minute) =>
          doc.copyWith(updatedAt: DateTime(2026, 1, 1, 0, minute));

      await store.save(stamped(plain, 0));
      final before = await file('sketch').readAsString();
      final rich = plain.copyWith(layers: _rich().layers);
      await store.save(stamped(rich, 1));
      expect(file('sketch6').existsSync(), isTrue);
      expect(file('sketch').existsSync(), isFalse);
      expect(await file('sketch.v3backup').readAsString(), before);

      final loaded = (await ProjectStore(directory: dir).load()).single;
      expect(jsonEncode(loaded.layers), jsonEncode(rich.layers));

      await store.save(stamped(plain, 2));
      expect(file('sketch').existsSync(), isTrue);
      expect(file('sketch6').existsSync(), isFalse);
      await store.delete(plain.id);
      expect(dir.listSync(), isEmpty);
    });
  });
}

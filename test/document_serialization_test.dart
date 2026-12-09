import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';

Stroke _stroke({String id = 'stroke-1'}) {
  return Stroke.fromBrush(
    id: id,
    brush: BrushSpec.defaults(EditorTool.ink).copyWith(size: 7, opacity: 0.8),
    seed: 99,
    points: const [
      StrokePoint(position: Offset(10, 20), pressure: 0.5, tilt: 0.2),
      StrokePoint(position: Offset(40, 50), pressure: 0.9, tilt: 0.1),
    ],
  );
}

SketchDocument _document() {
  final layer1 = SketchLayer(
    id: 'layer-1',
    name: 'Ink',
    visible: true,
    locked: false,
    opacity: 1,
    strokes: [_stroke()],
  );
  final layer2 = SketchLayer(
    id: 'layer-2',
    name: 'Color',
    visible: false,
    locked: true,
    opacity: 0.4,
    strokes: const [],
  );
  return SketchDocument(
    id: 'doc-1',
    name: 'Test drawing',
    width: 1024,
    height: 768,
    background: const CanvasBackground(
      transparent: true,
      color: Color(0xFFFFFFFF),
    ),
    layers: [layer1, layer2],
    activeLayerId: 'layer-2',
    createdAt: DateTime.utc(2026, 1, 2, 3, 4),
    updatedAt: DateTime.utc(2026, 1, 3, 4, 5),
  );
}

void main() {
  group('SketchDocument serialization', () {
    test('v2 round-trip preserves layers, settings and stroke properties', () {
      final original = _document();
      final json = original.toJson();
      expect(json['format'], 'sketch');
      expect(json['version'], kProjectFormatVersion);

      final restored = SketchDocument.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );

      expect(restored.id, original.id);
      expect(restored.name, original.name);
      expect(restored.width, original.width);
      expect(restored.height, original.height);
      expect(restored.background.transparent, isTrue);
      expect(restored.layers.length, 2);
      expect(restored.activeLayerId, 'layer-2');
      expect(restored.layers[1].visible, isFalse);
      expect(restored.layers[1].locked, isTrue);
      expect(restored.layers[1].opacity, closeTo(0.4, 0.0001));

      final stroke = restored.layers.first.strokes.single;
      expect(stroke.id, 'stroke-1');
      expect(stroke.tool, EditorTool.ink);
      expect(stroke.size, 7);
      expect(stroke.opacity, closeTo(0.8, 0.0001));
      expect(stroke.points.length, 2);
      expect(stroke.points.first.position, const Offset(10, 20));
      expect(stroke.points.last.pressure, closeTo(0.9, 0.0001));
    });

    test('migrates the v1 flat project format into one layer', () {
      final legacy = {
        'id': 'legacy-doc',
        'name': 'Old drawing',
        'updatedAt': '2025-05-01T10:00:00.000Z',
        'strokes': [
          {
            'tool': 'pen',
            'color': 0xFF112233,
            'width': 9,
            'points': [
              {'x': 1.0, 'y': 2.0, 'pressure': 0.4},
              {'x': 3.0, 'y': 4.0, 'pressure': 0.8},
            ],
          },
          {
            'tool': 'eraser',
            'color': 0xFF000000,
            'width': 4,
            'points': [
              {'x': 5.0, 'y': 6.0, 'pressure': 1.0},
            ],
          },
        ],
      };

      final document = SketchDocument.fromJson(
        legacy,
        fallbackName: 'Imported',
        defaultLayerName: 'Layer',
      );

      expect(document.name, 'Old drawing');
      expect(document.width, 1600);
      expect(document.height, 1200);
      expect(document.layers.length, 1);
      expect(document.layers.single.name, 'Layer');
      expect(document.layers.single.strokes.length, 2);
      expect(document.layers.single.strokes.first.tool, EditorTool.ink);
      expect(document.layers.single.strokes.first.size, 9);
      expect(document.layers.single.strokes.last.tool, EditorTool.eraser);
      expect(document.background.transparent, isFalse);
      expect(document.background.color, const Color(0xFFFBFBF9));
    });

    test('rejects a newer project version instead of partially reading it', () {
      expect(
        () => SketchDocument.fromJson({
          'format': 'sketch',
          'version': kProjectFormatVersion + 1,
          'document': {'layers': []},
        }),
        throwsFormatException,
      );
    });

    test('skips corrupt points and keeps the rest of the stroke', () {
      final stroke = Stroke.fromJson({
        'id': 'corrupt',
        'tool': 'ink',
        'color': 0xFF000000,
        'size': 4,
        'points': [
          {'x': 1, 'y': 2, 'pressure': 0.5},
          {'x': 'not-a-number', 'y': 2},
          {'x': 3, 'y': 4, 'pressure': 1.0},
        ],
      });

      expect(stroke.points.length, 2);
      expect(stroke.points.last.position, const Offset(3, 4));
    });

    test('defaults missing brush properties for old strokes', () {
      final stroke = Stroke.fromJson({
        'tool': 'marker',
        'color': 0xFFFF0000,
        'width': 12,
        'points': [
          {'x': 0, 'y': 0, 'pressure': 1},
        ],
      });

      expect(stroke.tool, EditorTool.marker);
      // Legacy marker rendering multiplied its base width by three.
      expect(stroke.size, 36);
      expect(stroke.opacity, greaterThan(0));
      expect(stroke.points.single.tilt, 0);
    });
  });
}

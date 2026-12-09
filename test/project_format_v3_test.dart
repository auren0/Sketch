import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/stroke_input.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';

SketchDocument _doc() {
  final strokes = <Stroke>[];
  for (final tool in [EditorTool.airbrush, EditorTool.pencil, EditorTool.ink]) {
    final b = BrushSpec.defaults(tool).copyWith(size: 14);
    final s = StrokeSampler(smoothing: 0.3, spacing: b.spacing, size: b.size);
    s.begin(const ui.Offset(20, 20), 0.5, 0);
    for (var i = 1; i < 60; i++) {
      s.add(
        ui.Offset(20 + (i * 37 % 160) * 1.0, 20 + (i * 53 % 90) * 1.0),
        0.3 + 0.7 * ((i % 10) / 10),
        0.2,
      );
    }
    strokes.add(
      Stroke.fromBrush(
        id: 'x${tool.name}',
        brush: b,
        seed: 3,
        points: s.points,
      ),
    );
  }
  return SketchDocument.blank(name: 'd', width: 200, height: 120).copyWith(
    layers: [
      SketchLayer(
        id: 'l',
        name: 'l',
        visible: true,
        locked: false,
        opacity: 1,
        strokes: strokes,
      ),
    ],
  );
}

Future<List<int>> _pixels(SketchDocument d) async {
  final img = await DocumentRenderer.renderToImage(d);
  final bytes = (await img.toByteData())!.buffer.asUint8List();
  img.dispose();
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'v3 round trip is visually identical and much smaller than v2',
    () async {
      final doc = _doc();
      final json = jsonEncode(doc.toJson());
      final back = SketchDocument.fromJson(
        Map<String, dynamic>.from(jsonDecode(json) as Map),
      );

      final a = doc.layers.first.strokes;
      final b = back.layers.first.strokes;
      expect(b.length, a.length);
      for (var s = 0; s < a.length; s++) {
        expect(b[s].points.length, a[s].points.length);
        for (var i = 0; i < a[s].points.length; i++) {
          expect(
            (b[s].points[i].position - a[s].points[i].position).distance,
            lessThan(0.01),
          );
          expect(
            b[s].points[i].pressure,
            closeTo(a[s].points[i].pressure, 0.0001),
          );
          expect(b[s].points[i].tilt, closeTo(a[s].points[i].tilt, 0.0001));
        }
      }

      final pa = await _pixels(doc);
      final pb = await _pixels(back);
      var bad = 0;
      for (var i = 0; i < pa.length; i++) {
        if ((pa[i] - pb[i]).abs() > 24) bad++;
      }
      expect(bad, lessThan(pa.length ~/ 500));

      // Legacy v2 representation of the same points.
      final legacy = jsonEncode(
        doc.toJson()
          ..['version'] = 2
          ..['document'] = {
            ...(doc.toJson()['document'] as Map<String, dynamic>),
            'layers': [
              for (final layer in doc.layers)
                {
                  ...layer.toJson(),
                  'strokes': [
                    for (final s in layer.strokes)
                      (s.toJson()..remove('pq'))
                        ..['points'] = [for (final p in s.points) p.toJson()],
                  ],
                },
            ],
          },
      );
      expect(json.length * 8, lessThan(legacy.length));
    },
  );

  test('old v2 files with explicit point lists still load', () {
    final legacy = {
      'format': 'sketch',
      'version': 2,
      'document': {
        'id': 'old',
        'name': 'Old',
        'width': 100,
        'height': 100,
        'layers': [
          {
            'id': 'l1',
            'name': 'L',
            'visible': true,
            'locked': false,
            'opacity': 1.0,
            'strokes': [
              {
                'id': 's',
                'tool': 'pencil',
                'color': 0xFF000000,
                'size': 8.0,
                'points': [
                  {'x': 10.123456789, 'y': 20.5, 'pressure': 0.4, 'tilt': 0.1},
                  {'x': 30.0, 'y': 40.0, 'pressure': 0.6, 'tilt': 0.1},
                ],
              },
            ],
          },
        ],
      },
    };
    final doc = SketchDocument.fromJson(
      Map<String, dynamic>.from(jsonDecode(jsonEncode(legacy)) as Map),
    );
    final pts = doc.layers.first.strokes.single.points;
    expect(pts.length, 2);
    expect(pts.first.position.dx, 10.123456789);
    expect(pts.first.pressure, 0.4);
  });
}

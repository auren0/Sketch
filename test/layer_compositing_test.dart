import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';

Stroke _horizontal({
  required String id,
  required EditorTool tool,
  required Color color,
  required double size,
}) {
  return Stroke.fromBrush(
    id: id,
    brush: BrushSpec.defaults(tool).copyWith(size: size, color: color),
    seed: 7,
    points: const [
      StrokePoint(position: Offset(8, 50), pressure: 1, tilt: 0),
      StrokePoint(position: Offset(92, 50), pressure: 1, tilt: 0),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an upper-layer eraser never erases the layer below', () async {
    final lower = SketchLayer(
      id: 'lower',
      name: 'Lower',
      visible: true,
      locked: false,
      opacity: 1,
      strokes: [
        _horizontal(
          id: 'red',
          tool: EditorTool.ink,
          color: const Color(0xFFFF0000),
          size: 30,
        ),
      ],
    );
    final upper = SketchLayer(
      id: 'upper',
      name: 'Upper',
      visible: true,
      locked: false,
      opacity: 1,
      strokes: [
        _horizontal(
          id: 'blue',
          tool: EditorTool.ink,
          color: const Color(0xFF0000FF),
          size: 30,
        ),
        _horizontal(
          id: 'erase',
          tool: EditorTool.eraser,
          color: const Color(0xFF000000),
          size: 40,
        ),
      ],
    );
    final document = SketchDocument(
      id: 'doc',
      name: 'Eraser isolation',
      width: 100,
      height: 100,
      background: CanvasBackground.transparentBackground,
      layers: [lower, upper],
      activeLayerId: 'upper',
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );

    final image = await DocumentRenderer.renderToImage(document);
    try {
      final raw = await image.toByteData(format: ImageByteFormat.rawRgba);
      final offset = (50 * image.width + 50) * 4;
      final red = raw!.getUint8(offset);
      final green = raw.getUint8(offset + 1);
      final blue = raw.getUint8(offset + 2);
      final alpha = raw.getUint8(offset + 3);

      // The upper blue stroke was fully erased, revealing the untouched lower
      // red stroke. If layer isolation were broken, this pixel would be
      // transparent or white.
      expect(alpha, 255);
      expect(red, greaterThan(200));
      expect(green, lessThan(40));
      expect(blue, lessThan(40));
    } finally {
      image.dispose();
    }
  });

  test(
    'layer opacity changes the composite without hiding lower content',
    () async {
      final lower = SketchLayer(
        id: 'lower',
        name: 'Lower',
        visible: true,
        locked: false,
        opacity: 1,
        strokes: [
          _horizontal(
            id: 'red',
            tool: EditorTool.ink,
            color: const Color(0xFFFF0000),
            size: 50,
          ),
        ],
      );
      final upper = SketchLayer(
        id: 'upper',
        name: 'Upper',
        visible: true,
        locked: false,
        opacity: 0.5,
        strokes: [
          _horizontal(
            id: 'blue',
            tool: EditorTool.ink,
            color: const Color(0xFF0000FF),
            size: 50,
          ),
        ],
      );
      final document = SketchDocument(
        id: 'doc',
        name: 'Opacity',
        width: 100,
        height: 100,
        background: CanvasBackground.transparentBackground,
        layers: [lower, upper],
        activeLayerId: 'upper',
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      );

      final image = await DocumentRenderer.renderToImage(document);
      try {
        final raw = await image.toByteData(format: ImageByteFormat.rawRgba);
        final offset = (50 * image.width + 50) * 4;
        final red = raw!.getUint8(offset);
        final blue = raw.getUint8(offset + 2);
        expect(red, greaterThan(100));
        expect(blue, greaterThan(100));
      } finally {
        image.dispose();
      }
    },
  );
}

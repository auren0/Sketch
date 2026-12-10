import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/history.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';

SketchDocument _blank({int width = 800, int height = 600}) {
  return SketchDocument.blank(name: 'Test', width: width, height: height);
}

void _draw(DrawingController controller, {double x = 10}) {
  controller.beginStroke(ui.Offset(x, 10));
  controller.extendStroke(ui.Offset(x + 40, 40));
  controller.endStroke(documentPoint: ui.Offset(x + 80, 70));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DrawingController controller;

  setUp(() {
    controller = DrawingController(document: _blank());
  });

  tearDown(() {
    controller.dispose();
  });

  group('DrawingController strokes', () {
    test('commits strokes to the active layer and supports undo/redo', () {
      _draw(controller);
      expect(controller.document.totalStrokes, 1);
      expect(controller.document.layers.single.strokes.length, 1);
      expect(controller.canUndo, isTrue);

      controller.undo();
      expect(controller.document.totalStrokes, 0);
      expect(controller.canRedo, isTrue);

      controller.redo();
      expect(controller.document.totalStrokes, 1);
    });

    test('cancelled strokes do not enter history or the document', () {
      controller.beginStroke(ui.Offset.zero);
      controller.extendStroke(const ui.Offset(20, 20));
      controller.cancelStroke();

      expect(controller.document.totalStrokes, 0);
      expect(controller.canUndo, isFalse);
    });

    test('stores pressure and eraser tool for inverted input', () {
      controller.beginStroke(
        ui.Offset.zero,
        pressure: 0.3,
        toolOverride: EditorTool.eraser,
      );
      controller.endStroke(
        documentPoint: const ui.Offset(20, 20),
        pressure: 0.8,
      );

      final stroke = controller.document.layers.single.strokes.single;
      expect(stroke.tool, EditorTool.eraser);
      expect(stroke.points.first.pressure, closeTo(0.3, 0.001));
    });
  });

  group('Layers', () {
    test('adds, selects and draws on independent layers', () {
      _draw(controller, x: 10);
      controller.addLayer(name: 'Layer 2');

      expect(controller.document.layers.length, 2);
      expect(controller.activeLayer!.name, 'Layer 2');

      _draw(controller, x: 100);
      expect(controller.document.layers[0].strokes.length, 1);
      expect(controller.document.layers[1].strokes.length, 1);

      controller.undo();
      expect(controller.document.layers[1].strokes.length, 0);
      expect(controller.document.layers[0].strokes.length, 1);
    });

    test('eraser only affects the active layer', () {
      _draw(controller, x: 10);
      final lowerId = controller.activeLayer!.id;
      controller.addLayer(name: 'Eraser layer');
      final upperId = controller.activeLayer!.id;
      controller.setTool(EditorTool.eraser);

      _draw(controller, x: 50);

      final lower = controller.document.layerById(lowerId)!;
      final upper = controller.document.layerById(upperId)!;
      expect(lower.strokes.length, 1);
      expect(lower.strokes.single.tool, EditorTool.ink);
      expect(upper.strokes.length, 1);
      expect(upper.strokes.single.tool, EditorTool.eraser);
    });

    test('locked and hidden layers reject drawing', () {
      final id = controller.activeLayer!.id;
      controller.toggleLayerLock(id);
      expect(controller.beginStroke(ui.Offset.zero), isFalse);

      controller.undo();
      expect(controller.activeLayerLocked, isFalse);
      expect(controller.beginStroke(ui.Offset.zero), isTrue);
      controller.cancelStroke();

      controller.toggleLayerVisibility(id);
      expect(controller.beginStroke(ui.Offset.zero), isFalse);
    });

    test('continuous opacity changes become one undo entry', () {
      final id = controller.activeLayer!.id;
      _draw(controller);
      controller.beginHistoryGroup('Layer opacity');
      controller.setLayerOpacity(id, 0.8, recordHistory: false);
      controller.setLayerOpacity(id, 0.5, recordHistory: false);
      controller.endHistoryGroup();

      expect(controller.document.activeLayer!.opacity, closeTo(0.5, 0.001));
      controller.undo();
      expect(controller.document.activeLayer!.opacity, closeTo(1, 0.001));
    });

    test('merge down combines opaque stroke layers', () async {
      _draw(controller, x: 10);
      controller.addLayer(name: 'Upper');
      _draw(controller, x: 40);
      final upperId = controller.activeLayer!.id;

      expect(controller.previewMergeDown(upperId), LayerMergeResult.success);
      expect(await controller.mergeDown(upperId), LayerMergeResult.success);
      expect(controller.document.layers.length, 1);
      expect(controller.document.layers.single.strokes.length, 2);
    });

    test('merge down makes an image where strokes cannot be joined', () {
      _draw(controller, x: 10);
      controller.addLayer(name: 'Upper');
      _draw(controller, x: 40);
      final upperId = controller.activeLayer!.id;
      expect(controller.mergeDownMakesImage(upperId), isFalse);

      controller.setLayerOpacity(upperId, 0.7);
      expect(controller.mergeDownMakesImage(upperId), isTrue);
      controller.setLayerOpacity(upperId, 1);
      controller.setTool(EditorTool.eraser);
      _draw(controller, x: 30);
      expect(controller.mergeDownMakesImage(upperId), isTrue);

      controller.toggleLayerLock(upperId);
      expect(
        controller.previewMergeDown(upperId),
        LayerMergeResult.layerLocked,
      );
    });

    test('deleting the last layer is refused', () {
      final id = controller.activeLayer!.id;
      expect(controller.deleteLayer(id), isFalse);
      expect(controller.document.layers.length, 1);
    });

    test('reordering from the display order updates storage order', () {
      controller.addLayer(name: 'Top');
      final ids = controller.document.layers.map((layer) => layer.id).toList();
      expect(ids.length, 2);

      // Display is top-to-bottom: [Top, Bottom]. Move Top below Bottom.
      controller.reorderLayersFromDisplay(0, 1);
      expect(controller.document.layers.first.id, ids[1]);
      expect(controller.document.layers.last.id, ids[0]);

      controller.undo();
      expect(controller.document.layers.first.id, ids[0]);
      expect(controller.document.layers.last.id, ids[1]);
    });

    test('clear canvas clears all layers in one undoable operation', () {
      _draw(controller, x: 10);
      controller.addLayer(name: 'Top');
      _draw(controller, x: 60);
      expect(controller.document.totalStrokes, 2);

      controller.clearCanvas();
      expect(controller.document.totalStrokes, 0);
      controller.undo();
      expect(controller.document.totalStrokes, 2);
    });

    test('layer picture cache can be replayed after undo', () {
      _draw(controller);
      final layer = controller.activeLayer!;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      controller.paintLayerContent(canvas, layer);
      final picture = recorder.endRecording();
      picture.dispose();

      controller.undo();
      final recorder2 = ui.PictureRecorder();
      controller.paintLayerContent(
        ui.Canvas(recorder2),
        controller.activeLayer!,
      );
      recorder2.endRecording().dispose();
      expect(controller.document.totalStrokes, 0);
    });
  });

  group('HistoryManager generic behavior used by the controller', () {
    test('snapshot limit is bounded', () {
      final history = HistoryManager<String>(limit: 2);
      for (var index = 0; index < 5; index++) {
        history.record('$index', 'edit');
      }
      expect(history.undoCount, 2);
    });
  });
}

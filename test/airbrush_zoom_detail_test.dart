import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/rendering/stroke_renderer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('airbrush live bake keeps fine detail when zoomed in', () async {
    final controller = DrawingController(document: SketchDocument.blank(name: 'A', width: 300, height: 120));
    controller.setViewSize(const ui.Size(900, 360));
    controller.viewport.setScaleAt(3, ui.Offset.zero);
    expect(controller.viewport.scale, 3);
    addTearDown(controller.dispose);
    controller.setTool(EditorTool.airbrush);
    controller.setBrushSize(10);
    controller.setBrushOpacity(0.6);
    controller.setBrushSpacing(0.15);
    controller.setBrushSmoothing(0);
    controller.beginStroke(const ui.Offset(20, 60));
    for (var i = 1; i <= 100; i++) {
      controller.extendStroke(ui.Offset(i.isEven ? 20 : 120, 60 + (i % 7)));
    }
    expect(controller.activeChunkCount, lessThan(16)); // compaction happened
    Future<List<int>> render(void Function(ui.Canvas) draw) async {
      final r = ui.PictureRecorder();
      final c = ui.Canvas(r);
      c.scale(3);
      draw(c);
      final p = r.endRecording();
      final img = await p.toImage(900, 360);
      final b = (await img.toByteData())!.buffer.asUint8List();
      img.dispose(); p.dispose();
      return b;
    }
    final live = await render(controller.paintActiveStroke);
    controller.endStroke();
    final s = controller.document.layers.first.strokes.single;
    final fin = await render((c) => StrokeRenderer.paint(c, s));
    // high-frequency energy: sum |a(x)-a(x+1)|
    int energy(List<int> b) { var e = 0; for (var y = 0; y < 360; y++) { for (var x = 0; x < 899; x++) { e += (b[(y*900+x)*4+3]-b[(y*900+x+1)*4+3]).abs(); } } return e; }
    // Baking at document resolution and magnifying it lost ~35% of the edge energy.
    expect(energy(live), greaterThan(energy(fin) * 0.9));
  });
}

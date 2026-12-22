import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/ui/widgets/debug_perf_overlay.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('DebugPerfOverlay reports live controller metrics and resets', (
    tester,
  ) async {
    final controller = DrawingController(
      document: SketchDocument.blank(name: 'PerfTest', width: 400, height: 300),
    )
      ..devicePixelRatio = 2.0
      ..setViewSize(const ui.Size(400, 300));
    addTearDown(controller.dispose);

    controller.setTool(EditorTool.ink);
    controller.beginStroke(const ui.Offset(20, 20));
    controller.extendStroke(const ui.Offset(100, 80));
    controller.endStroke(documentPoint: const ui.Offset(180, 140));

    // Paint one frame so path & hit/miss counters populate.
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    controller.debugBeginFrame();
    controller.paintLayer(
      canvas,
      controller.document.layers.single,
      viewSpace: true,
    );
    recorder.endRecording().dispose();

    final snap = controller.debugPerfSnapshot();
    expect(snap, isNotNull);
    expect(snap!.layers, 1);
    expect(snap.strokes, 1);
    expect(snap.visibleStrokes, 1);
    expect(snap.visiblePoints, greaterThanOrEqualTo(2));
    expect(snap.dpr, 2.0);
    expect(snap.cacheHits + snap.cacheMisses, greaterThan(0));
    expect(snap.formatSummary(fps: 60, jankCount: 0), contains('[DebugPerf]'));

    var closed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DebugPerfOverlay(
            controller: controller,
            onClose: () => closed = true,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('DEBUG PERF'), findsOneWidget);
    expect(find.textContaining('FPS:'), findsOneWidget);
    expect(find.textContaining('Cache:'), findsOneWidget);
    expect(find.textContaining('Path:'), findsOneWidget);

    await tester.tap(find.text('Reset'));
    await tester.pump();
    final afterReset = controller.debugPerfSnapshot()!;
    expect(afterReset.cacheHits, 0);
    expect(afterReset.cacheMisses, 0);

    await tester.tap(find.text('x'));
    await tester.pump();
    expect(closed, isTrue);
  });

  testWidgets('leaving the stress test stops it before its editor is gone', (
    tester,
  ) async {
    DrawingController build() => DrawingController(
      document: SketchDocument.blank(name: 'Mine', width: 400, height: 300),
    )..setViewSize(const ui.Size(400, 300));
    final controller = build();
    final throwaway = build();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DebugPerfOverlay(
            controller: controller,
            onClose: () {},
            stressPage: (onReady) => TextButton(
              onPressed: () => onReady(throwaway),
              child: const Text('start'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Stress test'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('start'));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(throwaway.document.name, 'Stress');

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    throwaway.dispose();
    await tester.pump(const Duration(seconds: 6));
    expect(tester.takeException(), isNull);
    expect(find.text('Stress test stopped'), findsOneWidget);
    expect(controller.document.name, 'Mine');
  });
}

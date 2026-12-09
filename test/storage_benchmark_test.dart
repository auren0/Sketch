// ignore_for_file: avoid_print
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/storage/project_store.dart';

SketchDocument _doc(int index, {int strokeCount = 500}) {
  final strokes = <Stroke>[];
  final random = (index + 1) * 17;
  for (var stroke = 0; stroke < strokeCount; stroke++) {
    final points = <StrokePoint>[];
    final startX = (stroke % 20) * 70.0;
    final startY = (stroke ~/ 20) * 30.0;
    for (var point = 0; point < 24; point++) {
      points.add(
        StrokePoint(
          position: Offset(
            startX + point * 2.0 + (random % 7) * 0.2,
            startY + ((point + random) % 11).toDouble(),
          ),
          pressure: 0.4 + (point % 6) / 10,
          tilt: 0,
        ),
      );
    }
    strokes.add(
      Stroke.fromBrush(
        id: 's$stroke',
        brush: BrushSpec.defaults(EditorTool.ink).copyWith(size: 4),
        seed: stroke + 1,
        points: points,
      ),
    );
  }
  final layer = SketchLayer(
    id: 'layer-$index',
    name: 'Layer',
    visible: true,
    locked: false,
    opacity: 1,
    strokes: strokes,
  );
  return SketchDocument(
    id: 'project-$index',
    name: 'Project $index',
    width: 1600,
    height: 1200,
    background: CanvasBackground.solidWhite,
    layers: [layer],
    activeLayerId: layer.id,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('storage save benchmark', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = ProjectStore();

    final legacyDocs = [
      for (var i = 0; i < 4; i++) jsonEncode(_doc(i).toJson()),
    ];
    await prefs.setStringList(ProjectStore.projectsKey, legacyDocs);

    for (var i = 0; i < 4; i++) {
      await store.save(_doc(i));
    }

    final values = prefs.getStringList(ProjectStore.projectsKey) ?? legacyDocs;
    final changed = _doc(1).copyWith(name: 'Changed project 1');

    // Reconstruct the work the old save path did: parse every project and
    // re-encode the entire library.
    final parseWatch = Stopwatch()..start();
    final parsed = [
      for (final value in values)
        SketchDocument.fromJson(jsonDecode(value) as Map<String, dynamic>),
    ];
    final parseMs = parseWatch.elapsedMilliseconds;

    final encodeWatch = Stopwatch()..start();
    final encoded = [
      for (final project in parsed) jsonEncode(project.toJson()),
    ];
    encoded[1] = jsonEncode(changed.toJson());
    final encodeMs = encodeWatch.elapsedMilliseconds;

    final oldWatch = Stopwatch()..start();
    await prefs.setStringList(ProjectStore.projectsKey, encoded);
    final oldTotalMs = oldWatch.elapsedMilliseconds;

    final newWatch = Stopwatch()..start();
    await store.save(changed);
    final newTotalMs = newWatch.elapsedMilliseconds;

    // Keep a reference so the old list is not optimized away before the timer.
    expect(parsed.length, 4);
    expect(encoded.length, 4);
    print(
      'STORAGE parseAll=${parseMs}ms encodeAll=${encodeMs}ms '
      'oldMockWrite=${oldTotalMs}ms newSave=${newTotalMs}ms '
      'libraryBytes=${values.fold<int>(0, (sum, value) => sum + value.length)}',
    );
  });
}

import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/storage/project_store.dart';

Stroke _stroke({
  required String id,
  required EditorTool tool,
  required Color color,
}) {
  return Stroke.fromBrush(
    id: id,
    brush: BrushSpec.defaults(tool).copyWith(size: 40, color: color),
    seed: 1,
    points: const [
      StrokePoint(position: Offset(10, 50), pressure: 1, tilt: 0),
      StrokePoint(position: Offset(90, 50), pressure: 1, tilt: 0),
    ],
  );
}

SketchDocument _document() {
  final lower = SketchLayer(
    id: 'lower',
    name: 'Lower',
    visible: true,
    locked: false,
    opacity: 1,
    strokes: [
      _stroke(id: 'red', tool: EditorTool.ink, color: const Color(0xFFFF0000)),
    ],
  );
  final upper = SketchLayer(
    id: 'upper',
    name: 'Upper',
    visible: true,
    locked: true,
    opacity: 0.5,
    strokes: [
      _stroke(
        id: 'blue',
        tool: EditorTool.marker,
        color: const Color(0xFF0000FF),
      ),
    ],
  );
  return SketchDocument(
    id: 'stored',
    name: 'Stored',
    width: 100,
    height: 100,
    background: const CanvasBackground(
      transparent: false,
      color: Color(0xFFFFFFFF),
    ),
    layers: [lower, upper],
    activeLayerId: 'upper',
    createdAt: DateTime.utc(2026, 2, 1),
    updatedAt: DateTime.utc(2026, 2, 2),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('saves and reloads the complete layer stack', () async {
    final store = ProjectStore();
    await store.save(_document());

    // Simulate a fresh application process with a new store instance.
    final reloaded = await ProjectStore().load();
    expect(reloaded.length, 1);
    final project = reloaded.single;
    expect(project.id, 'stored');
    expect(project.name, 'Stored');
    expect(project.layers.length, 2);
    expect(project.activeLayerId, 'upper');
    expect(project.layers.first.strokes.single.tool, EditorTool.ink);
    expect(project.layers.last.strokes.single.tool, EditorTool.marker);
    expect(project.layers.last.locked, isTrue);
    expect(project.layers.last.opacity, closeTo(0.5, 0.001));
  });

  test('migrates a legacy library entry on load', () async {
    final legacy =
        '{"id":"old","name":"Old","updatedAt":'
        '"2025-01-01T00:00:00.000Z","strokes":[{"tool":"pen",'
        '"color":4278190335,"width":5,"points":[{"x":1,"y":2,"pressure":1}]}]}';
    SharedPreferences.setMockInitialValues({
      ProjectStore.projectsKey: [legacy],
    });

    final projects = await ProjectStore().load();
    expect(projects.single.name, 'Old');
    expect(projects.single.layers.single.strokes.single.tool, EditorTool.ink);
  });

  test('deletes only the requested project', () async {
    final store = ProjectStore();
    final first = _document();
    final second = _document().copyWith(id: 'second', name: 'Second');
    await store.save(first);
    await store.save(second);

    await store.delete('stored');
    final projects = await store.load();
    expect(projects.length, 1);
    expect(projects.single.id, 'second');
  });

  test('deleting the last project does not resurrect it from backup', () async {
    final store = ProjectStore();
    await store.save(_document());
    await store.delete('stored');

    final projects = await store.load();
    expect(projects, isEmpty);
  });

  test(
    'recovers project from .bak file when primary .sketch is corrupt',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'sketch_test_recovery_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final store = ProjectStore(directory: tempDir);
      final doc = _document();
      await store.save(doc);

      final projectFile = File('${tempDir.path}/${doc.id}.sketch');
      final bakFile = File('${tempDir.path}/${doc.id}.sketch.bak');
      expect(await projectFile.exists(), isTrue);

      // Create a valid backup file and corrupt the primary file:
      await projectFile.copy(bakFile.path);
      await projectFile.writeAsString('{"corrupted_json": [true, null, ');

      // Reload with a fresh store:
      final freshStore = ProjectStore(directory: tempDir);
      final recovered = await freshStore.load();

      expect(recovered.length, equals(1));
      expect(recovered.first.id, equals(doc.id));
      expect(recovered.first.name, equals(doc.name));
      // Verify primary file was restored
      expect(await projectFile.readAsString(), contains('"stored"'));
    },
  );

  test('isolates unrecoverable corrupt files into .sketch.corrupt', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'sketch_test_corrupt_',
    );
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final corruptFile = File('${tempDir.path}/bad_project.sketch');
    await corruptFile.writeAsString('TOTALLY_NOT_JSON_DATA_12345');

    final store = ProjectStore(directory: tempDir);
    final projects = await store.load();

    expect(projects, isEmpty);
    expect(await corruptFile.exists(), isFalse);
    expect(
      await File('${tempDir.path}/bad_project.sketch.corrupt').exists(),
      isTrue,
    );
  });

  test('does not rewrite unchanged project to disk', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'sketch_test_nowrite_',
    );
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final store = ProjectStore(directory: tempDir);
    final doc = _document();
    await store.save(doc);

    final projectFile = File('${tempDir.path}/${doc.id}.sketch');
    final modTime1 = (await projectFile.stat()).modified;

    await Future<void>.delayed(const Duration(milliseconds: 50));
    // Save unchanged document again
    await store.save(doc);

    final modTime2 = (await projectFile.stat()).modified;
    expect(modTime2, equals(modTime1));
  });

  test('archives and clears legacy SharedPreferences keys once .sketch files exist', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'sketch_test_legacy_clean_',
    );
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final store = ProjectStore(directory: tempDir);
    await store.save(_document());

    SharedPreferences.setMockInitialValues({
      ProjectStore.backupKey: ['{"id":"backup1"}'],
      'liniya_projects_migrated_v1': ['{"id":"migrated1"}'],
    });

    final projects = await ProjectStore(directory: tempDir).load();
    expect(projects.length, 1);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(ProjectStore.backupKey), isNull);
    expect(prefs.getStringList('liniya_projects_migrated_v1'), isNull);

    final archiveFile = File('${tempDir.path}/legacy_shared_prefs_backup.json');
    expect(await archiveFile.exists(), isTrue);
    final contents = await archiveFile.readAsString();
    expect(contents, contains('backup1'));
    expect(contents, contains('migrated1'));
  });
}

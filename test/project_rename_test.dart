import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/storage/project_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a renamed project is persisted in the same format', () async {
    final dir = await Directory.systemTemp.createTemp('sketch_rename_');
    addTearDown(() => dir.delete(recursive: true));
    final doc = SketchDocument.blank(name: 'Old', width: 100, height: 80);
    final store = ProjectStore(directory: dir);
    await store.save(doc);
    await store.save(doc.copyWith(name: 'New', updatedAt: DateTime.utc(2030)));

    final loaded = (await ProjectStore(directory: dir).load()).single;
    expect(loaded.name, 'New');
    expect(loaded.id, doc.id);
    final json = jsonDecode(
      File('${dir.path}/${doc.id}.sketch').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(json['version'], kVectorFormatVersion);
  });

  test('an old file without a name still opens', () {
    final json = SketchDocument.blank(
      name: 'x',
      width: 100,
      height: 80,
    ).toJson();
    (json['document'] as Map).remove('name');
    expect(SketchDocument.fromJson(json).name, isNotEmpty);
  });
}

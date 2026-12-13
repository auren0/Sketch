import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/storage/project_store.dart';
import 'package:sketch/src/storage/web_blob_store.dart';

class _MemoryBlobs implements WebBlobStore {
  final Map<String, String> values = {};
  bool full = false;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    if (full) throw StateError('QuotaExceededError');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async => values.remove(key);
}

const _indexKey = 'sketch_web_projects_index_v2';
const _prefix = 'sketch_web_proj_v2_';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final document = SketchDocument.blank(name: 'Old', width: 100, height: 100);
  final key = '$_prefix${document.id}';
  final json = jsonEncode(document.toJson());

  setUp(() {
    SharedPreferences.setMockInitialValues({
      _indexKey: [document.id],
      key: json,
    });
  });

  test('projects move from preferences to the blob store', () async {
    final blobs = _MemoryBlobs();
    final loaded = await ProjectStore.web(Future.value(blobs)).load();

    expect(loaded.single.name, 'Old');
    expect(blobs.values[key], json);
    expect((await SharedPreferences.getInstance()).getString(key), isNull);
    // And are found there the next time.
    final again = await ProjectStore.web(Future.value(blobs)).load();
    expect(again.single.id, document.id);
  });

  test('a failed move keeps the preferences copy', () async {
    final blobs = _MemoryBlobs()..full = true;
    final loaded = await ProjectStore.web(Future.value(blobs)).load();

    expect(loaded.single.name, 'Old');
    expect((await SharedPreferences.getInstance()).getString(key), json);
  });

  test('a newer preferences copy replaces the stored one', () async {
    final older = jsonDecode(json) as Map<String, dynamic>;
    older['document']['name'] = 'Stale';
    older['document']['updatedAt'] = '2000-01-01T00:00:00.000';
    final blobs = _MemoryBlobs()..values[key] = jsonEncode(older);

    final loaded = await ProjectStore.web(Future.value(blobs)).load();

    expect(loaded.single.name, 'Old');
    expect(blobs.values[key], json);
  });

  test('without a blob store preferences are still used', () async {
    final store = ProjectStore.web(Future.value());
    await store.save(document.copyWith(name: 'Saved'));

    expect((await store.loadOne(document.id))!.name, 'Saved');
    await store.delete(document.id);
    expect(await store.loadOne(document.id), isNull);
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/storage/windows_data_migration.dart';

void main() {
  late Directory root;
  late Directory from;
  late Directory to;

  File file(Directory dir, String name) => File('${dir.path}/$name');

  void write(Directory dir, String name, String content) => file(dir, name)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  setUp(() {
    root = Directory.systemTemp.createTempSync('sketch_migration_');
    from = Directory('${root.path}/com.example/sketch');
    to = Directory('${root.path}/auren0/Sketch')..createSync(recursive: true);
    write(from, 'shared_preferences.json', '{"a":1}');
    write(from, 'flutter_secure_storage.dat', 'token');
    write(from, 'projects/one.sketch', 'project');
    write(from, 'projects/one.assets/abc', 'image');
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<DataMigrationResult> migrate() =>
      migrateDataDirectory(from: from, to: to);

  test('copies everything once and keeps the old folder', () async {
    expect(await migrate(), DataMigrationResult.copied);
    for (final name in [
      'shared_preferences.json',
      'flutter_secure_storage.dat',
      'projects/one.sketch',
      'projects/one.assets/abc',
    ]) {
      expect(
        file(to, name).readAsStringSync(),
        file(from, name).readAsStringSync(),
      );
    }
    expect(file(to, migrationDoneMarker).existsSync(), isTrue);

    file(to, 'projects/one.sketch').deleteSync();
    expect(await migrate(), DataMigrationResult.alreadyDone);
    expect(file(to, 'projects/one.sketch').existsSync(), isFalse);
  });

  test('never overwrites existing new data', () async {
    write(to, 'shared_preferences.json', 'new');
    expect(await migrate(), DataMigrationResult.skipped);
    expect(file(to, 'shared_preferences.json').readAsStringSync(), 'new');
    expect(file(to, 'projects/one.sketch').existsSync(), isFalse);
  });

  test('does nothing without an old folder', () async {
    from.deleteSync(recursive: true);
    expect(await migrate(), DataMigrationResult.nothingToMigrate);
    expect(to.listSync(), isEmpty);
  });

  test('a failed copy holds back settings and resumes later', () async {
    // A directory in the way of the partial file makes one copy fail.
    final blocker = Directory('${to.path}/projects/one.sketch.migrating')
      ..createSync(recursive: true);
    expect(await migrate(), DataMigrationResult.failed);
    expect(file(to, 'shared_preferences.json').existsSync(), isFalse);
    expect(file(to, migrationDoneMarker).existsSync(), isFalse);

    blocker.deleteSync();
    expect(await migrate(), DataMigrationResult.copied);
    expect(file(to, 'projects/one.sketch').readAsStringSync(), 'project');
    expect(file(to, 'shared_preferences.json').existsSync(), isTrue);
  });
}

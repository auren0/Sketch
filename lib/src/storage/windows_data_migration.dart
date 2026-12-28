import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Windows derives the data folder from the exe's CompanyName and ProductName.
/// Builds before 1.0.0 shipped used `com.example\sketch`.
const String migrationDoneMarker = '.migrated_from_com_example';
const String _pendingMarker = '.migration_pending';
const String _partialSuffix = '.migrating';

enum DataMigrationResult {
  alreadyDone,
  nothingToMigrate,
  skipped,
  copied,
  failed,
}

/// Copies the old Windows data folder to the current one. Must run before
/// anything reads settings, projects or tokens. Never throws.
Future<void> migrateWindowsDataIfNeeded() async {
  if (kIsWeb || !Platform.isWindows) return;
  try {
    final current = await getApplicationSupportDirectory();
    // %APPDATA%\<company>\<product> -> %APPDATA%\com.example\sketch
    final roaming = current.parent.parent.path;
    final result = await migrateDataDirectory(
      from: Directory('$roaming\\com.example\\sketch'),
      to: current,
    );
    debugPrint('Data folder migration: ${result.name}');
  } catch (error, stack) {
    debugPrint('Data folder migration failed: $error\n$stack');
  }
}

/// Copies every file of [from] into [to] and leaves [from] untouched.
///
/// Existing files are never overwritten, and a [to] that already holds data is
/// left alone. A failed or interrupted copy is resumed on the next start.
/// Settings and tokens are copied last: the sync state must never arrive
/// without the projects it describes.
@visibleForTesting
Future<DataMigrationResult> migrateDataDirectory({
  required Directory from,
  required Directory to,
}) async {
  try {
    final done = File('${to.path}/$migrationDoneMarker');
    if (await done.exists()) return DataMigrationResult.alreadyDone;
    if (!await from.exists()) return DataMigrationResult.nothingToMigrate;

    final pending = File('${to.path}/$_pendingMarker');
    if (!await pending.exists() && await _hasFiles(to)) {
      await done.writeAsString('skipped: data already present\n', flush: true);
      return DataMigrationResult.skipped;
    }

    final sources = <String, File>{
      await for (final entity in from.list(recursive: true, followLinks: false))
        if (entity is File)
          entity.path.substring(from.path.length + 1).replaceAll('\\', '/'):
              entity,
    };
    // Projects live in subfolders; settings and tokens are top-level files.
    int rank(String path) => path.contains('/') ? 0 : 1;
    final names = sources.keys.toList()
      ..sort((a, b) {
        final byRank = rank(a).compareTo(rank(b));
        return byRank != 0 ? byRank : a.compareTo(b);
      });

    await to.create(recursive: true);
    await pending.writeAsString(from.path, flush: true);

    var bytes = 0;
    for (final name in names) {
      final source = sources[name]!;
      final target = File('${to.path}/$name');
      if (await target.exists()) continue;
      await target.parent.create(recursive: true);
      final partial = await source.copy('${target.path}$_partialSuffix');
      final size = await source.length();
      if (await partial.length() != size) {
        throw FileSystemException('Copied size differs', target.path);
      }
      await partial.rename(target.path);
      bytes += size;
    }

    for (final name in names) {
      if (!await File('${to.path}/$name').exists()) {
        throw FileSystemException('File missing after copy', name);
      }
    }

    await done.writeAsString(
      'files: ${names.length}, bytes copied: $bytes\n',
      flush: true,
    );
    await pending.delete();
    return DataMigrationResult.copied;
  } catch (error, stack) {
    debugPrint('Data folder migration failed: $error\n$stack');
    return DataMigrationResult.failed;
  }
}

Future<bool> _hasFiles(Directory directory) async {
  if (!await directory.exists()) return false;
  return directory
      .list(recursive: true, followLinks: false)
      .any((entity) => entity is File);
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/brush.dart';
import '../models/color_palette.dart';
import '../models/document.dart';
import '../models/raster.dart';
import 'web_blob_store.dart';
import 'web_blob_store_stub.dart'
    if (dart.library.js_interop) 'web_blob_store_web.dart';

String _encodeProjectJson(Map<String, dynamic> jsonMap) => jsonEncode(jsonMap);

int _documentPointCount(SketchDocument project) {
  var total = 0;
  for (final layer in project.layers) {
    for (final stroke in layer.items) {
      total += stroke.points.length;
    }
  }
  return total;
}

final RegExp _assetReference = RegExp(r'"asset":"([0-9a-f]{64})"');

/// Versioned project storage.
///
/// On native platforms (Windows, Linux, Android), projects are stored
/// as independent `.sketch` files in an application directory to prevent the severe
/// I/O bottlenecks and Task Manager disk spikes caused by rewriting the entire
/// library into `SharedPreferences` on every save.
///
/// On Web, projects are kept in IndexedDB (localStorage holds only about 5 MB);
/// copies still in `SharedPreferences` are moved there as they are read.
/// Headless test environments use `SharedPreferences` with per-project keys.
///
/// Projects with images, blend modes or alpha lock are format v4 and live in `<id>.sketch4`, which older
/// builds do not list (they would treat the file as damaged); the images are in
/// `<id>.assets/`, one file per SHA-256, each written once. Projects with text
/// are format v5 and live in `<id>.sketch5`, those with layer groups, masks or
/// clipping are v6 and live in `<id>.sketch6` in the same way. The last v3, v4
/// or v5 file is kept aside as `.v3backup`, `.v4backup` or `.v5backup`.
///
/// Existing projects in the legacy `liniya_projects_v1` SharedPreferences store are
/// automatically migrated on first load, verified, and safely backed up without
/// any data loss.
class ProjectStore {
  ProjectStore({Directory? directory})
    : _backend = _createBackend(directory: directory);

  /// The browser backend over [blobs], for tests.
  @visibleForTesting
  ProjectStore.web(Future<WebBlobStore?> blobs)
    : _backend = _WebProjectStorage(blobs: blobs);

  /// Preserved for backward compatibility and legacy migration.
  static const String projectsKey = 'liniya_projects_v1';
  static const String backupKey = 'liniya_projects_backup_v1';

  /// Serialized write queue to guarantee order across fast asynchronous operations.
  static Future<void> _writeQueue = Future<void>.value();

  final _ProjectStorageBackend _backend;

  static _ProjectStorageBackend _createBackend({Directory? directory}) {
    if (kIsWeb) {
      return _WebProjectStorage();
    }
    return _NativeProjectStorage(directory: directory);
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _writeQueue = _writeQueue.then(
      (_) async {
        try {
          final result = await action();
          completer.complete(result);
        } catch (error, stack) {
          debugPrint('Project store operation failed: $error\n$stack');
          completer.completeError(error, stack);
        }
      },
      onError: (_) async {
        try {
          final result = await action();
          completer.complete(result);
        } catch (error, stack) {
          debugPrint('Project store operation failed: $error\n$stack');
          completer.completeError(error, stack);
        }
      },
    );
    return completer.future;
  }

  Future<List<SketchDocument>> load({
    String fallbackName = 'Imported project',
    String defaultLayerName = 'Layer 1',
  }) {
    return _backend.load(
      fallbackName: fallbackName,
      defaultLayerName: defaultLayerName,
    );
  }

  /// Loads one project by id, or null when missing/unreadable.
  Future<SketchDocument?> loadOne(
    String id, {
    String fallbackName = 'Imported project',
    String defaultLayerName = 'Layer 1',
  }) {
    return _backend.loadOne(
      id,
      fallbackName: fallbackName,
      defaultLayerName: defaultLayerName,
    );
  }

  /// Local mutations announced to cloud sync. Writes made by the sync engine
  /// itself run inside [runAsSyncWrite] and are not announced (no echo loop).
  static final StreamController<ProjectChange> _changes =
      StreamController<ProjectChange>.broadcast(sync: true);

  static Stream<ProjectChange> get changes => _changes.stream;

  static const Symbol _syncWriteKey = #sketchSyncWrite;

  static Future<T> runAsSyncWrite<T>(Future<T> Function() action) =>
      runZoned(action, zoneValues: {_syncWriteKey: true});

  static bool get _inSyncWrite => Zone.current[_syncWriteKey] == true;

  Future<void> save(SketchDocument project) {
    final announce = !_inSyncWrite;
    return _enqueue(() => _backend.save(project)).then((_) {
      if (announce) _changes.add(ProjectChange(project.id, deleted: false));
    });
  }

  /// Removes images that neither [open] nor any saved version of it uses, such
  /// as undone fills. Call when a project is opened, before it has history.
  Future<void> collectGarbage(SketchDocument open) {
    return _enqueue(() => _backend.collectGarbage(open))
        .catchError((Object error) {
          debugPrint('Could not clean up images of ${open.id}: $error');
        });
  }

  Future<void> delete(String id) {
    final announce = !_inSyncWrite;
    return _enqueue(() => _backend.delete(id)).then((_) {
      if (announce) _changes.add(ProjectChange(id, deleted: true));
    });
  }
}

class ProjectChange {
  const ProjectChange(this.id, {required this.deleted});
  final String id;
  final bool deleted;
}

abstract interface class _ProjectStorageBackend {
  Future<List<SketchDocument>> load({
    required String fallbackName,
    required String defaultLayerName,
  });

  Future<void> save(SketchDocument project);

  Future<void> delete(String id);

  Future<void> collectGarbage(SketchDocument open);

  Future<SketchDocument?> loadOne(
    String id, {
    required String fallbackName,
    required String defaultLayerName,
  });
}

/// Native file-per-project storage with atomic replacement, backup recovery,
/// and legacy SharedPreferences migration.
class _NativeProjectStorage implements _ProjectStorageBackend {
  _NativeProjectStorage({Directory? directory}) : _customDirectory = directory;

  final Directory? _customDirectory;
  Directory? _resolvedDir;
  _ProjectStorageBackend? _fallbackWebStorage;
  final Map<String, String> _lastSavedJsonById = {};

  Future<Directory?> _getDirectory() async {
    final resolved = _resolvedDir;
    if (resolved != null) return resolved;
    final custom = _customDirectory;
    if (custom != null) {
      if (!await custom.exists()) {
        await custom.create(recursive: true);
      }
      _resolvedDir = custom;
      return custom;
    }

    try {
      final base = await getApplicationSupportDirectory().timeout(
        const Duration(milliseconds: 500),
      );
      final dir = Directory('${base.path}/projects');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      _resolvedDir = dir;
      return dir;
    } catch (_) {
      try {
        final base = await getApplicationDocumentsDirectory().timeout(
          const Duration(milliseconds: 500),
        );
        final dir = Directory('${base.path}/Sketch/projects');
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        _resolvedDir = dir;
        return dir;
      } catch (_) {
        return null;
      }
    }
  }

  _ProjectStorageBackend _fallback() {
    return _fallbackWebStorage ??= _WebProjectStorage();
  }

  @override
  Future<List<SketchDocument>> load({
    required String fallbackName,
    required String defaultLayerName,
  }) async {
    final dir = await _getDirectory();
    if (dir == null) {
      return _fallback().load(
        fallbackName: fallbackName,
        defaultLayerName: defaultLayerName,
      );
    }

    // 1. Check and perform migration from legacy SharedPreferences if present.
    await _migrateLegacyIfNeeded(
      fallbackName: fallbackName,
      defaultLayerName: defaultLayerName,
      targetDir: dir,
    );

    // 2. Load all project files from the directory.
    final ids = <String>{
      for (final entity in dir.listSync())
        if (entity is File) ?_projectIdOf(entity.path),
    };

    final projects = <SketchDocument>[];
    for (final id in ids) {
      final doc = await _loadNewest(
        dir,
        id,
        fallbackName: fallbackName,
        defaultLayerName: defaultLayerName,
        isolateDamaged: true,
      );
      if (doc != null) projects.add(doc);
    }

    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return projects;
  }

  static String? _projectIdOf(String path) {
    final name = path.substring(path.lastIndexOf(RegExp(r'[/\\]')) + 1);
    for (final suffix in const [
      '.sketch',
      '.sketch4',
      '.sketch5',
      '.sketch6',
    ]) {
      if (name.endsWith(suffix)) {
        return name.substring(0, name.length - suffix.length);
      }
    }
    return null;
  }

  /// Reads `<id>.sketch6`, `.sketch5`, `.sketch4` and `.sketch`; if several
  /// exist the newest wins.
  Future<SketchDocument?> _loadNewest(
    Directory dir,
    String id, {
    required String fallbackName,
    required String defaultLayerName,
    required bool isolateDamaged,
  }) async {
    SketchDocument? best;
    String? bestJson;
    for (final suffix in const ['sketch6', 'sketch5', 'sketch4', 'sketch']) {
      final file = File('${dir.path}/$id.$suffix');
      if (!await file.exists()) continue;

      SketchDocument? doc;
      String? json;
      // The primary file first, then crash recovery from its backup.
      for (final source in [file, File('${file.path}.bak')]) {
        if (!await source.exists()) continue;
        try {
          final text = await source.readAsString();
          final decoded = jsonDecode(text);
          if (decoded is! Map) continue;
          doc = SketchDocument.fromJson(
            Map<String, dynamic>.from(decoded),
            fallbackName: fallbackName,
            defaultLayerName: defaultLayerName,
            resolveAsset: (hash) =>
                RasterAsset(hash, loader: () => _readAsset(dir, id, hash)),
          );
          json = text;
          if (source.path != file.path && isolateDamaged) {
            // Restore primary file from valid backup.
            await source.copy(file.path);
            debugPrint('Recovered project from ${source.path}.');
          }
          break;
        } catch (error) {
          debugPrint('Project file damaged (${source.path}): $error');
        }
      }

      if (doc == null) {
        if (isolateDamaged) {
          try {
            await file.rename('${file.path}.corrupt');
            debugPrint('Isolated unrecoverable project ${file.path}.corrupt');
          } catch (_) {}
        }
        continue;
      }
      if (best == null || doc.updatedAt.isAfter(best.updatedAt)) {
        best = doc;
        bestJson = json;
      }
    }
    if (best != null && isolateDamaged) _lastSavedJsonById[id] = bestJson!;
    return best;
  }

  static Future<Uint8List?> _readAsset(
    Directory dir,
    String id,
    String hash,
  ) async {
    final file = File('${dir.path}/$id.assets/$hash');
    return await file.exists() ? file.readAsBytes() : null;
  }

  /// Images are immutable and named by content, so each is written only once,
  /// before the project file that refers to it.
  Future<void> _writeAssets(Directory dir, SketchDocument project) async {
    final folder = Directory('${dir.path}/${project.id}.assets');
    for (final asset in project.rasterAssets.values) {
      final file = File('${folder.path}/${asset.hash}');
      if (await file.exists()) continue;
      final bytes = await asset.read();
      if (bytes == null) {
        // Already missing before this save: keep the reference and move on.
        if (_lastSavedJsonById[project.id]?.contains(asset.hash) ?? false) {
          continue;
        }
        throw FileSystemException('Image data is unavailable', file.path);
      }
      await folder.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    }
  }

  @override
  Future<void> collectGarbage(SketchDocument open) async {
    final dir = await _getDirectory();
    if (dir == null) return;
    final folder = Directory('${dir.path}/${open.id}.assets');
    if (!await folder.exists()) return;

    final used = {...open.rasterAssets.keys};
    for (final name in [
      'sketch6',
      'sketch6.bak',
      'sketch5',
      'sketch5.bak',
      'sketch5.v5backup',
      'sketch4',
      'sketch4.bak',
      'sketch4.v4backup',
    ]) {
      final file = File('${dir.path}/${open.id}.$name');
      if (!await file.exists()) continue;
      final text = await file.readAsString();
      used.addAll(_assetReference.allMatches(text).map((m) => m.group(1)!));
    }

    await for (final entity in folder.list()) {
      final name = entity.path.substring(entity.parent.path.length + 1);
      if (entity is File && !used.contains(name)) await entity.delete();
    }
    if (await folder.list().isEmpty) await folder.delete();
  }

  Future<void> _migrateLegacyIfNeeded({
    required String fallbackName,
    required String defaultLayerName,
    required Directory targetDir,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      var legacy = prefs.getStringList(ProjectStore.projectsKey);

      if (legacy == null || legacy.isEmpty) {
        final existingFiles = targetDir.listSync().where(
          (e) => e is File && _projectIdOf(e.path) != null,
        );
        final backup = prefs.getStringList(ProjectStore.backupKey);
        if (existingFiles.isEmpty) {
          if (backup != null && backup.isNotEmpty) {
            legacy = backup;
          }
        } else {
          // Legacy projects are already stored as individual .sketch files.
          // Archive any huge leftover SharedPreferences backup lists once to
          // disk and remove them so settings reads/writes don't drag 35 MB.
          final migrated = prefs.getStringList('liniya_projects_migrated_v1');
          final hasBackup = backup != null && backup.isNotEmpty;
          final hasMigrated = migrated != null && migrated.isNotEmpty;
          if (hasBackup || hasMigrated) {
            final archiveFile = File(
              '${targetDir.path}/legacy_shared_prefs_backup.json',
            );
            if (!await archiveFile.exists()) {
              await archiveFile.writeAsString(
                jsonEncode({
                  if (hasBackup) ProjectStore.backupKey: backup,
                  if (hasMigrated) 'liniya_projects_migrated_v1': migrated,
                }),
                flush: true,
              );
            }
            if (hasBackup) await prefs.remove(ProjectStore.backupKey);
            if (hasMigrated) await prefs.remove('liniya_projects_migrated_v1');
            debugPrint(
              'Archived and cleared leftover legacy SharedPreferences keys.',
            );
          }
        }
      }

      if (legacy != null && legacy.isNotEmpty) {
        debugPrint(
          'Migrating ${legacy.length} legacy project(s) to file-per-project storage...',
        );
        var migrated = 0;
        for (final raw in legacy) {
          try {
            final decoded = jsonDecode(raw);
            if (decoded is! Map) continue;
            final doc = SketchDocument.fromJson(
              Map<String, dynamic>.from(decoded),
              fallbackName: fallbackName,
              defaultLayerName: defaultLayerName,
            );
            await save(doc);
            migrated++;
          } catch (error) {
            debugPrint('Failed to migrate project entry: $error');
          }
        }

        if (migrated > 0) {
          // Keep a backup of the migrated entries and clear the legacy key.
          await prefs.setStringList('liniya_projects_migrated_v1', legacy);
          await prefs.remove(ProjectStore.projectsKey);
          debugPrint(
            'Migration successful: $migrated project(s) migrated to files.',
          );
        }
      }
    } catch (error) {
      debugPrint('Legacy migration check failed: $error');
    }
  }

  @override
  Future<void> save(SketchDocument project) async {
    final dir = await _getDirectory();
    if (dir == null) {
      return _fallback().save(project);
    }

    final jsonMap = project.toJson();
    final encoded = !kIsWeb && _documentPointCount(project) >= 500
        ? await compute(_encodeProjectJson, jsonMap)
        : jsonEncode(jsonMap);

    // Do not rewrite unchanged documents to disk.
    if (_lastSavedJsonById[project.id] == encoded) {
      return;
    }

    final version = project.formatVersion;
    if (project.hasRaster) await _writeAssets(dir, project);
    final suffix = switch (version) {
      kProjectFormatVersion => 'sketch6',
      kTextFormatVersion => 'sketch5',
      kImageFormatVersion => 'sketch4',
      _ => 'sketch',
    };
    final file = File('${dir.path}/${project.id}.$suffix');
    final tmpFile = File('${file.path}.tmp');
    final bakFile = File('${file.path}.bak');

    // 1. Write to temporary file with flush to guarantee persistence.
    await tmpFile.writeAsString(encoded, flush: true);

    // 2. Safe atomic replacement with backup copy.
    if (await file.exists()) {
      try {
        await file.copy(bakFile.path);
      } catch (_) {}
      try {
        await file.delete();
      } catch (_) {}
    }

    await tmpFile.rename(file.path);
    _lastSavedJsonById[project.id] = encoded;

    // Only one format may stay readable.
    final base = '${dir.path}/${project.id}';
    // Older versions are kept aside instead of deleted.
    if (version > kVectorFormatVersion) {
      await _setAside(File('$base.sketch'), '$base.sketch.v3backup');
      await _deleteIfExists(File('$base.sketch.bak'));
    }
    if (version > kImageFormatVersion) {
      await _setAside(File('$base.sketch4'), '$base.sketch4.v4backup');
      await _deleteIfExists(File('$base.sketch4.bak'));
    }
    if (version > kTextFormatVersion) {
      await _setAside(File('$base.sketch5'), '$base.sketch5.v5backup');
      await _deleteIfExists(File('$base.sketch5.bak'));
    }
    for (final newer in [
      if (version < kImageFormatVersion) 'sketch4',
      if (version < kTextFormatVersion) 'sketch5',
      if (version < kProjectFormatVersion) 'sketch6',
    ]) {
      await _deleteIfExists(File('$base.$newer'));
      await _deleteIfExists(File('$base.$newer.bak'));
    }
  }

  static Future<void> _setAside(File file, String backup) async {
    if (!await file.exists()) return;
    await _deleteIfExists(File(backup));
    await file.rename(backup);
  }

  static Future<void> _deleteIfExists(File file) async {
    if (await file.exists()) await file.delete();
  }

  @override
  Future<SketchDocument?> loadOne(
    String id, {
    required String fallbackName,
    required String defaultLayerName,
  }) async {
    final dir = await _getDirectory();
    if (dir == null) {
      return _fallback().loadOne(
        id,
        fallbackName: fallbackName,
        defaultLayerName: defaultLayerName,
      );
    }
    return _loadNewest(
      dir,
      id,
      fallbackName: fallbackName,
      defaultLayerName: defaultLayerName,
      isolateDamaged: false,
    );
  }

  @override
  Future<void> delete(String id) async {
    final dir = await _getDirectory();
    if (dir == null) {
      return _fallback().delete(id);
    }

    for (final suffix in const [
      'sketch',
      'sketch.tmp',
      'sketch.bak',
      'sketch.v3backup',
      'sketch4',
      'sketch4.tmp',
      'sketch4.bak',
      'sketch4.v4backup',
      'sketch5',
      'sketch5.tmp',
      'sketch5.bak',
      'sketch5.v5backup',
      'sketch6',
      'sketch6.tmp',
      'sketch6.bak',
    ]) {
      try {
        await _deleteIfExists(File('${dir.path}/$id.$suffix'));
      } catch (_) {}
    }
    try {
      final assets = Directory('${dir.path}/$id.assets');
      if (await assets.exists()) await assets.delete(recursive: true);
    } catch (_) {}

    _lastSavedJsonById.remove(id);
  }
}

/// Browser storage: one entry per project in IndexedDB, or in SharedPreferences
/// where IndexedDB is unavailable. The index is small and stays in preferences.
class _WebProjectStorage implements _ProjectStorageBackend {
  _WebProjectStorage({Future<WebBlobStore?>? blobs}) : _given = blobs;

  final Future<WebBlobStore?>? _given;
  static Future<WebBlobStore?>? _shared;

  Future<WebBlobStore?> get _blobs =>
      _given ?? (_shared ??= openWebBlobStore());

  static const String _indexKey = 'sketch_web_projects_index_v2';
  static const String _projectPrefix = 'sketch_web_proj_v2_';

  final Map<String, String> _lastSavedJsonById = {};

  @override
  Future<List<SketchDocument>> load({
    required String fallbackName,
    required String defaultLayerName,
  }) async {
    final prefs = await SharedPreferences.getInstance();

    // Migrate from legacy format if present.
    final legacy = prefs.getStringList(ProjectStore.projectsKey);
    if (legacy != null && legacy.isNotEmpty) {
      for (final raw in legacy) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! Map) continue;
          final doc = SketchDocument.fromJson(
            Map<String, dynamic>.from(decoded),
            fallbackName: fallbackName,
            defaultLayerName: defaultLayerName,
          );
          await save(doc);
        } catch (_) {}
      }
      await prefs.remove(ProjectStore.projectsKey);
    }

    final index = prefs.getStringList(_indexKey) ?? const <String>[];
    final projects = <SketchDocument>[];

    for (final id in index) {
      try {
        final raw = await _read(prefs, id);
        if (raw == null || raw.isEmpty) continue;
        final decoded = jsonDecode(raw);
        if (decoded is! Map) continue;
        final doc = SketchDocument.fromJson(
          Map<String, dynamic>.from(decoded),
          fallbackName: fallbackName,
          defaultLayerName: defaultLayerName,
        );
        projects.add(doc);
        _lastSavedJsonById[id] = raw;
      } catch (error) {
        debugPrint('Could not load project $id: $error');
      }
    }

    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return projects;
  }

  /// The stored JSON of a project, moving a preferences copy to IndexedDB. The
  /// copy is removed only after IndexedDB returns the same text.
  Future<String?> _read(SharedPreferences prefs, String id) async {
    final key = '$_projectPrefix$id';
    final legacy = prefs.getString(key);
    final blobs = await _blobs;
    if (blobs == null) return legacy;

    final stored = await blobs.read(key);
    if (legacy == null) return stored;
    // Both exist when an older build saved after the move: the newer one wins.
    final raw =
        stored != null && !_updatedAt(legacy).isAfter(_updatedAt(stored))
        ? stored
        : legacy;
    try {
      if (raw != stored) await blobs.write(key, raw);
      if (await blobs.read(key) == raw) await prefs.remove(key);
    } catch (error) {
      debugPrint('Project $id stays in local storage: $error');
    }
    return raw;
  }

  static DateTime _updatedAt(String raw) {
    try {
      final document = (jsonDecode(raw) as Map)['document'] as Map;
      return DateTime.parse(document['updatedAt'] as String);
    } catch (_) {
      return DateTime(0);
    }
  }

  @override
  Future<void> save(SketchDocument project) async {
    // Images are embedded here; the browser quota applies.
    final jsonMap = await project.toPortableJson(requireAll: false);
    final encoded = !kIsWeb && _documentPointCount(project) >= 500
        ? await compute(_encodeProjectJson, jsonMap)
        : jsonEncode(jsonMap);
    if (_lastSavedJsonById[project.id] == encoded) return;

    final prefs = await SharedPreferences.getInstance();
    final index = Set<String>.from(
      prefs.getStringList(_indexKey) ?? const <String>[],
    );
    index.add(project.id);

    final key = '$_projectPrefix${project.id}';
    final blobs = await _blobs;
    if (blobs != null) {
      await blobs.write(key, encoded);
      await prefs.remove(key);
    } else if (!await prefs.setString(key, encoded)) {
      throw StateError('Project does not fit in browser storage');
    }
    await prefs.setStringList(_indexKey, index.toList());
    _lastSavedJsonById[project.id] = encoded;
  }

  /// Embedded images disappear with the entry that holds them.
  @override
  Future<void> collectGarbage(SketchDocument open) async {}

  @override
  Future<SketchDocument?> loadOne(
    String id, {
    required String fallbackName,
    required String defaultLayerName,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final raw = await _read(prefs, id);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return SketchDocument.fromJson(
        Map<String, dynamic>.from(decoded),
        fallbackName: fallbackName,
        defaultLayerName: defaultLayerName,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> delete(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final index = Set<String>.from(
      prefs.getStringList(_indexKey) ?? const <String>[],
    );
    index.remove(id);

    await (await _blobs)?.delete('$_projectPrefix$id');
    await prefs.remove('$_projectPrefix$id');
    await prefs.setStringList(_indexKey, index.toList());
    _lastSavedJsonById.remove(id);
  }
}

/// App-wide brush preferences, independent of any project.
class BrushPreferences {
  static const String _key = 'sketch_brush_state_v2';
  String? _lastSavedJson;

  Future<BrushState> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return BrushState.defaults();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return BrushState.defaults();
      _lastSavedJson = raw;
      return BrushState.fromJson(Map<String, dynamic>.from(decoded));
    } catch (error) {
      debugPrint('Could not load brush preferences: $error');
      return BrushState.defaults();
    }
  }

  Future<void> save(BrushState state) async {
    final encoded = jsonEncode(state.toJson());
    if (encoded == _lastSavedJson) return; // Avoid redundant disk write.
    final prefs = await SharedPreferences.getInstance();
    final written = await prefs.setString(_key, encoded);
    if (!written) {
      throw StateError('The operating system rejected the preferences write.');
    }
    _lastSavedJson = encoded;
  }
}

/// App-wide color palettes and favorite colors, independent of any project.
class PalettePreferences {
  static const String _key = 'sketch_color_palettes_v1';
  String? _lastSavedJson;

  Future<ColorPaletteState> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return ColorPaletteState.defaults();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return ColorPaletteState.defaults();
      _lastSavedJson = raw;
      return ColorPaletteState.fromJson(Map<String, dynamic>.from(decoded));
    } catch (error) {
      debugPrint('Could not load color palettes: $error');
      return ColorPaletteState.defaults();
    }
  }

  Future<void> save(ColorPaletteState state) async {
    final encoded = jsonEncode(state.toJson());
    if (encoded == _lastSavedJson) return; // Avoid redundant disk write.
    final prefs = await SharedPreferences.getInstance();
    final written = await prefs.setString(_key, encoded);
    if (!written) {
      throw StateError('The operating system rejected the preferences write.');
    }
    _lastSavedJson = encoded;
  }
}

/// Small UI preferences that are not part of the artwork.
class EditorPreferences {
  static const String _tourKey = 'sketch_tour_v1';

  Future<bool> tourSeen() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_tourKey) ?? false;
    } catch (error) {
      debugPrint('Could not read the tour flag: $error');
      return false;
    }
  }

  Future<void> setTourSeen(bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_tourKey, value);
    } catch (error) {
      debugPrint('Could not persist the tour flag: $error');
    }
  }
}

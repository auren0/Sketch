import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/brush.dart';
import '../models/color_palette.dart';
import '../models/document.dart';

String _encodeProjectJson(Map<String, dynamic> jsonMap) => jsonEncode(jsonMap);

int _documentPointCount(SketchDocument project) {
  var total = 0;
  for (final layer in project.layers) {
    for (final stroke in layer.strokes) {
      total += stroke.points.length;
    }
  }
  return total;
}

/// Versioned project storage.
///
/// On native platforms (Windows, macOS, Linux, Android, iOS), projects are stored
/// as independent `.sketch` files in an application directory to prevent the severe
/// I/O bottlenecks and Task Manager disk spikes caused by rewriting the entire
/// library into `SharedPreferences` on every save.
///
/// On Web (or headless test environments), storage uses `SharedPreferences` with
/// per-project keys.
///
/// Existing projects in the legacy `liniya_projects_v1` SharedPreferences store are
/// automatically migrated on first load, verified, and safely backed up without
/// any data loss.
class ProjectStore {
  ProjectStore({Directory? directory})
    : _backend = _createBackend(directory: directory);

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
    final projects = <SketchDocument>[];
    final files = dir.listSync();

    for (final entity in files) {
      if (entity is! File || !entity.path.endsWith('.sketch')) continue;
      final file = entity;

      SketchDocument? doc;
      String? jsonContent;

      try {
        jsonContent = await file.readAsString();
        final decoded = jsonDecode(jsonContent);
        if (decoded is Map) {
          doc = SketchDocument.fromJson(
            Map<String, dynamic>.from(decoded),
            fallbackName: fallbackName,
            defaultLayerName: defaultLayerName,
          );
        }
      } catch (error) {
        debugPrint('Primary project file damaged (${file.path}): $error');
      }

      // If primary file failed, attempt recovery from .bak file.
      if (doc == null) {
        final bakFile = File('${file.path}.bak');
        if (await bakFile.exists()) {
          try {
            debugPrint('Attempting crash recovery from ${bakFile.path}...');
            jsonContent = await bakFile.readAsString();
            final decoded = jsonDecode(jsonContent);
            if (decoded is Map) {
              doc = SketchDocument.fromJson(
                Map<String, dynamic>.from(decoded),
                fallbackName: fallbackName,
                defaultLayerName: defaultLayerName,
              );
              // Restore primary file from valid backup.
              await bakFile.copy(file.path);
              debugPrint('Successfully recovered project from backup.');
            }
          } catch (bakError) {
            debugPrint('Backup file also unreadable: $bakError');
          }
        }
      }

      if (doc == null) {
        try {
          final corruptFile = File('${file.path}.corrupt');
          await file.rename(corruptFile.path);
          debugPrint(
            'Isolated unrecoverable project file to ${corruptFile.path}',
          );
        } catch (_) {}
      }

      if (doc != null && jsonContent != null) {
        projects.add(doc);
        _lastSavedJsonById[doc.id] = jsonContent;
      }
    }

    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return projects;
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
          (e) => e is File && e.path.endsWith('.sketch'),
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

    final file = File('${dir.path}/${project.id}.sketch');
    final tmpFile = File('${dir.path}/${project.id}.sketch.tmp');
    final bakFile = File('${dir.path}/${project.id}.sketch.bak');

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
    final file = File('${dir.path}/$id.sketch');
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      return SketchDocument.fromJson(
        Map<String, dynamic>.from(decoded),
        fallbackName: fallbackName,
        defaultLayerName: defaultLayerName,
      );
    } catch (error) {
      debugPrint('Could not read project $id: $error');
      return null;
    }
  }

  @override
  Future<void> delete(String id) async {
    final dir = await _getDirectory();
    if (dir == null) {
      return _fallback().delete(id);
    }

    final file = File('${dir.path}/$id.sketch');
    final tmpFile = File('${dir.path}/$id.sketch.tmp');
    final bakFile = File('${dir.path}/$id.sketch.bak');

    if (await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
    if (await tmpFile.exists()) {
      try {
        await tmpFile.delete();
      } catch (_) {}
    }
    if (await bakFile.exists()) {
      try {
        await bakFile.delete();
      } catch (_) {}
    }

    _lastSavedJsonById.remove(id);
  }
}

/// Web-compatible storage using SharedPreferences with per-project keys.
class _WebProjectStorage implements _ProjectStorageBackend {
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
      final raw = prefs.getString('$_projectPrefix$id');
      if (raw == null || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) continue;
        final doc = SketchDocument.fromJson(
          Map<String, dynamic>.from(decoded),
          fallbackName: fallbackName,
          defaultLayerName: defaultLayerName,
        );
        projects.add(doc);
        _lastSavedJsonById[id] = raw;
      } catch (_) {}
    }

    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return projects;
  }

  @override
  Future<void> save(SketchDocument project) async {
    final jsonMap = project.toJson();
    final encoded = !kIsWeb && _documentPointCount(project) >= 500
        ? await compute(_encodeProjectJson, jsonMap)
        : jsonEncode(jsonMap);
    if (_lastSavedJsonById[project.id] == encoded) return;

    final prefs = await SharedPreferences.getInstance();
    final index = Set<String>.from(
      prefs.getStringList(_indexKey) ?? const <String>[],
    );
    index.add(project.id);

    await prefs.setString('$_projectPrefix${project.id}', encoded);
    await prefs.setStringList(_indexKey, index.toList());
    _lastSavedJsonById[project.id] = encoded;
  }

  @override
  Future<SketchDocument?> loadOne(
    String id, {
    required String fallbackName,
    required String defaultLayerName,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_projectPrefix$id');
    if (raw == null || raw.isEmpty) return null;
    try {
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
  static const String _gestureHintKey = 'sketch_gesture_hint_v1';

  Future<bool> gestureHintSeen() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_gestureHintKey) ?? false;
    } catch (error) {
      debugPrint('Could not read the gesture hint flag: $error');
      return false;
    }
  }

  Future<void> markGestureHintSeen() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_gestureHintKey, true);
    } catch (error) {
      debugPrint('Could not persist the gesture hint flag: $error');
    }
  }
}

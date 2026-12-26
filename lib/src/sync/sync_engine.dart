import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';

import '../models/document.dart';
import '../models/ids.dart';
import '../models/raster.dart';
import 'project_codec.dart';
import 'sync_models.dart';

class LocalProjectMeta {
  const LocalProjectMeta(this.id, this.updatedAtMs);
  final String id;
  final int updatedAtMs;
}

/// Local project storage as the sync engine sees it. Writes made through this
/// interface must NOT be reported back as user edits (see the adapter).
abstract interface class SyncLocalStore {
  Future<List<LocalProjectMeta>> listMeta();
  Future<SketchDocument?> load(String id);
  Future<void> save(SketchDocument doc);
  Future<void> delete(String id);
}

abstract interface class SyncStateStore {
  Future<SyncState> load();
  Future<void> save(SyncState state);
}

typedef StatusCallback = void Function(String projectId, ProjectSyncStatus s);

/// Two-way sync of local projects with a [DriveBackend]. Pure Dart: no UI,
/// timers or platform code, so it is fully testable with fakes.
///
/// Rules (see [_reconcile]): never overwrite silently. When both sides changed
/// since the last sync the newer one stays the main project and the other one
/// is kept as a "conflict copy" (new id, synced as a normal project). Deletions
/// are tombstones; a deletion never beats a newer edit. The first sync merges.
class SyncEngine {
  SyncEngine({
    required this.backend,
    required this.local,
    required this.stateStore,
    this.onStatus,
    String Function()? idGenerator,
    DateTime Function()? clock,
    this.conflictSuffix = 'conflict',
  }) : _newId = idGenerator ?? newId,
       _clock = clock ?? DateTime.now;

  final DriveBackend backend;
  final SyncLocalStore local;
  final SyncStateStore stateStore;
  final StatusCallback? onStatus;
  final String conflictSuffix;
  final String Function() _newId;
  final DateTime Function() _clock;

  SyncState? _state;
  Future<void> _lock = Future<void>.value();
  final Map<String, RemoteFile> _remote = {};

  Future<SyncState> _loadState() async => _state ??= await stateStore.load();

  Future<void> _persist() async {
    final s = _state;
    if (s != null) await stateStore.save(s);
  }

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _lock = _lock.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// Records a local save so the next pass uploads it (survives restarts).
  Future<void> markDirty(String id) => _exclusive(() async {
    final s = await _loadState();
    s.deleted.remove(id);
    s.dirty.add(id);
    await _persist();
  });

  /// Records a local deletion so a tombstone is uploaded.
  Future<void> markDeleted(String id) => _exclusive(() async {
    final s = await _loadState();
    s.dirty.remove(id);
    s.deleted.add(id);
    await _persist();
  });

  bool get hasPendingWork {
    final s = _state;
    return s != null && (s.dirty.isNotEmpty || s.deleted.isNotEmpty);
  }

  /// Forgets all sync bookkeeping (sign out). Local projects are untouched.
  Future<void> reset() => _exclusive(() async {
    _state = SyncState();
    _remote.clear();
    await _persist();
  });

  /// Full reconcile of everything: first login (merge), manual "sync now",
  /// and recovery after an expired page token.
  Future<SyncReport> syncAll() => _exclusive(() async {
    final s = await _loadState();
    final report = SyncReport();
    // Take the token BEFORE listing so edits made meanwhile are not missed.
    final token = await backend.startPageToken();
    final remoteFiles = await backend.listAll();
    _remote
      ..clear()
      ..addEntries(remoteFiles.map((f) => MapEntry(f.projectId, f)));
    final localMeta = await local.listMeta();

    final ids = <String>{
      ..._remote.keys,
      ...localMeta.map((m) => m.id),
      ...s.deleted,
    };
    for (final id in ids) {
      await _reconcileSafely(id, report);
    }
    // Only advance the token when every project went through.
    if (report.failed == 0) {
      s.pageToken = token;
      s.dirty.clear();
    }
    await _persist();
    return report;
  });

  /// Cheap periodic pass: asks Drive what changed since the stored token and
  /// processes only those projects plus locally queued work.
  Future<SyncReport> syncIncremental() async {
    final s = await _loadState();
    if (s.pageToken == null) return syncAll();
    try {
      return await _exclusive(() async {
        final report = SyncReport();
        final token = s.pageToken!;
        final result = await backend.changes(token);

        final ids = <String>{...s.dirty, ...s.deleted};
        for (final file in result.changed) {
          _remote[file.projectId] = file;
          ids.add(file.projectId);
        }
        for (final fileId in result.removedFileIds) {
          final entry = s.links.entries.where((e) => e.value.fileId == fileId);
          for (final e in entry.toList()) {
            _remote.remove(e.key);
            ids.add(e.key);
          }
        }
        for (final id in ids) {
          await _reconcileSafely(id, report);
        }
        if (report.failed == 0) {
          s.pageToken = result.newPageToken;
          s.dirty.removeAll(ids);
        }
        await _persist();
        return report;
      });
    } on SyncTokenExpiredException {
      return syncAll();
    }
  }

  Future<void> _reconcileSafely(String id, SyncReport report) async {
    onStatus?.call(id, ProjectSyncStatus.syncing);
    try {
      await _reconcile(id, report);
      onStatus?.call(id, ProjectSyncStatus.synced);
    } on SyncOfflineException {
      onStatus?.call(id, ProjectSyncStatus.offline);
      report.failed++;
      rethrow; // stop the pass: everything else would fail the same way
    } on SyncAuthException {
      onStatus?.call(id, ProjectSyncStatus.error);
      report.failed++;
      rethrow;
    } on SyncRetryableException {
      onStatus?.call(id, ProjectSyncStatus.error);
      report.failed++;
      rethrow;
    } catch (_) {
      // One broken project must not block the rest.
      onStatus?.call(id, ProjectSyncStatus.error);
      report.failed++;
    }
  }

  RemoteFile? _remoteFor(String id, ProjectLink? link) {
    final cached = _remote[id];
    if (cached != null) return cached;
    if (link == null) return null;
    return RemoteFile(
      fileId: link.fileId,
      projectId: id,
      name: '',
      updatedAtMs: link.remoteUpdatedMs,
      deleted: false,
    );
  }

  Future<void> _reconcile(String id, SyncReport report) async {
    final s = await _loadState();
    final link = s.links[id];
    final remote = _remoteFor(id, link);
    final doc = await local.load(id);
    final pendingDelete = s.deleted.contains(id);

    if (doc == null) {
      if (remote == null || remote.deleted) {
        s.deleted.remove(id);
        s.links.remove(id);
        return;
      }
      if (pendingDelete &&
          link != null &&
          remote.updatedAtMs == link.remoteUpdatedMs) {
        // Deleted here, untouched in the cloud: propagate the deletion.
        final uploaded = await backend.upload(
          fileId: remote.fileId,
          projectId: id,
          name: remote.name,
          updatedAtMs: _clock().millisecondsSinceEpoch,
          deleted: true,
          bytes: ProjectCodec.tombstoneBytes(),
        );
        _remote[id] = uploaded;
        // A device that revives the project uploads its images again.
        for (final fileId in (await backend.listAssets(id)).values) {
          await backend.deleteFile(fileId);
        }
        s.links[id] = ProjectLink(
          fileId: uploaded.fileId,
          remoteUpdatedMs: uploaded.updatedAtMs,
          localUpdatedMs: link.localUpdatedMs,
        );
        s.deleted.remove(id);
        report.deletedRemote++;
        return;
      }
      // Either never seen here, or edited elsewhere after we deleted it:
      // restoring is the safe choice.
      await _download(id, remote, s, report);
      s.deleted.remove(id);
      return;
    }

    s.deleted.remove(id);
    final localMs = doc.updatedAt.millisecondsSinceEpoch;

    if (remote == null) {
      await _upload(doc, null, s, report);
      return;
    }

    if (remote.deleted) {
      if (link != null && localMs <= link.localUpdatedMs) {
        await local.delete(id);
        s.links.remove(id);
        report.deletedLocal++;
      } else {
        // Edited here after (or without knowing about) the deletion: keep it.
        await _upload(doc, remote.fileId, s, report);
      }
      return;
    }

    if (link == null) {
      if (remote.updatedAtMs == localMs) {
        s.links[id] = ProjectLink(
          fileId: remote.fileId,
          remoteUpdatedMs: remote.updatedAtMs,
          localUpdatedMs: localMs,
          hasAssets: doc.hasRaster,
        );
        return;
      }
      await _resolveConflict(doc, remote, s, report); // first-login merge
      return;
    }

    final localChanged = localMs > link.localUpdatedMs;
    final remoteChanged = remote.updatedAtMs != link.remoteUpdatedMs;
    if (!localChanged && !remoteChanged) return;
    if (localChanged && !remoteChanged) {
      await _upload(doc, remote.fileId, s, report);
    } else if (!localChanged && remoteChanged) {
      await _download(id, remote, s, report, current: doc);
    } else {
      await _resolveConflict(doc, remote, s, report);
    }
  }

  Future<void> _upload(
    SketchDocument doc,
    String? fileId,
    SyncState s,
    SyncReport report, {
    bool replacesImages = false,
  }) async {
    final assets = doc.rasterAssets;
    final hadAssets = replacesImages || (s.links[doc.id]?.hasAssets ?? false);
    // Images go first, so the project never refers to files that are not there.
    if (assets.isNotEmpty) {
      await _uploadAssets(doc.id, assets, await backend.listAssets(doc.id));
    }
    final bytes = await ProjectCodec.encode(doc);
    final uploaded = await backend.upload(
      fileId: fileId,
      projectId: doc.id,
      name: doc.name,
      updatedAtMs: doc.updatedAt.millisecondsSinceEpoch,
      deleted: false,
      bytes: bytes,
    );
    _remote[doc.id] = uploaded;
    ProjectLink link({required bool hasAssets}) => ProjectLink(
      fileId: uploaded.fileId,
      remoteUpdatedMs: uploaded.updatedAtMs,
      localUpdatedMs: doc.updatedAt.millisecondsSinceEpoch,
      hasAssets: hasAssets,
    );
    s.links[doc.id] = link(hasAssets: assets.isNotEmpty || hadAssets);
    if (assets.isNotEmpty || hadAssets) {
      await _tidyAssets(uploaded, assets);
      s.links[doc.id] = link(hasAssets: assets.isNotEmpty);
    }
    report.uploaded++;
  }

  Future<void> _uploadAssets(
    String projectId,
    Map<String, RasterAsset> assets,
    Map<String, String> remote,
  ) async {
    for (final asset in assets.values) {
      if (remote.containsKey(asset.hash)) continue;
      final bytes = await asset.read();
      if (bytes == null) {
        throw StateError('Image ${asset.hash} of $projectId is missing');
      }
      await backend.uploadAsset(projectId, asset.hash, bytes);
    }
  }

  /// After a project upload: restores images another device removed meanwhile
  /// and deletes those this version no longer uses. Nothing is deleted if the
  /// project changed again, since that version may need them.
  Future<void> _tidyAssets(
    RemoteFile uploaded,
    Map<String, RasterAsset> used,
  ) async {
    final id = uploaded.projectId;
    final remote = await backend.listAssets(id);
    await _uploadAssets(id, used, remote);
    final unused = [
      for (final entry in remote.entries)
        if (!used.containsKey(entry.key)) entry.value,
    ];
    if (unused.isEmpty) return;
    final current = await backend.stat(uploaded.fileId);
    if (current == null || current.updatedAtMs != uploaded.updatedAtMs) return;
    for (final fileId in unused) {
      await backend.deleteFile(fileId);
    }
  }

  /// Downloads a project with every image it needs; throws if one is missing so
  /// that an incomplete project is never saved. Images of [reuse] are not
  /// downloaded again.
  Future<SketchDocument> _fetch(
    RemoteFile remote,
    SketchDocument? reuse,
  ) async {
    final Uint8List bytes = await backend.download(remote.fileId);
    final local = reuse?.rasterAssets ?? const <String, RasterAsset>{};
    final fetched = <String, Uint8List>{};
    final doc = await ProjectCodec.decode(
      bytes,
      resolveAsset: (hash) => RasterAsset(
        hash,
        loader: () async => fetched[hash] ?? await local[hash]?.read(),
      ),
    );

    Map<String, String>? files;
    for (final asset in doc.rasterAssets.values) {
      if (await asset.read() != null) continue;
      files ??= await backend.listAssets(remote.projectId);
      final fileId = files[asset.hash];
      if (fileId == null) {
        throw StateError('Image ${asset.hash} is not in the cloud yet');
      }
      final data = await backend.download(fileId);
      if (RasterAsset.hashOf(data) != asset.hash) {
        throw const FormatException('Downloaded image is damaged');
      }
      fetched[asset.hash] = data;
    }

    // The file name/id in appProperties is authoritative for identity.
    return doc.id == remote.projectId
        ? doc
        : doc.copyWith(id: remote.projectId);
  }

  Future<void> _download(
    String id,
    RemoteFile remote,
    SyncState s,
    SyncReport report, {
    SketchDocument? current,
  }) async {
    final doc = await _fetch(remote, current);
    await local.save(doc);
    s.links[id] = ProjectLink(
      fileId: remote.fileId,
      remoteUpdatedMs: remote.updatedAtMs,
      localUpdatedMs: doc.updatedAt.millisecondsSinceEpoch,
      hasAssets: doc.hasRaster,
    );
    report.downloaded++;
  }

  static bool _sameContent(SketchDocument a, SketchDocument b) {
    String content(SketchDocument doc) {
      final json = Map<String, dynamic>.of(
        doc.toJson()['document'] as Map<String, dynamic>,
      );
      for (final key in const ['name', 'updatedAt', 'activeLayerId']) {
        json.remove(key);
      }
      // Which groups are open in the panel is not content either.
      for (final layer in json['layers'] as List) {
        (layer as Map).remove('collapsed');
      }
      return jsonEncode(json);
    }

    return content(a) == content(b);
  }

  /// Both sides changed. The newer version stays under the original id; the
  /// older one is preserved as a separate "conflict copy" project that then
  /// syncs like any other project.
  Future<void> _resolveConflict(
    SketchDocument doc,
    RemoteFile remote,
    SyncState s,
    SyncReport report,
  ) async {
    final remoteDoc = await _fetch(remote, doc);
    final localMs = doc.updatedAt.millisecondsSinceEpoch;
    final localNewer = localMs >= remote.updatedAtMs;
    if (_sameContent(doc, remoteDoc)) {
      // Only the name or timestamps differ: the newer wins, nothing to keep.
      if (localNewer) {
        await _upload(doc, remote.fileId, s, report);
      } else {
        await local.save(remoteDoc);
        s.links[doc.id] = ProjectLink(
          fileId: remote.fileId,
          remoteUpdatedMs: remote.updatedAtMs,
          localUpdatedMs: remoteDoc.updatedAt.millisecondsSinceEpoch,
          hasAssets: remoteDoc.hasRaster,
        );
        report.downloaded++;
      }
      return;
    }
    final older = localNewer ? remoteDoc : doc;
    final stamp = _clock()
        .toIso8601String()
        .substring(0, 16)
        .replaceAll('T', ' ');

    final copy = older.copyWith(
      id: _newId(),
      name: '${older.name} ($conflictSuffix $stamp)',
    );
    await local.save(copy);
    await _upload(copy, null, s, report);

    if (localNewer) {
      await _upload(
        doc,
        remote.fileId,
        s,
        report,
        replacesImages: remoteDoc.hasRaster,
      );
    } else {
      await local.save(remoteDoc);
      s.links[doc.id] = ProjectLink(
        fileId: remote.fileId,
        remoteUpdatedMs: remote.updatedAtMs,
        localUpdatedMs: remoteDoc.updatedAt.millisecondsSinceEpoch,
        hasAssets: remoteDoc.hasRaster,
      );
    }
    report.conflicts++;
  }
}

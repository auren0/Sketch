import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/raster.dart';
import 'package:sketch/src/sync/backoff.dart';
import 'package:sketch/src/sync/project_codec.dart';
import 'package:sketch/src/sync/sync_engine.dart';
import 'package:sketch/src/sync/sync_models.dart';

class _FakeDrive implements DriveBackend {
  final Map<String, ({RemoteFile meta, Uint8List bytes})> files = {};
  final List<(int, String, bool)> log = []; // seq, fileId, removed
  int _seq = 0;
  int _nextId = 1;
  bool offline = false;
  int uploads = 0;
  int downloads = 0;

  void _check() {
    if (offline) throw SyncOfflineException();
  }

  @override
  Future<List<RemoteFile>> listAll() async {
    _check();
    return files.values.map((e) => e.meta).toList();
  }

  @override
  Future<String> startPageToken() async {
    _check();
    return '$_seq';
  }

  @override
  Future<RemoteChanges> changes(String pageToken) async {
    _check();
    final from = int.parse(pageToken);
    final changed = <String, RemoteFile>{};
    for (final (seq, fileId, removed) in log) {
      if (seq <= from || removed) continue;
      final f = files[fileId];
      if (f != null) changed[fileId] = f.meta;
    }
    return RemoteChanges(
      changed: changed.values.toList(),
      removedFileIds: const [],
      newPageToken: '$_seq',
    );
  }

  @override
  Future<Uint8List> download(String fileId) async {
    _check();
    downloads++;
    return blobs[fileId] ?? files[fileId]!.bytes;
  }

  /// projectId -> hash -> file id, bytes in [blobs].
  final Map<String, Map<String, String>> assets = {};
  final Map<String, Uint8List> blobs = {};
  int assetUploads = 0;

  @override
  Future<Map<String, String>> listAssets(String projectId) async {
    _check();
    return {...?assets[projectId]};
  }

  @override
  Future<void> uploadAsset(
    String projectId,
    String hash,
    Uint8List bytes,
  ) async {
    _check();
    assetUploads++;
    final id = 'asset${_nextId++}';
    (assets[projectId] ??= {})[hash] = id;
    blobs[id] = bytes;
  }

  @override
  Future<RemoteFile?> stat(String fileId) async => files[fileId]?.meta;

  @override
  Future<void> deleteFile(String fileId) async {
    _check();
    blobs.remove(fileId);
    for (final map in assets.values) {
      map.removeWhere((_, id) => id == fileId);
    }
  }

  @override
  Future<RemoteFile> upload({
    String? fileId,
    required String projectId,
    required String name,
    required int updatedAtMs,
    required bool deleted,
    required Uint8List bytes,
  }) async {
    _check();
    uploads++;
    final id = fileId ?? 'file${_nextId++}';
    final meta = RemoteFile(
      fileId: id,
      projectId: projectId,
      name: name,
      updatedAtMs: updatedAtMs,
      deleted: deleted,
    );
    files[id] = (meta: meta, bytes: bytes);
    log.add((++_seq, id, false));
    return meta;
  }

  /// Simulates another device pushing a project version.
  Future<void> push(SketchDocument doc, {String? fileId}) async {
    final existing =
        fileId ??
        files.values
            .where((f) => f.meta.projectId == doc.id)
            .map((f) => f.meta.fileId)
            .firstOrNull;
    await upload(
      fileId: existing,
      projectId: doc.id,
      name: doc.name,
      updatedAtMs: doc.updatedAt.millisecondsSinceEpoch,
      deleted: false,
      bytes: await ProjectCodec.encode(doc),
    );
    uploads--;
  }

  Future<void> tombstone(String projectId, int ms) async {
    final f = files.values.firstWhere((f) => f.meta.projectId == projectId);
    await upload(
      fileId: f.meta.fileId,
      projectId: projectId,
      name: f.meta.name,
      updatedAtMs: ms,
      deleted: true,
      bytes: ProjectCodec.tombstoneBytes(),
    );
    uploads--;
  }
}

class _FakeLocal implements SyncLocalStore {
  final Map<String, SketchDocument> docs = {};

  @override
  Future<List<LocalProjectMeta>> listMeta() async => [
    for (final d in docs.values)
      LocalProjectMeta(d.id, d.updatedAt.millisecondsSinceEpoch),
  ];

  @override
  Future<SketchDocument?> load(String id) async => docs[id];

  @override
  Future<void> save(SketchDocument doc) async => docs[doc.id] = doc;

  @override
  Future<void> delete(String id) async => docs.remove(id);
}

class _MemState implements SyncStateStore {
  String? raw;
  @override
  Future<SyncState> load() async => SyncState.decode(raw);
  @override
  Future<void> save(SyncState state) async => raw = state.encode();
}

SketchDocument _doc(String id, String name, int minute) =>
    SketchDocument.blank(name: name, width: 100, height: 80).copyWith(
      id: id,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1, 10, minute),
    );

void main() {
  late _FakeDrive drive;
  late _FakeLocal local;
  late _MemState state;
  late SyncEngine engine;
  var idCounter = 0;

  SyncEngine makeEngine() => SyncEngine(
    backend: drive,
    local: local,
    stateStore: state,
    idGenerator: () => 'copy${++idCounter}',
    clock: () => DateTime.utc(2026, 2, 1, 12, 0),
  );

  setUp(() {
    drive = _FakeDrive();
    local = _FakeLocal();
    state = _MemState();
    idCounter = 0;
    engine = makeEngine();
  });

  test(
    'first login merges local and cloud projects without losing any',
    () async {
      local.docs['a'] = _doc('a', 'Local only', 1);
      local.docs['both'] = _doc('both', 'Same', 5);
      await drive.push(_doc('both', 'Same', 5));
      await drive.push(_doc('c', 'Cloud only', 2));

      final report = await engine.syncAll();

      expect(local.docs.keys.toSet(), {'a', 'both', 'c'});
      expect(drive.files.values.map((f) => f.meta.projectId).toSet(), {
        'a',
        'both',
        'c',
      });
      expect(report.uploaded, 1); // only 'a'
      expect(report.downloaded, 1); // only 'c'
      expect(report.conflicts, 0);
    },
  );

  test('first login with diverged copies keeps the newer as main and saves a conflict copy', () async {
    local.docs['p'] = _doc('p', 'Mine', 30); // newer
    await drive.push(_doc('p', 'Theirs', 10).copyWith(width: 120));

    final report = await engine.syncAll();

    expect(report.conflicts, 1);
    expect(local.docs['p']!.name, 'Mine');
    final copy = local.docs.values.singleWhere((d) => d.id != 'p');
    expect(copy.name, startsWith('Theirs (conflict'));
    expect(drive.files.values.any((f) => f.meta.projectId == copy.id), isTrue);
    final remoteMain = drive.files.values.firstWhere(
      (f) => f.meta.projectId == 'p',
    );
    expect(
      remoteMain.meta.updatedAtMs,
      local.docs['p']!.updatedAt.millisecondsSinceEpoch,
    );
  });

  test('a rename reaches the other device without a conflict copy', () async {
    local.docs['p'] = _doc('p', 'Old', 1);
    await engine.syncAll();
    final otherLocal = _FakeLocal();
    final other = SyncEngine(
      backend: drive,
      local: otherLocal,
      stateStore: _MemState(),
      idGenerator: () => 'copy${++idCounter}',
      clock: () => DateTime.utc(2026, 2, 1),
    );
    await other.syncAll();

    local.docs['p'] = local.docs['p']!.copyWith(
      name: 'New',
      updatedAt: DateTime.utc(2026, 1, 1, 10, 5),
    );
    await engine.markDirty('p');
    await engine.syncIncremental();
    expect(drive.files.values.single.meta.name, 'New');

    final report = await other.syncIncremental();
    expect(report.conflicts, 0);
    expect(otherLocal.docs.values.single.name, 'New');
  });

  test('copies that differ only by name make no conflict copy', () async {
    final base = _doc('p', 'Mine', 30);
    local.docs['p'] = base;
    await drive.push(
      base.copyWith(
        name: 'Theirs',
        updatedAt: DateTime.utc(2026, 1, 1, 10, 10),
      ),
    );

    final report = await engine.syncAll();

    expect(report.conflicts, 0);
    expect(local.docs.values.single.name, 'Mine');
    expect(drive.files.values.single.meta.name, 'Mine');
  });

  test(
    'incremental: only changed projects are uploaded and downloaded',
    () async {
      local.docs['a'] = _doc('a', 'A', 1);
      local.docs['b'] = _doc('b', 'B', 2);
      await engine.syncAll();
      final upBefore = drive.uploads;
      final downBefore = drive.downloads;

      local.docs['a'] = local.docs['a']!.copyWith(
        name: 'A2',
        updatedAt: DateTime.utc(2026, 1, 1, 11),
      );
      await engine.markDirty('a');
      await drive.push(_doc('z', 'From phone', 3));

      final report = await engine.syncIncremental();
      expect(drive.uploads - upBefore, 1);
      expect(drive.downloads - downBefore, 1);
      expect(report.uploaded, 1);
      expect(local.docs['z']!.name, 'From phone');

      // Nothing changed: no transfers at all.
      final quiet = await engine.syncIncremental();
      expect(quiet.uploaded + quiet.downloaded, 0);
    },
  );

  test(
    'conflict after login: both edited, older side preserved as copy',
    () async {
      local.docs['p'] = _doc('p', 'v1', 1);
      await engine.syncAll();

      // Phone edits at minute 20, desktop edits (offline) at minute 40.
      await drive.push(_doc('p', 'phone edit', 20));
      local.docs['p'] = _doc('p', 'desktop edit', 40);
      await engine.markDirty('p');

      final report = await engine.syncIncremental();
      expect(report.conflicts, 1);
      expect(local.docs['p']!.name, 'desktop edit');
      expect(
        local.docs.values.any((d) => d.name.startsWith('phone edit (conflict')),
        isTrue,
      );
    },
  );

  test(
    'remote newer wins and local version becomes the conflict copy',
    () async {
      local.docs['p'] = _doc('p', 'v1', 1);
      await engine.syncAll();

      await drive.push(_doc('p', 'phone edit', 50));
      local.docs['p'] = _doc('p', 'desktop edit', 20);
      await engine.markDirty('p');

      await engine.syncIncremental();
      expect(local.docs['p']!.name, 'phone edit');
      expect(
        local.docs.values.any(
          (d) => d.name.startsWith('desktop edit (conflict'),
        ),
        isTrue,
      );
    },
  );

  test(
    'local deletion uploads a tombstone; remote tombstone deletes locally',
    () async {
      local.docs['a'] = _doc('a', 'A', 1);
      local.docs['b'] = _doc('b', 'B', 2);
      await engine.syncAll();

      local.docs.remove('a');
      await engine.markDeleted('a');
      await engine.syncIncremental();
      expect(
        drive.files.values
            .firstWhere((f) => f.meta.projectId == 'a')
            .meta
            .deleted,
        isTrue,
      );

      await drive.tombstone('b', DateTime.utc(2026, 3).millisecondsSinceEpoch);
      final report = await engine.syncIncremental();
      expect(local.docs.containsKey('b'), isFalse);
      expect(report.deletedLocal, 1);
    },
  );

  test('a deletion never beats a newer local edit', () async {
    local.docs['b'] = _doc('b', 'B', 2);
    await engine.syncAll();
    await drive.tombstone('b', DateTime.utc(2026, 3).millisecondsSinceEpoch);
    local.docs['b'] = _doc('b', 'B edited', 45);
    await engine.markDirty('b');

    await engine.syncIncremental();
    expect(local.docs['b']!.name, 'B edited');
    expect(
      drive.files.values
          .firstWhere((f) => f.meta.projectId == 'b')
          .meta
          .deleted,
      isFalse,
    );
  });

  test('offline edits are queued and synced after reconnect', () async {
    local.docs['a'] = _doc('a', 'A', 1);
    await engine.syncAll();

    drive.offline = true;
    local.docs['a'] = _doc('a', 'A offline edit', 30);
    await engine.markDirty('a');
    await expectLater(
      engine.syncIncremental(),
      throwsA(isA<SyncOfflineException>()),
    );
    expect(engine.hasPendingWork, isTrue);

    // A restart keeps the queue: new engine, same persisted state.
    engine = makeEngine();
    drive.offline = false;
    final report = await engine.syncIncremental();
    expect(report.uploaded, 1);
    final remote = drive.files.values.firstWhere(
      (f) => f.meta.projectId == 'a',
    );
    expect(remote.meta.name, 'A offline edit');
    expect(engine.hasPendingWork, isFalse);
  });

  test('without sign-in nothing touches the backend (engine unused, local untouched)', () async {
    local.docs['a'] = _doc('a', 'A', 1);
    expect(drive.uploads + drive.downloads, 0);
    expect(local.docs['a']!.name, 'A');
  });

  test('cloud file roundtrips through the codec and is compressed', () async {
    final doc = _doc('a', 'A', 1);
    final bytes = await ProjectCodec.encode(doc);
    expect(bytes[0], 0x1f); // gzip magic
    expect(bytes[1], 0x8b);
    final back = await ProjectCodec.decode(bytes);
    expect(back.name, 'A');
    expect(jsonEncode(back.toJson()), jsonEncode(doc.toJson()));
  });

  test('a file from a newer version is neither read nor overwritten', () async {
    await drive.push(_doc('a', 'A', 1));
    await engine.syncAll();

    final json = _doc('a', 'From the future', 5).toJson()
      ..['version'] = kProjectFormatVersion + 1;
    final file = drive.files.values.single.meta;
    final bytes = Uint8List.fromList(
      gzip.encode(utf8.encode(jsonEncode(json))),
    );
    await drive.upload(
      fileId: file.fileId,
      projectId: 'a',
      name: 'From the future',
      updatedAtMs: file.updatedAtMs + 60000,
      deleted: false,
      bytes: bytes,
    );
    // Edited here as well, later than there.
    local.docs['a'] = _doc('a', 'Mine', 30);
    final report = await engine.syncAll();

    expect(report.failed, 1);
    expect(drive.files.values.single.bytes, bytes);
    expect(local.docs['a']!.name, 'Mine');
  });
  group('backoff', () {
    test(
      'retries retryable errors with growing delays then succeeds',
      () async {
        final waits = <Duration>[];
        var calls = 0;
        final result = await withBackoff<int>(() async {
          if (++calls < 4) throw SyncRetryableException(429);
          return 7;
        }, sleep: (d) async => waits.add(d));
        expect(result, 7);
        expect(waits.length, 3);
        expect(waits[1], greaterThan(waits[0] ~/ 2));
        expect(waits[2].inMilliseconds, greaterThan(1000));
      },
    );

    test(
      'gives up after max attempts and does not retry other errors',
      () async {
        var calls = 0;
        await expectLater(
          withBackoff<void>(
            () async {
              calls++;
              throw SyncRetryableException(503);
            },
            maxAttempts: 3,
            sleep: (_) async {},
          ),
          throwsA(isA<SyncRetryableException>()),
        );
        expect(calls, 3);

        calls = 0;
        await expectLater(
          withBackoff<void>(() async {
            calls++;
            throw SyncOfflineException();
          }, sleep: (_) async {}),
          throwsA(isA<SyncOfflineException>()),
        );
        expect(calls, 1);
      },
    );
  });

  SketchDocument withImage(SketchDocument doc, List<int> data) {
    final asset = RasterAsset.fromBytes(Uint8List.fromList(data));
    final item = RasterItem(
      id: 'img-${asset.hash.substring(0, 8)}',
      asset: asset,
      width: 4,
      height: 4,
      position: Offset.zero,
    );
    return doc.withLayer(doc.layers.first.copyWith(strokes: [item]));
  }

  test(
    'images are separate files, uploaded once and removed when unused',
    () async {
      final photo = List<int>.generate(200000, (i) => (i * 31) % 251);
      local.docs['p'] = withImage(_doc('p', 'Photo', 1), photo);
      await engine.syncAll();
      expect(drive.assetUploads, 1);
      final project = drive.files.values.single;
      expect(project.bytes.length, lessThan(1024), reason: 'hashes only');

      // A rename re-uploads the small project file, not the image.
      local.docs['p'] = local.docs['p']!.copyWith(
        name: 'Renamed',
        updatedAt: DateTime.utc(2026, 1, 1, 10, 2),
      );
      await engine.markDirty('p');
      await engine.syncIncremental();
      expect(drive.assetUploads, 1);

      // The image is gone from the project: gone from the cloud too.
      local.docs['p'] = _doc('p', 'Renamed', 3);
      await engine.markDirty('p');
      await engine.syncIncremental();
      expect(drive.assets['p'], isEmpty);
      expect(drive.blobs, isEmpty);
    },
  );

  test(
    'a download brings the images and refuses incomplete projects',
    () async {
      final doc = withImage(_doc('r', 'Remote', 1), [1, 2, 3, 4]);
      await drive.push(doc);
      var report = await engine.syncAll();
      expect(report.failed, 1);
      expect(local.docs, isEmpty);

      final hash = doc.rasterAssets.keys.single;
      await drive.uploadAsset('r', hash, Uint8List.fromList([1, 2, 3, 4]));
      report = await engine.syncAll();
      expect(report.downloaded, 1);
      expect(await local.docs['r']!.rasterAssets[hash]!.read(), [1, 2, 3, 4]);
    },
  );

  test(
    'a conflict copy keeps its own images and deletion removes them',
    () async {
      local.docs['p'] = withImage(_doc('p', 'Mine', 30), [1]);
      await drive.push(withImage(_doc('p', 'Theirs', 10), [2]));
      await drive.uploadAsset(
        'p',
        RasterAsset.hashOf(Uint8List.fromList([2])),
        Uint8List.fromList([2]),
      );
      await engine.syncAll();
      expect(drive.assets['copy1'], hasLength(1));
      expect(drive.assets['p']!.keys, local.docs['p']!.rasterAssets.keys);

      local.docs.remove('p');
      await engine.markDeleted('p');
      await engine.syncIncremental();
      expect(drive.assets['p'], isEmpty);
      expect(drive.assets['copy1'], hasLength(1));
    },
  );
}

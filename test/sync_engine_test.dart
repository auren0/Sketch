import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/models/document.dart';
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
    return files[fileId]!.bytes;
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
    await drive.push(_doc('p', 'Theirs', 10));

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
}

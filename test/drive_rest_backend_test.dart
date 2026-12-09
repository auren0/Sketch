import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sketch/src/sync/drive_rest_backend.dart';
import 'package:sketch/src/sync/sync_models.dart';

void main() {
  Future<String> token({bool forceRefresh = false}) async => 't';

  test('list/changes parse appProperties and use appDataFolder only', () async {
    final seen = <Uri>[];
    final client = MockClient((req) async {
      seen.add(req.url);
      expect(req.headers['Authorization'], 'Bearer t');
      if (req.url.path.endsWith('/changes')) {
        return http.Response(
          jsonEncode({
            'newStartPageToken': '9',
            'changes': [
              {
                'fileId': 'f1',
                'file': {
                  'id': 'f1',
                  'appProperties': {
                    'pid': 'p1',
                    'ms': '123',
                    'del': '0',
                    'nm': 'Cat',
                  },
                },
              },
              {'fileId': 'f2', 'removed': true},
            ],
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode({
          'files': [
            {
              'id': 'f1',
              'appProperties': {'pid': 'p1', 'ms': '5', 'del': '1'},
            },
            {'id': 'foreign'},
          ],
        }),
        200,
      );
    });
    final backend = DriveRestBackend(accessToken: token, client: client);

    final all = await backend.listAll();
    expect(all.single.projectId, 'p1');
    expect(all.single.deleted, isTrue);

    final changes = await backend.changes('1');
    expect(changes.changed.single.name, 'Cat');
    expect(changes.changed.single.updatedAtMs, 123);
    expect(changes.removedFileIds, ['f2']);
    expect(changes.newPageToken, '9');
    expect(
      seen.every((u) => u.queryParameters['spaces'] == 'appDataFolder'),
      isTrue,
    );
  });

  test('429 is retried with backoff, 401 refreshes the token once', () async {
    var calls = 0;
    final tokens = <bool>[];
    final client = MockClient((req) async {
      calls++;
      if (calls == 1) return http.Response('slow down', 429);
      if (calls == 2) return http.Response('expired', 401);
      return http.Response(jsonEncode({'startPageToken': '77'}), 200);
    });
    final waits = <Duration>[];
    final backend = DriveRestBackend(
      accessToken: ({bool forceRefresh = false}) async {
        tokens.add(forceRefresh);
        return 't';
      },
      client: client,
      sleep: (d) async => waits.add(d),
    );
    expect(await backend.startPageToken(), '77');
    expect(waits.length, 1);
    expect(tokens.contains(true), isTrue);
  });

  test(
    'upload sends metadata with parents only on create and maps network errors',
    () async {
      final bodies = <String>[];
      final client = MockClient((req) async {
        bodies.add(utf8.decode(req.bodyBytes, allowMalformed: true));
        return http.Response(
          jsonEncode({
            'id': 'new',
            'appProperties': {'pid': 'p', 'ms': '1', 'del': '0'},
          }),
          200,
        );
      });
      final backend = DriveRestBackend(accessToken: token, client: client);
      final created = await backend.upload(
        projectId: 'p',
        name: 'N',
        updatedAtMs: 1,
        deleted: false,
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      expect(created.fileId, 'new');
      expect(bodies.single, contains('appDataFolder'));
      await backend.upload(
        fileId: 'new',
        projectId: 'p',
        name: 'N',
        updatedAtMs: 2,
        deleted: false,
        bytes: Uint8List(1),
      );
      expect(bodies.last, isNot(contains('parents')));

      final offline = DriveRestBackend(
        accessToken: token,
        client: MockClient(
          (_) async => throw http.ClientException('no network'),
        ),
      );
      await expectLater(
        offline.startPageToken(),
        throwsA(isA<SyncOfflineException>()),
      );
    },
  );
}

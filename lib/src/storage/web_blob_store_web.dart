import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import 'web_blob_store.dart';

const String _database = 'sketch_storage';
const String _objects = 'projects';

/// Null when IndexedDB is unavailable (some private browsing modes).
Future<WebBlobStore?> openWebBlobStore() async {
  try {
    final request = web.window.indexedDB.open(_database, 1);
    request.onupgradeneeded = ((web.Event _) {
      (request.result! as web.IDBDatabase).createObjectStore(_objects);
    }).toJS;
    await _completed(request).timeout(const Duration(seconds: 5));
    // Ask the browser not to evict drawings when it runs short of space.
    unawaited(
      web.window.navigator.storage.persist().toDart.then<void>(
        (_) {},
        onError: (Object _) {},
      ),
    );
    return _IndexedDbStore(request.result! as web.IDBDatabase);
  } catch (error) {
    debugPrint('IndexedDB is unavailable: $error');
    return null;
  }
}

Future<void> _completed(web.IDBRequest request) {
  final done = Completer<void>();
  request.onsuccess = ((web.Event _) => done.complete()).toJS;
  request.onerror = ((web.Event _) {
    done.completeError(StateError('IndexedDB: ${request.error?.message}'));
  }).toJS;
  return done.future;
}

class _IndexedDbStore implements WebBlobStore {
  _IndexedDbStore(this._db);

  final web.IDBDatabase _db;

  /// Runs [action] and returns once its transaction is durably committed.
  Future<JSAny?> _run(
    String mode,
    web.IDBRequest Function(web.IDBObjectStore store) action,
  ) async {
    final transaction = _db.transaction(_objects.toJS, mode);
    final done = Completer<void>();
    void fail(web.Event _) {
      if (done.isCompleted) return;
      done.completeError(
        StateError('IndexedDB: ${transaction.error?.message ?? 'aborted'}'),
      );
    }

    transaction.oncomplete = ((web.Event _) => done.complete()).toJS;
    transaction.onabort = fail.toJS;
    transaction.onerror = fail.toJS;
    final request = action(transaction.objectStore(_objects));
    await done.future;
    return request.result;
  }

  @override
  Future<String?> read(String key) async {
    final value = await _run('readonly', (store) => store.get(key.toJS));
    return value.isA<JSString>() ? (value! as JSString).toDart : null;
  }

  @override
  Future<void> write(String key, String value) =>
      _run('readwrite', (store) => store.put(value.toJS, key.toJS));

  @override
  Future<void> delete(String key) =>
      _run('readwrite', (store) => store.delete(key.toJS));
}

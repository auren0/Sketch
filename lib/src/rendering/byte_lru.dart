import 'dart:collection';

/// Keeps the values used last within a number of bytes. Keys are compared by
/// identity.
class ByteLru<K extends Object, V> {
  ByteLru(this._maxBytes, {this.onEvict});

  /// Called for every value that leaves the cache.
  final void Function(V value)? onEvict;

  final LinkedHashMap<K, (V, int)> _entries = LinkedHashMap.identity();
  int _maxBytes;
  int _bytes = 0;

  int get bytes => _bytes;
  int get length => _entries.length;

  int get maxBytes => _maxBytes;

  set maxBytes(int value) {
    _maxBytes = value;
    _trim();
  }

  V? operator [](K key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _entries[key] = entry;
    return entry.$1;
  }

  /// Stores [value], which is kept at least until the next call even when it
  /// is larger than the whole cache.
  void put(K key, V value, int bytes) {
    remove(key);
    _entries[key] = (value, bytes);
    _bytes += bytes;
    _trim();
  }

  void remove(K key) {
    final entry = _entries.remove(key);
    if (entry == null) return;
    _bytes -= entry.$2;
    onEvict?.call(entry.$1);
  }

  void clear() {
    while (_entries.isNotEmpty) {
      remove(_entries.keys.first);
    }
  }

  void _trim() {
    while (_bytes > _maxBytes && _entries.length > 1) {
      remove(_entries.keys.first);
    }
  }
}

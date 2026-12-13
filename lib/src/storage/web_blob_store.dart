/// Large string values kept by the browser. localStorage holds about 5 MB in
/// total; IndexedDB holds a share of the free disk space.
abstract interface class WebBlobStore {
  Future<String?> read(String key);

  /// Throws when the browser refuses the write, e.g. over its quota.
  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

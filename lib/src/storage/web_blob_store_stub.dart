import 'web_blob_store.dart';

/// Outside the browser there is no IndexedDB.
Future<WebBlobStore?> openWebBlobStore() async => null;

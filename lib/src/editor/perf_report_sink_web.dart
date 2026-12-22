import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Offers [text] as a browser download and returns its file name.
Future<String> savePerfReport(String fileName, String text) async {
  final blob = web.Blob(
    [text.toJS].toJS,
    web.BlobPropertyBag(type: 'text/plain'),
  );
  final url = web.URL.createObjectURL(blob);
  (web.document.createElement('a') as web.HTMLAnchorElement)
    ..href = url
    ..download = fileName
    ..click();
  web.URL.revokeObjectURL(url);
  return fileName;
}

/// Skwasm uses its raster worker only on a cross-origin isolated page.
String describePerfPlatform() {
  const wasm = bool.fromEnvironment('dart.tool.dart2wasm');
  final isolated = web.window.crossOriginIsolated;
  final renderer = !wasm
      ? 'canvaskit (dart2js)'
      : isolated
      ? 'skwasm (wasm), multi-threaded'
      : 'skwasm (wasm), SINGLE-threaded: no COOP/COEP headers';
  return 'web $renderer, crossOriginIsolated=$isolated, '
      '${web.window.navigator.hardwareConcurrency} cpu, '
      '${web.window.navigator.userAgent}';
}

/// Browsers do not report process memory to the page.
int perfResidentBytes() => 0;

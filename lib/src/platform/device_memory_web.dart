import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// Physical memory in bytes as far as the browser tells: rounded, never more
/// than a few GB, and null in Safari and Firefox.
int? physicalMemoryBytes() {
  final gigabytes = (web.window.navigator as JSObject).getProperty<JSAny?>(
    'deviceMemory'.toJS,
  );
  if (!gigabytes.isA<JSNumber>()) return null;
  return ((gigabytes! as JSNumber).toDartDouble * 1024 * 1024 * 1024).round();
}

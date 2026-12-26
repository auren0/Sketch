import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Physical memory of the device in bytes; null when it cannot be found out.
int? physicalMemoryBytes() {
  try {
    if (Platform.isWindows) return _windows();
    if (Platform.isAndroid || Platform.isLinux) return _linux();
  } on Object catch (error) {
    // Missing symbols are errors, unreadable files are exceptions. Either way
    // the usual limits of the platform do.
    debugPrint('Memory size unknown: $error');
  }
  return null;
}

int? _linux() {
  final line = File(
    '/proc/meminfo',
  ).readAsLinesSync().where((line) => line.startsWith('MemTotal:')).firstOrNull;
  final kilobytes = RegExp(r'\d+').firstMatch(line ?? '')?.group(0);
  return kilobytes == null ? null : int.parse(kilobytes) * 1024;
}

int? _windows() {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final allocate = kernel
      .lookupFunction<
        Pointer<Uint64> Function(Uint32, Size),
        Pointer<Uint64> Function(int, int)
      >('LocalAlloc');
  final free = kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Uint64>),
        Pointer<Void> Function(Pointer<Uint64>)
      >('LocalFree');
  final installed = kernel
      .lookupFunction<
        Int32 Function(Pointer<Uint64>),
        int Function(Pointer<Uint64>)
      >('GetPhysicallyInstalledSystemMemory');
  const zeroed = 0x40;
  final kilobytes = allocate(zeroed, sizeOf<Uint64>());
  if (kilobytes == nullptr) return null;
  try {
    return installed(kilobytes) == 0 ? null : kilobytes.value * 1024;
  } finally {
    free(kilobytes);
  }
}

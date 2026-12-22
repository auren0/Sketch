import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Physical memory of the device in bytes; null when it cannot be found out.
int? physicalMemoryBytes() {
  try {
    if (Platform.isWindows) return _windows();
    if (Platform.isAndroid || Platform.isLinux) return _linux();
    if (Platform.isIOS || Platform.isMacOS) return _apple();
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

int? _apple() {
  final process = DynamicLibrary.process();
  final allocate = process
      .lookupFunction<
        Pointer<Uint64> Function(Size, Size),
        Pointer<Uint64> Function(int, int)
      >('calloc');
  final free = process
      .lookupFunction<
        Void Function(Pointer<Uint64>),
        void Function(Pointer<Uint64>)
      >('free');
  final sysctl = process
      .lookupFunction<
        Int32 Function(
          Pointer<Uint8>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Void>,
          Size,
        ),
        int Function(
          Pointer<Uint8>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Void>,
          int,
        )
      >('sysctlbyname');
  const name = 'hw.memsize';
  // The value, its size and the name of the setting.
  final memory = allocate(4, sizeOf<Uint64>());
  if (memory == nullptr) return null;
  try {
    final size = memory + 1;
    size.value = sizeOf<Uint64>();
    final text = (memory + 2).cast<Uint8>();
    for (var i = 0; i < name.length; i++) {
      text[i] = name.codeUnitAt(i);
    }
    return sysctl(text, memory, size, nullptr, 0) == 0 ? memory.value : null;
  } finally {
    free(memory);
  }
}

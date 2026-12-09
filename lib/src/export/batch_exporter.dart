import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../models/document.dart';
import 'document_exporter.dart';
import 'zip_archive.dart';

enum BatchExportFormat { png, jpeg, sketch }

extension BatchExportFormatExtension on BatchExportFormat {
  String get extension => switch (this) {
    BatchExportFormat.png => 'png',
    BatchExportFormat.jpeg => 'jpg',
    BatchExportFormat.sketch => 'sketch',
  };
}

class BatchExportResult {
  const BatchExportResult({
    required this.exportedCount,
    required this.failedCount,
    required this.cancelled,
    this.zipBytes,
  });

  final int exportedCount;
  final int failedCount;
  final bool cancelled;
  final Uint8List? zipBytes;
}

/// Exports multiple projects sequentially to bound peak memory usage.
abstract final class BatchExporter {
  /// Returns a unique filename (case-insensitive) for [baseName] + [extension]
  /// against [usedLowerNames] (which is updated in place).
  static String uniqueFileName(
    String baseName,
    String extension,
    Set<String> usedLowerNames,
  ) {
    final safeBase = DocumentExporter.safeFileName(baseName);
    var candidate = '$safeBase.$extension';
    var counter = 2;
    while (usedLowerNames.contains(candidate.toLowerCase())) {
      candidate = '$safeBase ($counter).$extension';
      counter++;
    }
    usedLowerNames.add(candidate.toLowerCase());
    return candidate;
  }

  static Future<Uint8List> encodeOne(
    SketchDocument document,
    BatchExportFormat format,
  ) {
    return switch (format) {
      BatchExportFormat.png => DocumentExporter.encodePng(
        document,
        includeBackground: !document.background.transparent,
      ),
      BatchExportFormat.jpeg => DocumentExporter.encodeJpeg(document),
      BatchExportFormat.sketch => Future<Uint8List>.value(
        DocumentExporter.encodeProject(document),
      ),
    };
  }

  /// Sequentially exports [projects] into [directoryPath] on native platforms.
  static Future<BatchExportResult> exportToDirectory({
    required List<SketchDocument> projects,
    required BatchExportFormat format,
    required String directoryPath,
    bool Function()? isCancelled,
    void Function(int completed, int total, String currentName)? onProgress,
  }) async {
    if (kIsWeb) {
      throw UnsupportedError('Directory export is not supported on Web.');
    }
    final usedNames = <String>{};
    final dir = Directory(directoryPath);
    if (await dir.exists()) {
      for (final entity in dir.listSync()) {
        if (entity is File) {
          final sep = entity.path.lastIndexOf(Platform.pathSeparator);
          final name = sep >= 0 ? entity.path.substring(sep + 1) : entity.path;
          usedNames.add(name.toLowerCase());
        }
      }
    } else {
      await dir.create(recursive: true);
    }

    var exported = 0;
    var failed = 0;
    var cancelled = false;

    for (var i = 0; i < projects.length; i++) {
      if (isCancelled?.call() == true) {
        cancelled = true;
        break;
      }
      final project = projects[i];
      onProgress?.call(i, projects.length, project.name);
      await Future<void>.delayed(Duration.zero);
      if (isCancelled?.call() == true) {
        cancelled = true;
        break;
      }
      try {
        final bytes = await encodeOne(project, format);
        if (isCancelled?.call() == true) {
          cancelled = true;
          break;
        }
        final fileName = uniqueFileName(
          project.name,
          format.extension,
          usedNames,
        );
        final outFile = File(
          '$directoryPath${Platform.pathSeparator}$fileName',
        );
        await outFile.writeAsBytes(bytes, flush: true);
        exported++;
      } catch (_) {
        failed++;
      }
    }

    onProgress?.call(exported + failed, projects.length, '');
    return BatchExportResult(
      exportedCount: exported,
      failedCount: failed,
      cancelled: cancelled,
    );
  }

  /// Sequentially exports [projects] into an in-memory ZIP archive (used for
  /// Web multi-file downloads and optional native ZIP export).
  static Future<BatchExportResult> exportToZip({
    required List<SketchDocument> projects,
    required BatchExportFormat format,
    bool Function()? isCancelled,
    void Function(int completed, int total, String currentName)? onProgress,
  }) async {
    final usedNames = <String>{};
    final zip = ZipArchiveBuilder();
    var exported = 0;
    var failed = 0;
    var cancelled = false;

    for (var i = 0; i < projects.length; i++) {
      if (isCancelled?.call() == true) {
        cancelled = true;
        break;
      }
      final project = projects[i];
      onProgress?.call(i, projects.length, project.name);
      await Future<void>.delayed(Duration.zero);
      if (isCancelled?.call() == true) {
        cancelled = true;
        break;
      }
      try {
        final bytes = await encodeOne(project, format);
        if (isCancelled?.call() == true) {
          cancelled = true;
          break;
        }
        final fileName = uniqueFileName(
          project.name,
          format.extension,
          usedNames,
        );
        zip.addFile(fileName, bytes);
        exported++;
      } catch (_) {
        failed++;
      }
    }

    onProgress?.call(exported + failed, projects.length, '');
    return BatchExportResult(
      exportedCount: exported,
      failedCount: failed,
      cancelled: cancelled,
      zipBytes: (!cancelled && exported > 0) ? zip.build() : null,
    );
  }
}

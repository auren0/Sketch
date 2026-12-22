import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Writes [text] to the downloads folder and returns the full path.
Future<String> savePerfReport(String fileName, String text) async {
  final directory =
      await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
  final file = File('${directory.path}${Platform.pathSeparator}$fileName');
  await file.writeAsString(text, flush: true);
  return file.path;
}

String describePerfPlatform() =>
    '${Platform.operatingSystem} ${Platform.operatingSystemVersion}, '
    '${Platform.numberOfProcessors} cpu';

int perfResidentBytes() => ProcessInfo.currentRss;

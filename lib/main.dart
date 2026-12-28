import 'package:flutter/widgets.dart';

import 'src/app.dart';
import 'src/storage/windows_data_migration.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await migrateWindowsDataIfNeeded();
  runApp(const SketchApp());
}

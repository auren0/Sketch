import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/app_version.dart';

void main() {
  test('appVersion matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(r'^version: ([^+\s]+)', multiLine: true)
        .firstMatch(pubspec);
    expect(appVersion, match?.group(1));
  });
}

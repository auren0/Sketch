import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/export/batch_exporter.dart';
import 'package:sketch/src/export/document_exporter.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/storage/project_store.dart';
import 'package:sketch/src/strings.dart';
import 'package:sketch/src/ui/projects_page.dart';

SketchDocument _makeProject(String id, String name, int minute) {
  return SketchDocument.blank(name: name, width: 200, height: 150).copyWith(
    id: id,
    createdAt: DateTime.utc(2026, 11, 25, 10, minute),
    updatedAt: DateTime.utc(2026, 11, 25, 10, minute),
  );
}

class _MemoryProjectStore extends ProjectStore {
  _MemoryProjectStore(
    List<SketchDocument> initial, {
    this.failingDeleteIds = const {},
  }) : _docs = List<SketchDocument>.of(initial);

  final List<SketchDocument> _docs;
  final Set<String> failingDeleteIds;
  int loadCalls = 0;

  @override
  Future<List<SketchDocument>> load({
    String fallbackName = 'Imported project',
    String defaultLayerName = 'Layer 1',
  }) async {
    loadCalls++;
    return List<SketchDocument>.of(_docs);
  }

  @override
  Future<void> save(SketchDocument project) async {
    _docs.removeWhere((d) => d.id == project.id);
    _docs.add(project);
  }

  @override
  Future<void> delete(String id) async {
    if (failingDeleteIds.contains(id)) {
      throw const FileSystemException('Simulated delete failure');
    }
    _docs.removeWhere((d) => d.id == id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'sketch_language_v1': 'en'});
    ProjectPreviewPainter.debugResetStats();
  });

  group('Multi-file import', () {
    test(
      'imports valid files, skips invalid files, and reassigns duplicate IDs',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'sketch_batch_import_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final store = ProjectStore(directory: tempDir);
        final existing = _makeProject('dup-id', 'Original', 1);
        await store.save(existing);

        final validDup = _makeProject('dup-id', 'Duplicate Import', 2);
        final validFresh = _makeProject('fresh-id', 'Fresh Import', 3);

        final result = await importProjectPayloads(
          payloads: [
            await DocumentExporter.encodeProject(validDup),
            Uint8List.fromList(utf8.encode('{broken json')),
            await DocumentExporter.encodeProject(validFresh),
          ],
          store: store,
          existingIds: {'dup-id'},
          fallbackName: 'Imported',
          defaultLayerName: 'Layer 1',
        );

        expect(result.imported.length, equals(2));
        expect(result.failedCount, equals(1));
        expect(result.imported.first.id, isNot(equals('dup-id')));
        expect(result.imported.last.id, equals('fresh-id'));

        final all = await store.load();
        expect(all.length, equals(3));
        expect(
          all.firstWhere((d) => d.id == 'dup-id').name,
          equals('Original'),
        );
      },
    );
  });

  group('Batch export', () {
    test('exports PNG, JPEG and .sketch to folder with unique filenames and cancellation', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'sketch_batch_export_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final docs = [
        _makeProject('p1', 'SameName', 1),
        _makeProject('p2', 'SameName', 2),
        _makeProject('p3', 'Third', 3),
      ];

      final sketchResult = await BatchExporter.exportToDirectory(
        projects: docs,
        format: BatchExportFormat.sketch,
        directoryPath: tempDir.path,
      );
      expect(sketchResult.exportedCount, equals(3));
      expect(sketchResult.failedCount, equals(0));
      expect(sketchResult.cancelled, isFalse);

      final names = tempDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toSet();
      expect(
        names,
        containsAll(['SameName.sketch', 'SameName (2).sketch', 'Third.sketch']),
      );

      // Verify ZIP export for PNG with duplicate names produces a valid PKZIP.
      final zipResult = await BatchExporter.exportToZip(
        projects: docs.take(2).toList(),
        format: BatchExportFormat.png,
      );
      expect(zipResult.exportedCount, equals(2));
      expect(zipResult.zipBytes, isNotNull);
      // PKZIP local header magic 'PK\x03\x04'
      expect(
        zipResult.zipBytes!.sublist(0, 4),
        equals([0x50, 0x4b, 0x03, 0x04]),
      );

      // Verify cancellation stops remaining exports.
      var count = 0;
      final cancelledResult = await BatchExporter.exportToZip(
        projects: docs,
        format: BatchExportFormat.jpeg,
        isCancelled: () => count >= 1,
        onProgress: (done, _, _) => count = done,
      );
      expect(cancelledResult.cancelled, isTrue);
      expect(cancelledResult.exportedCount, lessThan(docs.length));
    });
  });

  group('ProjectsPage multi-selection and batch deletion', () {
    testWidgets(
      'supports selection mode, select all, Escape exit, and batch delete with cache eviction',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(tester.view.reset);

        final store = _MemoryProjectStore([
          _makeProject('a', 'Alpha', 1),
          _makeProject('b', 'Beta', 2),
          _makeProject('c', 'Gamma', 3),
        ]);

        final settings = AppSettings()..language = AppLanguage.en;
        final s = const AppStrings(AppLanguage.en);

        await tester.pumpWidget(
          AppScope(
            settings: settings,
            child: MaterialApp(
              home: ProjectsPage(settings: settings, store: store),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Alpha'), findsOneWidget);
        expect(find.text('Beta'), findsOneWidget);
        expect(find.text('Gamma'), findsOneWidget);
        expect(ProjectPreviewPainter.debugCacheLength, equals(3));

        // Enter selection mode via explicit button, select Alpha and Beta.
        await tester.tap(find.byTooltip(s.selectProjects));
        await tester.pumpAndSettle();
        expect(find.text(s.selectedCount(0)), findsOneWidget);

        await tester.tap(find.text('Alpha'));
        await tester.pump();
        await tester.tap(find.text('Beta'));
        await tester.pump();
        expect(find.text(s.selectedCount(2)), findsOneWidget);

        // Select All -> 3 selected; Escape exits selection mode.
        await tester.tap(find.byTooltip(s.selectAll));
        await tester.pump();
        expect(find.text(s.selectedCount(3)), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Sketch'), findsOneWidget);

        // Re-enter via long press on Alpha, add Beta, then batch delete.
        await tester.longPress(find.text('Alpha'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Beta'));
        await tester.pump();
        expect(find.text(s.selectedCount(2)), findsOneWidget);

        await tester.tap(find.byTooltip(s.delete));
        await tester.pumpAndSettle();
        expect(find.text(s.deleteSelectedTitle(2)), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, s.delete));
        await tester.pumpAndSettle();

        expect(find.text('Alpha'), findsNothing);
        expect(find.text('Beta'), findsNothing);
        expect(find.text('Gamma'), findsOneWidget);
        // Preview caches for deleted projects must have been evicted & disposed.
        expect(
          ProjectPreviewPainter.debugDisposedCount,
          greaterThanOrEqualTo(2),
        );
        expect(ProjectPreviewPainter.debugCacheLength, equals(1));

        final remaining = await store.load();
        expect(remaining.map((p) => p.id).toList(), equals(['c']));
      },
    );

    testWidgets(
      'supports Ctrl-click, Shift-click range selection, and partial batch delete failures without reloading',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(tester.view.reset);

        final store = _MemoryProjectStore(
          [
            _makeProject('p1', 'One', 3),
            _makeProject('p2', 'Two', 2),
            _makeProject('p3', 'Three', 1),
          ],
          failingDeleteIds: const {'p2'},
        );

        final settings = AppSettings()..language = AppLanguage.en;
        final s = const AppStrings(AppLanguage.en);

        await tester.pumpWidget(
          AppScope(
            settings: settings,
            child: MaterialApp(
              home: ProjectsPage(settings: settings, store: store),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(store.loadCalls, equals(1));

        // Ctrl-click One -> enters selection mode with anchor at 0.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.tap(find.text('One'));
        await tester.pump();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        expect(find.text(s.selectedCount(1)), findsOneWidget);

        // Shift-click Three -> selects range One..Three (3 items).
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.tap(find.text('Three'));
        await tester.pump();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        expect(find.text(s.selectedCount(3)), findsOneWidget);

        // Deselect Three so only One and Two are deleted (Two will fail).
        await tester.tap(find.text('Three'));
        await tester.pump();
        expect(find.text(s.selectedCount(2)), findsOneWidget);

        await tester.tap(find.byTooltip(s.delete));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, s.delete));
        await tester.pumpAndSettle();

        // One was deleted; Two failed and stays; Three was unselected and stays.
        expect(find.text('One'), findsNothing);
        expect(find.text('Two'), findsOneWidget);
        expect(find.text('Three'), findsOneWidget);
        expect(find.text(s.batchDeleteSummary(1, 1)), findsOneWidget);
        // Library was updated incrementally without calling store.load() again.
        expect(store.loadCalls, equals(1));
      },
    );
  });
}

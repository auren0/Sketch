import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/strings.dart';
import 'package:sketch/src/ui/drawing_page.dart';
import 'package:sketch/src/ui/projects_page.dart';

Color _statusDotColor(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find.byKey(const ValueKey<String>('save_status_dot')),
  );
  return (box.decoration as BoxDecoration).color!;
}

Future<void> _drawQuickStroke(WidgetTester tester) async {
  final gesture = await tester.startGesture(const Offset(500, 350));
  await tester.pump();
  await gesture.moveBy(const Offset(80, 30));
  await tester.pump();
  await gesture.up();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'sketch_gesture_hint_v1': true,
      'sketch_language_v1': 'en',
    });
    ProjectPreviewPainter.debugResetStats();
  });

  group('ProjectPreviewPainter resize cache', () {
    test('does not regenerate ui.Image across 50 window resize sizes', () {
      final doc = SketchDocument.blank(
        name: 'Resize test',
        width: 1200,
        height: 900,
      );

      for (var i = 0; i < 50; i++) {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        final painter = ProjectPreviewPainter(document: doc, isDark: i.isEven);
        painter.paint(canvas, Size(180.0 + i * 7, 120.0 + i * 4));
        recorder.endRecording().dispose();
      }

      expect(ProjectPreviewPainter.debugGenerationCount, equals(1));
      expect(ProjectPreviewPainter.debugCacheLength, equals(1));
      expect(ProjectPreviewPainter.debugDisposedCount, equals(0));
    });

    test('disposes replaced ui.Image and bounds cache to maxCacheSize', () {
      final base = SketchDocument.blank(name: 'Doc', width: 400, height: 300);

      // Update same project timestamp -> old thumbnail must be disposed.
      for (var v = 0; v < 3; v++) {
        final updated = base.copyWith(
          updatedAt: DateTime.utc(2026, 11, 25, 10, 0, v),
        );
        final recorder = ui.PictureRecorder();
        ProjectPreviewPainter(
          document: updated,
          isDark: false,
        ).paint(Canvas(recorder), const Size(240, 160));
        recorder.endRecording().dispose();
      }
      expect(ProjectPreviewPainter.debugGenerationCount, equals(3));
      expect(ProjectPreviewPainter.debugCacheLength, equals(1));
      expect(ProjectPreviewPainter.debugDisposedCount, equals(2));

      // Exceed maxCacheSize with distinct projects -> bounded LRU with disposal.
      for (var i = 0; i < ProjectPreviewPainter.maxCacheSize + 10; i++) {
        final doc = SketchDocument.blank(
          name: 'P$i',
          width: 200,
          height: 200,
        ).copyWith(id: 'proj_$i');
        final recorder = ui.PictureRecorder();
        ProjectPreviewPainter(
          document: doc,
          isDark: true,
        ).paint(Canvas(recorder), const Size(240, 160));
        recorder.endRecording().dispose();
      }
      expect(
        ProjectPreviewPainter.debugCacheLength,
        lessThanOrEqualTo(ProjectPreviewPainter.maxCacheSize),
      );
      expect(
        ProjectPreviewPainter.debugDisposedCount,
        greaterThanOrEqualTo(12),
      );
    });
  });

  group('DrawingPage autosave-only workflow and save status indicator', () {
    Future<void> pumpEditor(
      WidgetTester tester, {
      required SketchDocument project,
      required Future<void> Function(SketchDocument) onChanged,
      AppLanguage language = AppLanguage.en,
    }) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);

      final settings = AppSettings()..language = language;
      await tester.pumpWidget(
        AppScope(
          settings: settings,
          child: MaterialApp(
            home: DrawingPage(project: project, onChanged: onChanged),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets(
      'removes manual Save button and menu action while keeping Export',
      (tester) async {
        final initialTime = DateTime(2026, 11, 25, 16, 20, 37);
        final doc = SketchDocument.blank(
          name: 'Clean UI',
          width: 800,
          height: 600,
        ).copyWith(updatedAt: initialTime);

        await pumpEditor(tester, project: doc, onChanged: (_) async {});

        final s = const AppStrings(AppLanguage.en);
        expect(find.byTooltip(s.save), findsNothing);
        expect(find.byTooltip(s.export), findsOneWidget);

        // Open More menu and confirm there is no manual Save item.
        await tester.tap(find.byTooltip(s.editorMore));
        await tester.pumpAndSettle();
        expect(find.text(s.save), findsNothing);
        expect(find.text(s.renameProject), findsOneWidget);

        // Close menu and verify restored timestamp & green dot.
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(_statusDotColor(tester), equals(const Color(0xFF34C759)));
        expect(find.text(s.saved), findsOneWidget);
        expect(find.text(s.lastSaved(initialTime)), findsOneWidget);
      },
    );

    testWidgets(
      'debounces autosave ~1500ms, updates status dot and timestamp',
      (tester) async {
        final initialTime = DateTime(2026, 11, 25, 12, 0, 0);
        final doc = SketchDocument.blank(
          name: 'Debounce',
          width: 800,
          height: 600,
        ).copyWith(updatedAt: initialTime);

        final savedDocs = <SketchDocument>[];
        final saveCompleter = Completer<void>();

        await pumpEditor(
          tester,
          project: doc,
          onChanged: (d) async {
            savedDocs.add(d);
            await saveCompleter.future;
          },
        );

        final s = const AppStrings(AppLanguage.en);
        expect(_statusDotColor(tester), equals(const Color(0xFF34C759)));

        // Draw stroke -> orange unsaved dot, not saved before 1500ms.
        await _drawQuickStroke(tester);
        expect(_statusDotColor(tester), equals(const Color(0xFFFF9500)));
        expect(find.text(s.unsaved), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 1000));
        expect(savedDocs, isEmpty);

        // Cross 1500ms -> saving starts (still orange).
        await tester.pump(const Duration(milliseconds: 600));
        expect(savedDocs.length, equals(1));
        expect(_statusDotColor(tester), equals(const Color(0xFFFF9500)));
        expect(find.text(s.saving), findsOneWidget);

        // Complete save -> green dot + updated timestamp.
        saveCompleter.complete();
        await tester.pumpAndSettle();
        expect(_statusDotColor(tester), equals(const Color(0xFF34C759)));
        expect(find.text(s.saved), findsOneWidget);
        expect(find.text(s.lastSaved(initialTime)), findsNothing);
      },
    );

    testWidgets(
      'never turns green while newer edits arrive during an in-flight save',
      (tester) async {
        final doc = SketchDocument.blank(
          name: 'Concurrent',
          width: 800,
          height: 600,
        );

        final completers = <Completer<void>>[];
        await pumpEditor(
          tester,
          project: doc,
          onChanged: (_) {
            final c = Completer<void>();
            completers.add(c);
            return c.future;
          },
        );

        await _drawQuickStroke(tester);
        await tester.pump(const Duration(milliseconds: 1600));
        expect(completers.length, equals(1));

        // Edit while first save is still in progress.
        await _drawQuickStroke(tester);

        // Finish first save: MUST stay orange because newer version is unsaved.
        completers[0].complete();
        await tester.pump();
        expect(_statusDotColor(tester), equals(const Color(0xFFFF9500)));

        // Second autosave fires after debounce and completes -> green.
        await tester.pump(const Duration(milliseconds: 1600));
        expect(completers.length, equals(2));
        completers[1].complete();
        await tester.pumpAndSettle();
        expect(_statusDotColor(tester), equals(const Color(0xFF34C759)));
      },
    );

    testWidgets(
      'shows red dot on failure, keeps old timestamp, and recovers on retry',
      (tester) async {
        final initialTime = DateTime(2026, 11, 25, 9, 30, 0);
        final doc = SketchDocument.blank(
          name: 'Retry',
          width: 800,
          height: 600,
        ).copyWith(updatedAt: initialTime);

        var attempts = 0;
        await pumpEditor(
          tester,
          project: doc,
          onChanged: (_) async {
            attempts++;
            if (attempts == 1) throw Exception('disk full');
          },
        );

        final s = const AppStrings(AppLanguage.en);
        await _drawQuickStroke(tester);
        await tester.pump(const Duration(milliseconds: 1600));

        // First attempt failed -> red dot, timestamp still initialTime.
        expect(attempts, equals(1));
        expect(_statusDotColor(tester), equals(const Color(0xFFFF3B30)));
        expect(find.text(s.saveStatusFailed), findsOneWidget);
        expect(find.text(s.lastSaved(initialTime)), findsOneWidget);

        // Automatic retry after 2s backoff succeeds -> green dot.
        await tester.pump(const Duration(seconds: 2, milliseconds: 100));
        await tester.pumpAndSettle();
        expect(attempts, equals(2));
        expect(_statusDotColor(tester), equals(const Color(0xFF34C759)));
        expect(find.text(s.saved), findsOneWidget);
      },
    );

    testWidgets(
      'skips save when exiting unchanged project and flushes pending edits on exit',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.reset);

        final doc = SketchDocument.blank(
          name: 'Exit flow',
          width: 800,
          height: 600,
        );
        var saves = 0;
        final settings = AppSettings()..language = AppLanguage.en;
        SketchDocument? poppedResult;

        await tester.pumpWidget(
          AppScope(
            settings: settings,
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () async {
                      poppedResult = await Navigator.of(context)
                          .push<SketchDocument>(
                            MaterialPageRoute<SketchDocument>(
                              builder: (_) => DrawingPage(
                                project: doc,
                                onChanged: (_) async {
                                  saves++;
                                },
                              ),
                            ),
                          );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        // 1. Open and exit immediately without editing -> 0 saves!
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('All projects'));
        await tester.pumpAndSettle();
        expect(saves, equals(0));
        expect(poppedResult, isNotNull);

        // 2. Open, draw stroke, exit immediately before 1500ms -> must save!
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await _drawQuickStroke(tester);
        await tester.tap(find.byTooltip('All projects'));
        await tester.pumpAndSettle();
        expect(saves, equals(1));
      },
    );
  });
}

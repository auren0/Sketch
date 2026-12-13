import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/theme.dart';
import 'package:sketch/src/ui/drawing_page.dart';
import 'package:sketch/src/ui/panels/brush_panel.dart';
import 'package:sketch/src/ui/panels/layers_panel.dart';
import 'package:sketch/src/ui/widgets/sketch_panel.dart';

SketchDocument _document() =>
    SketchDocument.blank(name: 'Panel Test', width: 800, height: 600);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> setViewport(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
  }

  for (final themeMode in [AppTheme.light, AppTheme.dark, AppTheme.oled]) {
    testWidgets(
      'Brush panel opens and interacts without ListTile/DecoratedBox exceptions in ${themeMode.name} theme',
      (tester) async {
        await setViewport(tester, const Size(1200, 800));
        final settings = AppSettings()..language = AppLanguage.ru;
        await settings.setTheme(themeMode);

        final theme = buildSketchTheme(
          themeMode,
          AppFont.raleway,
          AppWeight.regular,
          AppAccent.blue,
        );

        final capturedErrors = <FlutterErrorDetails>[];
        final oldHandler = FlutterError.onError;
        FlutterError.onError = (details) {
          capturedErrors.add(details);
          oldHandler?.call(details);
        };
        addTearDown(() => FlutterError.onError = oldHandler);

        await tester.pumpWidget(
          AppScope(
            settings: settings,
            child: MaterialApp(
              theme: theme,
              home: DrawingPage(project: _document(), onChanged: (_) async {}),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Open brush settings panel
        final brushSettingsButton = find.byTooltip('Настройки кисти');
        expect(brushSettingsButton, findsOneWidget);
        await tester.ensureVisible(brushSettingsButton);
        await tester.pumpAndSettle();
        await tester.tap(brushSettingsButton);
        await tester.pumpAndSettle();

        // Verify BrushPanelBody is rendered
        expect(find.byType(BrushPanelBody), findsOneWidget);
        expect(find.byType(SwitchListTile), findsAtLeastNWidgets(1));

        // Ensure no ListTile background / ink splash assertion was triggered
        for (final error in capturedErrors) {
          expect(
            error.toString(),
            isNot(
              contains(
                'ListTile background color or ink splashes may be invisible',
              ),
            ),
          );
        }
        expect(tester.takeException(), isNull);

        // Toggle a SwitchListTile inside the panel
        final switchTile = find.byType(SwitchListTile).first;
        await tester.ensureVisible(switchTile);
        await tester.pumpAndSettle();
        await tester.tap(switchTile);
        await tester.pumpAndSettle();

        for (final error in capturedErrors) {
          expect(
            error.toString(),
            isNot(
              contains(
                'ListTile background color or ink splashes may be invisible',
              ),
            ),
          );
        }
        expect(tester.takeException(), isNull);

        // Close the panel
        await tester.tap(find.byTooltip('Закрыть'));
        await tester.pumpAndSettle();
        expect(find.byType(BrushPanelBody), findsNothing);
      },
    );
  }

  testWidgets(
    'Layers panel has close button in header and can be dismissed via button or Escape key',
    (tester) async {
      await setViewport(tester, const Size(1200, 800));
      final settings = AppSettings()..language = AppLanguage.ru;

      await tester.pumpWidget(
        AppScope(
          settings: settings,
          child: MaterialApp(
            home: DrawingPage(project: _document(), onChanged: (_) async {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open layers panel
      final layersButton = find.byTooltip('Слои');
      expect(layersButton, findsOneWidget);
      await tester.ensureVisible(layersButton);
      await tester.pumpAndSettle();
      await tester.tap(layersButton);
      await tester.pumpAndSettle();

      expect(find.byType(LayersPanelBody), findsOneWidget);

      // Verify close button with tooltip 'Закрыть' exists in header
      final closeButton = find.byTooltip('Закрыть');
      expect(closeButton, findsOneWidget);

      // Tap close button
      await tester.tap(closeButton);
      await tester.pumpAndSettle();
      expect(find.byType(LayersPanelBody), findsNothing);

      // Open layers panel again
      await tester.ensureVisible(layersButton);
      await tester.pumpAndSettle();
      await tester.tap(layersButton);
      await tester.pumpAndSettle();
      expect(find.byType(LayersPanelBody), findsOneWidget);

      // Press Escape key
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(LayersPanelBody), findsNothing);
    },
  );

  testWidgets(
    'Toolbar contains divider separating drawing tools from editor panels',
    (tester) async {
      await setViewport(tester, const Size(1200, 800));

      await tester.pumpWidget(
        MaterialApp(
          home: DrawingPage(project: _document(), onChanged: (_) async {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PanelDivider), findsAtLeastNWidgets(1));

      // Panel buttons should have isPanel = true in SketchIconButton
      final panelIcons = tester.widgetList<SketchIconButton>(
        find.byType(SketchIconButton),
      );
      final panelButtons = panelIcons.where((b) => b.isPanel).toList();
      expect(panelButtons.length, greaterThanOrEqualTo(2)); // brush & layers
    },
  );
}

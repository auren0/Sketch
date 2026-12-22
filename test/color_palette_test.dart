import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/color_palette.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/storage/project_store.dart';
import 'package:sketch/src/strings.dart';
import 'package:sketch/src/ui/color_picker_dialog.dart';
import 'package:sketch/fluent_icons.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'sketch_language_v1': 'en'});
  });

  group('Color history & palettes model', () {
    test('BrushState deduplicates recentColors and keeps at most 20', () {
      var state = BrushState.defaults();
      for (var i = 0; i < 25; i++) {
        state = state.withRecentColor(Color(0xFF000000 + i * 0x010101));
      }
      expect(state.recentColors.length, equals(20));

      final top = state.recentColors.last;
      state = state.withRecentColor(top);
      expect(state.recentColors.first.toARGB32(), equals(top.toARGB32()));
      expect(
        state.recentColors.where((c) => c.toARGB32() == top.toARGB32()).length,
        equals(1),
      );
    });

    test('ColorPaletteState manages favorites and custom palettes', () {
      var state = ColorPaletteState.defaults();
      const red = Color(0xFFFF0000);
      const blue = Color(0xFF0000FF);

      state = state.toggleFavorite(red);
      expect(state.isFavorite(red), isTrue);
      expect(state.favoriteColors.length, equals(1));

      // Adding duplicate favorite does not duplicate it.
      state = state.addFavorite(red);
      expect(state.favoriteColors.length, equals(1));

      state = state.toggleFavorite(red);
      expect(state.isFavorite(red), isFalse);

      // Custom palette create / add color / rename / remove color / delete.
      state = state.createPalette('p1', 'My Palette', initialColors: [red]);
      expect(state.selectedPaletteId, equals('p1'));
      expect(state.activePalette.colors, equals([red]));

      state = state.addColorToPalette('p1', blue);
      state = state.addColorToPalette('p1', blue); // deduplicated
      expect(state.activePalette.colors.length, equals(2));

      state = state.renamePalette('p1', 'Renamed');
      expect(state.activePalette.name, equals('Renamed'));

      state = state.removeColorFromPalette('p1', red);
      expect(state.activePalette.colors, equals([blue]));

      state = state.deletePalette('p1');
      expect(state.customPalettes, isEmpty);
      expect(state.selectedPaletteId, equals('basic'));
    });

    test(
      'PalettePreferences persists and restores ColorPaletteState',
      () async {
        final prefs = PalettePreferences();
        var state = ColorPaletteState.defaults()
            .addFavorite(const Color(0xFF123456))
            .createPalette(
              'c1',
              'Warm',
              initialColors: [const Color(0xFFFF8800)],
            );

        await prefs.save(state);

        final reloaded = await PalettePreferences().load();
        expect(reloaded.isFavorite(const Color(0xFF123456)), isTrue);
        expect(reloaded.customPalettes.length, equals(1));
        expect(reloaded.customPalettes.first.name, equals('Warm'));
        expect(reloaded.selectedPaletteId, equals('c1'));
      },
    );
  });

  group('ColorPickerDialog palettes UI', () {
    testWidgets('applies color on tap and toggles favorite', (tester) async {
      final settings = AppSettings()..language = AppLanguage.en;
      final s = const AppStrings(AppLanguage.en);
      var palettes = ColorPaletteState.defaults();
      ColorPickerResult? result;

      await tester.pumpWidget(
        AppScope(
          settings: settings,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () async {
                      result = await showColorPicker(
                        context,
                        current: const Color(0xFF123456),
                        recentColors: const [Color(0xFF00AAFF)],
                        paletteState: palettes,
                        onPaletteChanged: (next) => palettes = next,
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text(s.favoriteColors), findsOneWidget);
      expect(find.text(s.palettes), findsOneWidget);

      // Toggle current color into favorites via the star icon button.
      await tester.tap(find.byIcon(FluentIcons.star_24_regular));
      await tester.pump();
      expect(palettes.isFavorite(const Color(0xFF123456)), isTrue);

      // Tap a recent color -> applies immediately and closes dialog.
      await tester.tap(find.byTooltip(s.addToFavorites).first);
      await tester.pumpAndSettle();
      expect(result?.color?.toARGB32(), equals(0xFF00AAFF));
    });
  });
}

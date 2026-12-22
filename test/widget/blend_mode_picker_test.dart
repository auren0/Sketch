import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/fluent_icons.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/ui/panels/blend_mode_picker.dart';

void main() {
  Widget app(AppLanguage language) {
    var mode = LayerBlendMode.normal;
    return AppScope(
      settings: AppSettings()..language = language,
      child: MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => BlendModeButton(
              value: mode,
              onSelected: (next) => setState(() => mode = next),
            ),
          ),
        ),
      ),
    );
  }

  const cases = {
    AppLanguage.ru: ['Затемнение', 'Осветление', 'Умножение'],
    AppLanguage.en: ['Darken', 'Lighten', 'Multiply'],
    AppLanguage.de: ['Abdunkeln', 'Aufhellen', 'Multiplizieren'],
  };

  for (final entry in cases.entries) {
    testWidgets(
      'blend picker groups, selects and shows the mode (${entry.key.name})',
      (tester) async {
        final [darken, lighten, multiply] = entry.value;
        await tester.pumpWidget(app(entry.key));
        await tester.tap(find.byType(BlendModeButton));
        await tester.pumpAndSettle();
        expect(find.text(darken), findsWidgets);
        expect(find.text(lighten), findsWidgets);

        await tester.tap(find.byKey(const ValueKey('blend-multiply')));
        await tester.pumpAndSettle();
        expect(find.byType(ListTile), findsNothing);
        expect(find.text(multiply), findsOneWidget);
        expect(
          find.byIcon(FluentIcons.dismiss_square_24_regular),
          findsOneWidget,
        );
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.windows,
      }),
    );
  }

  testWidgets('desktop menu closes on Esc without changing the mode', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(AppLanguage.en));
    await tester.tap(find.byType(BlendModeButton));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);
    expect(find.text('Normal'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}

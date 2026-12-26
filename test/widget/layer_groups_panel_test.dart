import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/fluent_icons.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/layer_mask.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/theme.dart';
import 'package:sketch/src/ui/drawing_page.dart';
import 'package:sketch/src/ui/panels/layers_panel.dart';
import 'package:sketch/src/ui/panels/mask_controls.dart';

SketchLayer _layer(
  String id, {
  String? parent,
  bool group = false,
  bool clipped = false,
  bool locked = false,
  LayerMask? mask,
}) => SketchLayer(
  id: id,
  name: id,
  visible: true,
  locked: locked,
  opacity: 1,
  strokes: const [],
  parentId: parent,
  isGroup: group,
  clipped: clipped,
  mask: mask,
);

SketchDocument _document(List<SketchLayer> layers, {String? active}) =>
    SketchDocument.blank(
      name: 'D',
      width: 200,
      height: 200,
    ).copyWith(layers: layers, activeLayerId: active ?? layers.first.id);

/// `a (g: b c) d`, bottom to top.
List<SketchLayer> _tree() => [
  _layer('a'),
  _layer('b', parent: 'g'),
  _layer('c', parent: 'g'),
  _layer('g', group: true),
  _layer('d'),
];

String _show(DrawingController controller) => controller.document.layers
    .map((l) => l.parentId == null ? l.id : '${l.id}/${l.parentId}')
    .join(' ');

Future<DrawingController> _openPanel(
  WidgetTester tester,
  List<SketchLayer> layers, {
  String? active,
  Size size = const Size(330, 720),
  AppTheme theme = AppTheme.light,
  AppLanguage language = AppLanguage.en,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final controller = DrawingController(
    document: _document(layers, active: active),
  );
  addTearDown(controller.dispose);
  final settings = AppSettings()..language = language;
  await tester.pumpWidget(
    AppScope(
      settings: settings,
      child: MaterialApp(
        theme: buildSketchTheme(
          theme,
          AppFont.raleway,
          AppWeight.regular,
          AppAccent.blue,
        ),
        home: Scaffold(body: LayersPanelBody(controller: controller)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

Finder _rowOf(String name) =>
    find.ancestor(of: find.text(name), matching: find.byType(InkWell)).first;

Finder _inRow(String name, Finder what) =>
    find.descendant(of: _rowOf(name), matching: what);

Future<void> _menu(WidgetTester tester, String row, String item) async {
  await tester.tap(_inRow(row, find.byTooltip('More')));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text(item).last);
  await tester.tap(find.text(item).last);
  await tester.pumpAndSettle();
}

/// Drags [name] to [part] of the height of the row [target].
Future<TestGesture> _drag(
  WidgetTester tester,
  String name,
  String target,
  double part, {
  PointerDeviceKind kind = PointerDeviceKind.touch,
}) async {
  final handle = _inRow(name, find.byIcon(FluentIcons.arrow_sort_24_regular));
  final gesture = await tester.startGesture(
    tester.getCenter(handle),
    kind: kind,
  );
  await gesture.moveBy(const Offset(0, -20));
  await tester.pump();
  final row = tester.getRect(_rowOf(target));
  await gesture.moveTo(Offset(row.left + 40, row.top + row.height * part));
  await tester.pump();
  return gesture;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // The panel of a desktop window, phones and a phone held sideways, with
  // rows that have everything a row can have.
  for (final theme in AppTheme.values) {
    for (final size in const [Size(330, 720), Size(360, 600), Size(568, 300)]) {
      testWidgets('${theme.name} ${size.width}x${size.height} has room', (
        tester,
      ) async {
        final controller = await _openPanel(
          tester,
          [
            _layer(
              'leaf',
              parent: 'g8',
              clipped: true,
              locked: true,
              mask: LayerMask.hideAll,
            ),
            for (var i = 8; i > 0; i--)
              _layer(
                'g$i',
                parent: i > 1 ? 'g${i - 1}' : null,
                group: true,
                clipped: true,
                mask: LayerMask.revealAll,
              ),
          ],
          active: 'g8',
          size: size,
          theme: theme,
          language: AppLanguage.de,
        );
        expect(tester.takeException(), isNull);
        controller.setEditingMask(true);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.drag(find.byType(ListView), const Offset(0, -900));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('leaf'), findsOneWidget);
      });
    }
  }

  testWidgets('members are indented and hidden by the arrow', (tester) async {
    final controller = await _openPanel(tester, _tree());
    expect(
      tester.getTopLeft(find.text('b')).dx,
      greaterThan(tester.getTopLeft(find.text('a')).dx),
    );
    await tester.tap(find.byTooltip('Collapse group'));
    await tester.pumpAndSettle();
    expect(find.text('b'), findsNothing);
    expect(controller.document.layerById('g')!.collapsed, isTrue);
    await tester.tap(find.byTooltip('Expand group'));
    await tester.pumpAndSettle();
    expect(find.text('b'), findsOneWidget);
  });

  testWidgets('layers picked by holding are grouped', (tester) async {
    final controller = await _openPanel(tester, [
      _layer('a'),
      _layer('b'),
      _layer('c'),
    ]);
    await tester.longPress(find.text('b'));
    await tester.pumpAndSettle();
    expect(find.text('Selected: 2'), findsOneWidget);
    await tester.tap(find.text('c'));
    await tester.pumpAndSettle();
    expect(find.text('Selected: 3'), findsOneWidget);
    await tester.tap(find.text('c'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Group layers'));
    await tester.pumpAndSettle();

    final layers = controller.document.layers;
    expect(layers.where((l) => l.parentId != null).map((l) => l.id), [
      'a',
      'b',
    ]);
    expect(layers.last.id, 'c');
    expect(find.text('Selected: 2'), findsNothing);
    controller.undo();
    expect(_show(controller), 'a b c');
  });

  testWidgets('a new group starts empty', (tester) async {
    final controller = await _openPanel(tester, [_layer('a')]);
    await tester.tap(find.byTooltip('New group'));
    await tester.pumpAndSettle();
    expect(controller.document.layers.map((l) => l.isGroup), [false, true]);
    expect(find.byIcon(FluentIcons.folder_open_24_regular), findsOneWidget);
  });

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('rows are dragged with ${kind.name}', (tester) async {
      final controller = await _openPanel(tester, _tree());

      var gesture = await _drag(tester, 'a', 'g', 0.5, kind: kind);
      expect(_show(controller), 'a b/g c/g g d');
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_show(controller), 'b/g c/g a/g g d');

      gesture = await _drag(tester, 'b', 'd', 0.1, kind: kind);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_show(controller), 'c/g a/g g d b');

      gesture = await _drag(tester, 'd', 'a', 0.9, kind: kind);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_show(controller), 'c/g d/g a/g g b');

      // A group does not go into itself.
      gesture = await _drag(tester, 'g', 'd', 0.5, kind: kind);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_show(controller), 'c/g d/g a/g g b');

      // Below an open group that is the lowest entry.
      gesture = await _drag(tester, 'b', 'c', 1.4, kind: kind);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_show(controller), 'b c/g d/g a/g g');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('dragging scrolls a long list', (tester) async {
    final controller = await _openPanel(tester, [
      for (var i = 0; i < 40; i++) _layer('l$i'),
    ]);
    final list = tester.getRect(find.byType(ListView));
    final gesture = await _drag(tester, 'l39', 'l38', 0.8);
    await gesture.moveTo(Offset(list.center.dx, list.bottom - 6));
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(Offset(0, i.isEven ? 0.5 : -0.5));
    }
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(position.pixels, greaterThan(200));
    // Away from the edge the list comes to rest and takes the row.
    await gesture.moveTo(list.center);
    await tester.pumpAndSettle();
    await gesture.moveBy(const Offset(0, 2));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(controller.document.layers.last.id, 'l38');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the pictures say what is painted on', (tester) async {
    final controller = await _openPanel(tester, [
      _layer('a', mask: LayerMask.revealAll),
      _layer('b'),
    ], active: 'b');
    await tester.tap(_inRow('a', find.byTooltip('Paint on the mask')));
    await tester.pumpAndSettle();
    expect(controller.document.activeLayerId, 'a');
    expect(controller.editingMask, isTrue);
    expect(find.byType(MaskShades), findsOneWidget);
    await tester.tap(_inRow('a', find.byTooltip('Paint on the layer')));
    await tester.pumpAndSettle();
    expect(controller.editingMask, isFalse);
    expect(find.byType(MaskShades), findsNothing);
  });

  testWidgets('masks are added and changed from the panel', (tester) async {
    final controller = await _openPanel(tester, [_layer('a')]);
    LayerMask? mask() => controller.document.layers.single.mask;

    await tester.ensureVisible(find.text('Add mask'));
    await tester.tap(find.text('Add mask'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('From selection'));
    await tester.pumpAndSettle();
    expect(mask(), isNull);
    expect(find.byType(SnackBar), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.byType(LayersPanelBody)))
        .clearSnackBars();
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Add mask'));
    await tester.tap(find.text('Add mask'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hide all'));
    await tester.pumpAndSettle();
    expect(mask()!.idleValue, 0);

    Future<void> choose(String item) async {
      final menu = find.byTooltip('Mask');
      await tester.ensureVisible(menu);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(item));
      await tester.pumpAndSettle();
    }

    await choose('Invert mask');
    expect(mask()!.idleValue, 255);
    await choose('Disable mask');
    expect(mask()!.enabled, isFalse);
    await choose('Delete mask');
    expect(mask(), isNull);
  });

  testWidgets('the menu moves, clips and ungroups', (tester) async {
    final controller = await _openPanel(tester, _tree());
    await _menu(tester, 'a', 'Move to group…');
    await tester.tap(find.widgetWithText(ListTile, 'g'));
    await tester.pumpAndSettle();
    expect(_show(controller), 'b/g c/g a/g g d');

    await _menu(tester, 'c', 'Move out of group');
    expect(_show(controller), 'b/g a/g g c d');

    await _menu(tester, 'b', 'Clip to the layer below');
    expect(controller.document.layerById('b')!.clipped, isFalse);
    expect(find.byType(SnackBar), findsOneWidget);
    await _menu(tester, 'c', 'Clip to the layer below');
    expect(controller.document.layerById('c')!.clipped, isTrue);

    await _menu(tester, 'g', 'Ungroup');
    expect(_show(controller), 'b a c d');
  });

  testWidgets('deleting a group asks about its layers', (tester) async {
    final controller = await _openPanel(tester, _tree());
    await _menu(tester, 'g', 'Delete layer');
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(_show(controller), 'a b/g c/g g d');

    await _menu(tester, 'g', 'Delete layer');
    await tester.tap(find.widgetWithText(TextButton, 'Ungroup'));
    await tester.pumpAndSettle();
    expect(_show(controller), 'a b c d');
    controller.undo();
    await tester.pumpAndSettle();

    await _menu(tester, 'g', 'Delete layer');
    await tester.tap(find.text('Delete with layers'));
    await tester.pumpAndSettle();
    expect(_show(controller), 'a d');
  });

  testWidgets('every menu item has an icon', (tester) async {
    await _openPanel(tester, _tree(), active: 'g');
    for (final row in ['g', 'b']) {
      await tester.tap(_inRow(row, find.byTooltip('More')));
      await tester.pumpAndSettle();
      final items = find.byWidgetPredicate((w) => w is PopupMenuItem);
      expect(items, findsAtLeastNWidgets(10));
      for (final item in items.evaluate()) {
        expect(
          find.descendant(
            of: find.byWidget(item.widget),
            matching: find.byType(Icon),
          ),
          findsOneWidget,
        );
      }
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
    }
  });

  for (final size in const [Size(1200, 800), Size(360, 740)]) {
    testWidgets('the canvas of ${size.width} tells that a mask is painted', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        AppScope(
          settings: AppSettings()..language = AppLanguage.en,
          child: MaterialApp(
            home: DrawingPage(
              project: _document([_layer('a', mask: LayerMask.revealAll)]),
              onChanged: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MaskShades), findsNothing);
      final button = find.byTooltip('Layers');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Paint on the mask').first);
      await tester.pumpAndSettle();
      // On a phone the open sheet has the shades too.
      final bar = find.byType(MaskBar);
      expect(
        find.descendant(
          of: bar,
          matching: find.text(
            size.width > 600 ? 'Painting on the mask' : 'Mask',
          ),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .getRect(
              find.descendant(
                of: bar,
                matching: find.byIcon(FluentIcons.checkmark_24_regular),
              ),
            )
            .right,
        lessThan(tester.getRect(bar).right),
      );
      expect(tester.takeException(), isNull);
    });
  }
}

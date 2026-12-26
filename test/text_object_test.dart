import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/editor/canvas_ops.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/selection.dart';
import 'package:sketch/src/export/document_exporter.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/text_item.dart';
import 'package:sketch/src/storage/project_store.dart';
import 'package:sketch/src/sync/project_codec.dart';
import 'package:sketch/src/ui/drawing_page.dart';
import 'package:sketch/fluent_icons.dart';

const _look = TextLook(
  font: TextFont.lora,
  size: 80,
  color: Color(0xFFCC0000),
  bold: true,
  italic: true,
  align: TextAlign.center,
  lineHeight: 1.5,
  letterSpacing: 2,
);

SketchDocument _blank() =>
    SketchDocument.blank(name: 'T', width: 800, height: 600);

TextItem _item([String text = 'Привет\nHello']) =>
    TextItem.at(const Offset(400, 200), text: text, look: _look);

SketchDocument _with(TextItem item) {
  final doc = _blank();
  return doc.withLayer(doc.layers.single.copyWith(strokes: [item]));
}

TextItem _only(SketchDocument doc) =>
    doc.layers.single.strokes.single as TextItem;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('text survives saving and old formats still load', () {
    final item = _item().copyWith(rotation: 0.4, scaleX: -2, atop: true);
    final json = jsonDecode(_with(item).toJsonString()) as Map<String, dynamic>;
    final read = _only(SketchDocument.fromJson(json));
    expect(read.toJson(), item.toJson());
    expect(read.look, item.look);

    for (var version = 1; version <= 5; version++) {
      final old = _blank().toJson()..['version'] = version;
      expect(SketchDocument.fromJson(old).layers, hasLength(1));
    }
    expect(
      () => SketchDocument.fromJson(_blank().toJson()..['version'] = 7),
      throwsFormatException,
    );
  });

  test('only projects with text get version 5', () {
    final plain = _blank();
    final locked = plain.withLayer(
      plain.layers.single.copyWith(alphaLock: true),
    );
    expect(plain.toJson()['version'], 3);
    expect(locked.toJson()['version'], 4);
    expect(_with(_item()).toJson()['version'], 5);
  });

  test('transforms change parameters, never the font size', () {
    final item = _item();
    final moved = transformItem(
      item,
      const BoxTransform(
        offset: Offset(10, 20),
        rotation: math.pi / 2,
        scaleX: 3,
        scaleY: 3,
      ),
      item.center,
    ) as TextItem;
    expect((moved.center - item.center - const Offset(10, 20)).distance, 0);
    expect(moved.rotation, closeTo(math.pi / 2, 1e-9));
    expect(moved.scaleX, closeTo(3, 1e-9));
    expect(moved.look.size, item.look.size);
    expect(itemBox(moved).width, closeTo(itemBox(item).height * 3, 1e-6));

    final turned = rotateCanvas(_with(item), CanvasTurn.right);
    expect(_only(turned).rotation, closeTo(math.pi / 2, 1e-9));
  });

  test('editing keeps the aligned side and the top in place', () {
    for (final align in [TextAlign.left, TextAlign.center, TextAlign.right]) {
      final item = TextItem.at(
        const Offset(300, 100),
        text: 'ab',
        look: _look.copyWith(align: align),
      );
      final next = item.edited('a much longer line\nand another', item.look);
      double side(Rect box) => switch (align) {
        TextAlign.left => box.left,
        TextAlign.right => box.right,
        _ => box.center.dx,
      };
      expect(side(itemBox(next)), closeTo(side(itemBox(item)), 1e-6));
      expect(itemBox(next).top, closeTo(itemBox(item).top, 1e-6));
    }
  });

  test('add, edit and delete are one undo step each', () {
    final controller = DrawingController(document: _blank());
    addTearDown(controller.dispose);
    final layerId = controller.activeLayer!.id;

    expect(controller.addText(_item()), isTrue);
    final added = _only(controller.document);
    expect(controller.textAt(added.center)?.item, same(added));

    final edited = added.edited('Другой', added.look);
    expect(controller.replaceText(layerId, added, edited), isTrue);
    expect(controller.replaceText(layerId, added, edited), isFalse);
    expect(controller.replaceText(layerId, edited, null), isTrue);
    expect(controller.document.totalStrokes, 0);

    controller.undo();
    expect(_only(controller.document).text, 'Другой');
    controller.undo();
    expect(_only(controller.document).text, added.text);
    controller.undo();
    expect(controller.document.totalStrokes, 0);
    expect(controller.canUndo, isFalse);
    controller.redo();
    expect(_only(controller.document).text, added.text);
  });

  test('eraser, alpha lock and merge treat text like other content', () async {
    final controller = DrawingController(document: _blank());
    addTearDown(controller.dispose);
    controller.toggleAlphaLock(controller.activeLayer!.id);
    controller.addText(_item());
    final text = _only(controller.document);
    expect(text.atop, isTrue);

    final eraser = (DrawingController(document: _blank())
      ..setViewSize(const Size(800, 600))
      ..beginStroke(text.center)
      ..endStroke(documentPoint: text.center + const Offset(20, 0)));
    addTearDown(eraser.dispose);
    final line = eraser.document.layers.single.strokes.single;
    expect(eraserTouches(line, text), isTrue);

    controller.addLayer();
    controller.addText(_item('Second'));
    await controller.mergeDown(controller.activeLayer!.id);
    expect(
      controller.document.layers.single.strokes.whereType<TextItem>(),
      hasLength(2),
    );

    controller.addLayer();
    controller.addText(_item('Third'));
    controller.setLayerBlendMode(
      controller.activeLayer!.id,
      LayerBlendMode.multiply,
    );
    await controller.mergeDown(controller.activeLayer!.id);
    expect(
      controller.document.layers.single.strokes.whereType<TextItem>(),
      isEmpty,
    );
  });

  test('characters outside the bundled fonts are recognised', () {
    for (final rune in 'AzÄßẞÉñАяЁё№«»—…€\n'.runes) {
      expect(isSupportedRune(rune), isTrue, reason: String.fromCharCode(rune));
    }
    expect(isSupportedRune(0x1F600), isFalse);
    expect(isSupportedRune(0x4E2D), isFalse);
  });

  test('exports contain the text', () async {
    final doc = _with(_item());
    final codec = await ui.instantiateImageCodec(
      await DocumentExporter.encodePng(doc),
    );
    final image = (await codec.getNextFrame()).image;
    final bytes = (await image.toByteData())!;
    final center = _only(doc).bounds;
    var red = 0;
    for (var y = center.top.ceil(); y < center.bottom.floor(); y++) {
      for (var x = center.left.ceil(); x < center.right.floor(); x++) {
        if (x < 0 || y < 0 || x >= 800 || y >= 600) continue;
        if (bytes.getUint8((y * 800 + x) * 4 + 1) < 0x80) red++;
      }
    }
    image.dispose();
    expect(red, greaterThan(100));

    final project = utf8.decode(await DocumentExporter.encodeProject(doc));
    expect(project, contains('"version": 5'));
    expect(project, contains('Привет'));
  });

  test('the cloud file carries the version older builds refuse', () async {
    final bytes = await ProjectCodec.encode(_with(_item()));
    final json = jsonDecode(utf8.decode(GZipDecoder().decodeBytes(bytes)));
    expect((json as Map)['version'], 5);
    expect(_only(await ProjectCodec.decode(bytes)).text, 'Привет\nHello');
  });

  test('text projects live in .sketch5 and keep the older file', () async {
    final dir = await Directory.systemTemp.createTemp('sketch_text_');
    addTearDown(() => dir.delete(recursive: true));
    final store = ProjectStore(directory: dir);
    final plain = _blank();
    File file(String suffix) => File('${dir.path}/${plain.id}.$suffix');
    SketchDocument stamped(SketchDocument doc, int minute) =>
        doc.copyWith(updatedAt: DateTime(2026, 1, 1, 0, minute));

    await store.save(stamped(plain, 0));
    final locked = plain.withLayer(
      plain.layers.single.copyWith(alphaLock: true),
    );
    await store.save(stamped(locked, 1));
    final text = locked.withLayer(
      locked.layers.single.copyWith(strokes: [_item()]),
    );
    await store.save(stamped(text, 2));

    expect(file('sketch5').existsSync(), isTrue);
    expect(file('sketch4').existsSync(), isFalse);
    expect(file('sketch').existsSync(), isFalse);
    expect(file('sketch4.v4backup').existsSync(), isTrue);
    expect(file('sketch.v3backup').existsSync(), isTrue);
    expect(_only((await store.loadOne(plain.id))!).text, 'Привет\nHello');

    await store.save(stamped(plain, 3));
    expect(file('sketch').existsSync(), isTrue);
    expect(file('sketch5').existsSync(), isFalse);

    await store.delete(plain.id);
    expect(dir.listSync(), isEmpty);
  });

  testWidgets('tap, type, done adds a text; tapping it edits it', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    SketchDocument? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: DrawingPage(
          project: _blank(),
          onChanged: (document) async => saved = document,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(FluentIcons.text_t_24_regular));
    await tester.pump();
    await tester.tapAt(const Offset(600, 400));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Тест 😀');
    await tester.pump();
    await tester.tap(find.byType(FilledButton).first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tapAt(const Offset(610, 400));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Тест ',
    );
    await tester.enterText(find.byType(TextField), 'Новый');
    await tester.pump();
    await tester.tap(find.byType(FilledButton).first);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(_only(saved!).text, 'Новый');
  });
}

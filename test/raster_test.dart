import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/flood_fill.dart';
import 'package:sketch/src/editor/shape_geometry.dart';
import 'package:sketch/src/export/document_exporter.dart';
import 'package:sketch/src/import/image_import.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/rendering/document_renderer.dart';
import 'package:sketch/src/storage/project_store.dart';
import 'package:sketch/src/sync/project_codec.dart';

const _red = Color(0xFFFF0000);
const _ink = Color(0xFF1C1C1E);

/// White-less test sheet: a transparent buffer with a black box outline whose
/// top side has a hole of [hole] pixels.
Uint8List _box(int size, {int hole = 0}) {
  final pixels = Uint8List(size * size * 4);
  void ink(int x, int y) => pixels[(y * size + x) * 4 + 3] = 255;
  for (var i = 10; i <= 30; i++) {
    if (i < 20 || i >= 20 + hole) ink(i, 10);
    ink(i, 30);
    ink(10, i);
    ink(30, i);
  }
  return pixels;
}

FloodFillRequest _request(
  Uint8List pixels, {
  int gap = 0,
  int tolerance = 30,
}) => FloodFillRequest(
  pixels: pixels,
  width: 40,
  height: 40,
  seedX: 20,
  seedY: 20,
  tolerance: tolerance,
  gap: gap,
  behind: true,
);

Uint8List _png(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  img.fill(image, color: img.ColorRgba8(0, 128, 255, 255));
  return img.encodePng(image);
}

/// A drawing with a black outlined square on its only layer.
DrawingController _squareController() {
  final controller = DrawingController(
    document: SketchDocument.blank(name: 'raster', width: 300, height: 200),
  )..setShapeKind(ShapeKind.rectangle);
  controller.beginStroke(const Offset(50, 50));
  controller.endStroke(documentPoint: const Offset(150, 150));
  controller.setTool(EditorTool.ink);
  controller.setColor(_red);
  return controller;
}

Future<Color> _pixel(SketchDocument document, Offset at) async =>
    (await DocumentRenderer.samplePixel(document, at))!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('flood fill', () {
    test('stays inside a closed outline and reaches under its edge', () {
      final mask = floodFill(_request(_box(40)))!;
      // Interior 11..29 plus the 1px line under which the fill extends.
      expect((mask.left, mask.top, mask.width, mask.height), (10, 10, 21, 21));
      expect(mask.alpha.every((a) => a == 255), isTrue);
    });

    test('leaks through a gap unless gap closing is on', () {
      expect(floodFill(_request(_box(40, hole: 4)))!.width, 40);
      final closed = floodFill(_request(_box(40, hole: 4), gap: 3))!;
      expect(closed.width, lessThan(26));
      expect(closed.height, lessThan(26));
    });

    test('tolerance decides whether a faint mark is a boundary', () {
      final pixels = _box(40);
      for (var y = 11; y < 30; y++) {
        pixels[(y * 40 + 25) * 4 + 3] = 40;
      }
      expect(floodFill(_request(pixels, tolerance: 60))!.width, 21);
      expect(floodFill(_request(pixels, tolerance: 10))!.width, lessThan(19));
    });
  });

  group('bucket fill', () {
    test('fills under the outline, is one undo step, and recolours', () async {
      final controller = _squareController();
      expect(
        await controller.bucketFill(const Offset(100, 100)),
        RasterResult.success,
      );
      var doc = controller.document;
      final fill = doc.rasterItems.single;
      expect(fill.behind, isTrue);
      expect(doc.layers.single.needsIsolation, isTrue);
      expect(await _pixel(doc, const Offset(100, 100)), _red);
      expect(await _pixel(doc, const Offset(50, 100)), _ink);
      // Anti-aliased edge: half outline, half fill, no white showing through.
      final fringe = await _pixel(doc, const Offset(52, 100));
      expect(fringe.g, lessThanOrEqualTo(_ink.g));
      expect(fringe.r, greaterThan(_ink.r));
      expect(await _pixel(doc, const Offset(20, 20)), const Color(0xFFFFFFFF));

      controller.undo();
      expect(controller.document.hasRaster, isFalse);
      controller.redo();
      expect(controller.document.rasterItems, hasLength(1));

      controller.setColor(const Color(0xFF00FF00));
      await controller.bucketFill(const Offset(100, 100));
      doc = controller.document;
      expect(doc.rasterItems.last.behind, isFalse);
      expect(
        await _pixel(doc, const Offset(100, 100)),
        const Color(0xFF00FF00),
      );
      controller.dispose();
    });

    test(
      'boundaries on another layer are respected only when sampled',
      () async {
        for (final sampleAll in [true, false]) {
          final controller = _squareController()
            ..addLayer()
            ..setFillSettings(FillSettings(sampleAll: sampleAll));
          await controller.bucketFill(const Offset(100, 100));
          final width = controller.document.rasterItems.single.width;
          expect(width, sampleAll ? lessThan(110) : 300);
          controller.dispose();
        }
      },
    );
  });

  group('import', () {
    test('keeps a fitting image byte for byte apart from metadata', () {
      final photo = img.Image(width: 40, height: 20);
      img.fill(photo, color: img.ColorRgb8(10, 200, 30));
      photo.exif.imageIfd.orientation = 6;
      photo.exif.imageIfd['Artist'] = 'secret-location';
      final jpeg = img.encodeJpg(photo);
      expect(String.fromCharCodes(jpeg), contains('secret-location'));

      final prepared = prepareImage(
        ImageImportRequest(jpeg, maxSide: 4096, maxPixels: 1000000),
      );
      expect(String.fromCharCodes(prepared.bytes), isNot(contains('secret')));
      expect((prepared.width, prepared.height), (40, 20));
      expect((prepared.quarterTurns, prepared.mirrored), (1, false));
      expect(prepared.downscaled, isFalse);
      expect(img.decodeJpg(prepared.bytes)!.width, 40);
    });

    test('downscales to the side and pixel limits', () {
      final side = prepareImage(
        ImageImportRequest(_png(400, 100), maxSide: 200, maxPixels: 1000000),
      );
      expect((side.width, side.height, side.downscaled), (200, 50, true));
      final area = prepareImage(
        ImageImportRequest(_png(400, 400), maxSide: 4096, maxPixels: 10000),
      );
      expect((area.width, area.height), (100, 100));
      expect(
        () => prepareImage(
          ImageImportRequest(
            Uint8List.fromList([1, 2, 3, 4]),
            maxSide: 10,
            maxPixels: 10,
          ),
        ),
        throwsFormatException,
      );
    });

    test('adds a fitted layer that exports and can be undone', () async {
      final controller = DrawingController(
        document: SketchDocument.blank(name: 'i', width: 300, height: 200),
      );
      expect(await controller.insertImage(_png(60, 60)), RasterResult.success);
      final doc = controller.document;
      expect(doc.layers, hasLength(2));
      expect(
        doc.rasterItems.single.bounds,
        const Rect.fromLTWH(50, 0, 200, 200),
      );

      final exported = img.decodePng(await DocumentExporter.encodePng(doc))!;
      expect(exported.getPixel(150, 100).b, 255);
      expect(exported.getPixel(150, 100).r, 0);
      expect(exported.getPixel(10, 100).r, 255);

      controller.undo();
      expect(controller.document.layers, hasLength(1));
      controller.dispose();
    });
  });

  group('format and storage', () {
    Future<SketchDocument> filled() async {
      final controller = _squareController();
      await controller.bucketFill(const Offset(100, 100));
      final doc = controller.document;
      controller.dispose();
      return doc;
    }

    test('v4 only when there are images; older versions still load', () async {
      final doc = await filled();
      expect(doc.toJson()['version'], 4);
      final blank = SketchDocument.blank(name: 'v');
      expect(blank.toJson()['version'], 3);
      for (var version = 1; version <= 3; version++) {
        final old = blank.toJson()..['version'] = version;
        expect(SketchDocument.fromJson(old).layers, hasLength(1));
      }

      final file = await DocumentExporter.encodeProject(doc);
      final back = SketchDocument.fromJson(
        jsonDecode(utf8.decode(file)) as Map<String, dynamic>,
      );
      final item = back.rasterItems.single;
      expect(item.behind, isTrue);
      expect(item.bounds, doc.rasterItems.single.bounds);
      expect(
        await item.asset.read(),
        await doc.rasterItems.single.asset.read(),
      );
    });

    test(
      'files are separate, v3 is set aside and orphans are removed',
      () async {
        final dir = await Directory.systemTemp.createTemp('sketch_raster_');
        addTearDown(() => dir.delete(recursive: true));
        final store = ProjectStore(directory: dir);
        final doc = await filled();
        final vector = doc.withLayer(
          doc.layers.single.copyWith(
            strokes: doc.layers.single.strokes.take(1).toList(),
          ),
        );
        File file(String suffix) => File('${dir.path}/${doc.id}.$suffix');
        final asset = File(
          '${dir.path}/${doc.id}.assets/${doc.rasterAssets.keys.single}',
        );

        await store.save(vector);
        await store.save(doc);
        expect(file('sketch4').existsSync(), isTrue);
        expect(file('sketch').existsSync(), isFalse);
        expect(file('sketch.v3backup').existsSync(), isTrue);
        expect(asset.existsSync(), isTrue);
        expect(
          await file('sketch4').readAsString(),
          isNot(contains('"assets"')),
        );

        final loaded = (await ProjectStore(directory: dir).load()).single;
        expect(await loaded.rasterItems.single.asset.read(), isNotNull);

        // The fill is gone from every saved version: opening removes its image.
        await store.save(vector);
        await store.collectGarbage(vector);
        expect(asset.existsSync(), isFalse);
        expect(file('sketch4').existsSync(), isFalse);

        await store.delete(doc.id);
        expect(dir.listSync(), isEmpty);
      },
    );

    test('sizes', () async {
      final doc = await filled();
      final png = (await doc.rasterAssets.values.single.read())!;
      final synced = await ProjectCodec.encode(doc);
      final portable = await DocumentExporter.encodeProject(doc);
      // ignore: avoid_print
      print(
        'SIZES fill png ${png.length} B, synced project ${synced.length} B, '
        'exported .sketch ${portable.length} B',
      );
      expect(synced.length, lessThan(2048));
      expect(
        utf8.decode(GZipDecoder().decodeBytes(synced)),
        isNot(contains('"assets"')),
      );
    });
  });
}

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../models/boxed_item.dart';
import '../models/document.dart';
import '../models/ids.dart';
import '../models/layer.dart';
import '../models/layer_tree.dart';
import '../models/raster.dart';
import '../models/stroke.dart';
import '../models/text_item.dart';
import '../rendering/document_renderer.dart';
import '../rendering/stroke_renderer.dart';
import 'drawing_controller.dart';
import 'selection.dart';

enum SelectionShape { rectangle, lasso }

enum SelectionMode { replace, add, subtract }

enum PasteResult { success, empty, blocked, overBudget }

/// Runs with this many points are drawn as an image while being dragged.
const int _rasterPreviewPoints = 8000;
const int _maxPreviewPixels = 16000000;

class _LayerSelection {
  _LayerSelection(this.source, this.items);

  /// The stroke list the items belong to; any edit replaces it.
  final List<Stroke> source;
  final Set<Stroke> items;
}

/// Selected items of the open drawing and the transform pending on them. Never
/// saved: the document only changes when an operation is applied, each as one
/// undo step.
class SelectionController extends ChangeNotifier {
  SelectionController(this.editor) {
    editor.addListener(_onEditorChanged);
    editor.commitPreview = apply;
    editor.selectedRegion = () => hasSelection ? _region ?? corners : null;
  }

  final DrawingController editor;

  /// Survives closing a project, so items can be pasted into another one.
  /// One list per source layer.
  static List<List<Stroke>>? _clipboard;

  @visibleForTesting
  static void clearClipboard() => _clipboard = null;

  SelectionShape _shape = SelectionShape.rectangle;
  SelectionMode _mode = SelectionMode.replace;
  bool _allLayers = false;
  bool _proportional =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  final Map<String, _LayerSelection> _selected = {};
  String? _activeLayerId;
  ui.Rect _box = ui.Rect.zero;
  BoxTransform _transform = BoxTransform.identity;
  Map<String, List<LayerRun>>? _plan;
  final Map<LayerRun, (ui.Picture?, ui.Image?, ui.Rect)> _previews = {};
  ui.Path? _outline;

  /// The area that was drawn to make this selection.
  List<ui.Offset>? _region;
  bool _applying = false;
  bool _disposed = false;

  SelectionShape get shape => _shape;
  SelectionMode get mode => _mode;
  bool get allLayers => _allLayers;
  bool get hasSelection => _selected.isNotEmpty;
  bool get hasClipboard => _clipboard != null;

  /// A transform is previewed but not applied.
  bool get isPending => !_transform.isIdentity;

  BoxTransform get transform => _transform;

  /// The selection box before the pending transform.
  ui.Rect get box => _box;

  /// The box as it looks now, clockwise from top left.
  List<ui.Offset> get corners => [
    for (final corner in [
      _box.topLeft,
      _box.topRight,
      _box.bottomRight,
      _box.bottomLeft,
    ])
      _transform.apply(corner, _box.center),
  ];

  Iterable<Stroke> get selectedItems =>
      _selected.values.expand((layer) => layer.items);

  /// Turned images can only be scaled evenly without resampling.
  bool get requiresProportional => !selectedItems.every(allowsFreeScale);

  bool get proportional => _proportional || requiresProportional;

  void setShape(SelectionShape value) {
    _shape = value;
    notifyListeners();
  }

  void setMode(SelectionMode value) {
    apply();
    _mode = value;
    notifyListeners();
  }

  void setAllLayers(bool value) {
    apply();
    _allLayers = value;
    if (!value) {
      _selected.removeWhere((id, _) => id != editor.document.activeLayerId);
      _refresh();
    }
    notifyListeners();
  }

  void setProportional(bool value) {
    _proportional = value;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Selecting
  // ---------------------------------------------------------------------------

  List<SketchLayer> get _selectable {
    final document = editor.document;
    return [
      for (final layer in document.layers)
        if (document.isShown(layer) &&
            !document.isLocked(layer) &&
            (_allLayers || layer.id == document.activeLayerId))
          layer,
    ];
  }

  /// Selects what the closed [polygon] touches.
  void selectRegion(List<ui.Offset> polygon, {SelectionMode? mode}) {
    if (polygon.length < 3) return;
    apply();
    final bounds = boundsOfPoints(polygon);
    _combine({
      for (final layer in _selectable)
        layer.id: {
          for (final item in layer.strokes)
            if (!item.isEraser && itemIntersects(item, polygon, bounds)) item,
        },
    }, mode ?? _mode);
    if ((mode ?? _mode) == SelectionMode.replace) _region = [...polygon];
  }

  /// Selects the topmost item at [point], or deselects on empty space.
  void selectAt(ui.Offset point, double reach, {SelectionMode? mode}) {
    apply();
    for (final layer in _selectable.reversed) {
      final item = itemAt(layer.strokes, point, reach);
      if (item != null) {
        _combine({
          layer.id: {item},
        }, mode ?? _mode);
        return;
      }
    }
    _combine(const {}, mode ?? _mode);
  }

  /// Selects exactly [item] of the layer [layerId].
  void selectItem(String layerId, Stroke item) {
    apply();
    _combine({
      layerId: {item},
    }, SelectionMode.replace);
  }

  void selectAll() {
    apply();
    _combine({
      for (final layer in _selectable)
        layer.id: {
          for (final item in layer.strokes)
            if (!item.isEraser) item,
        },
    }, SelectionMode.replace);
  }

  void invert() {
    apply();
    _combine({
      for (final layer in _selectable)
        layer.id: {
          for (final item in layer.strokes)
            if (!item.isEraser &&
                !(_selected[layer.id]?.items.contains(item) ?? false))
              item,
        },
    }, SelectionMode.replace);
  }

  void deselect() {
    apply();
    _clear();
  }

  void _combine(Map<String, Set<Stroke>> found, SelectionMode mode) {
    apply();
    final document = editor.document;
    if (mode == SelectionMode.replace) _selected.clear();
    for (final entry in found.entries) {
      final layer = document.layerById(entry.key);
      if (layer == null || entry.value.isEmpty) continue;
      final current = _selected[entry.key]?.items ?? (Set<Stroke>.identity());
      if (mode == SelectionMode.subtract) {
        current.removeAll(entry.value);
      } else {
        current.addAll(entry.value);
      }
      if (current.isEmpty) {
        _selected.remove(entry.key);
      } else {
        _selected[entry.key] = _LayerSelection(layer.strokes, current);
      }
    }
    _activeLayerId = document.activeLayerId;
    _refresh();
    notifyListeners();
  }

  /// Recomputes what depends on the set of selected items.
  void _refresh() {
    _dropPreviews();
    _transform = BoxTransform.identity;
    _outline = null;
    _region = null;
    ui.Rect? box;
    for (final item in selectedItems) {
      final rect = itemBox(item);
      box = box?.expandToInclude(rect) ?? rect;
    }
    _box = box ?? ui.Rect.zero;
  }

  void _clear() {
    _selected.clear();
    _refresh();
    notifyListeners();
  }

  /// Centre lines and image frames of the selected items, untransformed.
  ui.Path get outline {
    final cached = _outline;
    if (cached != null) return cached;
    final path = ui.Path();
    for (final item in selectedItems) {
      if (item is BoxedItem) {
        path.addPolygon(rasterCorners(item), true);
      } else if (item.points.length == 1) {
        path.addOval(
          ui.Rect.fromCircle(
            center: item.points.first.position,
            radius: item.size / 2,
          ),
        );
      } else if (item.points.isNotEmpty) {
        path.addPolygon([for (final p in item.points) p.position], false);
      }
    }
    return _outline = path;
  }

  // ---------------------------------------------------------------------------
  // Transforming
  // ---------------------------------------------------------------------------

  Map<String, List<LayerRun>> get _runs => _plan ??= {
    for (final entry in _selected.entries)
      entry.key: planRuns(entry.value.source, entry.value.items),
  };

  void setTransform(BoxTransform value) {
    if (!hasSelection) return;
    _transform = value;
    notifyListeners();
  }

  void flip({required bool horizontal}) {
    setTransform(_transform.flipped(horizontal: horizontal));
  }

  /// Drops the pending transform.
  void cancel() {
    if (!isPending) return;
    _transform = BoxTransform.identity;
    notifyListeners();
  }

  /// Writes the pending transform into the document.
  void apply() {
    if (!isPending || _applying) return;
    final document = editor.document;
    final center = _box.center;
    final transform = _transform;
    final moved = <String, _LayerSelection>{};
    final layers = [
      for (final layer in document.layers)
        if (_selected.containsKey(layer.id))
          () {
            final items = Set<Stroke>.identity();
            final strokes = <Stroke>[];
            for (final run in _runs[layer.id]!) {
              for (final item in run.items) {
                if (!run.selected) {
                  strokes.add(item);
                  continue;
                }
                final next = transformItem(item, transform, center);
                strokes.add(next);
                if (!next.isEraser) items.add(next);
              }
            }
            final next = List<Stroke>.unmodifiable(strokes);
            moved[layer.id] = _LayerSelection(next, items);
            return layer.copyWith(strokes: next);
          }()
        else
          layer,
    ];
    _selected
      ..clear()
      ..addAll(moved);
    _refresh();
    _edit(document.withLayers(layers), 'Transform selection');
    notifyListeners();
  }

  /// Layers that [paintLayer] draws.
  Set<String> get transformedLayers =>
      isPending ? _selected.keys.toSet() : const {};

  /// Draws [layer] with the pending transform. Returns false when the layer is
  /// not affected and should be painted as usual.
  bool paintLayer(ui.Canvas canvas, SketchLayer layer) {
    if (!isPending || !layer.visible || !_selected.containsKey(layer.id)) {
      return false;
    }
    final matrix = _transform.matrix(_box.center);
    canvas.saveLayer(
      editor.document.bounds,
      DocumentRenderer.compositePaint(layer),
    );
    for (final run in _runs[layer.id]!) {
      canvas.save();
      if (run.selected) canvas.transform(matrix);
      final (picture, image, area) = _previews[run] ??= _record(run);
      if (picture != null) {
        canvas.drawPicture(picture);
      } else {
        canvas.drawImageRect(
          image!,
          ui.Rect.fromLTWH(
            0,
            0,
            image.width.toDouble(),
            image.height.toDouble(),
          ),
          area,
          ui.Paint()..filterQuality = ui.FilterQuality.low,
        );
      }
      canvas.restore();
    }
    canvas.restore();
    return true;
  }

  (ui.Picture?, ui.Image?, ui.Rect) _record(LayerRun run) {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    // Flattening would lose how erasers and under-fills blend with other runs.
    final flat = !run.items.any(
      (i) => i.isEraser || i.atop || (i is RasterItem && i.behind),
    );
    var points = 0;
    var area = run.items.first.bounds;
    for (final item in run.items) {
      points += item.points.length;
      area = area.expandToInclude(item.bounds);
    }
    final rasterize =
        flat &&
        // A scaled bitmap would blur the glyphs.
        !run.items.any((i) => i is TextItem) &&
        points >= _rasterPreviewPoints &&
        area.width * area.height <= _maxPreviewPixels;
    if (rasterize) {
      area = ui.Rect.fromLTRB(
        area.left.floorToDouble(),
        area.top.floorToDouble(),
        area.right.ceilToDouble(),
        area.bottom.ceilToDouble(),
      );
      canvas.translate(-area.left, -area.top);
    }
    final viewport = editor.viewport;
    final pixelScale = !DocumentRenderer.usesTriangles(editor.document)
        ? null
        : rasterize
        ? 1.0
        : viewport.scale * editor.devicePixelRatio;
    for (final item in run.items) {
      StrokeRenderer.paint(canvas, item, pixelScale: pixelScale);
    }
    final picture = recorder.endRecording();
    if (!rasterize) return (picture, null, ui.Rect.zero);
    final image = picture.toImageSync(area.width.toInt(), area.height.toInt());
    picture.dispose();
    return (null, image, area);
  }

  void _dropPreviews() {
    for (final (picture, image, _) in _previews.values) {
      picture?.dispose();
      image?.dispose();
    }
    _previews.clear();
    _plan = null;
  }

  // ---------------------------------------------------------------------------
  // Clipboard-like operations
  // ---------------------------------------------------------------------------

  /// What would be copied: selected items with the erasures that go with them,
  /// one list per layer.
  List<List<Stroke>> _groups() {
    return [
      for (final layer in editor.document.layers)
        if (_selected.containsKey(layer.id))
          [
            for (final run in _runs[layer.id]!)
              if (run.selected) ...run.items,
          ],
    ];
  }

  /// Copies into the internal clipboard. Image data is read now so that the
  /// copy does not depend on the project it came from.
  Future<bool> copy() async {
    apply();
    if (!hasSelection) return false;
    final result = <List<Stroke>>[];
    for (final group in _groups()) {
      final items = <Stroke>[];
      for (final item in group) {
        if (item is! RasterItem) {
          items.add(item);
          continue;
        }
        final bytes = await item.asset.read();
        if (bytes == null || _disposed) return false;
        items.add(copyItem(item, asset: RasterAsset.fromBytes(bytes)));
      }
      result.add(items);
    }
    _clipboard = result;
    notifyListeners();
    return true;
  }

  Future<bool> cut() async {
    apply();
    final copied = Set<Stroke>.identity()..addAll(selectedItems);
    if (!await copy()) return false;
    // Never delete something that was not copied.
    if (!selectedItems.every(copied.contains)) return false;
    delete();
    return true;
  }

  void delete() {
    apply();
    if (!hasSelection) return;
    final document = editor.document;
    final layers = [
      for (final layer in document.layers)
        if (_selected.containsKey(layer.id))
          layer.copyWith(
            strokes: List<Stroke>.unmodifiable([
              for (final run in _runs[layer.id]!)
                if (!run.selected) ...run.items,
            ]),
          )
        else
          layer,
    ];
    _selected.clear();
    _refresh();
    _edit(document.withLayers(layers), 'Delete selection');
    notifyListeners();
  }

  PasteResult paste({String layerName = 'Selection'}) {
    final clipboard = _clipboard;
    if (clipboard == null) return PasteResult.empty;
    apply();
    return _insert(clipboard, layerName, 'Paste');
  }

  PasteResult duplicate({String layerName = 'Selection'}) {
    apply();
    if (!hasSelection) return PasteResult.empty;
    return _insert(_groups(), layerName, 'Duplicate selection');
  }

  /// Adds copies of [groups] and selects them. They go on the active layer;
  /// content with erasures or under-fills would affect what is already there,
  /// so it gets layers of its own, as do copies from several layers.
  PasteResult _insert(
    List<List<Stroke>> groups,
    String layerName,
    String label,
  ) {
    final document = editor.document;
    final assets = document.rasterAssets;
    var pixels = document.rasterPixels;
    ui.Rect? source;
    for (final item in groups.expand((g) => g)) {
      if (item is RasterItem && !assets.containsKey(item.asset.hash)) {
        assets[item.asset.hash] = item.asset;
        pixels += item.pixelCount;
      }
      if (item.isEraser) continue;
      source = source?.expandToInclude(itemBox(item)) ?? itemBox(item);
    }
    if (source == null) return PasteResult.empty;
    if (pixels > rasterPixelBudget && pixels > document.rasterPixels) {
      return PasteResult.overBudget;
    }

    // Next to the original when it is on screen, else in the middle of the view.
    final visible = editor.viewport.visibleDocumentRect.intersect(
      document.bounds,
    );
    final view = visible.width > 0 && visible.height > 0
        ? visible
        : document.bounds;
    final step = 24 / editor.viewport.scale;
    final offset = view.overlaps(source)
        ? ui.Offset(step, step)
        : view.center - source.center;
    final move = BoxTransform(offset: offset);

    final copies = [
      for (final group in groups)
        List<Stroke>.unmodifiable([
          for (final item in _visibleAlone(group))
            transformItem(copyItem(item), move, ui.Offset.zero),
        ]),
    ];
    var layers = [...document.layers];
    final active = document.layers[document.activeLayerIndex];
    final inserted = <SketchLayer>[];
    String activeId;
    final isolated = copies.any(
      (c) =>
          c.any((s) => s.isEraser || s.atop || (s is RasterItem && s.behind)),
    );
    if (copies.length == 1 && !isolated && !active.isGroup) {
      if (!document.isShown(active) || document.isLocked(active)) {
        return PasteResult.blocked;
      }
      final next = active.copyWith(
        strokes: List<Stroke>.unmodifiable([
          ...active.strokes,
          ...copies.first,
        ]),
      );
      layers[document.activeLayerIndex] = next;
      inserted.add(next);
      activeId = next.id;
    } else {
      final names = layers.map((l) => l.name).toSet();
      var number = 1;
      for (final strokes in copies) {
        while (names.contains('$layerName $number')) {
          number++;
        }
        names.add('$layerName $number');
        inserted.add(
          SketchLayer(
            id: newId(),
            name: '$layerName $number',
            visible: true,
            locked: false,
            opacity: 1,
            strokes: strokes,
          ),
        );
      }
      layers = LayerTree.insertAbove(layers, active.id, inserted);
      activeId = inserted.last.id;
    }

    _selected.clear();
    for (var i = 0; i < inserted.length; i++) {
      final items = Set<Stroke>.identity()
        ..addAll(copies[i].where((s) => !s.isEraser));
      _selected[inserted[i].id] = _LayerSelection(inserted[i].strokes, items);
    }
    _activeLayerId = activeId;
    _refresh();
    _edit(document.withLayers(layers, active: activeId), label);
    notifyListeners();
    return PasteResult.success;
  }

  /// An alpha-locked item copied without anything below it would be invisible,
  /// so it is copied as an ordinary one.
  static List<Stroke> _visibleAlone(List<Stroke> group) {
    final result = <Stroke>[];
    for (final item in group) {
      final orphan =
          item.atop && !result.any((b) => !b.isEraser && affects(item, b));
      result.add(orphan ? item.copyWith(atop: false) : item);
    }
    return result;
  }

  void _edit(SketchDocument next, String label) {
    _applying = true;
    try {
      editor.applyEdit(next, label);
    } finally {
      _applying = false;
    }
  }

  /// Keeps the selection consistent with edits made elsewhere.
  void _onEditorChanged() {
    if (_applying || !hasSelection) return;
    final document = editor.document;
    for (final entry in _selected.entries) {
      final layer = document.layerById(entry.key);
      if (layer == null ||
          !identical(layer.strokes, entry.value.source) ||
          !document.isShown(layer) ||
          document.isLocked(layer)) {
        _clear();
        return;
      }
    }
    // Leaving the tool or the layer keeps what the preview showed.
    if (!editor.selectChosen || document.activeLayerId != _activeLayerId) {
      deselect();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    editor.removeListener(_onEditorChanged);
    editor.commitPreview = null;
    editor.selectedRegion = null;
    _dropPreviews();
    super.dispose();
  }
}

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../import/image_import.dart';
import '../models/brush.dart';
import '../models/color_palette.dart';
import '../models/document.dart';
import '../models/ids.dart';
import '../models/layer.dart';
import '../models/layer_mask.dart';
import '../models/layer_tree.dart';
import '../models/raster.dart';
import '../models/stroke.dart';
import '../models/text_item.dart';
import '../rendering/document_renderer.dart';
import '../rendering/layer_nodes.dart';
import '../rendering/raster_images.dart';
import '../rendering/stroke_renderer.dart';
import 'bucket_fill.dart';
import 'canvas_viewport.dart';
import 'debug_perf_metrics.dart';
import 'frame_plan.dart';
import 'layer_merge.dart';
import 'history.dart';
import 'live_stroke.dart';
import 'render_budget.dart';
import 'shape_geometry.dart';
import 'snapping.dart';
import 'selection.dart';
import 'stroke_input.dart';
import 'symmetry.dart';
import 'tile_pyramid.dart';

/// Repaint-only signal. Pointer samples ping this notifier so the canvas can
/// repaint without rebuilding toolbars, panels or the whole widget tree.
class CanvasInvalidation extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _ActiveStroke {
  _ActiveStroke({
    required this.layerId,
    required this.brush,
    required this.chosenBrush,
    required this.seed,
    required this.sampler,
    required this.lastPointer,
    required List<SymmetryTransform> transforms,
    this.stabilizer,
  }) {
    lanes = [
      _Lane(null, sampler.points, StrokeRandom(seed)),
      for (final transform in transforms)
        _Lane(transform, [], StrokeRandom(seed)),
    ];
    sync();
  }

  final String layerId;
  final BrushSpec brush;

  /// The brush as it is set, whose colour a mask does not keep.
  final BrushSpec chosenBrush;
  final int seed;
  final StrokeSampler sampler;
  final StrokeStabilizer? stabilizer;

  late final LiveStroke live = LiveStroke(
    brush: brush,
    seed: seed,
    lanes: [for (final lane in lanes) lane.points],
  );

  /// The drawn stroke first, then one per symmetry copy.
  late final List<_Lane> lanes;

  /// Last raw pointer position; the stroke end catches up to it.
  ui.Offset lastPointer;

  /// Airbrush paint already baked, shared by all lanes to bound memory.
  ui.Image? bakedChunksImage;
  int lastChunkPointIndex = 0;

  List<StrokePoint> get points => sampler.points;

  /// Appends the samples the sampler has added since the last call.
  void sync() {
    for (final lane in lanes.skip(1)) {
      for (var i = lane.points.length; i < points.length; i++) {
        lane.points.add(lane.transform!.applyPoint(points[i]));
      }
    }
  }

  void disposeChunks() {
    for (final lane in lanes) {
      for (final pic in lane.chunkPictures) {
        pic.dispose();
      }
      lane.chunkPictures.clear();
    }
  }

  void dispose() {
    live.dispose();
    bakedChunksImage?.dispose();
    bakedChunksImage = null;
    disposeChunks();
  }
}

class _Lane {
  _Lane(this.transform, this.points, this.random);

  final SymmetryTransform? transform;
  final List<StrokePoint> points;
  final StrokeRandom random;
  final List<ui.Picture> chunkPictures = [];
  double? airbrushRemaining;
}

class _ActiveShape {
  _ActiveShape({
    required this.layerId,
    required this.kind,
    required this.start,
    required this.color,
    required this.settings,
    required this.transforms,
    required this.rawStart,
    this.snapper,
  }) : end = start;

  final List<SymmetryTransform> transforms;

  final String layerId;
  final ShapeKind kind;
  ui.Offset start;

  /// Where the drag began, before [start] was snapped.
  final ui.Offset rawStart;
  final Snapper? snapper;
  final ui.Color color;
  final ShapeSettings settings;
  ui.Offset end;
  bool constrain = false;

  List<Stroke> strokes() {
    final base = _baseStrokes();
    return [
      ...base,
      for (final transform in transforms)
        for (final stroke in base)
          stroke.copyWith(
            id: newStrokeId(),
            points: List<StrokePoint>.unmodifiable(
              stroke.points.map(transform.applyPoint),
            ),
          ),
    ];
  }

  List<Stroke> _baseStrokes() => ShapeGeometry.strokes(
    kind: kind,
    start: start,
    end: constrain ? ShapeGeometry.constrain(kind, start, end) : end,
    color: color,
    width: settings.width,
    fillColor: settings.fill ? settings.fillColor ?? color : null,
  );
}

class _LayerCache {
  _LayerCache(this.strokesRef);

  List<Stroke> strokesRef;
  ui.Picture? base;

  /// Cached counts for O(1) heuristic checks.
  int strokeCount = 0;
  int pointCount = 0;
  int bakedStrokeCount = 0;

  /// Too large to keep vectors besides its raster; rebuilt, never baked into.
  bool heavy = false;

  /// Strokes baked in after [base] was recorded, one picture per bake.
  final List<ui.Picture> extras = [];

  /// Raster snapshot of [base] for fast repeated compositing. At most a bounded
  /// number of layers keep one; picture fallback preserves correctness.
  ui.Image? image;
  bool imageStale = false;

  /// True when [image] was made only to keep a gesture smooth (the layer is
  /// below the normal raster-cache thresholds). Released after the gesture.
  bool previewOnly = false;
  final List<Stroke> pending = [];

  /// Snapshot of baked strokes in physical pixels of [screenView], drawn 1:1
  /// when settled and reused as a proxy during zoom/pan gestures.
  ui.Image? screen;
  Object? screenView;
  ui.Offset screenOrigin = ui.Offset.zero;
  double screenScale = 1;
  double screenRotation = 0;
  double screenDpr = 1;
  ui.Rect screenVisibleDocRect = ui.Rect.zero;

  void releaseScreen() {
    screen?.dispose();
    screen = null;
    screenView = null;
    screenVisibleDocRect = ui.Rect.zero;
  }

  /// Records nothing for [pending]; draws what [base] and [extras] hold.
  void paintVectors(ui.Canvas canvas) {
    final picture = base;
    if (picture != null) canvas.drawPicture(picture);
    extras.forEach(canvas.drawPicture);
  }

  void dispose() {
    base?.dispose();
    for (final picture in extras) {
      picture.dispose();
    }
    extras.clear();
    image?.dispose();
    image = null;
    imageStale = false;
    releaseScreen();
  }
}

/// Why nothing can be drawn on the active layer.
enum DrawingBlock { hidden, locked, group, maskOff }

enum LayerMergeResult {
  success,
  noLayerBelow,
  layerHidden,
  layerLocked,

  /// There is nothing to merge.
  nothing,
  busy,

  /// The drawing changed while the layers were being flattened.
  outdated,
  overBudget,

  /// The canvas is too large to be turned into an image.
  tooLarge,
}

/// Outcome of a bucket fill or image import.
enum RasterResult {
  success,

  /// Success, but the image was reduced to fit the limits.
  downscaled,
  nothing,
  blocked,
  busy,

  /// The drawing changed while the fill was being computed.
  outdated,
  overBudget,
  unsupported,

  /// The image has too many pixels to be decoded on this device.
  tooLarge,
}

/// Central editor state.
///
/// Owns the document, tools, viewport, snapshot history and per-layer picture
/// caches. The widget layer only routes input, renders panels and persists the
/// immutable document through a callback.
class DrawingController extends ChangeNotifier {
  DrawingController({
    required SketchDocument document,
    BrushState? brushState,
    RenderBudget? budget,
  }) : _document = document,
       _brushes = brushState ?? BrushState.defaults(),
       _budget = budget ?? RenderBudget.device {
    StrokeRenderer.maxCacheBytes = _budget.maxGeometryCacheBytes;
    _viewport.setDocumentSize(document.width, document.height);
    _lastZoomPercent = _viewport.zoomPercent;
    zoomPercentNotifier = ValueNotifier<int>(_lastZoomPercent);
    unawaited(_loadImages());
  }

  /// Keep static layer replay cheap without allowing graphics memory to grow
  /// without bound. Larger documents fall back to vector picture replay.
  static const int maxRasterCacheBytes = 128 * 1024 * 1024;
  static const int maxRasterDimension = 2560;

  /// Above these a layer keeps only its raster snapshot. Airbrush particles
  /// make huge display lists; other brushes are far cheaper.
  static const int _airbrushPointLimit = 8000;
  static const int _vectorPointLimit = 200000;

  /// Pending strokes after which a layer that is not baked is re-recorded.
  static const int _rebuildAfter = 64;

  /// Rope length in screen pixels at stabilization 100.
  static const double maxStabilizerRadius = 40;

  final RenderBudget _budget;
  final DebugRenderTracker? _perf = kPerfDiagnostics
      ? DebugRenderTracker()
      : null;

  RenderBudget get renderBudget => _budget;

  /// Drops everything that is only kept to be faster later.
  void releaseMemory() {
    _tiles.trim();
    StrokeRenderer.clearCache();
  }

  /// Marks the start of a document paint frame (diagnostics only).
  void debugBeginFrame() {
    if (kPerfDiagnostics) _perf?.beginFrame();
  }

  /// Resets debug performance counters (diagnostics only).
  void resetDebugPerfCounters() {
    if (kPerfDiagnostics) _perf?.reset();
  }

  /// Returns a snapshot of live rendering metrics, or null in release builds.
  DebugRenderSnapshot? debugPerfSnapshot() {
    if (!kPerfDiagnostics) return null;
    final tracker = _perf;
    if (tracker == null) return null;

    final visibleRect = _viewport.visibleDocumentRect;
    var visibleLayers = 0;
    var totalStrokes = 0;
    var totalRasters = 0;
    var visibleStrokes = 0;
    var visiblePoints = 0;

    for (final layer in _document.layers) {
      final isVis = layer.visible && layer.opacity > 0.001;
      if (isVis) visibleLayers++;
      for (final stroke in layer.strokes) {
        if (stroke is RasterItem) {
          totalRasters++;
        } else {
          totalStrokes++;
        }
        if (isVis &&
            !visibleRect.isEmpty &&
            stroke.bounds.overlaps(visibleRect)) {
          visibleStrokes++;
          visiblePoints += stroke.points.length;
        }
      }
    }

    var docCacheBytes = 0;
    var screenCacheBytes = _active?.live.bytes ?? 0;
    for (final cache in _caches.values) {
      final img = cache.image;
      if (img != null) docCacheBytes += img.width * img.height * 4;
      final scr = cache.screen;
      if (scr != null) screenCacheBytes += scr.width * scr.height * 4;
    }

    return DebugRenderSnapshot(
      layers: _document.layers.length,
      visibleLayers: visibleLayers,
      strokes: totalStrokes,
      rasterItems: totalRasters,
      visibleStrokes: visibleStrokes,
      visiblePoints: visiblePoints,
      activeStrokePoints: isDrawing
          ? (_active?.points.length ?? tracker.activeStrokePoints)
          : 0,
      lastActiveStrokeMs: isDrawing ? tracker.lastActiveStrokeMs : 0,
      documentCacheBytes: docCacheBytes,
      screenCacheBytes: screenCacheBytes,
      tileCacheBytes: _tiles.totalBytes,
      tileCount: _tiles.tileCount,
      cacheHits: tracker.cacheHits,
      cacheMisses: tracker.cacheMisses,
      lastBakeMs: tracker.lastBakeMs,
      bakeCount: tracker.bakeCount,
      lastRebuildMs: tracker.lastRebuildMs,
      rebuildCount: tracker.rebuildCount,
      lastSnapshotBuildMs: tracker.lastSnapshotBuildMs,
      snapshotBuildCount: tracker.snapshotBuildCount,
      zoom: _viewport.scale,
      dpr: devicePixelRatio,
      rotationDeg: _viewport.rotation * 180 / math.pi,
      renderPath: tracker.renderPath,
    );
  }

  final CanvasViewport _viewport = CanvasViewport();
  final CanvasInvalidation canvasTick = CanvasInvalidation();
  final HistoryManager<SketchDocument> _history =
      HistoryManager<SketchDocument>(limit: 60);

  final Map<String, _LayerCache> _caches = {};
  late final TilePyramid _tiles = TilePyramid(
    maxBytes: _budget.maxTileCacheBytes,
    onChanged: canvasTick.ping,
  );

  /// Document version the tiles were last synchronized with.
  int _tiledVersion = -1;

  /// Layer whose opacity is being adjusted; it gets tiles of its own.
  String? _adjustedLayerId;
  late final ValueNotifier<int> zoomPercentNotifier;
  final ValueNotifier<int> rotationDegreesNotifier = ValueNotifier<int>(0);

  SketchDocument _document;
  BrushState _brushes;
  ColorPaletteState _palettes = ColorPaletteState.defaults();
  EditorTool _selectedTool = EditorTool.ink;
  EditorTool _lastDrawingTool = EditorTool.ink;
  EditorTool _lastBrushTool = EditorTool.ink;
  _ActiveStroke? _active;
  _ActiveShape? _activeShape;
  ShapeKind? _shapeKind;
  bool _fillTool = false;
  bool _selectTool = false;
  bool _textTool = false;

  /// Style of the last text, offered for the next one.
  TextLook? _textLook;
  bool _disposed = false;
  SymmetrySettings _symmetry = const SymmetrySettings();
  bool _axisMoving = false;

  /// Drawing symmetry; an app preference, not part of the document.
  SymmetrySettings get symmetry => _symmetry;

  void setSymmetry(SymmetrySettings value) {
    if (value == _symmetry) return;
    _symmetry = value;
    if (!value.isActive) _axisMoving = false;
    notifyListeners();
  }

  /// While true a drag on the canvas moves the symmetry center.
  bool get axisMoving => _axisMoving;

  set axisMoving(bool value) {
    if (value == _axisMoving) return;
    _axisMoving = value;
    notifyListeners();
  }

  List<SymmetryTransform> _symmetryTransforms() =>
      _symmetry.transforms(_document.bounds.size);

  /// Applies what a tool only previews, before layers are combined.
  VoidCallback? commitPreview;

  /// Set by the selection tool: the outline of what is selected, null when
  /// nothing is.
  List<ui.Offset>? Function()? selectedRegion;

  /// True while a fill, an import or a merge is being computed.
  final ValueNotifier<bool> rasterBusy = ValueNotifier<bool>(false);
  bool _shapeConstrain = false;

  /// Snapping of shapes, text and transforms; brushes never use it.
  final SnapFeedback snap = SnapFeedback();

  void setSnapping(bool value) {
    if (snap.enabled == value) return;
    snap.enabled = value;
    notifyListeners();
  }

  int _documentVersion = 0;
  int _brushVersion = 0;
  int _paletteVersion = 0;
  int _lastZoomPercent = 100;
  int _cacheRebuildCount = 0;
  bool _pickingColor = false;
  bool _rasterPreview = false;

  /// True from a view change until it settles; screen snapshots wait for that.
  bool _viewMoving = false;

  /// True once the gesture has zoomed or rotated. Until then it only pans, so
  /// tiles baked at the current scale stay valid.
  bool _viewRescaled = false;
  Timer? _qualityRefreshTimer;
  int _docStatsVersion = -1;
  bool _docIsHeavyForTiles = false;

  SketchDocument get document => _document;
  CanvasViewport get viewport => _viewport;
  EditorTool get selectedTool => _selectedTool;
  EditorTool get lastDrawingTool => _lastDrawingTool;
  BrushState get brushState => _brushes;
  ColorPaletteState get paletteState => _palettes;

  int get documentVersion => _documentVersion;
  int get brushVersion => _brushVersion;
  int get paletteVersion => _paletteVersion;

  /// Diagnostics for benchmarks/tests; not used by rendering decisions.
  int get cacheRebuildCount => _cacheRebuildCount;
  int get rasterCacheBytes {
    var total = 0;
    for (final cache in _caches.values) {
      final image = cache.image;
      if (image != null) total += image.width * image.height * 4;
    }
    return total;
  }

  int get tileCacheBytes => _tiles.totalBytes;
  int get tileCacheCount => _tiles.tileCount;

  /// Whether the view has settled and no tile is waiting to be baked.
  bool get isViewSettled =>
      !_viewMoving &&
      !(_qualityRefreshTimer?.isActive ?? false) &&
      (!_usesTileCache ||
          _tiledVersion == _documentVersion && _tiles.isSettled);

  bool get canUndo => _history.canUndo;
  bool get canRedo => _history.canRedo;
  String? get nextUndoLabel => _history.nextUndoLabel;
  String? get nextRedoLabel => _history.nextRedoLabel;

  bool get isDrawing => _active != null || _activeShape != null;

  /// The selected shape while the shapes tool is active.
  ShapeKind? get shapeKind =>
      _selectedTool == EditorTool.eyedropper ? null : _shapeKind;
  ShapeSettings get shapeSettings => _brushes.shapes;

  /// Touch-friendly equivalent of holding Shift.
  bool get shapeConstrain => _shapeConstrain;

  double get stabilization => _brushes.stabilization;

  /// Whether a tap fills instead of drawing.
  bool get fillActive => _selectedTool != EditorTool.eyedropper && _fillTool;
  FillSettings get fillSettings => _brushes.fill;

  /// The selection tool is chosen, possibly with the eyedropper on top of it.
  bool get selectChosen => _selectTool;

  /// Whether drags select and transform instead of drawing.
  bool get selectActive =>
      _selectedTool != EditorTool.eyedropper && _selectTool;
  bool get isPickingColor => _pickingColor;

  /// While true the editor uses bounded raster snapshots for static layers.
  /// After a short idle period it repaints once from vector pictures for crisp
  /// output at high zoom.
  bool get useRasterPreview => _rasterPreview;

  BrushSpec brushFor(EditorTool tool) => _brushes.specFor(tool);

  /// The brush used for the next stroke. While the eyedropper is active this
  /// returns the last real drawing brush so the UI still shows it.
  BrushSpec get currentBrush {
    final tool = _selectedTool.isDrawingTool ? _selectedTool : _lastDrawingTool;
    return _brushes.specFor(tool);
  }

  EditorTool get _colorTarget =>
      _selectedTool == EditorTool.eraser ||
          _selectedTool == EditorTool.eyedropper
      ? _lastBrushTool
      : _selectedTool;

  /// The eraser's own colour is irrelevant, so the colour button keeps showing
  /// (and editing) the most recent real brush colour.
  Color get currentColor => _brushes.specFor(_colorTarget).color;
  List<Color> get recentColors => _brushes.recentColors;
  List<BrushSpec> get recentBrushes => _brushes.recentBrushes;
  List<BrushSpec> get builtInPresets =>
      builtInBrushPresets.map((preset) => preset.spec).toList(growable: false);

  SketchLayer? get activeLayer => _document.activeLayer;

  /// The layer whose mask is painted instead of its content.
  String? _maskTargetId;
  bool _showMaskOverlay = false;

  /// Whether drawing goes into the mask of the active layer.
  bool get editingMask {
    final layer = activeLayer;
    return layer != null && layer.mask != null && layer.id == _maskTargetId;
  }

  bool get showMaskOverlay => _showMaskOverlay;

  void setShowMaskOverlay(bool value) {
    if (_showMaskOverlay == value) return;
    _showMaskOverlay = value;
    canvasTick.ping();
    notifyListeners();
  }

  /// Chooses between the active layer and its mask as what is painted on.
  void setEditingMask(bool value) {
    if (editingMask == value) return;
    cancelStroke();
    _maskTargetId = value && activeLayer?.mask != null
        ? _document.activeLayerId
        : null;
    // The selection tool only knows the content of layers.
    if (editingMask) _selectTool = false;
    _tiledVersion = -1;
    canvasTick.ping();
    notifyListeners();
  }

  /// Id of what a stroke is added to, a layer or a mask.
  String get _strokeTargetId => editingMask
      ? LayerMask.idFor(_document.activeLayerId)
      : _document.activeLayerId;

  /// New strokes stay within what the layer already shows.
  bool get _strokeKeepsAlpha =>
      !editingMask && (activeLayer?.alphaLock ?? false);
  bool get activeLayerVisible {
    final layer = activeLayer;
    return layer != null && _document.isShown(layer);
  }

  bool get activeLayerLocked {
    final layer = activeLayer;
    return layer == null || _document.isLocked(layer);
  }

  bool get canDrawOnActiveLayer => drawingBlock == null;

  /// Why nothing can be drawn now, null when it can.
  DrawingBlock? get drawingBlock {
    if (activeLayerLocked) return DrawingBlock.locked;
    if (!activeLayerVisible) return DrawingBlock.hidden;
    if (editingMask) {
      return activeLayer!.mask!.enabled ? null : DrawingBlock.maskOff;
    }
    return activeLayer!.isGroup ? DrawingBlock.group : null;
  }

  bool get fingerDrawing => _fingerDrawing;
  bool _fingerDrawing = true;

  int get zoomPercent => _viewport.zoomPercent;

  // ---------------------------------------------------------------------------
  // Viewport
  // ---------------------------------------------------------------------------

  /// Physical pixels per logical pixel of the display showing the canvas.
  double devicePixelRatio = 1.0;

  /// Called from layout. Does not call notifyListeners (safe during build).
  void setViewSize(ui.Size size) {
    _viewport.setViewSize(size);
    _lastZoomPercent = _viewport.zoomPercent;
    canvasTick.ping();
  }

  void zoomAt(ui.Offset focalScreen, double factor) {
    _viewport.zoomAt(focalScreen, factor);
    _afterViewportChange();
  }

  /// Rotates the view (not the document) around [focalScreen].
  void rotateAt(ui.Offset focalScreen, double radians) {
    _viewport.rotateAt(focalScreen, radians);
    _afterViewportChange();
  }

  void resetRotation() {
    _viewport.resetRotation();
    _afterViewportChange();
  }

  void zoomIn([ui.Offset? focal]) {
    _viewport.zoomIn(focal);
    _afterViewportChange();
  }

  void zoomOut([ui.Offset? focal]) {
    _viewport.zoomOut(focal);
    _afterViewportChange();
  }

  void panBy(ui.Offset screenDelta) {
    if (screenDelta == ui.Offset.zero) return;
    _viewport.panBy(screenDelta);
    // A pinch zooms and pans at once; it is aligned when it ends.
    if (!_viewRescaled) _alignView();
    _viewMoving = true;
    _beginInteractivePreview();
    _scheduleQualityRefresh();
    canvasTick.ping();
  }

  void _alignView() {
    if (!_usesTileCache) return;
    _viewport.alignOrigin(
      (origin) => _tiles.alignedOrigin(
        origin,
        scale: _viewport.scale,
        rotation: _viewport.rotation,
        dpr: devicePixelRatio,
      ),
    );
  }

  void fitToView() {
    _viewport.fit();
    _afterViewportChange(forceNotify: true);
  }

  void resetZoom() {
    _viewport.resetZoom();
    _afterViewportChange(forceNotify: true);
  }

  void _afterViewportChange({bool forceNotify = false}) {
    _viewMoving = true;
    _viewRescaled = true;
    _beginInteractivePreview();
    _scheduleQualityRefresh();
    canvasTick.ping();
    final percent = _viewport.zoomPercent;
    if (percent != zoomPercentNotifier.value) {
      zoomPercentNotifier.value = percent;
    }
    final degrees = (_viewport.rotation * 180 / math.pi).round();
    if (degrees != rotationDegreesNotifier.value) {
      rotationDegreesNotifier.value = degrees;
    }
    if (forceNotify) {
      _lastZoomPercent = percent;
      notifyListeners();
    }
  }

  void _beginInteractivePreview() {
    _qualityRefreshTimer?.cancel();
    if (_rasterPreview) return;
    _rasterPreview = true;
    canvasTick.ping();
  }

  /// A view that has not moved for this long is no longer part of a gesture.
  static const Duration _settleDelay = Duration(milliseconds: 150);

  void _scheduleQualityRefresh() {
    _qualityRefreshTimer?.cancel();
    _qualityRefreshTimer = Timer(_settleDelay, () {
      _viewMoving = false;
      _viewRescaled = false;
      _alignView();
      final settledView = _currentScreenViewKey();
      for (final cache in _caches.values) {
        if (cache.screen != null && cache.screenView != settledView) {
          cache.releaseScreen();
        }
      }
      if (!isDrawing) {
        _caches.values.forEach(_bake);
      }
      _rasterPreview = false;
      _releasePreviewOnlyImages();
      canvasTick.ping();
    });
  }

  void _releasePreviewOnlyImages() {
    for (final cache in _caches.values) {
      if (!cache.previewOnly) continue;
      cache.image?.dispose();
      cache.image = null;
      cache.previewOnly = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Tools and brushes
  // ---------------------------------------------------------------------------

  /// Whether a tap creates or edits a text instead of drawing.
  bool get textActive => _selectedTool != EditorTool.eyedropper && _textTool;

  void selectText() {
    _textTool = true;
    _fillTool = false;
    _selectTool = false;
    _shapeKind = null;
    if (!_selectedTool.isBrush) _selectedTool = _lastBrushTool;
    _lastDrawingTool = _selectedTool;
    notifyListeners();
  }

  /// The style a new text starts with.
  TextLook get newTextLook =>
      (_textLook ??
              TextLook(
                size: (_document.height / 16).roundToDouble().clamp(16, 160),
              ))
          .copyWith(color: currentColor);

  /// The topmost text at [point] on a visible, unlocked layer.
  ({String layerId, TextItem item})? textAt(ui.Offset point) {
    final ids = editingMask
        ? [if (canDrawOnActiveLayer) _strokeTargetId]
        : [
            for (final layer in _document.layers.reversed)
              if (_document.isShown(layer) && !_document.isLocked(layer))
                layer.id,
          ];
    for (final id in ids) {
      for (final item in _itemsOf(id)!.reversed) {
        if (item is TextItem && itemAt([item], point, 0) != null) {
          return (layerId: id, item: item);
        }
      }
    }
    return null;
  }

  /// Adds [item] to the active layer as one undo step.
  bool addText(TextItem item) {
    if (!canDrawOnActiveLayer || item.text.trim().isEmpty) return false;
    _textLook = item.look;
    _commitStrokes(_strokeTargetId, [_paintText(item)], 'Text');
    return true;
  }

  TextItem _paintText(TextItem item) => editingMask
      ? item.copyWith(
          look: item.look.copyWith(color: _paintColor(item.look.color)),
        )
      : item;

  /// What is painted on a layer or, with the id of one, on a mask.
  List<Stroke>? _itemsOf(String id) {
    final layer = _document.layerById(LayerMask.layerIdOf(id));
    return LayerMask.isMaskId(id) ? layer?.mask?.strokes : layer?.strokes;
  }

  /// The layer that [id] is or whose mask it is, with other content.
  SketchLayer _withItems(String id, List<Stroke> items) {
    final layer = _document.layerById(LayerMask.layerIdOf(id))!;
    final strokes = List<Stroke>.unmodifiable(items);
    return LayerMask.isMaskId(id)
        ? layer.withMask(layer.mask!.copyWith(strokes: strokes))
        : layer.copyWith(strokes: strokes);
  }

  /// Puts [next] in the place of [old], or removes [old] when null or blank.
  /// False when [old] is no longer there to be changed.
  bool replaceText(String layerId, TextItem old, TextItem? next) {
    final layer = _document.layerById(LayerMask.layerIdOf(layerId));
    final items = _itemsOf(layerId);
    if (layer == null ||
        items == null ||
        !_document.isShown(layer) ||
        _document.isLocked(layer)) {
      return false;
    }
    final index = items.indexWhere((item) => identical(item, old));
    if (index < 0) return false;
    final blank = next == null || next.text.trim().isEmpty;
    if (next != null) _textLook = next.look;
    cancelStroke();
    final strokes = [...items];
    if (blank) {
      strokes.removeAt(index);
    } else {
      strokes[index] = _paintText(next);
    }
    _setDocument(
      _document
          .withLayer(_withItems(layerId, strokes))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: blank ? 'Delete text' : 'Edit text',
    );
    return true;
  }

  void selectSelectionTool() {
    setEditingMask(false);
    _textTool = false;
    _selectTool = true;
    _fillTool = false;
    _shapeKind = null;
    if (!_selectedTool.isBrush) _selectedTool = _lastBrushTool;
    _lastDrawingTool = _selectedTool;
    notifyListeners();
  }

  void selectFill() {
    _textTool = false;
    _fillTool = true;
    _selectTool = false;
    _shapeKind = null;
    if (!_selectedTool.isBrush) _selectedTool = _lastBrushTool;
    _lastDrawingTool = _selectedTool;
    notifyListeners();
  }

  void setFillSettings(FillSettings settings) {
    _brushes = _brushes.copyWith(fill: settings);
    _brushVersion++;
    notifyListeners();
  }

  void setShapeKind(ShapeKind kind) {
    _textTool = false;
    _fillTool = false;
    _selectTool = false;
    _shapeKind = kind;
    if (!_selectedTool.isBrush) _selectedTool = _lastBrushTool;
    _lastDrawingTool = _selectedTool;
    notifyListeners();
  }

  void setShapeSettings(ShapeSettings settings) {
    _brushes = _brushes.copyWith(shapes: settings);
    _brushVersion++;
    notifyListeners();
  }

  void setShapeConstrain(bool value) {
    if (_shapeConstrain == value) return;
    _shapeConstrain = value;
    notifyListeners();
  }

  void setStabilization(double value) {
    _brushes = _brushes.copyWith(stabilization: value);
    _brushVersion++;
    notifyListeners();
  }

  void setTool(EditorTool tool) {
    // The eyedropper is a detour: other modes resume after picking.
    final leavesMode =
        tool != EditorTool.eyedropper &&
        (_shapeKind != null || _fillTool || _selectTool || _textTool);
    if (_selectedTool == tool && !leavesMode) return;
    if (leavesMode) {
      _textTool = false;
      _shapeKind = null;
      _fillTool = false;
      _selectTool = false;
    }
    _selectedTool = tool;
    if (tool.isDrawingTool) _lastDrawingTool = tool;
    if (tool.isBrush) _lastBrushTool = tool;
    notifyListeners();
  }

  void setFingerDrawing(bool value) {
    if (_fingerDrawing == value) return;
    _fingerDrawing = value;
    notifyListeners();
  }

  void toggleFingerDrawing() => setFingerDrawing(!_fingerDrawing);

  void setColor(Color color) {
    final target = _colorTarget == EditorTool.eyedropper
        ? EditorTool.ink
        : _colorTarget;

    final spec = _brushes.specFor(target).copyWith(color: color);
    _brushes = _brushes.withSpec(spec).withRecentColor(color);
    _brushVersion++;

    if (_selectedTool == EditorTool.eyedropper) {
      _selectedTool = _lastDrawingTool;
    }
    _lastBrushTool = target;
    notifyListeners();
  }

  void setBrushSize(double value) {
    _updateCurrentBrush((spec) => spec.copyWith(size: value));
  }

  void adjustBrushSize(double factor) {
    if (shapeKind != null) {
      setShapeSettings(
        shapeSettings.copyWith(width: shapeSettings.width * factor),
      );
      return;
    }
    setBrushSize(currentBrush.size * factor);
  }

  void setBrushOpacity(double value) {
    _updateCurrentBrush((spec) => spec.copyWith(opacity: value));
  }

  void setBrushHardness(double value) {
    _updateCurrentBrush((spec) => spec.copyWith(hardness: value));
  }

  void setBrushSmoothing(double value) {
    _updateCurrentBrush((spec) => spec.copyWith(smoothing: value));
  }

  void setBrushSpacing(double value) {
    _updateCurrentBrush((spec) => spec.copyWith(spacing: value));
  }

  void setPressureEnabled(bool value) {
    _updateCurrentBrush((spec) => spec.copyWith(pressureEnabled: value));
  }

  void setTiltEnabled(bool value) {
    _updateCurrentBrush((spec) => spec.copyWith(tiltEnabled: value));
  }

  EditorTool get _brushTarget =>
      _selectedTool == EditorTool.eyedropper ? _lastDrawingTool : _selectedTool;

  void _updateCurrentBrush(BrushSpec Function(BrushSpec spec) update) {
    final tool = _brushTarget;
    if (tool == EditorTool.eyedropper) return;
    final updated = update(_brushes.specFor(tool)).copyWith(tool: tool);
    _brushes = _brushes.withSpec(updated);
    _brushVersion++;
    notifyListeners();
  }

  void applyBrushSpec(BrushSpec spec, {bool preserveColor = true}) {
    final tool = spec.tool;
    if (!tool.isDrawingTool) return;
    final color = preserveColor ? _brushes.specFor(tool).color : spec.color;
    _brushes = _brushes.withSpec(spec.copyWith(color: color));
    _selectedTool = tool;
    _shapeKind = null;
    _fillTool = false;
    _selectTool = false;
    _lastDrawingTool = tool;
    _lastBrushTool = tool;
    _brushVersion++;
    notifyListeners();
  }

  void resetCurrentBrush() {
    final tool = _brushTarget;
    if (tool == EditorTool.eyedropper) return;
    _brushes = _brushes.withSpec(BrushSpec.defaults(tool));
    _brushVersion++;
    notifyListeners();
  }

  void restoreBrushState(BrushState state) {
    _brushes = state;
    if (_selectedTool == EditorTool.eyedropper) return;
    _brushVersion++;
    notifyListeners();
  }

  void restorePaletteState(ColorPaletteState state) {
    _palettes = state;
    notifyListeners();
  }

  void updatePaletteState(ColorPaletteState state) {
    _palettes = state;
    _paletteVersion++;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Strokes
  // ---------------------------------------------------------------------------

  bool beginStroke(
    ui.Offset documentPoint, {
    double pressure = 1,
    double tilt = 0,
    EditorTool? toolOverride,
  }) {
    if (!canDrawOnActiveLayer) return false;

    final tool =
        toolOverride ??
        (_selectedTool.isDrawingTool ? _selectedTool : _lastDrawingTool);
    if (tool == EditorTool.eyedropper) return false;

    final shape = toolOverride == null ? shapeKind : null;
    if (shape != null) {
      final snapper = snap.enabled
          ? Snapper.forDocument(
              _document,
              scale: _viewport.scale,
              symmetry: _symmetry,
            )
          : null;
      final start = snapper?.point(documentPoint);
      snap.show(start?.guides ?? const []);
      _activeShape = _ActiveShape(
        layerId: _strokeTargetId,
        kind: shape,
        start: start?.point ?? documentPoint,
        rawStart: documentPoint,
        snapper: snapper,
        color: _paintColor(currentColor),
        settings: shapeSettings,
        transforms: _symmetryTransforms(),
      );
      _viewMoving = false;
      _beginInteractivePreview();
      canvasTick.ping();
      return true;
    }

    final chosen = _brushes.specFor(tool);
    final brush = _paintBrush(chosen);
    final sampler = StrokeSampler(
      smoothing: brush.smoothing,
      spacing: brush.spacing,
      size: brush.size,
    )..begin(documentPoint, pressure, tilt);

    _active = _ActiveStroke(
      layerId: _strokeTargetId,
      brush: brush,
      chosenBrush: chosen,
      seed: _seedFor(documentPoint),
      sampler: sampler,
      lastPointer: documentPoint,
      transforms: _symmetryTransforms(),
      stabilizer:
          stabilization > 0 &&
              tool != EditorTool.eraser &&
              tool != EditorTool.pixel
          ? StrokeStabilizer(
              // Screen-sized, so it feels the same at every zoom level.
              radius:
                  stabilization / 100 * maxStabilizerRadius / _viewport.scale,
              start: documentPoint,
            )
          : null,
    );
    _viewMoving = false;
    _beginInteractivePreview();
    canvasTick.ping();
    return true;
  }

  /// [color] as it goes into the layer, or into its mask as a shade of gray.
  Color _paintColor(Color color) =>
      editingMask ? activeLayer!.mask!.paintColor(color) : color;

  /// The eraser hides when it is used on a mask.
  BrushSpec _paintBrush(BrushSpec brush) {
    if (!editingMask) return brush;
    final erases = brush.tool == EditorTool.eraser;
    return brush.copyWith(
      tool: erases ? EditorTool.ink : null,
      color: _paintColor(erases ? const Color(0xFF000000) : brush.color),
    );
  }

  void extendStroke(
    ui.Offset documentPoint, {
    double pressure = 1,
    double tilt = 0,
    bool constrain = false,
    bool snapping = true,
  }) {
    final shape = _activeShape;
    if (shape != null) {
      _dragShape(shape, documentPoint, constrain, snapping);
      canvasTick.ping();
      return;
    }
    final active = _active;
    if (active == null) return;
    active.lastPointer = documentPoint;
    active.sampler.add(
      active.stabilizer?.follow(documentPoint) ?? documentPoint,
      pressure,
      tilt,
    );
    active.sync();
    _checkAirbrushChunking(active);
    canvasTick.ping();
  }

  void _dragShape(
    _ActiveShape shape,
    ui.Offset point,
    bool constrain,
    bool snapping,
  ) {
    final constrained = constrain || _shapeConstrain;
    final snapper = snapping ? shape.snapper : null;
    if (snapper == null) {
      shape
        ..start = shape.rawStart
        ..end = point
        ..constrain = constrained;
      snap.clear();
      return;
    }
    shape.start = snapper.point(shape.rawStart).point;
    final snapped = snapper.shape(
      shape.kind,
      shape.start,
      point,
      constrained: constrained,
    );
    shape
      ..end = snapped.point
      ..constrain = false;
    snap.show(snapped.guides);
  }

  void pulseStationarySpray(
    ui.Offset documentPoint, {
    double pressure = 1,
    double tilt = 0,
  }) {
    final active = _active;
    if (active == null || active.brush.tool != EditorTool.airbrush) return;
    active.sampler.addStationary(
      active.stabilizer?.position ?? documentPoint,
      pressure,
      tilt,
    );
    active.sync();
    _checkAirbrushChunking(active);
    canvasTick.ping();
  }

  void _checkAirbrushChunking(_ActiveStroke active) {
    if (active.brush.tool != EditorTool.airbrush) return;
    const chunkSize = 36;
    while (active.points.length - active.lastChunkPointIndex > chunkSize) {
      final from = active.lastChunkPointIndex;
      final to = from + chunkSize;
      for (final lane in active.lanes) {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        lane.airbrushRemaining = StrokeRenderer.paintAirbrushChunk(
          canvas,
          color: active.brush.color,
          size: active.brush.size,
          hardness: active.brush.hardness,
          spacing: active.brush.spacing,
          pressureEnabled: active.brush.pressureEnabled,
          tiltEnabled: active.brush.tiltEnabled,
          random: lane.random,
          points: lane.points.sublist(from, to + 1),
          initialRemaining: lane.airbrushRemaining,
          includeFirstPoint: from == 0,
          includeLastPoint: false,
        );
        lane.chunkPictures.add(recorder.endRecording());
      }
      active.lastChunkPointIndex = to;
    }
    // 16 pictures for a single stroke; at most 48 over all symmetry copies.
    final limit = (48 ~/ active.lanes.length).clamp(4, 16);
    if (active.lanes.first.chunkPictures.length >= limit) {
      _compactAirbrushChunks(active);
    }
  }

  void _compactAirbrushChunks(_ActiveStroke active) {
    final maxDim = math.max(_document.width, _document.height);
    // Bake at the on-screen resolution (zoom x device pixel ratio) so the
    // accumulated paint is not magnified from a document-resolution bitmap,
    // which softens fine airbrush grain. Capped by the raster dimension limit
    // (documents above it keep the previous reduced-resolution behavior).
    final displayScale = math.max(1.0, _viewport.scale * devicePixelRatio);
    final scale = math.min(displayScale, maxRasterDimension / maxDim);
    final targetW = math.max(1, (_document.width * scale).round());
    final targetH = math.max(1, (_document.height * scale).round());

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final prevImage = active.bakedChunksImage;
    if (prevImage != null) {
      canvas.drawImageRect(
        prevImage,
        ui.Rect.fromLTWH(
          0,
          0,
          prevImage.width.toDouble(),
          prevImage.height.toDouble(),
        ),
        ui.Rect.fromLTWH(0, 0, targetW.toDouble(), targetH.toDouble()),
        ui.Paint()..filterQuality = ui.FilterQuality.low,
      );
    }
    if (scale != 1.0) {
      canvas.scale(scale);
    }
    for (final lane in active.lanes) {
      for (final pic in lane.chunkPictures) {
        canvas.drawPicture(pic);
      }
    }
    final picture = recorder.endRecording();
    final nextImage = picture.toImageSync(targetW, targetH);
    picture.dispose();
    prevImage?.dispose();
    active.disposeChunks();
    active.bakedChunksImage = nextImage;
  }

  void endStroke({
    ui.Offset? documentPoint,
    double pressure = 1,
    double tilt = 0,
    bool constrain = false,
    bool snapping = true,
  }) {
    final shape = _activeShape;
    if (shape != null) {
      if (documentPoint != null) {
        _dragShape(shape, documentPoint, constrain, snapping);
      }
      snap.clear();
      _activeShape = null;
      _commitStrokes(shape.layerId, shape.strokes(), 'Shape');
      return;
    }
    final active = _active;
    if (active == null) return;

    if (documentPoint != null) {
      active.sampler.finish(documentPoint, pressure, tilt);
    } else if (active.stabilizer != null && active.points.isNotEmpty) {
      final last = active.points.last;
      active.sampler.finish(active.lastPointer, last.pressure, last.tilt);
    }

    active.sync();
    final strokes = [
      for (final lane in active.lanes)
        if (lane.points.isNotEmpty)
          Stroke.fromBrush(
            id: newStrokeId(),
            brush: active.brush,
            seed: active.seed,
            points: List<StrokePoint>.of(lane.points),
          ),
    ];
    _active = null;
    active.dispose();
    _commitStrokes(
      active.layerId,
      strokes,
      'Stroke',
      recentBrush: active.chosenBrush,
    );
  }

  /// Appends [strokes] to a layer as one undo step.
  void _commitStrokes(
    String layerId,
    List<Stroke> strokes,
    String label, {
    BrushSpec? recentBrush,
  }) {
    final layer = _document.layerById(LayerMask.layerIdOf(layerId));
    final isMask = LayerMask.isMaskId(layerId);
    final before = _itemsOf(layerId);
    if (layer == null || before == null || strokes.isEmpty) {
      _scheduleQualityRefresh();
      canvasTick.ping();
      return;
    }
    if (layer.alphaLock && !isMask) {
      strokes = [
        for (final s in strokes) s.isEraser ? s : s.copyWith(atop: true),
      ];
    }

    final newLayer = _withItems(layerId, [...before, ...strokes]);
    final painted = isMask ? newLayer.mask!.asLayer(layer.id) : newLayer;
    final newStrokes = painted.strokes;
    final nextDocument = _document
        .withLayer(newLayer)
        .copyWith(updatedAt: DateTime.now());

    _history.record(_document, label);
    _document = nextDocument;

    final cache = _caches[layerId];
    if (_usesTileCache) {
      if (cache != null) {
        _caches.remove(layerId)?.dispose();
      }
    } else if (cache != null && identical(cache.strokesRef, before)) {
      cache.strokesRef = newStrokes;
      cache.strokeCount = newStrokes.length;
      for (final s in strokes) {
        cache.pointCount += s.points.length;
      }
      cache.pending.addAll(strokes);
      cache.heavy = _isHeavy(painted);
      final bakeLimit = _budget.cachedCompositing
          ? _budget.maxPendingStrokes
          : 6;
      if (!cache.heavy && cache.pending.length >= bakeLimit) {
        _bake(cache);
      } else if (cache.heavy && cache.pending.length >= _rebuildAfter) {
        _rebuildCache(painted, cache);
      }
    } else {
      _syncCaches();
    }

    _documentVersion++;
    if (recentBrush != null) {
      _brushes = _brushes.withRecentBrush(recentBrush);
      _brushVersion++;
    }

    _scheduleQualityRefresh();
    canvasTick.ping();
    notifyListeners();
  }

  void cancelStroke() {
    if (!isDrawing) return;
    _active?.dispose();
    _active = null;
    _activeShape = null;
    snap.clear();
    _scheduleQualityRefresh();
    canvasTick.ping();
  }

  void paintActiveStroke(ui.Canvas canvas) {
    final Stopwatch? sw = kPerfDiagnostics ? (Stopwatch()..start()) : null;
    // Preview alpha lock the way the committed stroke will be painted.
    final atop = _strokeKeepsAlpha && _active?.brush.tool != EditorTool.eraser;
    if (atop) {
      canvas.saveLayer(
        _document.bounds,
        ui.Paint()..blendMode = ui.BlendMode.srcATop,
      );
    }
    _paintActiveContent(canvas);
    if (atop) canvas.restore();
    if (kPerfDiagnostics && sw != null) {
      sw.stop();
      final pts = _active != null
          ? _active!.lanes.fold<int>(0, (sum, l) => sum + l.points.length)
          : 0;
      _perf?.recordActiveStroke(sw.elapsedMicroseconds / 1000.0, pts);
    }
  }

  void _paintActiveContent(ui.Canvas canvas) {
    final shape = _activeShape;
    if (shape != null) {
      for (final stroke in shape.strokes()) {
        StrokeRenderer.paint(canvas, stroke);
      }
      return;
    }
    final active = _active;
    if (active == null || active.points.isEmpty) return;

    final lanes = active.lanes;
    if (active.brush.tool == EditorTool.airbrush &&
        (active.bakedChunksImage != null ||
            lanes.first.chunkPictures.isNotEmpty)) {
      final opacity = active.brush.opacity.clamp(0.01, 1.0).toDouble();
      final grouped = opacity < 0.999;
      void beginGroup() {
        if (!grouped) return;
        canvas.saveLayer(
          _document.bounds,
          ui.Paint()..color = ui.Color.fromRGBO(255, 255, 255, opacity),
        );
      }

      void endGroup() {
        if (grouped) canvas.restore();
      }

      // Each copy is its own opacity group, as the committed strokes are. Once
      // paint is baked into the shared image they can only be grouped together.
      final baked = active.bakedChunksImage;
      if (baked != null) {
        beginGroup();
        canvas.drawImageRect(
          baked,
          ui.Rect.fromLTWH(
            0,
            0,
            baked.width.toDouble(),
            baked.height.toDouble(),
          ),
          _document.bounds,
          ui.Paint()..filterQuality = ui.FilterQuality.low,
        );
      }
      for (final lane in lanes) {
        if (baked == null) beginGroup();
        for (final pic in lane.chunkPictures) {
          canvas.drawPicture(pic);
        }
        final tail = lane.points.sublist(active.lastChunkPointIndex);
        if (tail.length >= 2) {
          StrokeRenderer.paintAirbrushChunk(
            canvas,
            color: active.brush.color,
            size: active.brush.size,
            hardness: active.brush.hardness,
            spacing: active.brush.spacing,
            pressureEnabled: active.brush.pressureEnabled,
            tiltEnabled: active.brush.tiltEnabled,
            random: lane.random.clone(),
            points: tail,
            initialRemaining: lane.airbrushRemaining,
            includeFirstPoint: false,
            includeLastPoint: true,
          );
        }
        if (baked == null) endGroup();
      }
      if (baked != null) endGroup();
      return;
    }

    if (LiveStroke.supports(active.brush.tool) &&
        active.live.paint(
          canvas,
          scale: _viewport.scale,
          rotation: _viewport.rotation,
          dpr: devicePixelRatio,
          origin: _viewport.origin,
          viewSize: _viewport.viewSize,
          docBounds: _document.bounds,
        )) {
      return;
    }
    for (final lane in lanes) {
      StrokeRenderer.paintLive(
        canvas,
        brush: active.brush,
        points: lane.points,
        seed: active.seed,
      );
    }
  }

  BrushSpec? get activeBrush => _active?.brush;
  int get activeStrokePointCount => _active?.points.length ?? 0;
  int get activeChunkCount => _active?.lanes.first.chunkPictures.length ?? 0;

  /// Replaces the document with an edit made outside the controller (the
  /// selection tool) as one undo step.
  void applyEdit(SketchDocument next, String label) {
    cancelStroke();
    _setDocument(next.copyWith(updatedAt: DateTime.now()), historyLabel: label);
    unawaited(_loadImages());
  }

  /// Points that undo snapshots of canvas operations may hold together.
  static const int _canvasHistoryPoints = 4000000;

  /// Applies a crop, resize, flip or rotation as one undo step.
  void applyCanvas(SketchDocument next) {
    if (identical(next, _document)) return;
    cancelStroke();
    var points = 1;
    for (final layer in _document.layers) {
      points += _pointCount(layer);
    }
    _setDocument(
      next.copyWith(updatedAt: DateTime.now()),
      historyLabel: 'Canvas',
    );
    // Each of these rewrites every point, so heavy drawings keep fewer.
    _history.keepRecent(
      'Canvas',
      (_canvasHistoryPoints ~/ points).clamp(2, 60),
    );
    unawaited(_loadImages());
  }

  /// Caches and the view depend on the canvas size.
  void _followCanvasSize(SketchDocument previous) {
    if (previous.width == _document.width &&
        previous.height == _document.height) {
      return;
    }
    _disposeCaches();
    _viewport.setDocumentSize(_document.width, _document.height);
    _viewport.fit();
    _lastZoomPercent = _viewport.zoomPercent;
    zoomPercentNotifier.value = _lastZoomPercent;
  }

  // ---------------------------------------------------------------------------
  // Raster content
  // ---------------------------------------------------------------------------

  /// Decodes the document's images, then redraws the layers that use them.
  Future<void> _loadImages() async {
    final images = RasterImageCache.main;
    final items = _document.rasterItems.toList();
    if (items.every((item) => images.isSettled(item.asset.hash))) return;
    await images.load(items);
    if (_disposed) return;
    _disposeLayerCaches();
    _tiles.markAllStale();
    _syncCaches();
    canvasTick.ping();
    notifyListeners();
  }

  void _disposeCaches() {
    _tiles.clear();
    _tiledVersion = -1;
    _disposeLayerCaches();
  }

  void _disposeLayerCaches() {
    for (final cache in _caches.values) {
      cache.dispose();
    }
    _caches.clear();
  }

  /// Fills the closed area at [documentPoint] with the current colour.
  Future<RasterResult> bucketFill(ui.Offset documentPoint) async {
    if (rasterBusy.value || isDrawing) return RasterResult.busy;
    if (!canDrawOnActiveLayer) return RasterResult.blocked;
    if (!_document.bounds.contains(documentPoint)) return RasterResult.nothing;

    rasterBusy.value = true;
    final version = _documentVersion;
    final layerId = _strokeTargetId;
    try {
      final item = await bucketFillItem(
        _document,
        point: documentPoint,
        color: _paintColor(currentColor),
        settings: fillSettings,
        mask: editingMask ? activeLayer!.mask : null,
      );
      if (_disposed) return RasterResult.outdated;
      if (_documentVersion != version || _strokeTargetId != layerId) {
        return RasterResult.outdated;
      }
      if (item == null) return RasterResult.nothing;
      if (!_document.rasterAssets.containsKey(item.asset.hash) &&
          _document.rasterPixels + item.pixelCount > rasterPixelBudget) {
        return RasterResult.overBudget;
      }
      await RasterImageCache.main.load([..._document.rasterItems, item]);
      if (_disposed || _documentVersion != version) {
        return RasterResult.outdated;
      }
      _commitStrokes(layerId, [item], 'Fill');
      return RasterResult.success;
    } finally {
      if (!_disposed) rasterBusy.value = false;
    }
  }

  /// Places an encoded image on a new layer above the active one, fitted to the
  /// canvas.
  Future<RasterResult> insertImage(
    Uint8List bytes, {
    bool fromClipboard = false,
    String? layerName,
  }) async {
    if (rasterBusy.value || isDrawing) return RasterResult.busy;
    final remaining = rasterPixelBudget - _document.rasterPixels;
    if (remaining < 250000) return RasterResult.overBudget;

    rasterBusy.value = true;
    try {
      final PreparedImage prepared;
      try {
        prepared = await compute(
          prepareImage,
          ImageImportRequest(
            bytes,
            maxSide: kMaxRasterSide,
            maxPixels: remaining,
            allowBmp: fromClipboard,
          ),
        );
      } on ImageTooLargeException {
        return RasterResult.tooLarge;
      } catch (error) {
        debugPrint('Image import failed: $error');
        return RasterResult.unsupported;
      }
      if (_disposed) return RasterResult.outdated;

      final turned = prepared.quarterTurns.isOdd;
      final scale = math.min(
        _document.width / (turned ? prepared.height : prepared.width),
        _document.height / (turned ? prepared.width : prepared.height),
      );
      final center = _document.bounds.center;
      final item = RasterItem(
        id: newId(),
        asset: RasterAsset.fromBytes(prepared.bytes),
        width: prepared.width,
        height: prepared.height,
        position:
            center -
            ui.Offset(prepared.width * scale / 2, prepared.height * scale / 2),
        scaleX: prepared.mirrored ? -scale : scale,
        scaleY: scale,
        rotation: prepared.quarterTurns * math.pi / 2,
      );
      await RasterImageCache.main.load([..._document.rasterItems, item]);
      if (_disposed) return RasterResult.outdated;
      if (RasterImageCache.main.hasFailed(item.asset.hash)) {
        return RasterResult.unsupported;
      }

      final layer = SketchLayer(
        id: newId(),
        name: layerName == null
            ? _nextLayerName()
            : _uniqueLayerName(layerName),
        visible: true,
        locked: false,
        opacity: 1,
        strokes: List<Stroke>.unmodifiable([item]),
      );
      _setDocument(
        _document.copyWith(
          layers: LayerTree.insertAbove(
            _document.layers,
            _document.activeLayerId,
            [layer],
          ),
          activeLayerId: layer.id,
          updatedAt: DateTime.now(),
        ),
        historyLabel: 'Insert image',
      );
      return prepared.downscaled
          ? RasterResult.downscaled
          : RasterResult.success;
    } finally {
      if (!_disposed) rasterBusy.value = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Layer rendering cache
  // ---------------------------------------------------------------------------

  void paintLayerContent(
    ui.Canvas canvas,
    SketchLayer layer, {
    bool? preferRaster,
  }) {
    final cache = _ensureCache(layer);
    _paintLayerContent(canvas, cache, preferRaster ?? _rasterPreview);
  }

  static const int _kGestureProxyMinStrokes = 64;
  static const int _kGestureProxyMinPoints = 6000;

  bool _isGestureProxyLayer(_LayerCache cache) =>
      cache.strokeCount >= _kGestureProxyMinStrokes ||
      cache.pointCount >= _kGestureProxyMinPoints;

  bool get _isDocumentHeavyForTiles {
    if (_docStatsVersion == _documentVersion) return _docIsHeavyForTiles;
    _docStatsVersion = _documentVersion;
    return _docIsHeavyForTiles = DocumentRenderer.isHeavy(_document);
  }

  bool get _usesTileCache =>
      _budget.cachedCompositing || _isDocumentHeavyForTiles;

  TileView get _tileView => TileView(
    scale: _viewport.scale,
    rotation: _viewport.rotation,
    dpr: devicePixelRatio,
    origin: _viewport.origin,
    size: _viewport.viewSize,
    visibleDocRect: _viewport.visibleDocumentRect,
    docBounds: _document.bounds,
    overview: _viewport.overview,
    moving: _viewMoving,
    rescaling: _viewMoving && _viewRescaled,
    drawing: isDrawing,
  );

  /// Splits the visible layers into what is drawn from common tiles: a layer
  /// that changes often gets its own, still ones between them share a set.
  List<TileSurface> _tileSurfaces(
    List<SketchLayer> layers,
    Set<String> external,
  ) {
    final surfaces = <TileSurface>[];
    var run = <SketchLayer>[];

    void endRun() {
      if (run.isEmpty) return;
      final blends = run.any((l) => l.blendMode != LayerBlendMode.normal);
      surfaces.add(
        TileSurface(
          run,
          background:
              blends && run.length > 1 && !_document.background.transparent
              ? _document.background.color
              : null,
        ),
      );
      run = [];
    }

    for (final layer in layers) {
      if (!layer.visible || layer.opacity <= 0.001) continue;
      final handled = external.contains(layer.id);
      if (handled ||
          layer.id == _document.activeLayerId ||
          layer.id == _adjustedLayerId) {
        endRun();
        surfaces.add(TileSurface([layer], external: handled));
        continue;
      }
      if (layer.strokes.isEmpty) continue;
      // Other blend modes need what is below them, which only the bottom group
      // can hold completely.
      if (layer.blendMode != LayerBlendMode.normal && surfaces.isNotEmpty) {
        endRun();
        surfaces.add(TileSurface([layer]));
        continue;
      }
      run.add(layer);
    }
    endRun();
    return surfaces;
  }

  Set<String> _externalLayers = const {};

  /// Paints all visible layers onto a canvas with the view transform.
  ///
  /// [layerPainter] draws the layers in [externalLayers], which are being
  /// transformed, instead of the controller.
  void paintDocumentLayers(
    ui.Canvas canvas, {
    void Function(ui.Canvas canvas, SketchLayer layer)? layerPainter,
    Set<String> externalLayers = const {},
  }) {
    if (_viewport.viewSize.isEmpty || !_usesTileCache) {
      final layers = LayerNode.flat(_document.layers);
      if (layers == null) {
        _composeLayers(canvas, layerPainter, externalLayers);
        return;
      }
      for (final layer in layers) {
        if (externalLayers.contains(layer.id)) {
          layerPainter?.call(canvas, layer);
        } else {
          paintLayer(canvas, layer, viewSpace: true);
        }
      }
      return;
    }

    _tiles.view = _tileView;
    if (_tiledVersion != _documentVersion ||
        !setEquals(_externalLayers, externalLayers)) {
      _externalLayers = {...externalLayers};
      final layers = LayerNode.flat(_document.layers);
      if (layers != null) {
        _tiles.setSurfaces(
          _tileSurfaces(layers, externalLayers),
          _document.layers,
        );
      } else {
        final plan = FramePlan(
          LayerNode.of(_document.layers),
          activeId: _document.activeLayerId,
          adjustedId: _adjustedLayerId,
          external: externalLayers,
          background: _document.background.transparent
              ? null
              : _document.background.color,
        );
        _tiles.setSurfaces(plan.surfaces, _document.layers, plan: plan);
      }
      _tiledVersion = _documentVersion;
    }
    _tiles.bakeVisible();

    var strokePending = isDrawing && activeLayerVisible;
    final target = _strokeTargetId;
    final plan = _tiles.shownPlan;
    if (plan is FramePlan) {
      final surfaces = _tiles.surfaces;
      void paint(int index, ui.Paint paint) {
        final hasStroke = strokePending && surfaces[index].contains(target);
        if (hasStroke) strokePending = false;
        _paintSurface(
          canvas,
          surfaces[index],
          paint: paint,
          hasStroke: hasStroke,
        );
      }

      LayerNode.composeAll(
        plan.nodes,
        CanvasSink(
          canvas,
          _document.bounds,
          paintContent: (node, layerPaint, fresh) {
            if (surfaces[plan.contentOf(node)].external) {
              _paintExternal(canvas, node.layer, layerPaint, layerPainter);
            } else {
              paint(plan.contentOf(node), layerPaint);
            }
          },
          paintMask: (node) => paint(plan.maskOf(node), ui.Paint()),
        ),
      );
      if (strokePending && !editingMask) paintActiveStroke(canvas);
      _tiles.schedule();
      return;
    }
    for (final surface in _tiles.surfaces) {
      if (surface.external) {
        layerPainter?.call(canvas, surface.layers.single);
        continue;
      }
      final hasStroke = strokePending && surface.contains(target);
      _paintSurface(
        canvas,
        surface,
        paint: surface.paint,
        hasStroke: hasStroke,
      );
      if (hasStroke) strokePending = false;
    }
    // Its layer has been added a moment ago and has no tiles yet.
    if (strokePending && !editingMask) paintActiveStroke(canvas);
    _tiles.schedule();
  }

  /// Paints a document with groups, masks or clipping without tiles.
  void _composeLayers(
    ui.Canvas canvas,
    void Function(ui.Canvas canvas, SketchLayer layer)? layerPainter,
    Set<String> external,
  ) {
    LayerNode.composeAll(
      LayerNode.of(_document.layers),
      CanvasSink(
        canvas,
        _document.bounds,
        paintContent: (node, paint, fresh) {
          final layer = node.layer;
          if (external.contains(layer.id)) {
            _paintExternal(canvas, layer, paint, layerPainter);
            return;
          }
          final apart = !LayerNode.isPlainPaint(paint);
          if (apart) canvas.saveLayer(_document.bounds, paint);
          paintLayer(canvas, _unblended(layer), viewSpace: true);
          if (apart) canvas.restore();
        },
        paintMask: (node) => paintLayer(
          canvas,
          node.layer.mask!.asLayer(node.layer.id),
          viewSpace: true,
        ),
      ),
    );
  }

  /// [layer] as it is painted within its own group.
  static SketchLayer _unblended(SketchLayer layer) =>
      layer.copyWith(opacity: 1, blendMode: LayerBlendMode.normal);

  void _paintExternal(
    ui.Canvas canvas,
    SketchLayer layer,
    ui.Paint paint,
    void Function(ui.Canvas canvas, SketchLayer layer)? layerPainter,
  ) {
    final apart = !LayerNode.isPlainPaint(paint);
    if (apart) canvas.saveLayer(_document.bounds, paint);
    layerPainter?.call(canvas, _unblended(layer));
    if (apart) canvas.restore();
  }

  /// Tints what the mask that is being painted hides.
  void paintMaskOverlay(ui.Canvas canvas) {
    final layer = activeLayer;
    if (!_showMaskOverlay || layer == null || !editingMask) return;
    final mask = layer.mask!;
    canvas
      ..saveLayer(
        _document.bounds,
        ui.Paint()..colorFilter = mask.overlayFilter,
      )
      ..drawPaint(ui.Paint()..color = CanvasSink.maskFill(mask));
    final content = mask.asLayer(layer.id);
    final plan = _tiles.shownPlan;
    if (_usesTileCache && plan is FramePlan) {
      for (final surface in _tiles.surfaces) {
        if (!surface.contains(content.id)) continue;
        _paintSurface(canvas, surface, paint: ui.Paint(), hasStroke: isDrawing);
      }
    } else if (!_usesTileCache) {
      paintLayer(canvas, content, viewSpace: true);
    }
    canvas.restore();
  }

  void _paintLayerTiled(ui.Canvas canvas, SketchLayer layer) {
    _tiles.view = _tileView;
    final surface = _tiles.add(TileSurface([layer]));
    _tiledVersion = _documentVersion;
    _tiles.bakeVisible();
    _paintSurface(
      canvas,
      surface,
      paint: surface.paint,
      hasStroke: isDrawing && layer.id == _strokeTargetId,
    );
    _tiles.schedule();
  }

  void _paintSurface(
    ui.Canvas canvas,
    TileSurface surface, {
    required ui.Paint paint,
    required bool hasStroke,
  }) {
    if (kPerfDiagnostics) {
      _perf?.recordLayerPath(DebugRenderPath.tiles, cacheHit: true);
    }
    if (!hasStroke) {
      _tiles.draw(canvas, surface, paint);
      return;
    }
    // The tiles hold the finished alpha of the layer. Only a stroke that
    // blends with it, or a layer that is composited as a whole, needs a group.
    final grouped =
        _strokeKeepsAlpha ||
        _active?.brush.tool == EditorTool.eraser ||
        !LayerNode.isPlainPaint(paint);
    if (grouped) canvas.saveLayer(_document.bounds, paint);
    _tiles.draw(canvas, surface, grouped ? ui.Paint() : paint);
    paintActiveStroke(canvas);
    if (grouped) canvas.restore();
  }

  Object _currentScreenViewKey() => (
    _viewport.origin,
    _viewport.rotation,
    _viewport.scale,
    _viewport.viewSize,
    devicePixelRatio,
  );

  bool _screenCoversVisibleDoc(_LayerCache cache, ui.Rect visibleDoc) {
    if (cache.screen == null || visibleDoc.isEmpty) return false;
    final covered = cache.screenVisibleDocRect;
    const tol = 2.0;
    return covered.left <= visibleDoc.left + tol &&
        covered.top <= visibleDoc.top + tol &&
        covered.right >= visibleDoc.right - tol &&
        covered.bottom >= visibleDoc.bottom - tol;
  }

  void _paintStrokesCulled(
    ui.Canvas canvas,
    Iterable<Stroke> strokes,
    ui.Rect? visibleRect,
  ) {
    final cull = visibleRect != null && !visibleRect.isEmpty;
    for (final stroke in strokes) {
      if (cull && !stroke.bounds.overlaps(visibleRect)) continue;
      StrokeRenderer.paint(canvas, stroke);
    }
  }

  /// Composites one layer for the editor.
  ///
  /// A flattened image with no pending vector strokes is already eraser-safe:
  /// its alpha contains the eraser result. Such a layer can be drawn directly,
  /// even with opacity, without an offscreen saveLayer. Layers with pending
  /// strokes or the active in-progress stroke still need isolation.
  ///
  /// With [viewSpace] the canvas carries the editor's view transform, which
  /// allows drawing from a snapshot made of physical screen pixels.
  void paintLayer(
    ui.Canvas canvas,
    SketchLayer layer, {
    bool viewSpace = false,
  }) {
    if (!layer.visible || layer.opacity <= 0.001) return;
    if (viewSpace && !_viewport.viewSize.isEmpty && _usesTileCache) {
      _paintLayerTiled(canvas, layer);
      return;
    }
    final cache = _ensureCache(layer);
    final hasActiveStroke = isDrawing && layer.id == _strokeTargetId;
    final visibleDoc = viewSpace
        ? _document.bounds.intersect(_viewport.visibleDocumentRect)
        : ui.Rect.zero;

    if (viewSpace && !_usesTileCache && !_budget.cachedCompositing) {
      // Fast pure-vector path for light desktop documents: stays razor-sharp
      // even mid-zoom with zero tile memory overhead.
      final isolatesStroke =
          hasActiveStroke &&
          (_strokeKeepsAlpha || _active?.brush.tool == EditorTool.eraser);
      final needsSaveLayer =
          isolatesStroke ||
          layer.opacity < 0.999 ||
          layer.blendMode != LayerBlendMode.normal ||
          layer.needsIsolation;
      if (needsSaveLayer) {
        canvas.saveLayer(
          _document.bounds,
          DocumentRenderer.compositePaint(layer),
        );
      }
      if (kPerfDiagnostics) {
        _perf?.recordLayerPath(DebugRenderPath.vector, cacheHit: false);
      }
      _paintLayerContent(canvas, cache, false, visibleRect: visibleDoc);
      if (hasActiveStroke) paintActiveStroke(canvas);
      if (needsSaveLayer) canvas.restore();
      return;
    }

    // During pan/zoom/rotate, reuse the cached screen snapshot as a proxy when
    // it still covers the visible document (or for heavy layers on desktop),
    // avoiding expensive vector replays during interactive gestures.
    if (viewSpace &&
        _viewMoving &&
        (_budget.cachedCompositing || _isGestureProxyLayer(cache)) &&
        cache.screen != null &&
        _screenCoversVisibleDoc(cache, visibleDoc)) {
      if (cache.pending.isEmpty && !hasActiveStroke) {
        if (kPerfDiagnostics) {
          _perf?.recordLayerPath(DebugRenderPath.screenCache, cacheHit: true);
        }
        _drawScreenProxy(canvas, cache, DocumentRenderer.compositePaint(layer));
        return;
      }
      final isolatesStroke =
          hasActiveStroke &&
          (!_budget.cachedCompositing ||
              _strokeKeepsAlpha ||
              _active?.brush.tool == EditorTool.eraser);
      final needsSaveLayer =
          isolatesStroke ||
          layer.opacity < 0.999 ||
          layer.blendMode != LayerBlendMode.normal ||
          layer.needsIsolation;
      if (needsSaveLayer) {
        canvas.saveLayer(
          _document.bounds,
          DocumentRenderer.compositePaint(layer),
        );
      }
      if (kPerfDiagnostics) {
        _perf?.recordLayerPath(DebugRenderPath.screenCache, cacheHit: true);
      }
      _drawScreenProxy(canvas, cache, ui.Paint());
      _paintStrokesCulled(canvas, cache.pending, visibleDoc);
      if (hasActiveStroke) paintActiveStroke(canvas);
      if (needsSaveLayer) canvas.restore();
      return;
    }

    // Cached compositing: a document raster is as sharp as the screen needs
    // until it is magnified, and stands in for the vectors while the view moves.
    var compose =
        viewSpace &&
        (_budget.cachedCompositing ||
            (_viewMoving && _isGestureProxyLayer(cache))) &&
        (_viewMoving || _documentRasterIsSharp);
    // Layers the raster budget leaves out keep using screen snapshots.
    if (compose &&
        !_viewMoving &&
        cache.image == null &&
        !_shouldRasterize(layer, cache, force: true)) {
      compose = false;
    }
    if (compose && !_viewMoving) cache.releaseScreen();
    final screen = viewSpace && !compose ? _screenSnapshot(layer, cache) : null;

    if (screen != null && cache.pending.isEmpty && !hasActiveStroke) {
      if (kPerfDiagnostics) {
        _perf?.recordLayerPath(DebugRenderPath.screenCache, cacheHit: true);
      }
      _drawScreen(canvas, screen, DocumentRenderer.compositePaint(layer));
      return;
    }

    // In viewSpace, a 1x document-resolution raster is visibly blurry when it
    // is magnified; unless [compose] applies, prefer vector replay whenever
    // cache.base is available.
    final useDocumentRaster = compose || (!viewSpace && _rasterPreview);

    if (screen == null &&
        useDocumentRaster &&
        (cache.image == null || cache.imageStale) &&
        cache.base != null &&
        (compose || !hasActiveStroke) &&
        _shouldRasterize(layer, cache, force: !compose || _viewMoving)) {
      cache.image?.dispose();
      cache.image = _rasterize(cache);
      cache.imageStale = false;
      cache.previewOnly = !compose;
    }

    if (screen == null &&
        (useDocumentRaster || cache.base == null) &&
        cache.image != null &&
        !cache.imageStale &&
        cache.pending.isEmpty &&
        !hasActiveStroke) {
      if (kPerfDiagnostics) {
        _perf?.recordLayerPath(DebugRenderPath.documentRaster, cacheHit: true);
      }
      final image = cache.image!;
      final paint = DocumentRenderer.compositePaint(layer)
        ..filterQuality = _imageQuality(image);
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        _document.bounds,
        paint,
      );
      return;
    }

    // Ink over an opaque normal layer looks the same without its own group,
    // which saves a full-screen offscreen pass on every frame of a stroke.
    final isolatesStroke =
        hasActiveStroke &&
        (!_budget.cachedCompositing ||
            _strokeKeepsAlpha ||
            _active?.brush.tool == EditorTool.eraser);
    final needsSaveLayer =
        isolatesStroke ||
        layer.opacity < 0.999 ||
        layer.blendMode != LayerBlendMode.normal ||
        layer.needsIsolation;
    if (needsSaveLayer) {
      canvas.saveLayer(
        _document.bounds,
        DocumentRenderer.compositePaint(layer),
      );
    }
    if (screen != null) {
      if (kPerfDiagnostics) {
        _perf?.recordLayerPath(DebugRenderPath.screenCache, cacheHit: true);
      }
      _drawScreen(canvas, screen, ui.Paint());
      _paintStrokesCulled(canvas, cache.pending, visibleDoc);
    } else {
      if (kPerfDiagnostics) {
        final rasterHit =
            cache.image != null &&
            !cache.imageStale &&
            (useDocumentRaster || cache.base == null);
        _perf?.recordLayerPath(
          rasterHit ? DebugRenderPath.documentRaster : DebugRenderPath.vector,
          cacheHit: rasterHit,
        );
      }
      _paintLayerContent(
        canvas,
        cache,
        useDocumentRaster,
        visibleRect: viewSpace ? visibleDoc : null,
      );
    }
    if (hasActiveStroke) paintActiveStroke(canvas);
    if (needsSaveLayer) canvas.restore();
  }

  /// The snapshot matching the current view, made on demand while drawing.
  /// Null while the view moves, without vectors or when over the budget.
  ui.Image? _screenSnapshot(SketchLayer layer, _LayerCache cache) {
    final size = _viewport.viewSize;
    if (_viewMoving || cache.base == null || size.isEmpty) return null;
    final dpr = devicePixelRatio;
    final view = _currentScreenViewKey();
    if (cache.screen != null && cache.screenView == view) return cache.screen;
    cache.releaseScreen();
    // Where every frame is rasterized anew, idle frames need the snapshot too.
    // On desktop, heavy layers also keep a screen snapshot so subsequent
    // settled/drawing/zoom frames avoid replaying hundreds of strokes.
    if (!_rasterPreview &&
        !_budget.cachedCompositing &&
        !_isGestureProxyLayer(cache)) {
      return null;
    }

    final width = (size.width * dpr).ceil();
    final height = (size.height * dpr).ceil();
    var used = 0;
    for (final other in _caches.values) {
      if (other.screenView != view) other.releaseScreen();
      final image = other.screen;
      if (image != null) used += image.width * image.height * 4;
    }
    if (used + width * height * 4 > _budget.maxScreenCacheBytes) return null;

    final Stopwatch? sw = kPerfDiagnostics ? (Stopwatch()..start()) : null;
    final visibleDoc = _document.bounds.intersect(
      _viewport.visibleDocumentRect,
    );
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    _applyViewTransform(canvas, dpr);
    if (cache.bakedStrokeCount > 0 &&
        cache.bakedStrokeCount <= layer.strokes.length) {
      _paintStrokesCulled(
        canvas,
        layer.strokes.take(cache.bakedStrokeCount),
        visibleDoc,
      );
    } else {
      cache.paintVectors(canvas);
    }
    final picture = recorder.endRecording();
    cache.screen = picture.toImageSync(width, height);
    cache.screenView = view;
    cache.screenOrigin = _viewport.origin;
    cache.screenScale = _viewport.scale;
    cache.screenRotation = _viewport.rotation;
    cache.screenDpr = dpr;
    cache.screenVisibleDocRect = visibleDoc;
    picture.dispose();
    if (kPerfDiagnostics && sw != null) {
      sw.stop();
      _perf?.recordSnapshotBuild(sw.elapsedMicroseconds / 1000.0);
    }
    return cache.screen;
  }

  /// Draws a screen snapshot onto a canvas that carries the view transform.
  void _drawScreen(ui.Canvas canvas, ui.Image image, ui.Paint paint) {
    final width = image.width.toDouble();
    final height = image.height.toDouble();
    canvas
      ..save()
      ..scale(1 / _viewport.scale)
      ..rotate(-_viewport.rotation)
      ..translate(-_viewport.origin.dx, -_viewport.origin.dy)
      ..drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, width, height),
        ui.Rect.fromLTWH(
          0,
          0,
          width / devicePixelRatio,
          height / devicePixelRatio,
        ),
        paint..filterQuality = ui.FilterQuality.low,
      )
      ..restore();
  }

  /// Draws a previously captured screen snapshot mapped back into document space.
  void _drawScreenProxy(ui.Canvas canvas, _LayerCache cache, ui.Paint paint) {
    final image = cache.screen!;
    final width = image.width.toDouble();
    final height = image.height.toDouble();
    canvas
      ..save()
      ..scale(1 / cache.screenScale)
      ..rotate(-cache.screenRotation)
      ..translate(-cache.screenOrigin.dx, -cache.screenOrigin.dy)
      ..drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, width, height),
        ui.Rect.fromLTWH(
          0,
          0,
          width / cache.screenDpr,
          height / cache.screenDpr,
        ),
        paint..filterQuality = ui.FilterQuality.low,
      )
      ..restore();
  }

  void _applyViewTransform(ui.Canvas canvas, double dpr) {
    canvas
      ..scale(dpr)
      ..translate(_viewport.origin.dx, _viewport.origin.dy)
      ..rotate(_viewport.rotation)
      ..scale(_viewport.scale);
  }

  /// Resolution of document rasters relative to the document. Canvases over the
  /// raster limit get a reduced one, used only for cached compositing.
  double get _rasterScale => math.min(
    1.0,
    maxRasterDimension / math.max(_document.width, _document.height),
  );

  bool get _documentRasterIsSharp =>
      _viewport.scale * devicePixelRatio <= _rasterScale * 1.05;

  ui.FilterQuality _imageQuality(ui.Image image) {
    // Plain bilinear sampling shimmers when shrinking below half size.
    final shrunk =
        _budget.cachedCompositing &&
        _viewport.scale * devicePixelRatio * _document.width <
            image.width * 0.5;
    return shrunk ? ui.FilterQuality.medium : ui.FilterQuality.low;
  }

  ui.Image _rasterize(_LayerCache cache) {
    final scale = _rasterScale;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    if (scale != 1) canvas.scale(scale);
    cache.paintVectors(canvas);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      math.max(1, (_document.width * scale).round()),
      math.max(1, (_document.height * scale).round()),
    );
    picture.dispose();
    return image;
  }

  /// Appends the pending strokes of [cache] to its picture and active raster
  /// without replaying what is already in them.
  void _bake(_LayerCache cache) {
    // Heavy layers keep the strokes sharp as vectors until they are rebuilt.
    if (cache.pending.isEmpty || cache.heavy) return;
    final Stopwatch? sw = kPerfDiagnostics ? (Stopwatch()..start()) : null;
    final bakedCount = cache.pending.length;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    for (final stroke in cache.pending) {
      StrokeRenderer.paint(canvas, stroke);
    }
    final strokes = recorder.endRecording();
    cache.pending.clear();
    cache.bakedStrokeCount += bakedCount;

    final screen = cache.screen;
    if (screen != null && cache.screenView == _currentScreenViewKey()) {
      cache.screen = _paintedOver(screen, (canvas) {
        _applyViewTransform(canvas, devicePixelRatio);
        canvas.drawPicture(strokes);
      });
      if (cache.image != null) cache.imageStale = true;
    } else {
      final image = cache.image;
      if (image != null && !cache.imageStale) {
        cache.image = _paintedOver(image, (canvas) {
          canvas.scale(
            image.width / _document.width,
            image.height / _document.height,
          );
          canvas.drawPicture(strokes);
        });
      } else if (image != null) {
        cache.imageStale = true;
      }
    }

    if (cache.base == null) {
      cache.base = strokes;
    } else {
      cache.extras.add(strokes);
    }
    if (kPerfDiagnostics && sw != null) {
      sw.stop();
      _perf?.recordBake(sw.elapsedMicroseconds / 1000.0);
    }
  }

  /// A copy of [image] with [paint] on top; disposes [image].
  ui.Image _paintedOver(ui.Image image, void Function(ui.Canvas) paint) {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)
      ..drawImage(image, ui.Offset.zero, ui.Paint());
    paint(canvas);
    final picture = recorder.endRecording();
    final next = picture.toImageSync(image.width, image.height);
    picture.dispose();
    image.dispose();
    return next;
  }

  void _paintLayerContent(
    ui.Canvas canvas,
    _LayerCache cache,
    bool preferRaster, {
    ui.Rect? visibleRect,
  }) {
    final image = cache.image;
    if (image != null &&
        !cache.imageStale &&
        (preferRaster || cache.base == null)) {
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        _document.bounds,
        ui.Paint()..filterQuality = _imageQuality(image),
      );
    } else {
      cache.paintVectors(canvas);
    }
    _paintStrokesCulled(canvas, cache.pending, visibleRect);
  }

  _LayerCache _ensureCache(SketchLayer layer) {
    var cache = _caches[layer.id];
    if (cache == null || !identical(cache.strokesRef, layer.strokes)) {
      cache ??= _LayerCache(layer.strokes);
      _caches[layer.id] = cache;
      _rebuildCache(layer, cache);
    }
    return cache;
  }

  int _pointCount(SketchLayer layer, [EditorTool? tool]) {
    var count = 0;
    for (final stroke in layer.strokes) {
      if (tool != null && stroke.tool != tool) continue;
      count += stroke.points.length;
    }
    return count;
  }

  void _rebuildCache(SketchLayer layer, _LayerCache cache) {
    final Stopwatch? sw = kPerfDiagnostics ? (Stopwatch()..start()) : null;
    cache.dispose();
    cache.base = null;
    cache.image = null;
    cache.imageStale = false;
    cache.previewOnly = false;
    cache.pending.clear();
    cache.strokesRef = layer.strokes;
    cache.strokeCount = layer.strokes.length;
    cache.pointCount = _pointCount(layer);
    cache.bakedStrokeCount = layer.strokes.length;
    cache.heavy = _isHeavy(layer);
    _cacheRebuildCount++;

    if (layer.strokes.isEmpty) return;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    for (final stroke in layer.strokes) {
      StrokeRenderer.paint(canvas, stroke);
    }
    final picture = recorder.endRecording();
    cache.base = picture;

    if (_shouldRasterize(layer, cache)) {
      cache.image = _rasterize(cache);
      // Heavy layers (e.g. 60k-point airbrush strokes) consume hundreds of MB
      // if kept as raw vector display lists alongside the raster snapshot.
      // A reduced raster cannot replace the vectors.
      if (_rasterScale == 1 && cache.heavy) {
        cache.base?.dispose();
        cache.base = null;
      }
    }
    if (kPerfDiagnostics && sw != null) {
      sw.stop();
      _perf?.recordRebuild(sw.elapsedMicroseconds / 1000.0);
    }
  }

  bool _isHeavy(SketchLayer layer) =>
      _pointCount(layer, EditorTool.airbrush) >= _airbrushPointLimit ||
      _pointCount(layer) >= _vectorPointLimit;

  bool _shouldRasterize(
    SketchLayer layer,
    _LayerCache candidate, {
    bool force = false,
  }) {
    if (!force &&
        layer.strokes.length < _budget.minRasterStrokes &&
        _pointCount(layer) < _budget.minRasterPoints) {
      return false;
    }
    final scale = _rasterScale;
    if (scale < 1 && !_budget.cachedCompositing) return false;

    final bytes = (_document.width * scale * _document.height * scale * 4)
        .round();
    var used = 0;
    for (final cache in _caches.values) {
      if (identical(cache, candidate)) continue;
      final image = cache.image;
      if (image != null) used += image.width * image.height * 4;
    }
    return used + bytes <= maxRasterCacheBytes;
  }

  void _syncCaches() {
    final layers = [
      for (final layer in _document.layers) ...[
        layer,
        ?layer.mask?.asLayer(layer.id),
      ],
    ];
    final liveIds = {for (final layer in layers) layer.id};
    if (!_usesTileCache) {
      _tiles.clear();
      _tiledVersion = -1;
    }

    for (final layer in layers) {
      if (!_usesTileCache) {
        _ensureCache(layer);
      }
    }

    final stale = _caches.keys.where((id) => !liveIds.contains(id)).toList();
    for (final id in stale) {
      _caches.remove(id)?.dispose();
    }
  }

  // ---------------------------------------------------------------------------
  // History
  // ---------------------------------------------------------------------------

  void undo() {
    cancelStroke();
    _history.cancelGroup();
    final restored = _history.undo(_document);
    if (restored == null) return;
    _restoreDocument(restored);
  }

  void redo() {
    cancelStroke();
    _history.cancelGroup();
    final restored = _history.redo(_document);
    if (restored == null) return;
    _restoreDocument(restored);
  }

  void _restoreDocument(SketchDocument document) {
    final previous = _document;
    if (previous.activeLayerId != document.activeLayerId) _maskTargetId = null;
    _document = document;
    _followCanvasSize(previous);
    _documentVersion++;
    _syncCaches();
    canvasTick.ping();
    notifyListeners();
    unawaited(_loadImages());
  }

  void beginHistoryGroup(String label) {
    _history.beginGroup(_document, label);
  }

  void endHistoryGroup() {
    _history.endGroup(_document);
  }

  // ---------------------------------------------------------------------------
  // Layers
  // ---------------------------------------------------------------------------

  void setActiveLayer(String id) {
    if (_document.activeLayerId == id || _document.layerById(id) == null) {
      return;
    }
    _setDocument(_document.copyWith(activeLayerId: id), historyLabel: null);
  }

  void addLayer({String? name}) {
    final layer = SketchLayer(
      id: newId(),
      name: name == null ? _nextLayerName() : _uniqueLayerName(name),
      visible: true,
      locked: false,
      opacity: 1,
      strokes: const [],
    );
    final layers = LayerTree.insertAbove(
      _document.layers,
      _document.activeLayerId,
      [layer],
    );
    _setDocument(
      _document.copyWith(
        layers: layers,
        activeLayerId: layer.id,
        updatedAt: DateTime.now(),
      ),
      historyLabel: 'Add layer',
    );
  }

  /// Copies a layer, or a group with everything in it, to the place above it.
  void duplicateLayer(String id) {
    final index = _document.indexOfLayer(id);
    if (index < 0) return;
    final source = _document.layers[index];
    final sources = LayerTree.block(_document.layers, index);
    final ids = {for (final layer in sources) layer.id: newId()};
    final copies = [
      for (final layer in sources)
        layer
            .withParent(ids[layer.parentId] ?? layer.parentId)
            .copyWith(
              id: ids[layer.id],
              name: layer.id == id
                  ? _uniqueLayerName('${source.name} copy')
                  : null,
            ),
    ];
    _setDocument(
      _document.copyWith(
        layers: LayerTree.insertAbove(
          _document.layers,
          id,
          copies,
          beside: true,
        ),
        activeLayerId: copies.last.id,
        updatedAt: DateTime.now(),
      ),
      historyLabel: 'Duplicate layer',
    );
  }

  /// Whether a layer remains when [id] is deleted with its contents.
  bool canDeleteLayer(String id) {
    final index = _document.indexOfLayer(id);
    if (index < 0) return false;
    final gone = LayerTree.block(_document.layers, index);
    int layersIn(List<SketchLayer> list) =>
        list.where((l) => !l.isGroup).length;
    return layersIn(_document.layers) > layersIn(gone);
  }

  /// Deletes a layer, or a group with everything in it.
  bool deleteLayer(String id) {
    if (!canDeleteLayer(id)) return false;
    cancelStroke();
    final index = _document.indexOfLayer(id);
    final start = LayerTree.blockStart(_document.layers, index);
    final layers = [..._document.layers]..removeRange(start, index + 1);
    final below = layers.take(start).where((l) => !l.isGroup).lastOrNull;
    _setDocument(
      _document.copyWith(
        layers: layers,
        activeLayerId: layers.any((l) => l.id == _document.activeLayerId)
            ? null
            : (below ?? layers.firstWhere((l) => !l.isGroup)).id,
        updatedAt: DateTime.now(),
      ),
      historyLabel: 'Delete layer',
    );
    return true;
  }

  // --- Groups ---------------------------------------------------------------

  static SketchLayer _newGroup(String name) => SketchLayer(
    id: newId(),
    name: name,
    visible: true,
    locked: false,
    opacity: 1,
    strokes: const [],
    isGroup: true,
  );

  /// Adds an empty group above the active layer and makes it active. False
  /// when groups are nested too deeply there.
  bool addGroup({required String name}) {
    final group = _newGroup(_uniqueLayerName(name));
    final layers = LayerTree.insertAbove(
      _document.layers,
      _document.activeLayerId,
      [group],
    );
    final added = layers.firstWhere((l) => l.id == group.id);
    if (LayerTree.depthOf(layers, added) >= kMaxGroupDepth) return false;
    _setDocument(
      _document.copyWith(
        layers: layers,
        activeLayerId: group.id,
        updatedAt: DateTime.now(),
      ),
      historyLabel: 'Add group',
    );
    return true;
  }

  /// Puts the layers and groups [ids] into a new group. False when that is
  /// nested too deeply.
  bool groupLayers(Set<String> ids, {required String name}) => _arrange(
    LayerTree.group(_document.layers, ids, _newGroup(_uniqueLayerName(name))),
    'Group layers',
  );

  /// Removes a group but keeps what is in it.
  bool ungroupLayer(String id) {
    final layers = LayerTree.ungroup(_document.layers, id);
    if (layers == null || !layers.any((l) => !l.isGroup)) return false;
    if (_document.activeLayerId != id) return _arrange(layers, 'Ungroup');
    final top = _document.layers.lastWhere(
      (l) => l.parentId == id,
      orElse: () => layers.lastWhere((l) => !l.isGroup),
    );
    _setDocument(
      _document.copyWith(
        layers: layers,
        activeLayerId: top.id,
        updatedAt: DateTime.now(),
      ),
      historyLabel: 'Ungroup',
    );
    return true;
  }

  /// Moves [id] with its contents next to or into [targetId]. False when that
  /// is impossible or changes nothing.
  bool moveLayerTo(String id, String targetId, LayerDrop place) => _arrange(
    LayerTree.move(_document.layers, id, targetId, place),
    'Reorder layers',
  );

  /// Takes a layer out of its group, to the place above it.
  bool moveOutOfGroup(String id) {
    final parentId = _document.layerById(id)?.parentId;
    return parentId != null && moveLayerTo(id, parentId, LayerDrop.above);
  }

  bool _arrange(List<SketchLayer>? layers, String label) {
    if (layers == null) return false;
    _setDocument(
      _document.copyWith(layers: layers, updatedAt: DateTime.now()),
      historyLabel: label,
    );
    return true;
  }

  void setGroupCollapsed(String id, bool collapsed) {
    final group = _document.layerById(id);
    if (group == null || group.collapsed == collapsed) return;
    _setDocument(_document.withLayer(group.copyWith(collapsed: collapsed)));
  }

  // --- Masks and clipping ---------------------------------------------------

  void _setMask(SketchLayer layer, LayerMask? mask, String label) {
    cancelStroke();
    _setDocument(
      _document
          .withLayer(layer.withMask(mask))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: label,
    );
  }

  /// Gives a layer without one a [mask], which is then what is painted on.
  void addMask(String id, LayerMask mask) {
    final layer = _document.layerById(id);
    if (layer == null || layer.mask != null) return;
    commitPreview?.call();
    cancelStroke();
    _setDocument(
      _document
          .withLayer(_document.layerById(id)!.withMask(mask))
          .copyWith(activeLayerId: id, updatedAt: DateTime.now()),
      historyLabel: 'Add mask',
    );
    setEditingMask(true);
  }

  /// Gives a layer a mask that only reveals what is selected.
  Future<bool> addMaskFromSelection(String id) async {
    if (rasterBusy.value || isDrawing) return false;
    commitPreview?.call();
    final region = selectedRegion?.call();
    if (region == null || _document.layerById(id)?.mask != null) return false;
    rasterBusy.value = true;
    final version = _documentVersion;
    try {
      final item = await filledRegion(_document, region);
      if (item == null || _disposed || _documentVersion != version) {
        return false;
      }
      await RasterImageCache.main.load([..._document.rasterItems, item]);
      if (_disposed || _documentVersion != version) return false;
      addMask(id, LayerMask.hideAll.copyWith(strokes: [item]));
      return true;
    } finally {
      if (!_disposed) rasterBusy.value = false;
    }
  }

  void deleteMask(String id) {
    final layer = _document.layerById(id);
    if (layer?.mask == null) return;
    _setMask(layer!, null, 'Delete mask');
  }

  void toggleMaskEnabled(String id) {
    final layer = _document.layerById(id);
    final mask = layer?.mask;
    if (mask == null) return;
    _setMask(layer!, mask.copyWith(enabled: !mask.enabled), 'Mask on or off');
  }

  void invertMask(String id) {
    final layer = _document.layerById(id);
    final mask = layer?.mask;
    if (mask == null) return;
    _setMask(layer!, mask.copyWith(inverted: !mask.inverted), 'Invert mask');
  }

  /// Removes from the layer what its mask hides, and the mask. A group becomes
  /// a layer by that.
  Future<LayerMergeResult> applyMask(String id) async {
    commitPreview?.call();
    final layer = _document.layerById(id);
    final mask = layer?.activeMask;
    if (layer == null || mask == null) return LayerMergeResult.nothing;
    if (mask.strokes.isEmpty && mask.idleValue == 255 ||
        !layer.isGroup && layer.strokes.isEmpty) {
      deleteMask(id);
      return LayerMergeResult.success;
    }
    final block = LayerTree.block(_document.layers, _document.indexOfLayer(id));
    final blocked = _mergeBlock(block, [layer]);
    if (blocked != null) return blocked;
    return _merge(
      [
        ...block.take(block.length - 1),
        layer.copyWith(
          opacity: 1,
          blendMode: LayerBlendMode.normal,
          clipped: false,
        ),
      ],
      merged: layer.withMask(null).copyWith(isGroup: false, collapsed: false),
      label: 'Apply mask',
    );
  }

  /// Whether [id] has something below it that it could be clipped to.
  bool canClipLayer(String id) =>
      LayerTree.siblingBelow(_document.layers, id) != null;

  void toggleLayerClipped(String id) {
    final layer = _document.layerById(id);
    if (layer == null || !layer.clipped && !canClipLayer(id)) return;
    cancelStroke();
    _setDocument(
      _document
          .withLayer(layer.copyWith(clipped: !layer.clipped))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: 'Clip layer',
    );
  }

  void renameLayer(String id, String name) {
    final layer = _document.layerById(id);
    final trimmed = name.trim();
    if (layer == null || trimmed.isEmpty || trimmed == layer.name) return;
    _setDocument(
      _document
          .withLayer(layer.copyWith(name: trimmed))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: 'Rename layer',
    );
  }

  void toggleLayerVisibility(String id) {
    final layer = _document.layerById(id);
    if (layer == null) return;
    _setDocument(
      _document
          .withLayer(layer.copyWith(visible: !layer.visible))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: 'Layer visibility',
    );
  }

  void toggleLayerLock(String id) {
    final layer = _document.layerById(id);
    if (layer == null) return;
    _setDocument(
      _document
          .withLayer(layer.copyWith(locked: !layer.locked))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: 'Layer lock',
    );
  }

  void setLayerBlendMode(String id, LayerBlendMode mode) {
    final layer = _document.layerById(id);
    if (layer == null || layer.blendMode == mode) return;
    _setDocument(
      _document
          .withLayer(layer.copyWith(blendMode: mode))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: 'Layer blend mode',
    );
  }

  void toggleAlphaLock(String id) {
    final layer = _document.layerById(id);
    if (layer == null) return;
    cancelStroke();
    _setDocument(
      _document
          .withLayer(layer.copyWith(alphaLock: !layer.alphaLock))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: 'Alpha lock',
    );
  }

  void setLayerOpacity(String id, double opacity, {bool recordHistory = true}) {
    final layer = _document.layerById(id);
    if (layer == null) return;
    final next = opacity.clamp(0.0, 1.0).toDouble();
    if ((layer.opacity - next).abs() < 0.0001) return;
    _adjustedLayerId = id;
    if (!recordHistory) {
      _beginInteractivePreview();
      _scheduleQualityRefresh();
    }
    _setDocument(
      _document
          .withLayer(layer.copyWith(opacity: next))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: recordHistory ? 'Layer opacity' : null,
    );
  }

  void clearLayer(String id) {
    final layer = _document.layerById(id);
    if (layer == null || layer.strokes.isEmpty) return;
    if (_document.isLocked(layer)) return;
    _setDocument(
      _document
          .withLayer(layer.copyWith(strokes: const []))
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: 'Clear layer',
    );
  }

  void clearCanvas() {
    if (_document.isEmpty) return;
    cancelStroke();
    var changed = false;
    final layers = <SketchLayer>[];
    for (final layer in _document.layers) {
      if (!_document.isLocked(layer) && layer.strokes.isNotEmpty) {
        layers.add(layer.copyWith(strokes: const []));
        changed = true;
      } else {
        layers.add(layer);
      }
    }
    if (!changed) return;
    _setDocument(
      _document.copyWith(layers: layers, updatedAt: DateTime.now()),
      historyLabel: 'Clear canvas',
    );
  }

  /// What becomes one layer when [id] is merged down, and the layer it goes
  /// into. Clipped layers keep their look only together with what they are
  /// clipped to.
  ({List<SketchLayer> roots, List<SketchLayer> sources, SketchLayer into})?
  _mergeDownPlan(String id) {
    final layers = _document.layers;
    final upper = _document.layerById(id);
    final lower = LayerTree.siblingBelow(layers, id);
    if (upper == null || lower == null) return null;
    final roots = upper.clipped
        ? [lower, upper]
        : [
            ...LayerTree.clipUnit(layers, lower.id),
            ...LayerTree.clipUnit(layers, id),
          ];
    return (
      roots: roots,
      sources: [
        for (final root in roots) ...[
          ...LayerTree.block(
            layers,
            _document.indexOfLayer(root.id),
          ).where((l) => l.id != root.id),
          // Both clipped to the same layer, which is not part of this.
          lower.clipped && upper.clipped ? root.copyWith(clipped: false) : root,
        ],
      ],
      into: roots.first,
    );
  }

  /// Why [roots], of which [sources] are all entries, cannot be merged.
  LayerMergeResult? _mergeBlock(
    List<SketchLayer> sources,
    List<SketchLayer> roots,
  ) {
    if (!roots.every(_document.isShown)) return LayerMergeResult.layerHidden;
    if (sources.any(_document.isLocked)) return LayerMergeResult.layerLocked;
    return null;
  }

  LayerMergeResult previewMergeDown(String id) {
    final plan = _mergeDownPlan(id);
    if (plan == null) return LayerMergeResult.noLayerBelow;
    return _mergeBlock(plan.sources, plan.roots) ?? LayerMergeResult.success;
  }

  /// Whether the strokes of [sources] can simply be put into one list. Else
  /// they must become an image to keep their look: masks, blend modes and
  /// opacity apply to a layer as a whole, and erasers, under-fills or
  /// alpha-locked strokes of an upper layer would reach into the lower ones.
  static bool _canJoin(List<SketchLayer> sources) {
    final layers = LayerNode.flat(sources);
    return layers != null &&
        layers.every(
          (l) => l.blendMode == LayerBlendMode.normal && l.opacity > 0.9999,
        ) &&
        layers.skip(1).every((l) => !l.needsIsolation);
  }

  /// Whether merging [id] down turns the layers into an image.
  bool mergeDownMakesImage(String id) {
    final plan = _mergeDownPlan(id);
    return plan != null && !_canJoin(plan.sources);
  }

  Future<LayerMergeResult> mergeDown(String id) async {
    commitPreview?.call();
    final plan = _mergeDownPlan(id);
    if (plan == null) return LayerMergeResult.noLayerBelow;
    final blocked = _mergeBlock(plan.sources, plan.roots);
    if (blocked != null) return blocked;
    return _merge(
      plan.sources,
      merged: _mergedInto(plan.into),
      label: 'Merge layer down',
    );
  }

  /// Takes the place of [layer], with its opacity, mask and the like baked in.
  static SketchLayer _mergedInto(SketchLayer layer) => SketchLayer(
    id: layer.id,
    name: layer.name,
    visible: true,
    locked: false,
    opacity: 1,
    strokes: const [],
    alphaLock: layer.alphaLock,
    parentId: layer.parentId,
    clipped: layer.clipped,
  );

  List<SketchLayer> _membersOf(String groupId) => [
    for (final layer in _document.layers)
      if (LayerTree.isInside(_document.layers, layer, groupId)) layer,
  ];

  /// Whether merging the group [id] turns it into an image.
  bool mergeGroupMakesImage(String id) => !_canJoin(_membersOf(id));

  /// Turns a group into one layer that keeps its opacity, blend mode and mask.
  Future<LayerMergeResult> mergeGroup(String id) async {
    commitPreview?.call();
    final group = _document.layerById(id);
    if (group == null || !group.isGroup) return LayerMergeResult.nothing;
    final members = _membersOf(id);
    if (members.every((l) => l.isGroup)) return LayerMergeResult.nothing;
    final blocked = _mergeBlock([...members, group], [group]);
    if (blocked != null) return blocked;
    return _merge(
      members,
      merged: group.copyWith(isGroup: false, collapsed: false),
      label: 'Merge group',
    );
  }

  /// Flattens the visible layers into the active one, or, with [copyName],
  /// into a new top layer while the originals are only hidden.
  Future<LayerMergeResult> mergeVisible({String? copyName}) async {
    commitPreview?.call();
    final layers = _document.layers;
    final sources = [
      for (final layer in layers)
        if (_document.isShown(layer)) layer,
    ];
    final visible = sources.where((l) => !l.isGroup).toList();
    if (visible.isEmpty) return LayerMergeResult.nothing;
    if (copyName == null) {
      if (sources.any((l) => l.locked)) return LayerMergeResult.layerLocked;
      if (sources.length == 1 && _canJoin(sources)) {
        return LayerMergeResult.nothing;
      }
    }
    final active = activeLayer;
    final into = active != null && visible.contains(active)
        ? active
        : visible.last;
    if (copyName == null) {
      // Groups stay when something hidden is in them. The result goes above
      // all groups around its place, as nothing may change its look.
      final root = LayerTree.ancestors(layers, into).lastOrNull ?? into;
      return _merge(
        sources,
        merged: _mergedInto(into).withParent(null).copyWith(clipped: false),
        label: 'Merge visible',
        place: (merged) {
          final gone = {for (final layer in visible) layer.id};
          final kept = <SketchLayer>[];
          for (final layer in layers) {
            final emptied =
                layer.isGroup &&
                !kept.any((l) => l.parentId == layer.id) &&
                layers.any((l) => l.parentId == layer.id);
            if (!gone.contains(layer.id) && !emptied) {
              // What it was clipped to may be gone.
              kept.add(layer.clipped ? layer.copyWith(clipped: false) : layer);
            }
            if (layer.id == root.id) kept.add(merged);
          }
          return kept;
        },
      );
    }
    return _merge(
      sources,
      merged: _mergedInto(into)
          .withParent(null)
          .copyWith(
            id: newId(),
            name: _uniqueLayerName(copyName),
            clipped: false,
          ),
      label: 'Merge visible',
      place: (merged) => [
        for (final layer in layers)
          layer.visible && layer.parentId == null
              ? layer.copyWith(visible: false)
              : layer,
        merged,
      ],
    );
  }

  /// Puts the content of [sources] into [merged], which takes the place of the
  /// layer with its id unless [place] says otherwise.
  Future<LayerMergeResult> _merge(
    List<SketchLayer> sources, {
    required SketchLayer merged,
    required String label,
    List<SketchLayer> Function(SketchLayer merged)? place,
  }) async {
    if (rasterBusy.value || isDrawing) return LayerMergeResult.busy;
    final version = _documentVersion;
    final join = _canJoin(sources);
    if (!join && math.max(_document.width, _document.height) > kMaxRasterSide) {
      return LayerMergeResult.tooLarge;
    }

    rasterBusy.value = true;
    try {
      final List<Stroke> strokes;
      if (join) {
        strokes = [
          for (final layer in LayerNode.flat(sources)!) ...layer.strokes,
        ];
      } else {
        final item = await flattenLayers(_document, sources);
        if (_disposed || _documentVersion != version) {
          return LayerMergeResult.outdated;
        }
        strokes = [?item];
      }

      final result = merged.copyWith(
        strokes: List<Stroke>.unmodifiable(strokes),
      );
      final ids = {for (final layer in sources) layer.id};
      final layers =
          place?.call(result) ??
          [
            for (final layer in _document.layers)
              if (layer.id == result.id)
                result
              else if (!ids.contains(layer.id))
                layer,
          ];
      final next = _document.copyWith(
        layers: layers,
        activeLayerId: merged.id,
        updatedAt: DateTime.now(),
      );
      if (next.rasterPixels > rasterPixelBudget &&
          next.rasterPixels > _document.rasterPixels) {
        return LayerMergeResult.overBudget;
      }
      await RasterImageCache.main.load(next.rasterItems);
      if (_disposed || _documentVersion != version) {
        return LayerMergeResult.outdated;
      }
      _setDocument(next, historyLabel: label);
      return LayerMergeResult.success;
    } finally {
      if (!_disposed) rasterBusy.value = false;
    }
  }

  /// Accepts indices for the top-to-bottom list shown in the layers panel.
  /// [newIndex] is expected to be already adjusted for the removed item, as
  /// provided by Flutter's modern `onReorderItem` callback.
  void reorderLayersFromDisplay(int oldIndex, int newIndex) {
    final display = _document.layers.reversed.toList();
    if (oldIndex < 0 || oldIndex >= display.length) return;
    final target = newIndex.clamp(0, display.length - 1).toInt();
    if (target == oldIndex) return;
    moveLayerTo(
      display[oldIndex].id,
      display[target].id,
      target < oldIndex ? LayerDrop.above : LayerDrop.below,
    );
  }

  /// Moves a layer one place up (1) or down (-1), out of its group when it is
  /// the last one there.
  void moveLayer(String id, int direction) {
    final layers = _document.layers;
    final up = direction > 0;
    final target =
        (up
            ? LayerTree.siblingAbove(layers, id)?.id
            : LayerTree.siblingBelow(layers, id)?.id) ??
        _document.layerById(id)?.parentId;
    if (target == null) return;
    moveLayerTo(id, target, up ? LayerDrop.above : LayerDrop.below);
  }
  // ---------------------------------------------------------------------------
  // Document-level operations
  // ---------------------------------------------------------------------------

  void renameDocument(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == _document.name) return;
    _setDocument(
      _document.copyWith(name: trimmed, updatedAt: DateTime.now()),
      historyLabel: null,
    );
  }

  void setBackground(CanvasBackground background) {
    if (background.transparent == _document.background.transparent &&
        background.color.toARGB32() == _document.background.color.toARGB32()) {
      return;
    }
    _setDocument(
      _document.copyWith(background: background, updatedAt: DateTime.now()),
      historyLabel: 'Canvas background',
    );
    // The label above is intentional: changing a canvas background is an
    // artwork-level change and should be undoable.
  }

  Future<Color?> pickColorAt(ui.Offset documentPoint) async {
    if (_pickingColor) return null;
    _pickingColor = true;
    notifyListeners();
    try {
      final color = await DocumentRenderer.samplePixel(
        _document,
        documentPoint,
      );
      if (color != null) {
        setColor(color);
        if (_selectedTool == EditorTool.eyedropper) {
          _selectedTool = _lastDrawingTool;
          notifyListeners();
        }
      }
      return color;
    } finally {
      _pickingColor = false;
      notifyListeners();
    }
  }

  void loadDocument(SketchDocument document, {bool resetViewport = true}) {
    cancelStroke();
    _maskTargetId = null;
    _document = document;
    _documentVersion++;
    _history.clear();
    _viewport.setDocumentSize(document.width, document.height);
    if (resetViewport) _viewport.fit();
    _disposeCaches();
    _syncCaches();
    unawaited(_loadImages());
    _lastZoomPercent = _viewport.zoomPercent;
    zoomPercentNotifier.value = _lastZoomPercent;
    canvasTick.ping();
    notifyListeners();
  }

  void _setDocument(SketchDocument next, {String? historyLabel}) {
    if (identical(next, _document)) return;
    final previous = _document;
    if (previous.activeLayerId != next.activeLayerId) _maskTargetId = null;
    _document = next;
    if (historyLabel != null) _history.record(previous, historyLabel);
    _followCanvasSize(previous);
    _documentVersion++;
    _syncCaches();
    canvasTick.ping();
    notifyListeners();
  }

  String _nextLayerName() {
    final used = _document.layers.map((layer) => layer.name).toSet();
    var index = _document.layers.where((layer) => !layer.isGroup).length + 1;
    while (used.contains('Layer $index')) {
      index++;
    }
    return 'Layer $index';
  }

  String _uniqueLayerName(String base) {
    final used = _document.layers.map((layer) => layer.name).toSet();
    if (!used.contains(base)) return base;
    var index = 2;
    while (used.contains('$base $index')) {
      index++;
    }
    return '$base $index';
  }

  int _seedFor(ui.Offset point) {
    return point.dx.round() * 73856093 ^
        point.dy.round() * 19349663 ^
        DateTime.now().microsecondsSinceEpoch;
  }

  @override
  void dispose() {
    _disposed = true;
    rasterBusy.dispose();
    snap.dispose();
    RasterImageCache.main.clear();
    _active?.dispose();
    _qualityRefreshTimer?.cancel();
    _tiles.dispose();
    for (final cache in _caches.values) {
      cache.dispose();
    }
    _caches.clear();
    canvasTick.dispose();
    zoomPercentNotifier.dispose();
    rotationDegreesNotifier.dispose();
    super.dispose();
  }
}

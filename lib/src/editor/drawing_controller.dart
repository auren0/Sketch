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
import '../models/raster.dart';
import '../models/stroke.dart';
import '../models/text_item.dart';
import '../rendering/document_renderer.dart';
import '../rendering/raster_images.dart';
import '../rendering/stroke_renderer.dart';
import 'bucket_fill.dart';
import 'canvas_viewport.dart';
import 'debug_perf_metrics.dart';
import 'layer_merge.dart';
import 'history.dart';
import 'render_budget.dart';
import 'shape_geometry.dart';
import 'snapping.dart';
import 'selection.dart';
import 'stroke_input.dart';
import 'symmetry.dart';
import 'tile_cache.dart';

/// Repaint-only signal. Pointer samples ping this notifier so the canvas can
/// repaint without rebuilding toolbars, panels or the whole widget tree.
class CanvasInvalidation extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _ActiveStroke {
  _ActiveStroke({
    required this.layerId,
    required this.brush,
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
  final int seed;
  final StrokeSampler sampler;
  final StrokeStabilizer? stabilizer;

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

class _ScreenLayerBuffer {
  ui.Image? image;
  Object? key;
  ui.Offset origin = ui.Offset.zero;
  double scale = 1;
  double rotation = 0;
  double dpr = 1;
  ui.Rect visibleDocRect = ui.Rect.zero;

  int get bytes => image == null ? 0 : image!.width * image!.height * 4;

  void dispose() {
    image?.dispose();
    image = null;
    key = null;
    visibleDocRect = ui.Rect.zero;
  }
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
       _budget = budget ?? RenderBudget.select() {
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
  final DebugRenderTracker? _perf = kPerfDiagnostics ? DebugRenderTracker() : null;

  RenderBudget get renderBudget => _budget;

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
    var screenCacheBytes = _groupBufferBytes;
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
  final TileCacheManager _tiles = TileCacheManager();
  final _ScreenLayerBuffer _belowBuffer = _ScreenLayerBuffer();
  final _ScreenLayerBuffer _aboveBuffer = _ScreenLayerBuffer();
  final _ScreenLayerBuffer _gestureComposite = _ScreenLayerBuffer();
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
  Timer? _tileRebakeTimer;
  Stopwatch? _frameBakeStopwatch;
  int _docStatsVersion = -1;
  bool _docIsHeavyForTiles = false;

  int get _groupBufferBytes =>
      _belowBuffer.bytes + _aboveBuffer.bytes + _gestureComposite.bytes;

  int get _effectiveTileBudgetBytes =>
      math.max(8 * 1024 * 1024, _budget.maxTileCacheBytes - _groupBufferBytes);

  void _invalidateGroupBuffers() {
    _belowBuffer.dispose();
    _aboveBuffer.dispose();
    _gestureComposite.dispose();
  }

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
      _tileRebakeTimer == null &&
      !(_qualityRefreshTimer?.isActive ?? false);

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

  bool get activeLayerVisible => activeLayer?.visible ?? false;
  bool get activeLayerLocked => activeLayer?.locked ?? true;
  bool get canDrawOnActiveLayer =>
      activeLayer != null && activeLayerVisible && !activeLayerLocked;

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
    _onViewMoved();
    _beginInteractivePreview();
    _scheduleQualityRefresh();
    canvasTick.ping();
  }

  void fitToView() {
    _viewport.fit();
    _afterViewportChange(forceNotify: true);
  }

  void resetZoom() {
    _viewport.resetZoom();
    _afterViewportChange(forceNotify: true);
  }

  void _onViewMoved() {
    _viewMoving = true;
    _tileRebakeTimer?.cancel();
    _tileRebakeTimer = null;
  }

  void _afterViewportChange({bool forceNotify = false}) {
    _onViewMoved();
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
    _tileRebakeTimer?.cancel();
    _tileRebakeTimer = null;
    if (_rasterPreview) return;
    _rasterPreview = true;
    canvasTick.ping();
  }

  void _scheduleQualityRefresh() {
    _qualityRefreshTimer?.cancel();
    _qualityRefreshTimer = Timer(const Duration(milliseconds: 350), () {
      _viewMoving = false;
      _viewRescaled = false;
      _gestureComposite.dispose();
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
      _pumpProgressiveTileRebake();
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
    for (final layer in _document.layers.reversed) {
      if (!layer.visible || layer.locked) continue;
      for (final item in layer.strokes.reversed) {
        if (item is TextItem && itemAt([item], point, 0) != null) {
          return (layerId: layer.id, item: item);
        }
      }
    }
    return null;
  }

  /// Adds [item] to the active layer as one undo step.
  bool addText(TextItem item) {
    if (!canDrawOnActiveLayer || item.text.trim().isEmpty) return false;
    _textLook = item.look;
    _commitStrokes(activeLayer!.id, [item], 'Text');
    return true;
  }

  /// Puts [next] in the place of [old], or removes [old] when null or blank.
  /// False when [old] is no longer there to be changed.
  bool replaceText(String layerId, TextItem old, TextItem? next) {
    final layer = _document.layerById(layerId);
    if (layer == null || !layer.visible || layer.locked) return false;
    final index = layer.strokes.indexWhere((item) => identical(item, old));
    if (index < 0) return false;
    final blank = next == null || next.text.trim().isEmpty;
    if (next != null) _textLook = next.look;
    cancelStroke();
    final strokes = [...layer.strokes];
    if (blank) {
      strokes.removeAt(index);
    } else {
      strokes[index] = next;
    }
    _setDocument(
      _document
          .withLayer(
            layer.copyWith(strokes: List<Stroke>.unmodifiable(strokes)),
          )
          .copyWith(updatedAt: DateTime.now()),
      historyLabel: blank ? 'Delete text' : 'Edit text',
    );
    return true;
  }

  void selectSelectionTool() {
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
        layerId: activeLayer!.id,
        kind: shape,
        start: start?.point ?? documentPoint,
        rawStart: documentPoint,
        snapper: snapper,
        color: currentColor,
        settings: shapeSettings,
        transforms: _symmetryTransforms(),
      );
      _viewMoving = false;
      _beginInteractivePreview();
      canvasTick.ping();
      return true;
    }

    final brush = _brushes.specFor(tool);
    final sampler = StrokeSampler(
      smoothing: brush.smoothing,
      spacing: brush.spacing,
      size: brush.size,
    )..begin(documentPoint, pressure, tilt);

    _active = _ActiveStroke(
      layerId: activeLayer!.id,
      brush: brush,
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
      recentBrush: active.brush,
    );
  }

  /// Appends [strokes] to a layer as one undo step.
  void _commitStrokes(
    String layerId,
    List<Stroke> strokes,
    String label, {
    BrushSpec? recentBrush,
  }) {
    final layer = _document.layerById(layerId);
    if (layer == null || strokes.isEmpty) {
      _scheduleQualityRefresh();
      canvasTick.ping();
      return;
    }
    if (layer.alphaLock) {
      strokes = [
        for (final s in strokes) s.isEraser ? s : s.copyWith(atop: true),
      ];
    }

    final newStrokes = List<Stroke>.unmodifiable([
      ...layer.strokes,
      ...strokes,
    ]);
    final newLayer = layer.copyWith(strokes: newStrokes);
    final nextDocument = _document
        .withLayer(newLayer)
        .copyWith(updatedAt: DateTime.now());

    _history.record(_document, label);
    _document = nextDocument;

    final tileState = _tiles.stateFor(layer.id);
    if (identical(tileState.bakedRef, layer.strokes)) {
      tileState.bakedRef = newStrokes;
      tileState.bakedCount = newStrokes.length;
      final grid = tileState.current;
      if (grid != null &&
          grid.matchesScaleAndRotation(
            _viewport.scale,
            _viewport.rotation,
            devicePixelRatio,
          )) {
        final Stopwatch? sw = kPerfDiagnostics ? (Stopwatch()..start()) : null;
        _tiles.paintIncremental(
          tileState,
          grid,
          strokes,
          docBounds: _document.bounds,
        );
        _tiles.releaseFallback(tileState);
        if (kPerfDiagnostics && sw != null) {
          sw.stop();
          _perf?.recordBake(sw.elapsedMicroseconds / 1000.0);
        }
      } else {
        _tiles.clearLayer(layer.id);
        tileState.bakedRef = newStrokes;
        tileState.bakedCount = newStrokes.length;
      }
    }

    final cache = _caches[layer.id];
    if (_usesTileCache) {
      if (cache != null) {
        _caches.remove(layer.id)?.dispose();
      }
    } else if (cache != null && identical(cache.strokesRef, layer.strokes)) {
      cache.strokesRef = newStrokes;
      cache.strokeCount = newStrokes.length;
      for (final s in strokes) {
        cache.pointCount += s.points.length;
      }
      cache.pending.addAll(strokes);
      cache.heavy = _isHeavy(newLayer);
      final bakeLimit = _budget.cachedCompositing ? _budget.maxPendingStrokes : 6;
      if (!cache.heavy && cache.pending.length >= bakeLimit) {
        _bake(cache);
      } else if (cache.heavy && cache.pending.length >= _rebuildAfter) {
        _rebuildCache(newLayer, cache);
      }
    } else {
      _syncCaches();
    }

    _documentVersion++;
    _gestureComposite.dispose();
    if (layer.id != _document.activeLayerId) {
      _belowBuffer.dispose();
      _aboveBuffer.dispose();
    }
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
    final atop =
        (activeLayer?.alphaLock ?? false) &&
        _active?.brush.tool != EditorTool.eraser;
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
    _disposeCaches();
    _syncCaches();
    canvasTick.ping();
    notifyListeners();
  }

  void _disposeCaches() {
    _tileRebakeTimer?.cancel();
    _tileRebakeTimer = null;
    _invalidateGroupBuffers();
    _tiles.clearAll();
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
    final layerId = activeLayer!.id;
    try {
      final item = await bucketFillItem(
        _document,
        point: documentPoint,
        color: currentColor,
        settings: fillSettings,
      );
      if (_disposed) return RasterResult.outdated;
      if (_documentVersion != version || _document.activeLayerId != layerId) {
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
          layers: [..._document.layers]
            ..insert(_document.activeLayerIndex + 1, layer),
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
  static const double _kTileBakeBudgetMs = 12.0;

  bool _isGestureProxyLayer(_LayerCache cache) =>
      cache.strokeCount >= _kGestureProxyMinStrokes ||
      cache.pointCount >= _kGestureProxyMinPoints;

  bool get _isDocumentHeavyForTiles {
    if (_docStatsVersion == _documentVersion) return _docIsHeavyForTiles;
    _docStatsVersion = _documentVersion;
    var strokes = 0;
    var points = 0;
    for (final layer in _document.layers) {
      strokes += layer.strokes.length;
      for (final s in layer.strokes) {
        points += s.points.length;
      }
    }
    _docIsHeavyForTiles =
        strokes >= _kGestureProxyMinStrokes ||
        points >= _kGestureProxyMinPoints;
    return _docIsHeavyForTiles;
  }

  bool get _usesTileCache => _budget.cachedCompositing || _isDocumentHeavyForTiles;

  bool _isFirstVisibleLayer(SketchLayer layer) {
    for (final candidate in _document.layers) {
      if (candidate.visible && candidate.opacity > 0.001) {
        return candidate.id == layer.id;
      }
    }
    return false;
  }

  LayerTileState _ensureTileState(SketchLayer layer) {
    final state = _tiles.stateFor(layer.id);
    if (!identical(state.bakedRef, layer.strokes)) {
      _tiles.clearLayer(layer.id);
      state.bakedRef = layer.strokes;
      state.bakedCount = layer.strokes.length;
    }
    return state;
  }

  /// Returns layer IDs that are currently handled by static group buffers
  /// (`_belowBuffer` / `_aboveBuffer`) and therefore do not need per-layer tile
  /// re-baking during progressive zoom settle.
  Set<String> _groupedLayerIds() {
    final visible = <SketchLayer>[
      for (final l in _document.layers)
        if (l.visible && l.opacity > 0.001) l,
    ];
    if (visible.length < 3) return const {};
    final activeIdx = visible.indexWhere(
      (l) => l.id == _document.activeLayerId,
    );
    if (activeIdx < 0) return const {};
    final below = visible.sublist(0, activeIdx);
    final above = visible.sublist(activeIdx + 1);
    final ids = <String>{};
    if (below.length >= 2 &&
        (_document.background.transparent ||
            below.every((l) => l.blendMode == LayerBlendMode.normal))) {
      for (final l in below) {
        ids.add(l.id);
      }
    }
    if (above.length >= 2 &&
        above.every((l) => l.blendMode == LayerBlendMode.normal)) {
      for (final l in above) {
        ids.add(l.id);
      }
    }
    return ids;
  }

  /// Incrementally bakes visible missing tiles across layers within a frame
  /// time budget so zoom settle does not stall the UI thread.
  void _pumpProgressiveTileRebake() {
    if (_disposed || _viewMoving || _viewport.viewSize.isEmpty) return;
    if (!_usesTileCache) return;

    final liveIds = {for (final l in _document.layers) l.id};
    _tiles.syncLayerIds(liveIds);

    final groupedIds = _groupedLayerIds();
    final sw = Stopwatch()..start();
    final ordered = <SketchLayer>[
      if (activeLayer != null &&
          activeLayer!.visible &&
          activeLayer!.opacity > 0.001)
        activeLayer!,
      for (final layer in _document.layers)
        if (layer.visible &&
            layer.opacity > 0.001 &&
            layer.id != _document.activeLayerId &&
            !groupedIds.contains(layer.id))
          layer,
    ];

    var bakedAny = false;
    var hasMore = false;
    final dpr = devicePixelRatio;

    for (final layer in ordered) {
      if (layer.strokes.isEmpty) continue;
      final state = _ensureTileState(layer);
      final grid = _tiles.ensureCurrentGrid(
        state,
        scale: _viewport.scale,
        rotation: _viewport.rotation,
        dpr: dpr,
        origin: _viewport.origin,
      );
      final range = grid.visibleRange(
        viewSize: _viewport.viewSize,
        curOrigin: _viewport.origin,
        docBounds: _document.bounds,
      );
      if (range.isEmpty) continue;

      final missing = <TileCoord>[];
      for (var ty = range.minTy; ty <= range.maxTy; ty++) {
        for (var tx = range.minTx; tx <= range.maxTx; tx++) {
          final coord = TileCoord(tx, ty);
          if (_tiles.getTile(grid, coord) == null) missing.add(coord);
        }
      }
      if (missing.isEmpty) {
        _tiles.releaseFallback(state);
        continue;
      }

      for (final coord in missing) {
        if (bakedAny && sw.elapsedMicroseconds / 1000.0 >= _kTileBakeBudgetMs) {
          hasMore = true;
          break;
        }
        final img = _tiles.bakeTile(
          state,
          grid,
          coord,
          layer.strokes,
          docBounds: _document.bounds,
          maxBytes: _effectiveTileBudgetBytes,
        );
        if (img == null) {
          // Hard memory cap reached: stop allocating more tiles this tick.
          break;
        }
        bakedAny = true;
        if (kPerfDiagnostics) {
          _perf?.recordBake(sw.elapsedMicroseconds / 1000.0);
        }
      }

      var layerComplete = true;
      for (var ty = range.minTy; ty <= range.maxTy && layerComplete; ty++) {
        for (var tx = range.minTx; tx <= range.maxTx; tx++) {
          if (_tiles.getTile(grid, TileCoord(tx, ty)) == null) {
            layerComplete = false;
            break;
          }
        }
      }
      if (layerComplete) {
        _tiles.releaseFallback(state);
      } else if (hasMore) {
        break;
      }
    }

    if (hasMore && !_disposed) {
      _tileRebakeTimer?.cancel();
      _tileRebakeTimer = Timer(
        const Duration(milliseconds: 16),
        _pumpProgressiveTileRebake,
      );
    } else {
      _tileRebakeTimer = null;
    }
    if (bakedAny && !_disposed) {
      canvasTick.ping();
    }
  }

  /// Paints all visible layers in [viewSpace], using group composite buffers
  /// for static layers below/above the active layer and a single gesture
  /// composite during pan/zoom/rotate on multi-layer heavy documents.
  void paintDocumentLayers(
    ui.Canvas canvas, {
    bool Function(ui.Canvas canvas, SketchLayer layer)? customLayerPainter,
    bool allowGroupCache = true,
  }) {
    if (_viewport.viewSize.isEmpty) {
      for (final layer in _document.layers) {
        if (customLayerPainter != null && customLayerPainter(canvas, layer)) {
          continue;
        }
        paintLayer(canvas, layer, viewSpace: true);
      }
      return;
    }

    _tiles.beginFrame();
    final visibleLayers = <SketchLayer>[
      for (final layer in _document.layers)
        if (layer.visible && layer.opacity > 0.001) layer,
    ];
    if (visibleLayers.isEmpty) return;

    final useMultiLayerCache =
        allowGroupCache && _usesTileCache && visibleLayers.length >= 2;

    if (useMultiLayerCache && _viewMoving) {
      if (_tryPaintGestureComposite(canvas, visibleLayers)) return;
    } else if (!_viewMoving) {
      _gestureComposite.dispose();
    }

    final activeIdx = visibleLayers.indexWhere(
      (l) => l.id == _document.activeLayerId,
    );
    final canUseGroupBuffers =
        useMultiLayerCache && visibleLayers.length >= 3 && activeIdx >= 0;

    _frameBakeStopwatch = Stopwatch()..start();
    try {
      if (!canUseGroupBuffers) {
        for (final layer in visibleLayers) {
          if (customLayerPainter != null && customLayerPainter(canvas, layer)) {
            continue;
          }
          paintLayer(canvas, layer, viewSpace: true);
        }
        return;
      }

      final below = visibleLayers.sublist(0, activeIdx);
      final active = visibleLayers[activeIdx];
      final above = visibleLayers.sublist(activeIdx + 1);

      final belowOk =
          below.length >= 2 &&
          (_document.background.transparent ||
              below.every((l) => l.blendMode == LayerBlendMode.normal));
      final aboveOk =
          above.length >= 2 &&
          above.every((l) => l.blendMode == LayerBlendMode.normal);

      if (belowOk &&
          _paintGroupBuffered(canvas, _belowBuffer, 'below', below)) {
        // Painted from cached static below buffer.
      } else {
        if (!belowOk) _belowBuffer.dispose();
        for (final layer in below) {
          if (customLayerPainter != null && customLayerPainter(canvas, layer)) {
            continue;
          }
          paintLayer(canvas, layer, viewSpace: true);
        }
      }

      if (customLayerPainter == null || !customLayerPainter(canvas, active)) {
        paintLayer(canvas, active, viewSpace: true);
      }

      if (aboveOk &&
          _paintGroupBuffered(canvas, _aboveBuffer, 'above', above)) {
        // Painted from cached static above buffer.
      } else {
        if (!aboveOk) _aboveBuffer.dispose();
        for (final layer in above) {
          if (customLayerPainter != null && customLayerPainter(canvas, layer)) {
            continue;
          }
          paintLayer(canvas, layer, viewSpace: true);
        }
      }
    } finally {
      _frameBakeStopwatch = null;
    }
  }

  bool _bufferCoversVisibleDoc(_ScreenLayerBuffer buffer, ui.Rect visibleDoc) {
    if (buffer.image == null || visibleDoc.isEmpty) return false;
    final covered = buffer.visibleDocRect;
    const tol = 2.0;
    return covered.left <= visibleDoc.left + tol &&
        covered.top <= visibleDoc.top + tol &&
        covered.right >= visibleDoc.right - tol &&
        covered.bottom >= visibleDoc.bottom - tol;
  }

  void _drawBufferMapped(ui.Canvas canvas, _ScreenLayerBuffer buffer) {
    final image = buffer.image!;
    final w = image.width.toDouble();
    final h = image.height.toDouble();
    canvas
      ..save()
      ..scale(1 / buffer.scale)
      ..rotate(-buffer.rotation)
      ..translate(-buffer.origin.dx, -buffer.origin.dy)
      ..drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, w, h),
        ui.Rect.fromLTWH(0, 0, w / buffer.dpr, h / buffer.dpr),
        ui.Paint()..filterQuality = ui.FilterQuality.low,
      )
      ..restore();
  }

  bool _layerHasAllVisibleTiles(SketchLayer layer) {
    if (layer.strokes.isEmpty) return false;
    final state = _tiles.stateFor(layer.id);
    if (!identical(state.bakedRef, layer.strokes)) return false;
    final grid = state.current;
    if (grid == null ||
        !grid.matchesScaleAndRotation(
          _viewport.scale,
          _viewport.rotation,
          devicePixelRatio,
        )) {
      return false;
    }
    final range = grid.visibleRange(
      viewSize: _viewport.viewSize,
      curOrigin: _viewport.origin,
      docBounds: _document.bounds,
    );
    if (range.isEmpty) return false;
    for (var ty = range.minTy; ty <= range.maxTy; ty++) {
      for (var tx = range.minTx; tx <= range.maxTx; tx++) {
        if (_tiles.getTile(grid, TileCoord(tx, ty)) == null) return false;
      }
    }
    return true;
  }

  Object _groupBufferKey(String tag, List<SketchLayer> layers) => (
    tag,
    _viewport.origin,
    _viewport.rotation,
    _viewport.scale,
    _viewport.viewSize,
    devicePixelRatio,
    Object.hashAll([
      for (final l in layers)
        (l.id, l.strokes, l.opacity, l.blendMode, l.visible, l.alphaLock),
    ]),
  );

  bool _paintGroupBuffered(
    ui.Canvas canvas,
    _ScreenLayerBuffer buffer,
    String tag,
    List<SketchLayer> layers,
  ) {
    if (_viewMoving) return false;
    final key = _groupBufferKey(tag, layers);
    if (buffer.image != null && buffer.key == key) {
      if (kPerfDiagnostics) {
        _perf?.recordLayerPath(DebugRenderPath.screenCache, cacheHit: true);
      }
      _drawBufferMapped(canvas, buffer);
      return true;
    }
    buffer.dispose();

    // Defer building the group buffer while a progressive zoom re-bake is still
    // in flight so we don't snapshot mid-transition fallback tiles.
    if (_tileRebakeTimer != null) return false;

    final dpr = devicePixelRatio;
    final size = _viewport.viewSize;
    final width = (size.width * dpr).ceil();
    final height = (size.height * dpr).ceil();
    final bytes = width * height * 4;
    if (_groupBufferBytes + bytes > _budget.maxTileCacheBytes ~/ 2) {
      return false;
    }

    final visibleDoc = _document.bounds.intersect(
      _viewport.visibleDocumentRect,
    );
    final Stopwatch? sw = kPerfDiagnostics ? (Stopwatch()..start()) : null;
    final recorder = ui.PictureRecorder();
    final recCanvas = ui.Canvas(recorder);
    _applyViewTransform(recCanvas, dpr);
    recCanvas.clipRect(_document.bounds);
    for (final layer in layers) {
      if (layer.strokes.isEmpty) continue;
      if (_layerHasAllVisibleTiles(layer)) {
        final grid = _tiles.stateFor(layer.id).current!;
        final range = grid.visibleRange(
          viewSize: size,
          curOrigin: _viewport.origin,
          docBounds: _document.bounds,
        );
        _tiles.drawGridFast(
          recCanvas,
          grid,
          range: range,
          curScale: _viewport.scale,
          curRot: _viewport.rotation,
          curOrigin: _viewport.origin,
          paint: DocumentRenderer.compositePaint(layer),
        );
      } else {
        DocumentRenderer.paintLayer(
          recCanvas,
          layer,
          bounds: _document.bounds,
          paintContent: (c, l) => _paintStrokesCulled(c, l.strokes, visibleDoc),
        );
      }
    }
    final picture = recorder.endRecording();
    buffer.image = picture.toImageSync(width, height);
    if (kPerfDiagnostics) RenderCounters.composites++;
    buffer.key = key;
    buffer.origin = _viewport.origin;
    buffer.scale = _viewport.scale;
    buffer.rotation = _viewport.rotation;
    buffer.dpr = dpr;
    buffer.visibleDocRect = visibleDoc;
    picture.dispose();
    if (kPerfDiagnostics && sw != null) {
      sw.stop();
      _perf?.recordSnapshotBuild(sw.elapsedMicroseconds / 1000.0);
      _perf?.recordLayerPath(DebugRenderPath.screenCache, cacheHit: false);
    }
    _drawBufferMapped(canvas, buffer);
    return true;
  }

  bool _tryPaintGestureComposite(
    ui.Canvas canvas,
    List<SketchLayer> visibleLayers,
  ) {
    final visibleDoc = _document.bounds.intersect(
      _viewport.visibleDocumentRect,
    );
    if (_gestureComposite.image != null &&
        _gestureComposite.key == _documentVersion &&
        _bufferCoversVisibleDoc(_gestureComposite, visibleDoc)) {
      if (kPerfDiagnostics) {
        _perf?.recordLayerPath(DebugRenderPath.screenCache, cacheHit: true);
      }
      _drawBufferMapped(canvas, _gestureComposite);
      return true;
    }
    _gestureComposite.dispose();

    final dpr = devicePixelRatio;
    final size = _viewport.viewSize;
    final width = (size.width * dpr).ceil();
    final height = (size.height * dpr).ceil();
    final bytes = width * height * 4;
    if (_groupBufferBytes + bytes > _budget.maxTileCacheBytes ~/ 2) {
      return false;
    }

    final Stopwatch? sw = kPerfDiagnostics ? (Stopwatch()..start()) : null;
    final recorder = ui.PictureRecorder();
    final recCanvas = ui.Canvas(recorder);
    _applyViewTransform(recCanvas, dpr);
    recCanvas.clipRect(_document.bounds);
    final needsBg =
        !_document.background.transparent &&
        visibleLayers.any((l) => l.blendMode != LayerBlendMode.normal);
    if (needsBg) {
      recCanvas.drawRect(
        _document.bounds,
        ui.Paint()..color = _document.background.color,
      );
    }

    final activeIdx = visibleLayers.indexWhere(
      (l) => l.id == _document.activeLayerId,
    );
    final useBelow =
        activeIdx >= 2 &&
        _belowBuffer.image != null &&
        _bufferCoversVisibleDoc(_belowBuffer, visibleDoc) &&
        (_document.background.transparent ||
            visibleLayers
                .sublist(0, activeIdx)
                .every((l) => l.blendMode == LayerBlendMode.normal));
    final useAbove =
        activeIdx >= 0 &&
        visibleLayers.length - 1 - activeIdx >= 2 &&
        _aboveBuffer.image != null &&
        _bufferCoversVisibleDoc(_aboveBuffer, visibleDoc) &&
        visibleLayers
            .sublist(activeIdx + 1)
            .every((l) => l.blendMode == LayerBlendMode.normal);

    if (useBelow) {
      _drawBufferMapped(recCanvas, _belowBuffer);
    } else {
      final end = activeIdx >= 0 ? activeIdx : visibleLayers.length;
      for (var i = 0; i < end; i++) {
        _paintLayerTiled(recCanvas, visibleLayers[i]);
      }
    }
    if (activeIdx >= 0) {
      _paintLayerTiled(recCanvas, visibleLayers[activeIdx]);
      if (useAbove) {
        _drawBufferMapped(recCanvas, _aboveBuffer);
      } else {
        for (var i = activeIdx + 1; i < visibleLayers.length; i++) {
          _paintLayerTiled(recCanvas, visibleLayers[i]);
        }
      }
    }
    final picture = recorder.endRecording();
    _gestureComposite.image = picture.toImageSync(width, height);
    if (kPerfDiagnostics) RenderCounters.composites++;
    _gestureComposite.key = _documentVersion;
    _gestureComposite.origin = _viewport.origin;
    _gestureComposite.scale = _viewport.scale;
    _gestureComposite.rotation = _viewport.rotation;
    _gestureComposite.dpr = dpr;
    _gestureComposite.visibleDocRect = visibleDoc;
    picture.dispose();
    if (kPerfDiagnostics && sw != null) {
      sw.stop();
      _perf?.recordSnapshotBuild(sw.elapsedMicroseconds / 1000.0);
    }
    _drawBufferMapped(canvas, _gestureComposite);
    return true;
  }

  /// Renders [layer] in `viewSpace` using 512x512 screen-resolution tiles.
  void _paintLayerTiled(ui.Canvas canvas, SketchLayer layer) {
    if (_frameBakeStopwatch == null && _isFirstVisibleLayer(layer)) {
      _tiles.beginFrame();
    }
    final isActive = layer.id == _document.activeLayerId;
    final hasActiveStroke = isActive && isDrawing;
    final state = _ensureTileState(layer);

    if (layer.strokes.isEmpty) {
      if (kPerfDiagnostics) {
        _perf?.recordLayerPath(DebugRenderPath.tiles, cacheHit: true);
      }
      if (hasActiveStroke) {
        final isolatesStroke =
            layer.alphaLock || _active?.brush.tool == EditorTool.eraser;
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
        paintActiveStroke(canvas);
        if (needsSaveLayer) canvas.restore();
      }
      return;
    }

    final grid = _tiles.ensureCurrentGrid(
      state,
      scale: _viewport.scale,
      rotation: _viewport.rotation,
      dpr: devicePixelRatio,
      origin: _viewport.origin,
    );
    final range = grid.visibleRange(
      viewSize: _viewport.viewSize,
      curOrigin: _viewport.origin,
      docBounds: _document.bounds,
    );
    if (range.isEmpty) {
      if (hasActiveStroke) {
        paintActiveStroke(canvas);
      }
      return;
    }

    final missing = <TileCoord>[];
    for (var ty = range.minTy; ty <= range.maxTy; ty++) {
      for (var tx = range.minTx; tx <= range.maxTx; tx++) {
        final coord = TileCoord(tx, ty);
        if (_tiles.getTile(grid, coord) == null) missing.add(coord);
      }
    }

    // While panning, a tile that scrolls into view is baked once; replaying
    // its strokes on every frame of the gesture costs the same each time.
    if ((!_viewMoving || !_viewRescaled) && missing.isNotEmpty) {
      final sw = _frameBakeStopwatch ?? (Stopwatch()..start());
      final remaining = <TileCoord>[];
      var bakedHere = 0;
      for (var i = 0; i < missing.length; i++) {
        // Keep per-frame tile bake within budget unless this is a single-layer
        // small viewport (<= 4 tiles) with no fallback yet.
        final allowFinishSmall =
            _frameBakeStopwatch == null &&
            missing.length <= 4 &&
            !state.hasFallback;
        final overBudget =
            (bakedHere > 0 || _frameBakeStopwatch != null) &&
            !allowFinishSmall &&
            sw.elapsedMicroseconds / 1000.0 >= _kTileBakeBudgetMs;
        if (overBudget) {
          remaining.addAll(missing.sublist(i));
          break;
        }
        final img = _tiles.bakeTile(
          state,
          grid,
          missing[i],
          layer.strokes,
          docBounds: _document.bounds,
          maxBytes: _effectiveTileBudgetBytes,
          keepRecent: _viewMoving,
        );
        if (img == null) {
          remaining.addAll(missing.sublist(i));
          break;
        }
        bakedHere++;
      }
      if (kPerfDiagnostics && bakedHere > 0) {
        _perf?.recordBake(sw.elapsedMicroseconds / 1000.0);
      }
      missing
        ..clear()
        ..addAll(remaining);
      if (missing.isEmpty) {
        _tiles.releaseFallback(state);
      } else if (_tileRebakeTimer == null && !_disposed) {
        _tileRebakeTimer = Timer(
          const Duration(milliseconds: 16),
          _pumpProgressiveTileRebake,
        );
      }
    } else if (missing.isEmpty) {
      _tiles.releaseFallback(state);
    }

    if (kPerfDiagnostics) {
      _perf?.recordLayerPath(
        DebugRenderPath.tiles,
        cacheHit: missing.isEmpty,
      );
    }

    final isolatesStroke =
        hasActiveStroke &&
        (layer.alphaLock || _active?.brush.tool == EditorTool.eraser);
    // Baked tiles already contain any prior eraser alpha; saveLayer is only
    // needed when an active stroke requires isolation or when layer opacity /
    // non-normal blendMode cannot be folded into a single tile draw.
    final needsSaveLayer =
        isolatesStroke ||
        ((hasActiveStroke || missing.isNotEmpty) &&
            (layer.opacity < 0.999 ||
                layer.blendMode != LayerBlendMode.normal ||
                layer.needsIsolation));

    if (needsSaveLayer) {
      canvas.saveLayer(
        _document.bounds,
        DocumentRenderer.compositePaint(layer),
      );
    }

    final tilePaint = needsSaveLayer
        ? ui.Paint()
        : DocumentRenderer.compositePaint(layer);

    if (missing.length < range.count) {
      _tiles.drawGridFast(
        canvas,
        grid,
        range: range,
        curScale: _viewport.scale,
        curRot: _viewport.rotation,
        curOrigin: _viewport.origin,
        paint: tilePaint,
      );
    }

    if (missing.isNotEmpty) {
      _drawMissingTilesFallback(
        canvas,
        grid,
        missing,
        state,
        layer.strokes,
        tilePaint,
      );
    }

    if (hasActiveStroke) paintActiveStroke(canvas);
    if (needsSaveLayer) canvas.restore();
  }

  void _drawMissingTilesFallback(
    ui.Canvas canvas,
    TileGrid grid,
    List<TileCoord> missing,
    LayerTileState state,
    List<Stroke> strokes,
    ui.Paint paint,
  ) {
    final fallback = state.fallback;
    // Fast whole-layer fallback when zero tiles exist in current grid.
    if (fallback != null && !fallback.isEmpty && grid.isEmpty) {
      _tiles.drawGridProxy(canvas, fallback, paint: paint);
      return;
    }

    for (final coord in missing) {
      final logicalRect = grid.tileLogicalScreenRect(
        coord.tx,
        coord.ty,
        _viewport.origin,
      );
      canvas
        ..save()
        ..scale(1 / _viewport.scale)
        ..rotate(-_viewport.rotation)
        ..translate(-_viewport.origin.dx, -_viewport.origin.dy)
        ..clipRect(logicalRect)
        ..translate(_viewport.origin.dx, _viewport.origin.dy)
        ..rotate(_viewport.rotation)
        ..scale(_viewport.scale);
      if (fallback != null && !fallback.isEmpty) {
        _tiles.drawGridProxy(canvas, fallback, paint: paint);
      } else {
        final docRect = grid.tileDocBounds(coord.tx, coord.ty);
        _paintStrokesCulled(canvas, strokes, docRect);
      }
      canvas.restore();
    }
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
    final isActive = layer.id == _document.activeLayerId;
    final hasActiveStroke = isActive && isDrawing;
    final visibleDoc = viewSpace
        ? _document.bounds.intersect(_viewport.visibleDocumentRect)
        : ui.Rect.zero;

    if (viewSpace &&
        !_usesTileCache &&
        !_budget.cachedCompositing) {
      // Fast pure-vector path for light desktop documents: stays razor-sharp
      // even mid-zoom with zero tile memory overhead.
      final isolatesStroke =
          hasActiveStroke &&
          (layer.alphaLock || _active?.brush.tool == EditorTool.eraser);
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
      _paintLayerContent(
        canvas,
        cache,
        false,
        visibleRect: visibleDoc,
      );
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
        _drawScreenProxy(
          canvas,
          cache,
          DocumentRenderer.compositePaint(layer),
        );
        return;
      }
      final isolatesStroke =
          hasActiveStroke &&
          (!_budget.cachedCompositing ||
              layer.alphaLock ||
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
    final screen = viewSpace && !compose
        ? _screenSnapshot(layer, cache)
        : null;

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
            layer.alphaLock ||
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
    final visibleDoc = _document.bounds.intersect(_viewport.visibleDocumentRect);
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
        ui.Rect.fromLTWH(0, 0, width / devicePixelRatio, height / devicePixelRatio),
        paint..filterQuality = ui.FilterQuality.low,
      )
      ..restore();
  }

  /// Draws a previously captured screen snapshot mapped back into document space.
  void _drawScreenProxy(
    ui.Canvas canvas,
    _LayerCache cache,
    ui.Paint paint,
  ) {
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
        ui.Rect.fromLTWH(0, 0, width / cache.screenDpr, height / cache.screenDpr),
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
        _viewport.scale * devicePixelRatio * _document.width < image.width * 0.5;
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
    final liveIds = {for (final layer in _document.layers) layer.id};
    _tiles.syncLayerIds(liveIds);

    for (final layer in _document.layers) {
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
    final index = _document.activeLayerIndex;
    final layer = SketchLayer(
      id: newId(),
      name: name == null ? _nextLayerName() : _uniqueLayerName(name),
      visible: true,
      locked: false,
      opacity: 1,
      strokes: const [],
    );
    final layers = [..._document.layers]..insert(index + 1, layer);
    _setDocument(
      _document.copyWith(
        layers: layers,
        activeLayerId: layer.id,
        updatedAt: DateTime.now(),
      ),
      historyLabel: 'Add layer',
    );
  }

  void duplicateLayer(String id) {
    final index = _document.indexOfLayer(id);
    if (index < 0) return;
    final source = _document.layers[index];
    final copy = source.copyWith(
      id: newId(),
      name: _uniqueLayerName('${source.name} copy'),
      strokes: source.strokes,
    );
    final layers = [..._document.layers]..insert(index + 1, copy);
    _setDocument(
      _document.copyWith(
        layers: layers,
        activeLayerId: copy.id,
        updatedAt: DateTime.now(),
      ),
      historyLabel: 'Duplicate layer',
    );
  }

  bool deleteLayer(String id) {
    if (_document.layers.length <= 1) return false;
    final index = _document.indexOfLayer(id);
    if (index < 0) return false;
    cancelStroke();
    final layers = [..._document.layers]..removeAt(index);
    final currentActive = _document.activeLayer;
    final active = _document.activeLayerId == id || currentActive == null
        ? layers[(index - 1).clamp(0, layers.length - 1).toInt()]
        : currentActive;
    _setDocument(
      _document.copyWith(
        layers: layers,
        activeLayerId: active.id,
        updatedAt: DateTime.now(),
      ),
      historyLabel: 'Delete layer',
    );
    return true;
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
    if (layer == null || layer.locked || layer.strokes.isEmpty) return;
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
      if (!layer.locked && layer.strokes.isNotEmpty) {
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

  LayerMergeResult previewMergeDown(String id) {
    final index = _document.indexOfLayer(id);
    if (index <= 0) return LayerMergeResult.noLayerBelow;
    final upper = _document.layers[index];
    final lower = _document.layers[index - 1];

    if (!upper.visible || !lower.visible) {
      return LayerMergeResult.layerHidden;
    }
    if (upper.locked || lower.locked) {
      return LayerMergeResult.layerLocked;
    }
    return LayerMergeResult.success;
  }

  /// Whether the strokes of [layers] can simply be put into one list. Else
  /// they must become an image to keep their look: blend modes and opacity
  /// apply to a layer as a whole, and erasers, under-fills or alpha-locked
  /// strokes of an upper layer would reach into the lower ones.
  static bool _canJoin(List<SketchLayer> layers) =>
      layers.every(
        (l) => l.blendMode == LayerBlendMode.normal && l.opacity > 0.9999,
      ) &&
      layers.skip(1).every((l) => !l.needsIsolation);

  /// Whether merging [id] down turns the two layers into an image.
  bool mergeDownMakesImage(String id) {
    final index = _document.indexOfLayer(id);
    return index > 0 &&
        !_canJoin(_document.layers.sublist(index - 1, index + 1));
  }

  Future<LayerMergeResult> mergeDown(String id) async {
    commitPreview?.call();
    final check = previewMergeDown(id);
    if (check != LayerMergeResult.success) return check;
    final index = _document.indexOfLayer(id);
    return _merge(
      _document.layers.sublist(index - 1, index + 1),
      into: _document.layers[index - 1],
      label: 'Merge layer down',
    );
  }

  /// Flattens the visible layers into the active one, or, with [copyName],
  /// into a new top layer while the originals are only hidden.
  Future<LayerMergeResult> mergeVisible({String? copyName}) async {
    commitPreview?.call();
    final visible = [
      for (final layer in _document.layers)
        if (layer.visible) layer,
    ];
    if (visible.isEmpty) return LayerMergeResult.nothing;
    if (copyName == null) {
      if (visible.any((l) => l.locked)) return LayerMergeResult.layerLocked;
      if (visible.length == 1 && _canJoin(visible)) {
        return LayerMergeResult.nothing;
      }
    }
    final active = _document.activeLayer;
    return _merge(
      visible,
      into: active != null && active.visible ? active : visible.last,
      copyName: copyName,
      label: 'Merge visible',
    );
  }

  Future<LayerMergeResult> _merge(
    List<SketchLayer> sources, {
    required SketchLayer into,
    required String label,
    String? copyName,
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
        strokes = [for (final layer in sources) ...layer.strokes];
      } else {
        final item = await flattenLayers(_document, sources);
        if (_disposed || _documentVersion != version) {
          return LayerMergeResult.outdated;
        }
        strokes = [?item];
      }

      final merged = SketchLayer(
        id: copyName == null ? into.id : newId(),
        name: copyName == null ? into.name : _uniqueLayerName(copyName),
        visible: true,
        locked: false,
        opacity: 1,
        strokes: List<Stroke>.unmodifiable(strokes),
        alphaLock: into.alphaLock,
      );
      final ids = {for (final layer in sources) layer.id};
      final layers = copyName == null
          ? [
              for (final layer in _document.layers)
                if (layer.id == into.id)
                  merged
                else if (!ids.contains(layer.id))
                  layer,
            ]
          : [
              for (final layer in _document.layers)
                ids.contains(layer.id) ? layer.copyWith(visible: false) : layer,
              merged,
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
    final layer = display.removeAt(oldIndex);
    display.insert(target, layer);
    final storage = display.reversed.toList(growable: false);
    _setDocument(
      _document.copyWith(layers: storage, updatedAt: DateTime.now()),
      historyLabel: 'Reorder layers',
    );
  }

  void moveLayer(String id, int direction) {
    final index = _document.indexOfLayer(id);
    if (index < 0) return;
    final target = (index + direction)
        .clamp(0, _document.layers.length - 1)
        .toInt();
    if (target == index) return;
    final layers = [..._document.layers];
    final layer = layers.removeAt(index);
    layers.insert(target, layer);
    _setDocument(
      _document.copyWith(layers: layers, updatedAt: DateTime.now()),
      historyLabel: 'Reorder layers',
    );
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
    var index = _document.layers.length + 1;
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
    _tileRebakeTimer?.cancel();
    _invalidateGroupBuffers();
    _tiles.clearAll();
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

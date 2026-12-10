import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../models/brush.dart';
import '../models/color_palette.dart';
import '../models/document.dart';
import '../models/ids.dart';
import '../models/layer.dart';
import '../models/stroke.dart';
import '../rendering/document_renderer.dart';
import '../rendering/stroke_renderer.dart';
import 'canvas_viewport.dart';
import 'history.dart';
import 'shape_geometry.dart';
import 'stroke_input.dart';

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
    this.stabilizer,
  }) : random = StrokeRandom(seed);

  final String layerId;
  final BrushSpec brush;
  final int seed;
  final StrokeSampler sampler;
  final StrokeStabilizer? stabilizer;
  final StrokeRandom random;

  /// Last raw pointer position; the stroke end catches up to it.
  ui.Offset lastPointer;

  final List<ui.Picture> chunkPictures = [];
  ui.Image? bakedChunksImage;
  int lastChunkPointIndex = 0;
  double? airbrushRemaining;

  List<StrokePoint> get points => sampler.points;

  void dispose() {
    bakedChunksImage?.dispose();
    bakedChunksImage = null;
    for (final pic in chunkPictures) {
      pic.dispose();
    }
    chunkPictures.clear();
  }
}

class _ActiveShape {
  _ActiveShape({
    required this.layerId,
    required this.kind,
    required this.start,
    required this.color,
    required this.settings,
  }) : end = start;

  final String layerId;
  final ShapeKind kind;
  final ui.Offset start;
  final ui.Color color;
  final ShapeSettings settings;
  ui.Offset end;
  bool constrain = false;

  List<Stroke> strokes() => ShapeGeometry.strokes(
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

  /// Raster snapshot of [base] for fast repeated compositing. At most a bounded
  /// number of layers keep one; picture fallback preserves correctness.
  ui.Image? image;

  /// True when [image] was made only to keep a gesture smooth (the layer is
  /// below the normal raster-cache thresholds). Released after the gesture.
  bool previewOnly = false;
  final List<Stroke> pending = [];
}

enum LayerMergeResult {
  success,
  noLayerBelow,
  requiresOpaqueLayers,
  upperContainsEraser,
  layerHidden,
  layerLocked,
}

/// Central editor state.
///
/// Owns the document, tools, viewport, snapshot history and per-layer picture
/// caches. The widget layer only routes input, renders panels and persists the
/// immutable document through a callback.
class DrawingController extends ChangeNotifier {
  DrawingController({required SketchDocument document, BrushState? brushState})
    : _document = document,
      _brushes = brushState ?? BrushState.defaults() {
    _viewport.setDocumentSize(document.width, document.height);
    _lastZoomPercent = _viewport.zoomPercent;
    zoomPercentNotifier = ValueNotifier<int>(_lastZoomPercent);
  }

  static const int cacheCompactionThreshold = 64;

  /// Keep static layer replay cheap without allowing graphics memory to grow
  /// without bound. Larger documents fall back to vector picture replay.
  static const int maxRasterCacheBytes = 128 * 1024 * 1024;
  static const int maxRasterDimension = 2560;
  static const int minStrokesForRasterCache = 32;

  /// Rope length in screen pixels at stabilization 100.
  static const double maxStabilizerRadius = 40;

  final CanvasViewport _viewport = CanvasViewport();
  final CanvasInvalidation canvasTick = CanvasInvalidation();
  final HistoryManager<SketchDocument> _history =
      HistoryManager<SketchDocument>(limit: 60);

  final Map<String, _LayerCache> _caches = {};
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
  bool _shapeConstrain = false;
  int _documentVersion = 0;
  int _brushVersion = 0;
  int _paletteVersion = 0;
  int _lastZoomPercent = 100;
  int _cacheRebuildCount = 0;
  bool _pickingColor = false;
  bool _rasterPreview = false;
  Timer? _qualityRefreshTimer;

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

  void _afterViewportChange({bool forceNotify = false}) {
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

  void _scheduleQualityRefresh() {
    _qualityRefreshTimer?.cancel();
    _qualityRefreshTimer = Timer(const Duration(milliseconds: 350), () {
      if (!_rasterPreview) return;
      // At or below 100% the document-resolution snapshot already matches the
      // display. Only pay for a vector refresh when upscaling would be visible.
      final hasPreviewOnly = _caches.values.any((c) => c.previewOnly);
      if (_viewport.scale <= 1.05 && !hasPreviewOnly) return;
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

  void setShapeKind(ShapeKind kind) {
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
    // The eyedropper is a detour: the shapes tool resumes after picking.
    final leavesShapes = tool != EditorTool.eyedropper && _shapeKind != null;
    if (_selectedTool == tool && !leavesShapes) return;
    if (leavesShapes) _shapeKind = null;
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
      _activeShape = _ActiveShape(
        layerId: activeLayer!.id,
        kind: shape,
        start: documentPoint,
        color: currentColor,
        settings: shapeSettings,
      );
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
    _beginInteractivePreview();
    canvasTick.ping();
    return true;
  }

  void extendStroke(
    ui.Offset documentPoint, {
    double pressure = 1,
    double tilt = 0,
    bool constrain = false,
  }) {
    final shape = _activeShape;
    if (shape != null) {
      shape
        ..end = documentPoint
        ..constrain = constrain || _shapeConstrain;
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
    _checkAirbrushChunking(active);
    canvasTick.ping();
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
    _checkAirbrushChunking(active);
    canvasTick.ping();
  }

  void _checkAirbrushChunking(_ActiveStroke active) {
    if (active.brush.tool != EditorTool.airbrush) return;
    const chunkSize = 36;
    while (active.points.length - active.lastChunkPointIndex > chunkSize) {
      final from = active.lastChunkPointIndex;
      final to = from + chunkSize;
      final slice = active.points.sublist(from, to + 1);
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      active.airbrushRemaining = StrokeRenderer.paintAirbrushChunk(
        canvas,
        color: active.brush.color,
        size: active.brush.size,
        hardness: active.brush.hardness,
        spacing: active.brush.spacing,
        pressureEnabled: active.brush.pressureEnabled,
        tiltEnabled: active.brush.tiltEnabled,
        random: active.random,
        points: slice,
        initialRemaining: active.airbrushRemaining,
        includeFirstPoint: from == 0,
        includeLastPoint: false,
      );
      active.chunkPictures.add(recorder.endRecording());
      active.lastChunkPointIndex = to;
    }
    if (active.chunkPictures.length >= 16) {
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
    for (final pic in active.chunkPictures) {
      canvas.drawPicture(pic);
    }
    final picture = recorder.endRecording();
    final nextImage = picture.toImageSync(targetW, targetH);
    picture.dispose();
    prevImage?.dispose();
    for (final pic in active.chunkPictures) {
      pic.dispose();
    }
    active.chunkPictures.clear();
    active.bakedChunksImage = nextImage;
  }

  void endStroke({
    ui.Offset? documentPoint,
    double pressure = 1,
    double tilt = 0,
    bool constrain = false,
  }) {
    final shape = _activeShape;
    if (shape != null) {
      shape
        ..end = documentPoint ?? shape.end
        ..constrain = constrain || _shapeConstrain;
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

    final strokes = [
      if (active.points.isNotEmpty)
        Stroke.fromBrush(
          id: newStrokeId(),
          brush: active.brush,
          seed: active.seed,
          points: List<StrokePoint>.of(active.points),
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

    final cache = _caches[layer.id];
    if (cache != null && identical(cache.strokesRef, layer.strokes)) {
      cache.strokesRef = newStrokes;
      cache.pending.addAll(strokes);
      if (cache.pending.length >= cacheCompactionThreshold) {
        _rebuildCache(newLayer, cache);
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
    _scheduleQualityRefresh();
    canvasTick.ping();
  }

  void paintActiveStroke(ui.Canvas canvas) {
    final shape = _activeShape;
    if (shape != null) {
      for (final stroke in shape.strokes()) {
        StrokeRenderer.paint(canvas, stroke);
      }
      return;
    }
    final active = _active;
    if (active == null || active.points.isEmpty) return;

    if (active.brush.tool == EditorTool.airbrush &&
        (active.bakedChunksImage != null || active.chunkPictures.isNotEmpty)) {
      final opacity = active.brush.opacity.clamp(0.01, 1.0).toDouble();
      final grouped = opacity < 0.999;
      if (grouped) {
        canvas.saveLayer(
          _document.bounds,
          ui.Paint()..color = ui.Color.fromRGBO(255, 255, 255, opacity),
        );
      }
      final baked = active.bakedChunksImage;
      if (baked != null) {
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
      for (final pic in active.chunkPictures) {
        canvas.drawPicture(pic);
      }
      final tail = active.points.sublist(active.lastChunkPointIndex);
      if (tail.length >= 2) {
        final tailRandom = active.random.clone();
        StrokeRenderer.paintAirbrushChunk(
          canvas,
          color: active.brush.color,
          size: active.brush.size,
          hardness: active.brush.hardness,
          spacing: active.brush.spacing,
          pressureEnabled: active.brush.pressureEnabled,
          tiltEnabled: active.brush.tiltEnabled,
          random: tailRandom,
          points: tail,
          initialRemaining: active.airbrushRemaining,
          includeFirstPoint: false,
          includeLastPoint: true,
        );
      }
      if (grouped) {
        canvas.restore();
      }
      return;
    }

    StrokeRenderer.paintLive(
      canvas,
      brush: active.brush,
      points: active.points,
      seed: active.seed,
    );
  }

  BrushSpec? get activeBrush => _active?.brush;
  int get activeStrokePointCount => _active?.points.length ?? 0;
  int get activeChunkCount => _active?.chunkPictures.length ?? 0;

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

  /// Composites one layer for the editor.
  ///
  /// A flattened image with no pending vector strokes is already eraser-safe:
  /// its alpha contains the eraser result. Such a layer can be drawn directly,
  /// even with opacity, without an offscreen saveLayer. Layers with pending
  /// strokes or the active in-progress stroke still need isolation.
  void paintLayer(ui.Canvas canvas, SketchLayer layer) {
    if (!layer.visible || layer.opacity <= 0.001) return;
    final cache = _ensureCache(layer);
    final isActive = layer.id == _document.activeLayerId;
    final hasActiveStroke = isActive && isDrawing;

    // During pan/zoom/rotate a light layer would otherwise be re-tessellated
    // from vectors every frame. Snapshot it once; released after the gesture.
    if (_rasterPreview &&
        cache.image == null &&
        cache.base != null &&
        !hasActiveStroke &&
        _shouldRasterize(layer, cache, force: true)) {
      cache.image = cache.base!.toImageSync(_document.width, _document.height);
      cache.previewOnly = true;
    }

    if (_rasterPreview &&
        cache.image != null &&
        cache.pending.isEmpty &&
        !hasActiveStroke) {
      final image = cache.image!;
      final paint = ui.Paint()..filterQuality = ui.FilterQuality.low;
      if (layer.opacity < 0.999) {
        paint.color = ui.Color.fromRGBO(255, 255, 255, layer.opacity);
      }
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        _document.bounds,
        paint,
      );
      return;
    }

    canvas.saveLayer(
      _document.bounds,
      ui.Paint()..color = ui.Color.fromRGBO(255, 255, 255, layer.opacity),
    );
    _paintLayerContent(canvas, cache, _rasterPreview);
    if (hasActiveStroke) paintActiveStroke(canvas);
    canvas.restore();
  }

  void _paintLayerContent(
    ui.Canvas canvas,
    _LayerCache cache,
    bool preferRaster,
  ) {
    final image = cache.image;
    if (image != null && (preferRaster || cache.base == null)) {
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        _document.bounds,
        ui.Paint()..filterQuality = ui.FilterQuality.low,
      );
    } else {
      final base = cache.base;
      if (base != null) canvas.drawPicture(base);
    }
    for (final stroke in cache.pending) {
      StrokeRenderer.paint(canvas, stroke);
    }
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

  int _pointCount(SketchLayer layer) {
    var count = 0;
    for (final stroke in layer.strokes) {
      count += stroke.points.length;
    }
    return count;
  }

  void _rebuildCache(SketchLayer layer, _LayerCache cache) {
    cache.base?.dispose();
    cache.image?.dispose();
    cache.base = null;
    cache.image = null;
    cache.previewOnly = false;
    cache.pending.clear();
    cache.strokesRef = layer.strokes;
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
      final image = picture.toImageSync(_document.width, _document.height);
      cache.image = image;
      // Heavy layers (e.g. 60k-point airbrush strokes) consume hundreds of MB
      // if kept as raw vector display lists alongside the raster snapshot.
      if (_pointCount(layer) >= 8000) {
        cache.base?.dispose();
        cache.base = null;
      }
    }
  }

  bool _shouldRasterize(
    SketchLayer layer,
    _LayerCache candidate, {
    bool force = false,
  }) {
    if (!force &&
        layer.strokes.length < minStrokesForRasterCache &&
        _pointCount(layer) < 4000) {
      return false;
    }
    final maxDimension = math.max(_document.width, _document.height);
    if (maxDimension > maxRasterDimension) return false;

    final bytes = _document.width * _document.height * 4;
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

    for (final layer in _document.layers) {
      _ensureCache(layer);
    }

    final stale = _caches.keys.where((id) => !liveIds.contains(id)).toList();
    for (final id in stale) {
      final cache = _caches.remove(id);
      cache?.base?.dispose();
      cache?.image?.dispose();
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
    _document = document;
    _documentVersion++;
    _syncCaches();
    canvasTick.ping();
    notifyListeners();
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
    if ((upper.opacity - 1).abs() > 0.0001 ||
        (lower.opacity - 1).abs() > 0.0001) {
      return LayerMergeResult.requiresOpaqueLayers;
    }
    if (upper.strokes.any((stroke) => stroke.isEraser)) {
      return LayerMergeResult.upperContainsEraser;
    }
    return LayerMergeResult.success;
  }

  LayerMergeResult mergeDown(String id) {
    final check = previewMergeDown(id);
    if (check != LayerMergeResult.success) return check;
    final index = _document.indexOfLayer(id);
    final upper = _document.layers[index];
    final lower = _document.layers[index - 1];

    final merged = lower.copyWith(
      strokes: List<Stroke>.unmodifiable([...lower.strokes, ...upper.strokes]),
    );
    final layers = [..._document.layers];
    layers[index - 1] = merged;
    layers.removeAt(index);
    _setDocument(
      _document.copyWith(
        layers: layers,
        activeLayerId: merged.id,
        updatedAt: DateTime.now(),
      ),
      historyLabel: 'Merge layer down',
    );
    return LayerMergeResult.success;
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
    for (final cache in _caches.values) {
      cache.base?.dispose();
      cache.image?.dispose();
    }
    _caches.clear();
    _syncCaches();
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
    _active?.dispose();
    _qualityRefreshTimer?.cancel();
    for (final cache in _caches.values) {
      cache.base?.dispose();
      cache.image?.dispose();
    }
    _caches.clear();
    canvasTick.dispose();
    zoomPercentNotifier.dispose();
    rotationDegreesNotifier.dispose();
    super.dispose();
  }
}

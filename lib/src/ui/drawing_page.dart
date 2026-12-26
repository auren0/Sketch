import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';

import '../editor/canvas_ops.dart';
import '../editor/debug_perf_metrics.dart';
import '../editor/drawing_controller.dart';
import '../editor/symmetry.dart';
import '../editor/selection.dart';
import '../editor/selection_controller.dart';
import '../editor/shape_geometry.dart';
import '../editor/snapping.dart';
import '../export/document_exporter.dart';
import '../../fluent_icons.dart';
import '../models/brush.dart';
import '../models/document.dart';
import '../models/text_item.dart';
import '../rendering/document_renderer.dart';
import '../settings.dart';
import '../storage/project_store.dart';
import '../strings.dart';
import '../theme.dart';
import 'color_picker_dialog.dart';
import 'crop_overlay.dart';
import 'panels/brush_panel.dart';
import 'panels/canvas_panel.dart';
import 'panels/fill_panel.dart';
import 'panels/selection_bar.dart';
import 'panels/layers_panel.dart';
import 'panels/mask_controls.dart';
import 'panels/shape_panel.dart';
import 'panels/symmetry_panel.dart';
import 'rename_project_dialog.dart';
import 'selection_overlay.dart';
import 'snap_guide_overlay.dart';
import 'symmetry_overlay.dart';
import 'text_editor_sheet.dart';
import 'panels/tool_rail.dart';
import 'panels/zoom_controls.dart';
import 'settings_page.dart';
import 'widgets/debug_perf_overlay.dart';
import 'widgets/sketch_panel.dart';

class DrawingPage extends StatefulWidget {
  const DrawingPage({
    super.key,
    required this.project,
    required this.onChanged,
    this.onDiagnosticsReady,
  });

  final SketchDocument project;
  final Future<void> Function(SketchDocument project) onChanged;

  /// Set by the stress test, which drives the editor on a throwaway document:
  /// nothing is saved and the user's preferences are neither read nor written.
  final ValueChanged<DrawingController>? onDiagnosticsReady;

  @override
  State<DrawingPage> createState() => _DrawingPageState();
}

enum _EditorPanel { brush, layers }

class _SaveState {
  const _SaveState({
    this.isDirty = false,
    this.saving = false,
    this.exporting = false,
    this.saveError,
    this.lastSavedAt,
  });

  final bool isDirty;
  final bool saving;
  final bool exporting;
  final String? saveError;
  final DateTime? lastSavedAt;

  _SaveState copyWith({
    bool? isDirty,
    bool? saving,
    bool? exporting,
    Object? saveError = _sentinel,
    DateTime? lastSavedAt,
  }) {
    return _SaveState(
      isDirty: isDirty ?? this.isDirty,
      saving: saving ?? this.saving,
      exporting: exporting ?? this.exporting,
      saveError: identical(saveError, _sentinel)
          ? this.saveError
          : saveError as String?,
      lastSavedAt: lastSavedAt ?? this.lastSavedAt,
    );
  }

  static const Object _sentinel = Object();
}

int _projectPointCount(SketchDocument project) {
  var total = 0;
  for (final layer in project.layers) {
    for (final stroke in layer.items) {
      total += stroke.points.length;
    }
  }
  return total;
}

class _DrawingPageState extends State<DrawingPage> with WidgetsBindingObserver {
  static const Duration _autosaveDebounce = Duration(milliseconds: 1500);
  static const int _maxSaveRetries = 3;

  late final DrawingController controller;
  late final SelectionController selection;
  late final SelectionGesture selectionGesture;
  late final CropController crop;
  Object? _cropState;
  late final ValueNotifier<_SaveState> _saveState;
  final BrushPreferences _brushPreferences = BrushPreferences();
  final PalettePreferences _palettePreferences = PalettePreferences();
  final EditorPreferences _editorPreferences = EditorPreferences();

  Timer? _autosaveTimer;
  Timer? _retryTimer;
  Timer? _brushSaveTimer;
  Timer? _paletteSaveTimer;
  Timer? _readyFallbackTimer;
  Animation<double>? _routeAnimation;
  int _savedVersion = 0;
  int _lastSavedBrushVersion = 0;
  int _lastSavedPaletteVersion = 0;
  int _retryCount = 0;
  late DateTime _lastSavedAt;
  bool _canvasReady = true;
  bool _exiting = false;
  bool _canPop = false;
  bool _showHint = false;
  int _tourStep = 0;
  bool _isWide = false;
  bool _debugPerfVisible =
      kPerfDiagnostics && const bool.fromEnvironment('DEBUG_PERF_OVERLAY');
  _EditorPanel? _panel;
  Future<bool>? _saveOperation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lastSavedAt = widget.project.updatedAt;
    _saveState = ValueNotifier(_SaveState(lastSavedAt: _lastSavedAt));
    controller = DrawingController(document: widget.project);
    selection = SelectionController(controller);
    selectionGesture = SelectionGesture(selection);
    crop = CropController(controller);
    _savedVersion = controller.documentVersion;
    _lastSavedBrushVersion = controller.brushVersion;
    controller.addListener(_onControllerChanged);

    // Defer heavy initial layer rasterization until route transition settles
    // so opening large projects does not stall the navigation animation.
    if (_projectPointCount(widget.project) >= 4000) {
      _canvasReady = false;
      _readyFallbackTimer = Timer(
        const Duration(milliseconds: 220),
        _markCanvasReady,
      );
    }

    final onDiagnosticsReady = widget.onDiagnosticsReady;
    if (onDiagnosticsReady == null) {
      unawaited(_loadPreferences());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) onDiagnosticsReady(controller);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final symmetry = AppScope.maybeOf(context)?.symmetry;
    if (symmetry != null) controller.setSymmetry(symmetry);
    controller.snap.enabled = AppScope.maybeOf(context)?.snapping ?? true;
    if (!_canvasReady && _routeAnimation == null) {
      final animation = ModalRoute.of(context)?.animation;
      if (animation == null || animation.status == AnimationStatus.completed) {
        _markCanvasReady();
      } else {
        _routeAnimation = animation;
        animation.addStatusListener(_onRouteAnimationStatus);
      }
    }
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _markCanvasReady();
    }
  }

  void _markCanvasReady() {
    _readyFallbackTimer?.cancel();
    _readyFallbackTimer = null;
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _routeAnimation = null;
    if (!mounted || _canvasReady) return;
    setState(() => _canvasReady = true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autosaveTimer?.cancel();
    _retryTimer?.cancel();
    _brushSaveTimer?.cancel();
    _paletteSaveTimer?.cancel();
    _readyFallbackTimer?.cancel();
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    controller.removeListener(_onControllerChanged);
    crop.dispose();
    selectionGesture.dispose();
    selection.dispose();
    controller.dispose();
    _saveState.dispose();
    super.dispose();
  }

  Future<void> _loadPreferences() async {
    final state = await _brushPreferences.load();
    final palettes = await _palettePreferences.load();
    if (!mounted) return;
    controller.restoreBrushState(state);
    controller.restorePaletteState(palettes);
    _lastSavedBrushVersion = controller.brushVersion;
    _lastSavedPaletteVersion = controller.paletteVersion;
    _brushSaveTimer?.cancel();
    _paletteSaveTimer?.cancel();

    await _loadTour();
  }

  Future<void> _loadTour() async {
    final seen = await _editorPreferences.tourSeen();
    if (!mounted || _showHint == !seen) return;
    setState(() {
      _showHint = !seen;
      _tourStep = 0;
    });
  }

  /// What a crop in progress depends on.
  Object get _cropDependencies => (
    controller.documentVersion,
    controller.selectedTool,
    controller.shapeKind,
    controller.fillActive,
    controller.selectActive,
  );

  Future<void> _openCanvasMenu() async {
    crop.stop();
    final action = await showCanvasSheet(context);
    if (!mounted || action == null) return;
    // Applies a pending transform and clears the selection.
    selection.deselect();
    switch (action) {
      case CanvasAction.crop:
        if (_showHint) _dismissHint();
        setState(() => _panel = null);
        // The selection bar would share the crop bar's place.
        if (controller.selectActive) {
          controller.setTool(controller.selectedTool);
        }
        controller.fitToView();
        _cropState = _cropDependencies;
        crop.begin();
      case CanvasAction.resize || CanvasAction.scale:
        final scale = action == CanvasAction.scale;
        final choice = await showDialog<CanvasSizeChoice>(
          context: context,
          builder: (context) =>
              CanvasSizeDialog(document: controller.document, scale: scale),
        );
        if (!mounted || choice == null) return;
        controller.applyCanvas(
          scale
              ? scaleImage(controller.document, choice.width, choice.height)
              : resizeCanvas(
                  controller.document,
                  choice.width,
                  choice.height,
                  anchorX: choice.anchorX,
                  anchorY: choice.anchorY,
                ),
        );
      case CanvasAction.flipHorizontal || CanvasAction.flipVertical:
        controller.applyCanvas(
          flipCanvas(
            controller.document,
            horizontal: action == CanvasAction.flipHorizontal,
          ),
        );
      case CanvasAction.rotateRight ||
          CanvasAction.rotateLeft ||
          CanvasAction.rotateHalf:
        controller.applyCanvas(
          rotateCanvas(controller.document, switch (action) {
            CanvasAction.rotateRight => CanvasTurn.right,
            CanvasAction.rotateLeft => CanvasTurn.left,
            _ => CanvasTurn.half,
          }),
        );
    }
  }

  void _applyCrop() {
    if (!crop.active) return;
    final rect = crop.rect;
    crop.stop();
    controller.applyCanvas(cropCanvas(controller.document, rect));
  }

  Future<void> _editCropValues() async {
    final values = await showDialog<List<int>>(
      context: context,
      builder: (context) => CropValuesDialog(rect: crop.rect),
    );
    if (!mounted || values == null) return;
    crop.setRect(values[0], values[1], values[2], values[3]);
  }

  void _onControllerChanged() {
    if (widget.onDiagnosticsReady != null) return;
    if (crop.active && _cropState != _cropDependencies) crop.stop();
    // The first-run hint would cover the selection actions.
    if (_showHint && controller.selectActive) _dismissHint();
    if (controller.documentVersion != _savedVersion) {
      _retryCount = 0;
      _retryTimer?.cancel();
      _saveState.value = _saveState.value.copyWith(
        isDirty: true,
        saveError: null,
      );
      _scheduleAutosave();
    }
    if (controller.brushVersion != _lastSavedBrushVersion) {
      _scheduleBrushSave();
    }
    if (controller.paletteVersion != _lastSavedPaletteVersion) {
      _schedulePaletteSave();
    }
  }

  void _scheduleAutosave() {
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(_autosaveDebounce, () {
      // Never serialize or write while an active stroke is in progress.
      if (controller.isDrawing) {
        _scheduleAutosave();
        return;
      }
      if (!_isDirty) return;
      unawaited(_saveProject());
    });
  }

  void _scheduleBrushSave() {
    _brushSaveTimer?.cancel();
    _brushSaveTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(_persistBrushPreferences());
      unawaited(_persistPalettePreferences());
    });
  }

  void _schedulePaletteSave() {
    _paletteSaveTimer?.cancel();
    _paletteSaveTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(_persistPalettePreferences());
    });
  }

  Future<void> _persistBrushPreferences() async {
    if (widget.onDiagnosticsReady != null) return;
    if (controller.brushVersion == _lastSavedBrushVersion) return;
    try {
      await _brushPreferences.save(controller.brushState);
      _lastSavedBrushVersion = controller.brushVersion;
    } catch (error) {
      debugPrint('Could not persist brush preferences: $error');
    }
  }

  Future<void> _persistPalettePreferences() async {
    if (widget.onDiagnosticsReady != null) return;
    if (controller.paletteVersion == _lastSavedPaletteVersion) return;
    try {
      await _palettePreferences.save(controller.paletteState);
      _lastSavedPaletteVersion = controller.paletteVersion;
    } catch (error) {
      debugPrint('Could not persist color palettes: $error');
    }
  }

  bool get _isDirty => controller.documentVersion != _savedVersion;

  Future<bool> _saveProject() {
    final inFlight = _saveOperation;
    if (inFlight != null) return inFlight;
    if (!_isDirty) return Future<bool>.value(true);

    final operation = _performSave();
    _saveOperation = operation;
    unawaited(
      operation.whenComplete(() {
        if (identical(_saveOperation, operation)) {
          _saveOperation = null;
        }
        if (mounted &&
            !_exiting &&
            _isDirty &&
            _saveState.value.saveError == null) {
          _scheduleAutosave();
        }
      }),
    );
    return operation;
  }

  Future<bool> _performSave() async {
    final version = controller.documentVersion;
    final savedTime = DateTime.now();
    final snapshot = controller.document.copyWith(updatedAt: savedTime);
    _saveState.value = _saveState.value.copyWith(
      isDirty: true,
      saving: true,
      saveError: null,
    );

    try {
      await widget.onChanged(snapshot);
      if (version > _savedVersion) _savedVersion = version;
      _lastSavedAt = savedTime;
      _retryCount = 0;
      _retryTimer?.cancel();
      if (!mounted) return true;
      final stillDirty = controller.documentVersion != _savedVersion;
      _saveState.value = _saveState.value.copyWith(
        isDirty: stillDirty,
        saving: false,
        saveError: null,
        lastSavedAt: _lastSavedAt,
      );
      return true;
    } catch (error) {
      debugPrint('Autosave failed: $error');
      if (!mounted) return false;
      final wasError = _saveState.value.saveError != null;
      _saveState.value = _saveState.value.copyWith(
        isDirty: _isDirty,
        saving: false,
        saveError: error.toString(),
      );
      if (!wasError) {
        final s = AppStrings.of(context);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(s.saveFailed)));
      }
      if (!_exiting && _isDirty && _retryCount < _maxSaveRetries) {
        _retryCount++;
        final backoff = Duration(seconds: 2 << (_retryCount - 1));
        _retryTimer?.cancel();
        _retryTimer = Timer(backoff, () {
          if (!mounted || _exiting || !_isDirty) return;
          if (controller.isDrawing) {
            _scheduleAutosave();
            return;
          }
          unawaited(_saveProject());
        });
      }
      return false;
    }
  }

  Future<void> _exit() async {
    if (_exiting) return;
    _exiting = true;
    controller.cancelStroke();
    selection.apply();
    _autosaveTimer?.cancel();
    _retryTimer?.cancel();
    unawaited(_persistBrushPreferences());
    unawaited(_persistPalettePreferences());

    var saved = true;
    if (_saveOperation != null || _isDirty) {
      saved = await _saveProject();
      while (saved && _isDirty) {
        // A newer edit arrived while the previous save was in flight.
        _saveOperation = null;
        saved = await _saveProject();
      }
    }
    if (!mounted) return;

    if (!saved) {
      final s = AppStrings.of(context);
      final leave = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(s.saveFailed),
          content: Text(s.saveBeforeExitFailed),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.stay),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(s.exitWithoutSaving),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (leave != true) {
        _exiting = false;
        if (_isDirty) _scheduleAutosave();
        return;
      }
    }

    final resultDoc = controller.document.copyWith(updatedAt: _lastSavedAt);
    setState(() => _canPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop<SketchDocument>(resultDoc);
    });
  }

  @override
  void didHaveMemoryPressure() => controller.releaseMemory();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      if (_isDirty) {
        _autosaveTimer?.cancel();
        unawaited(_saveProject());
      }
      unawaited(_persistBrushPreferences());
      unawaited(_persistPalettePreferences());
    }
  }

  // ---------------------------------------------------------------------------
  // Commands used by the editor chrome
  // ---------------------------------------------------------------------------

  Future<void> _openColorPicker() async {
    final result = await showColorPicker(
      context,
      current: controller.currentColor,
      recentColors: controller.recentColors,
      paletteState: controller.paletteState,
      onPaletteChanged: controller.updatePaletteState,
    );
    if (!mounted || result == null) return;
    if (result.pickFromCanvas) {
      controller.setTool(EditorTool.eyedropper);
      final s = AppStrings.of(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(s.eyedropperActive)));
      return;
    }
    final color = result.color;
    if (color != null) controller.setColor(color);
  }

  void _openFill() {
    controller.selectFill();
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (context) => FillPanelBody(controller: controller),
      ),
    );
  }

  Future<void> _fillAt(Offset documentPoint) async {
    _showRasterResult(await controller.bucketFill(documentPoint));
  }

  Future<void> _insertImage() async {
    final s = AppStrings.of(context);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
      );
      if (!mounted || files.isEmpty) return;
      final length = await files.first.length();
      if (length != null && length > 128 * 1024 * 1024) {
        _showMessage(s.imageUnsupported);
        return;
      }
      final bytes = await files.first.readAsBytes();
      if (!mounted) return;
      _showRasterResult(
        await controller.insertImage(bytes, layerName: s.imageLayer),
      );
    } catch (error) {
      debugPrint('Image import failed: $error');
      if (mounted) _showMessage(s.imageUnsupported);
    }
  }

  Future<void> _pasteImage() async {
    final s = AppStrings.of(context);
    try {
      final bytes = await Pasteboard.image;
      if (!mounted) return;
      if (bytes == null || bytes.isEmpty) {
        _showMessage(s.clipboardNoImage);
        return;
      }
      _showRasterResult(
        await controller.insertImage(
          bytes,
          fromClipboard: true,
          layerName: s.imageLayer,
        ),
      );
    } catch (error) {
      debugPrint('Paste failed: $error');
      if (mounted) _showMessage(s.clipboardNoImage);
    }
  }

  void _showRasterResult(RasterResult result) {
    if (!mounted) return;
    final s = AppStrings.of(context);
    final message = switch (result) {
      RasterResult.success || RasterResult.busy => null,
      RasterResult.blocked => null,
      RasterResult.downscaled => s.imageDownscaled,
      RasterResult.nothing => s.fillNothing,
      RasterResult.outdated => s.fillOutdated,
      RasterResult.overBudget => s.imageLimitReached,
      RasterResult.unsupported => s.imageUnsupported,
      RasterResult.tooLarge => s.imageTooLarge,
    };
    if (result == RasterResult.blocked) _blocked();
    if (message != null) _showMessage(message);
  }

  bool _editingText = false;

  /// A tap with the text tool: edits the text there or writes a new one.
  Future<void> _textAt(Offset point) async {
    if (_editingText) return;
    final hit = controller.textAt(point);
    if (hit == null) {
      if (!controller.canDrawOnActiveLayer) return _blocked();
      if (!controller.document.bounds.contains(point)) return;
    }
    _editingText = true;
    final result = await showTextEditor(
      context,
      controller: controller,
      item: hit?.item,
    );
    _editingText = false;
    if (result == null || !mounted) return;

    final (:action, :text, :look) = result;
    var done = true;
    if (hit == null) {
      if (text.trim().isNotEmpty) {
        done = controller.addText(
          _snapped(TextItem.at(point, text: text, look: look)),
        );
      }
    } else {
      final (:layerId, :item) = hit;
      var current = item;
      if (action == TextEditAction.delete) {
        done = controller.replaceText(layerId, item, null);
      } else if (text != item.text || look != item.look) {
        current = item.edited(text, look);
        done = controller.replaceText(layerId, item, current);
      }
      if (done &&
          action == TextEditAction.transform &&
          text.trim().isNotEmpty) {
        controller.setActiveLayer(layerId);
        controller.selectSelectionTool();
        selection.selectItem(layerId, current);
      }
    }
    if (!done) _showMessage(AppStrings.of(context).textChanged);
  }

  /// A new text near a canvas or object line is aligned to it.
  TextItem _snapped(TextItem item) {
    if (!controller.snap.enabled) return item;
    final snapper = Snapper.forDocument(
      controller.document,
      scale: controller.viewport.scale,
      symmetry: controller.symmetry,
    );
    final delta = snapper.box(itemBox(item)).point;
    if (delta == Offset.zero) return item;
    return item.placed(
      center: item.center + delta,
      scaleX: item.scaleX,
      scaleY: item.scaleY,
      rotation: item.rotation,
    );
  }

  void _openShapes() {
    if (controller.shapeKind == null) {
      controller.setShapeKind(ShapeKind.rectangle);
    }
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (context) => ShapePanelBody(controller: controller),
      ),
    );
  }

  void _setSymmetry(SymmetrySettings value) {
    controller.setSymmetry(value);
    unawaited(AppScope.maybeOf(context)?.setSymmetry(value));
  }

  void _openSymmetry() {
    controller.axisMoving = false;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheetContext) => SymmetryPanelBody(
          controller: controller,
          onChanged: _setSymmetry,
          onMoveAxis: () {
            Navigator.of(sheetContext).pop();
            controller.axisMoving = true;
            _showMessage(AppStrings.of(context).symmetryMoveHint);
          },
        ),
      ),
    );
  }

  void _toggleBrushPanel() {
    if (_isWide) {
      setState(() {
        _panel = _panel == _EditorPanel.brush ? null : _EditorPanel.brush;
      });
    } else {
      _showBrushSheet();
    }
  }

  void _toggleLayersPanel() {
    if (_isWide) {
      setState(() {
        _panel = _panel == _EditorPanel.layers ? null : _EditorPanel.layers;
      });
    } else {
      _showLayersSheet();
    }
  }

  void _showBrushSheet() {
    final s = AppStrings.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => _EditorSheet(
        title: s.brushSettings,
        child: BrushPanelBody(controller: controller),
      ),
    );
  }

  void _showLayersSheet() {
    final s = AppStrings.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => _EditorSheet(
        title: s.layers,
        heightFactor: 0.82,
        child: LayersPanelBody(
          controller: controller,
          bottomInset: MediaQuery.paddingOf(context).bottom,
        ),
      ),
    );
  }

  Future<void> _renameProject() async {
    final result = await showRenameProjectDialog(
      context,
      controller.document.name,
    );
    if (result != null) controller.renameDocument(result);
  }

  Future<void> _editBackground() async {
    final result = await showDialog<CanvasBackground>(
      context: context,
      builder: (context) =>
          _BackgroundDialog(initial: controller.document.background),
    );
    if (result != null) controller.setBackground(result);
  }

  Future<void> _clearCanvas() async {
    final s = AppStrings.of(context);
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.clearCanvasTitle),
        content: Text(s.clearCanvasBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.clearCanvas),
          ),
        ],
      ),
    );
    if (approved == true) controller.clearCanvas();
  }

  void _showGestures() {
    final s = AppStrings.of(context);
    if (_showHint) _dismissHint();
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.gestures),
        content: Text(s.gesturesExtended),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.done),
          ),
        ],
      ),
    );
  }

  void _dismissHint() {
    unawaited(_editorPreferences.setTourSeen(true));
    setState(() => _showHint = false);
  }

  Future<void> _openSettings() async {
    final settings = AppScope.maybeOf(context);
    if (settings == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => SettingsPage(settings: settings)),
    );
    // "Show tips again" may have been pressed there.
    if (mounted) await _loadTour();
  }

  Future<bool?> _askExportOptions({required bool jpeg}) {
    return showDialog<bool>(
      context: context,
      builder: (context) => _ExportOptionsDialog(
        jpeg: jpeg,
        initiallyIncludeBackground:
            !jpeg || !controller.document.background.transparent,
      ),
    );
  }

  Future<void> _exportImage({required bool jpeg}) async {
    if (_saveState.value.exporting) return;
    final s = AppStrings.of(context);
    final includeBackground = await _askExportOptions(jpeg: jpeg);
    if (!mounted || includeBackground == null) return;

    selection.apply();
    _saveState.value = _saveState.value.copyWith(exporting: true);
    try {
      final bytes = jpeg
          ? await DocumentExporter.encodeJpeg(controller.document)
          : await DocumentExporter.encodePng(
              controller.document,
              includeBackground: includeBackground,
            );
      final extension = jpeg ? 'jpg' : 'png';
      final filename =
          '${DocumentExporter.safeFileName(controller.document.name)}.$extension';
      final uri = await FilePicker.saveFile(
        dialogTitle: s.exportDialogTitle,
        fileName: filename,
        bytes: bytes,
      );
      if (!mounted) return;
      if (uri != null) _showMessage(s.exportComplete);
    } catch (error) {
      debugPrint('Image export failed: $error');
      if (!mounted) return;
      _showMessage(s.imageExportFailed);
    } finally {
      if (mounted) {
        _saveState.value = _saveState.value.copyWith(exporting: false);
      }
    }
  }

  Future<void> _exportProjectFile() async {
    final s = AppStrings.of(context);
    selection.apply();
    try {
      final bytes = await DocumentExporter.encodeProject(
        controller.document.copyWith(updatedAt: DateTime.now()),
      );
      final uri = await FilePicker.saveFile(
        dialogTitle: s.exportProject,
        fileName:
            '${DocumentExporter.safeFileName(controller.document.name)}.sketch',
        bytes: bytes,
      );
      if (mounted && uri != null) _showMessage(s.exportSaved);
    } catch (error) {
      debugPrint('Project export failed: $error');
      if (!mounted) return;
      _showMessage(s.exportFailed);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _blocked() {
    final s = AppStrings.of(context);
    _showMessage(switch (controller.drawingBlock) {
      DrawingBlock.locked => s.layerLocked,
      DrawingBlock.group => s.groupActive,
      DrawingBlock.maskOff => s.maskOff,
      DrawingBlock.hidden || null => s.layerHidden,
    });
  }

  void _eyedropperEmpty() {
    _showMessage(AppStrings.of(context).transparentPixel);
  }

  void _undo() {
    // Undo first takes back a crop or transform that is only previewed.
    if (crop.active) {
      crop.stop();
    } else if (selection.isPending) {
      selection.cancel();
    } else {
      controller.undo();
    }
  }

  void _redo() {
    selection.cancel();
    controller.redo();
  }

  void _selectShape(SelectionShape shape) {
    controller.selectSelectionTool();
    selection.setShape(shape);
  }

  void _selectAll() {
    controller.selectSelectionTool();
    selection.selectAll();
  }

  void _pasteSelection() {
    final s = AppStrings.of(context);
    controller.selectSelectionTool();
    _showPasteResult(selection.paste(layerName: s.selectionLayer));
  }

  void _duplicateSelection() {
    final s = AppStrings.of(context);
    _showPasteResult(selection.duplicate(layerName: s.selectionLayer));
  }

  void _showPasteResult(PasteResult result) {
    if (result == PasteResult.blocked) _blocked();
    if (result == PasteResult.overBudget) {
      _showMessage(AppStrings.of(context).imageLimitReached);
    }
  }

  Future<void> _copySelection({bool cut = false}) async {
    if (!selection.hasSelection) return;
    final done = await (cut ? selection.cut() : selection.copy());
    if (!done && mounted) {
      _showMessage(AppStrings.of(context).selectionCopyFailed);
    }
  }

  /// Ctrl+V: the copied selection while selecting, else a system image.
  void _paste() {
    if (controller.selectActive && selection.hasClipboard) {
      _pasteSelection();
    } else {
      unawaited(_pasteImage());
    }
  }

  void _handleEnter() {
    if (crop.active) {
      _applyCrop();
    } else {
      selection.apply();
    }
  }

  void _handleEscape() {
    if (crop.active) {
      crop.stop();
    } else if (selection.isPending) {
      selectionGesture.cancel();
      selection.cancel();
    } else if (_panel != null) {
      setState(() => _panel = null);
    } else if (controller.selectActive && selection.hasSelection) {
      selection.deselect();
    } else if (_showHint) {
      _dismissHint();
    }
  }

  Map<ShortcutActivator, VoidCallback> _shortcuts() {
    VoidCallback tool(EditorTool value) =>
        () => controller.setTool(value);
    return {
      const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
      for (final meta in const [false, true]) ...{
        SingleActivator(LogicalKeyboardKey.keyA, control: !meta, meta: meta):
            _selectAll,
        SingleActivator(LogicalKeyboardKey.keyD, control: !meta, meta: meta):
            selection.deselect,
        SingleActivator(
          LogicalKeyboardKey.keyI,
          control: !meta,
          meta: meta,
          shift: true,
        ): selection.invert,
        SingleActivator(
          LogicalKeyboardKey.keyC,
          control: !meta,
          meta: meta,
        ): () =>
            unawaited(_copySelection()),
        SingleActivator(
          LogicalKeyboardKey.keyX,
          control: !meta,
          meta: meta,
        ): () =>
            unawaited(_copySelection(cut: true)),
        SingleActivator(LogicalKeyboardKey.keyJ, control: !meta, meta: meta):
            _duplicateSelection,
      },
      const SingleActivator(LogicalKeyboardKey.delete): selection.delete,
      const SingleActivator(LogicalKeyboardKey.backspace): selection.delete,
      const SingleActivator(LogicalKeyboardKey.enter): _handleEnter,
      const SingleActivator(LogicalKeyboardKey.numpadEnter): _handleEnter,
      const SingleActivator(LogicalKeyboardKey.keyM): () =>
          _selectShape(SelectionShape.rectangle),
      const SingleActivator(LogicalKeyboardKey.keyL): () =>
          _selectShape(SelectionShape.lasso),
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
      const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): _undo,
      const SingleActivator(
        LogicalKeyboardKey.keyZ,
        control: true,
        shift: true,
      ): _redo,
      const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true):
          _redo,
      const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redo,
      const SingleActivator(LogicalKeyboardKey.digit1): tool(EditorTool.pencil),
      const SingleActivator(LogicalKeyboardKey.digit2): tool(EditorTool.ink),
      const SingleActivator(LogicalKeyboardKey.digit3): tool(EditorTool.marker),
      const SingleActivator(LogicalKeyboardKey.digit4): tool(
        EditorTool.highlighter,
      ),
      const SingleActivator(LogicalKeyboardKey.digit5): tool(
        EditorTool.airbrush,
      ),
      const SingleActivator(LogicalKeyboardKey.digit6): tool(EditorTool.pixel),
      const SingleActivator(LogicalKeyboardKey.keyE): tool(EditorTool.eraser),
      const SingleActivator(LogicalKeyboardKey.keyG): controller.selectFill,
      const SingleActivator(LogicalKeyboardKey.keyT): controller.selectText,
      const SingleActivator(LogicalKeyboardKey.keyV, control: true): _paste,
      const SingleActivator(LogicalKeyboardKey.keyV, meta: true): _paste,
      const SingleActivator(LogicalKeyboardKey.keyI): tool(
        EditorTool.eyedropper,
      ),
      const SingleActivator(LogicalKeyboardKey.bracketLeft): () =>
          controller.adjustBrushSize(0.8),
      const SingleActivator(LogicalKeyboardKey.bracketRight): () =>
          controller.adjustBrushSize(1.25),
      const SingleActivator(LogicalKeyboardKey.equal): () =>
          controller.zoomIn(),
      const SingleActivator(LogicalKeyboardKey.equal, shift: true): () =>
          controller.zoomIn(),
      const SingleActivator(LogicalKeyboardKey.minus): () =>
          controller.zoomOut(),
      const SingleActivator(LogicalKeyboardKey.digit0, control: true):
          controller.fitToView,
      const SingleActivator(LogicalKeyboardKey.digit1, control: true):
          controller.resetZoom,
      const SingleActivator(LogicalKeyboardKey.digit0, meta: true):
          controller.fitToView,
      const SingleActivator(LogicalKeyboardKey.digit1, meta: true):
          controller.resetZoom,
      if (kPerfDiagnostics) ...{
        const SingleActivator(LogicalKeyboardKey.f9): _toggleDebugPerf,
        const SingleActivator(
          LogicalKeyboardKey.keyD,
          control: true,
          shift: true,
        ): _toggleDebugPerf,
        const SingleActivator(LogicalKeyboardKey.keyD, meta: true, shift: true):
            _toggleDebugPerf,
      },
    };
  }

  void _toggleDebugPerf() {
    if (!kPerfDiagnostics) return;
    setState(() => _debugPerfVisible = !_debugPerfVisible);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = AppStrings.of(context);
    final appSettings = AppScope.maybeOf(context);
    final oled = appSettings?.theme == AppTheme.oled;
    final workspace = workspaceColorFor(theme.brightness, oled: oled);

    return PopScope<Object?>(
      canPop: _canPop,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        unawaited(_exit());
      },
      child: CallbackShortcuts(
        bindings: _shortcuts(),
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: workspace,
            body: LayoutBuilder(
              builder: (context, constraints) {
                controller.devicePixelRatio = MediaQuery.devicePixelRatioOf(
                  context,
                );
                controller.setViewSize(constraints.biggest);
                final size = constraints.biggest;
                final wide = size.width >= 900;
                _isWide = wide;
                final safe = MediaQuery.paddingOf(context);
                final margin = wide ? 16.0 : 12.0;
                final top = safe.top + margin;

                final topControls = Positioned(
                  top: margin,
                  left: margin,
                  right: margin,
                  child: SafeArea(
                    bottom: false,
                    child: ValueListenableBuilder<_SaveState>(
                      valueListenable: _saveState,
                      builder: (context, saveState, _) {
                        return _TopControls(
                          controller: controller,
                          projectName: controller.document.name,
                          showName: size.width >= 520,
                          isWide: wide,
                          isDirty: saveState.isDirty || _isDirty,
                          saving: saveState.saving,
                          exporting: saveState.exporting,
                          saveError: saveState.saveError,
                          lastSavedAt: saveState.lastSavedAt,
                          onBack: _exit,
                          onUndo: _undo,
                          onRedo: _redo,
                          onExportPng: () => _exportImage(jpeg: false),
                          onExportJpeg: () => _exportImage(jpeg: true),
                          onExportProject: _exportProjectFile,
                          onToggleFinger: controller.toggleFingerDrawing,
                          onRename: _renameProject,
                          onBackground: _editBackground,
                          onCanvas: _openCanvasMenu,
                          onClear: _clearCanvas,
                          onInsertImage: _insertImage,
                          onPasteImage: _pasteImage,
                          onGestures: _showGestures,
                          onSettings: _openSettings,
                        );
                      },
                    ),
                  ),
                );

                return Stack(
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: _WorkspacePainter(
                            isDark: theme.brightness == Brightness.dark,
                          ),
                        ),
                      ),
                    ),
                    if (_canvasReady)
                      Positioned.fill(
                        child: _CanvasSurface(
                          controller: controller,
                          selection: selectionGesture,
                          crop: crop,
                          isDark: theme.brightness == Brightness.dark,
                          onBlocked: _blocked,
                          onFill: _fillAt,
                          onText: (point) => unawaited(_textAt(point)),
                          onEyedropperEmpty: _eyedropperEmpty,
                          onAxisMoved: _setSymmetry,
                        ),
                      ),
                    topControls,
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: ValueListenableBuilder<bool>(
                        valueListenable: controller.rasterBusy,
                        builder: (context, busy, _) => busy
                            ? const LinearProgressIndicator()
                            : const SizedBox.shrink(),
                      ),
                    ),
                    if (wide)
                      Positioned(
                        left: margin + 80,
                        right: margin + 80,
                        top: top + 64,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SelectionBar(
                              selection: selection,
                              onPaste: _pasteSelection,
                              onDuplicate: _duplicateSelection,
                              onCopy: () => unawaited(_copySelection()),
                              onCut: () => unawaited(_copySelection(cut: true)),
                            ),
                            MaskBar(controller: controller),
                          ],
                        ),
                      ),
                    Positioned(
                      left: margin,
                      right: margin,
                      top: top + 64,
                      child: Center(
                        child: CropBar(
                          crop: crop,
                          onValues: _editCropValues,
                          onApply: _applyCrop,
                        ),
                      ),
                    ),
                    if (wide)
                      Positioned(
                        left: margin,
                        top: top + 64,
                        bottom: margin,
                        child: SafeArea(
                          top: false,
                          child: Align(
                            alignment: Alignment.topLeft,
                            child: ToolRail(
                              controller: controller,
                              axis: Axis.vertical,
                              onColorTap: _openColorPicker,
                              onBrushSettings: _toggleBrushPanel,
                              onLayers: _toggleLayersPanel,
                              onShapes: _openShapes,
                              onFill: _openFill,
                              onText: controller.selectText,
                              onSymmetry: _openSymmetry,
                              brushSettingsOpen: _panel == _EditorPanel.brush,
                              layersOpen: _panel == _EditorPanel.layers,
                            ),
                          ),
                        ),
                      )
                    else
                      Positioned(
                        left: margin,
                        right: margin,
                        bottom: margin,
                        child: SafeArea(
                          top: false,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Center(child: MaskBar(controller: controller)),
                              Center(
                                child: SelectionBar(
                                  selection: selection,
                                  onPaste: _pasteSelection,
                                  onDuplicate: _duplicateSelection,
                                  onCopy: () => unawaited(_copySelection()),
                                  onCut: () =>
                                      unawaited(_copySelection(cut: true)),
                                ),
                              ),
                              const SizedBox(height: 6),
                              ZoomControls(
                                controller: controller,
                                compact: true,
                              ),
                              const SizedBox(height: 6),
                              ToolRail(
                                controller: controller,
                                axis: Axis.horizontal,
                                onColorTap: _openColorPicker,
                                onBrushSettings: _toggleBrushPanel,
                                onLayers: _toggleLayersPanel,
                                onShapes: _openShapes,
                                onFill: _openFill,
                                onText: controller.selectText,
                                onSymmetry: _openSymmetry,
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (wide)
                      Positioned(
                        right: margin,
                        bottom: margin,
                        child: SafeArea(
                          top: false,
                          child: ZoomControls(controller: controller),
                        ),
                      ),
                    if (wide && _panel == _EditorPanel.brush)
                      Positioned(
                        right: margin,
                        top: top + 64,
                        bottom: margin + 56,
                        width: 330,
                        child: SafeArea(
                          top: false,
                          child: SketchPanel(
                            child: Column(
                              children: [
                                _PanelHeader(
                                  title: s.brushSettings,
                                  onClose: () => setState(() => _panel = null),
                                ),
                                Expanded(
                                  child: BrushPanelBody(controller: controller),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (wide && _panel == _EditorPanel.layers)
                      Positioned(
                        right: margin,
                        top: top + 64,
                        bottom: margin + 56,
                        width: 330,
                        child: SafeArea(
                          top: false,
                          child: SketchPanel(
                            child: LayersPanelBody(
                              controller: controller,
                              onClose: () => setState(() => _panel = null),
                            ),
                          ),
                        ),
                      ),
                    if (_showHint)
                      Positioned(
                        left: wide ? margin + 78 : margin,
                        right: wide ? null : margin,
                        bottom: wide ? margin : margin + 118,
                        width: wide ? 330 : null,
                        child: _TourCard(
                          steps: s.tourSteps,
                          step: _tourStep,
                          strings: s,
                          onNext: () {
                            if (_tourStep + 1 < s.tourSteps.length) {
                              setState(() => _tourStep++);
                            } else {
                              _dismissHint();
                            }
                          },
                          onSkip: _dismissHint,
                        ),
                      ),
                    if (kPerfDiagnostics && _debugPerfVisible)
                      DebugPerfOverlay(
                        controller: controller,
                        stressPage: (onReady) => DrawingPage(
                          project: SketchDocument.blank(name: 'Stress'),
                          onChanged: (_) async {},
                          onDiagnosticsReady: onReady,
                        ),
                        onClose: _toggleDebugPerf,
                      ),
                    if (kPerfDiagnostics && !_debugPerfVisible)
                      SafeArea(
                        child: Align(
                          alignment: Alignment.bottomLeft,
                          child: Padding(
                            padding: const EdgeInsets.only(
                              left: 12,
                              bottom: 12,
                            ),
                            child: GestureDetector(
                              onTap: _toggleDebugPerf,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Text(
                                  'PERF',
                                  style: TextStyle(
                                    color: Color(0xFF64D2FF),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    fontFamily: 'monospace',
                                    decoration: TextDecoration.none,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Top chrome
// -----------------------------------------------------------------------------

class _TopControls extends StatelessWidget {
  const _TopControls({
    required this.controller,
    required this.projectName,
    required this.showName,
    required this.isWide,
    required this.isDirty,
    required this.saving,
    required this.exporting,
    required this.saveError,
    required this.lastSavedAt,
    required this.onBack,
    required this.onUndo,
    required this.onRedo,
    required this.onExportPng,
    required this.onExportJpeg,
    required this.onExportProject,
    required this.onToggleFinger,
    required this.onRename,
    required this.onBackground,
    required this.onCanvas,
    required this.onClear,
    required this.onInsertImage,
    required this.onPasteImage,
    required this.onGestures,
    required this.onSettings,
  });

  final DrawingController controller;
  final String projectName;
  final bool showName;
  final bool isWide;
  final bool isDirty;
  final bool saving;
  final bool exporting;
  final String? saveError;
  final DateTime? lastSavedAt;
  final VoidCallback onBack;
  final VoidCallback onUndo;
  final VoidCallback onRedo;
  final VoidCallback onExportPng;
  final VoidCallback onExportJpeg;
  final VoidCallback onExportProject;
  final VoidCallback onToggleFinger;
  final VoidCallback onRename;
  final VoidCallback onBackground;
  final VoidCallback onCanvas;
  final VoidCallback onClear;
  final VoidCallback onInsertImage;
  final VoidCallback onPasteImage;
  final VoidCallback onGestures;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: SketchPanel(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: s.allProjects,
                        onPressed: onBack,
                        icon: const Icon(FluentIcons.arrow_left_24_regular),
                      ),
                      if (showName) ...[
                        const SizedBox(width: 2),
                        Flexible(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 280),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  projectName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.labelLarge,
                                ),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _StatusDot(
                                      isDirty: isDirty,
                                      saving: saving,
                                      saveError: saveError,
                                      lastSavedAt: lastSavedAt,
                                      strings: s,
                                      compactPadding: true,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        _statusText(s),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall
                                            ?.copyWith(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (lastSavedAt != null)
                                  Text(
                                    s.lastSaved(lastSavedAt!),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          fontSize: 11,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant
                                              .withValues(alpha: 0.78),
                                        ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ] else
                        _StatusDot(
                          isDirty: isDirty,
                          saving: saving,
                          saveError: saveError,
                          lastSavedAt: lastSavedAt,
                          strings: s,
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SketchPanel(
              padding: const EdgeInsets.all(5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: s.undo,
                    onPressed: controller.canUndo ? onUndo : null,
                    icon: const Icon(FluentIcons.arrow_undo_24_regular),
                  ),
                  IconButton(
                    tooltip: s.redo,
                    onPressed: controller.canRedo ? onRedo : null,
                    icon: const Icon(FluentIcons.arrow_redo_24_regular),
                  ),
                  PopupMenuButton<String>(
                    tooltip: s.export,
                    enabled: !exporting,
                    icon: exporting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(FluentIcons.arrow_export_24_regular),
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        value: 'png',
                        child: _menuRow(
                          FluentIcons.image_24_regular,
                          s.exportPng,
                        ),
                      ),
                      PopupMenuItem(
                        value: 'jpeg',
                        child: _menuRow(
                          FluentIcons.image_24_regular,
                          s.exportJpeg,
                        ),
                      ),
                      PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'project',
                        child: _menuRow(
                          FluentIcons.document_24_regular,
                          s.exportProjectFile,
                        ),
                      ),
                    ],
                    onSelected: (value) {
                      if (value == 'png') onExportPng();
                      if (value == 'jpeg') onExportJpeg();
                      if (value == 'project') onExportProject();
                    },
                  ),
                  PopupMenuButton<String>(
                    tooltip: s.editorMore,
                    icon: const Icon(FluentIcons.more_horizontal_24_regular),
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        value: 'finger',
                        child: Semantics(
                          checked: controller.fingerDrawing,
                          child: Row(
                            children: [
                              Expanded(
                                child: _menuRow(
                                  FluentIcons.hand_draw_24_regular,
                                  s.fingerDrawing,
                                ),
                              ),
                              if (controller.fingerDrawing) ...[
                                const SizedBox(width: 8),
                                const Icon(
                                  FluentIcons.checkmark_24_regular,
                                  size: 18,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'insertImage',
                        child: _menuRow(
                          FluentIcons.image_24_regular,
                          s.insertImage,
                        ),
                      ),
                      PopupMenuItem(
                        value: 'pasteImage',
                        child: _menuRow(
                          FluentIcons.document_24_regular,
                          s.pasteImage,
                        ),
                      ),
                      PopupMenuItem(
                        value: 'rename',
                        child: _menuRow(
                          FluentIcons.edit_24_regular,
                          s.renameProject,
                        ),
                      ),
                      PopupMenuItem(
                        value: 'canvas',
                        child: _menuRow(
                          FluentIcons.document_24_regular,
                          s.canvas,
                        ),
                      ),
                      PopupMenuItem(
                        value: 'background',
                        child: _menuRow(
                          FluentIcons.color_fill_24_regular,
                          s.background,
                        ),
                      ),
                      PopupMenuItem(
                        value: 'fit',
                        child: _menuRow(
                          FluentIcons.zoom_fit_24_regular,
                          s.zoomFit,
                        ),
                      ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'gestures',
                        child: _menuRow(
                          FluentIcons.info_24_regular,
                          s.gestures,
                        ),
                      ),
                      PopupMenuItem(
                        value: 'settings',
                        child: _menuRow(
                          FluentIcons.settings_24_regular,
                          s.settings,
                        ),
                      ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'clear',
                        child: _menuRow(
                          FluentIcons.broom_24_regular,
                          s.clearCanvas,
                        ),
                      ),
                    ],
                    onSelected: (value) {
                      switch (value) {
                        case 'finger':
                          onToggleFinger();
                          break;
                        case 'insertImage':
                          onInsertImage();
                          break;
                        case 'pasteImage':
                          onPasteImage();
                          break;
                        case 'rename':
                          onRename();
                          break;
                        case 'canvas':
                          onCanvas();
                          break;
                        case 'background':
                          onBackground();
                          break;
                        case 'fit':
                          controller.fitToView();
                          break;
                        case 'gestures':
                          onGestures();
                          break;
                        case 'settings':
                          onSettings();
                          break;
                        case 'clear':
                          onClear();
                          break;
                      }
                    },
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  String _statusText(AppStrings s) {
    if (saveError != null) return s.saveStatusFailed;
    if (saving) return s.saving;
    if (isDirty) return s.unsaved;
    return s.saved;
  }

  Widget _menuRow(IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 19),
        const SizedBox(width: 10),
        Flexible(
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({
    required this.isDirty,
    required this.saving,
    required this.saveError,
    required this.lastSavedAt,
    required this.strings,
    this.compactPadding = false,
  });

  static const Color savedColor = Color(0xFF34C759);
  static const Color pendingColor = Color(0xFFFF9500);
  static const Color errorColor = Color(0xFFFF3B30);

  final bool isDirty;
  final bool saving;
  final String? saveError;
  final DateTime? lastSavedAt;
  final AppStrings strings;
  final bool compactPadding;

  @override
  Widget build(BuildContext context) {
    final color = saveError != null
        ? errorColor
        : (saving || isDirty)
        ? pendingColor
        : savedColor;
    final status = saveError != null
        ? strings.saveStatusFailed
        : saving
        ? strings.saving
        : isDirty
        ? strings.unsaved
        : strings.saved;
    final tooltip = lastSavedAt != null
        ? '$status\n${strings.lastSaved(lastSavedAt!)}'
        : status;

    return Tooltip(
      message: tooltip,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: compactPadding ? 0 : 6),
        child: SizedBox(
          width: 9,
          height: 9,
          child: DecoratedBox(
            key: const ValueKey<String>('save_status_dot'),
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
      ),
    );
  }
}

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.title, required this.onClose});

  final String title;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 6, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
          IconButton(
            tooltip: AppStrings.of(context).close,
            onPressed: onClose,
            icon: const Icon(FluentIcons.dismiss_24_regular, size: 20),
          ),
        ],
      ),
    );
  }
}

class _EditorSheet extends StatelessWidget {
  const _EditorSheet({
    required this.title,
    required this.child,
    this.heightFactor = 0.72,
  });

  final String title;
  final Widget child;
  final double heightFactor;

  @override
  Widget build(BuildContext context) {
    return FractionallySizedBox(
      heightFactor: heightFactor,
      child: Column(
        children: [
          const SizedBox(height: 6),
          Container(
            width: 42,
            height: 4,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.onSurfaceVariant
                  .withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          _PanelHeader(title: title, onClose: () => Navigator.pop(context)),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// A step of the first-run tour. It never blocks the canvas.
class _TourCard extends StatelessWidget {
  const _TourCard({
    required this.steps,
    required this.step,
    required this.strings,
    required this.onNext,
    required this.onSkip,
  });

  final List<(String, String)> steps;
  final int step;
  final AppStrings strings;
  final VoidCallback onNext;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (title, body) = steps[step];
    final last = step == steps.length - 1;
    return SketchPanel(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(body, style: theme.textTheme.bodySmall),
          Row(
            children: [
              Text(
                '${step + 1}/${steps.length}',
                style: theme.textTheme.labelSmall,
              ),
              const SizedBox(width: 8),
              // Long translations wrap instead of overflowing a narrow card.
              Expanded(
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                    if (!last)
                      TextButton(
                        onPressed: onSkip,
                        child: Text(strings.tourSkip),
                      ),
                    TextButton(
                      onPressed: onNext,
                      child: Text(last ? strings.dismiss : strings.tourNext),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BackgroundDialog extends StatefulWidget {
  const _BackgroundDialog({required this.initial});

  final CanvasBackground initial;

  @override
  State<_BackgroundDialog> createState() => _BackgroundDialogState();
}

class _BackgroundDialogState extends State<_BackgroundDialog> {
  late bool _transparent = widget.initial.transparent;
  late Color _color = widget.initial.color.toARGB32() == 0
      ? Colors.white
      : widget.initial.color;

  Future<void> _pickColor() async {
    final result = await showColorPicker(
      context,
      current: _color,
      recentColors: const [Colors.white, kPaper, Colors.black],
    );
    if (!mounted || result == null || result.pickFromCanvas) return;
    final color = result.color;
    if (color != null) {
      setState(() {
        _color = color;
        _transparent = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final theme = Theme.of(context);

    return AlertDialog(
      title: Text(s.background),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                avatar: const Icon(FluentIcons.color_fill_24_regular, size: 18),
                label: Text(s.solidBackground),
                selected: !_transparent,
                onSelected: (_) => setState(() => _transparent = false),
              ),
              ChoiceChip(
                avatar: const Icon(FluentIcons.grid_24_regular, size: 18),
                label: Text(s.transparentBackground),
                selected: _transparent,
                onSelected: (_) => setState(() => _transparent = true),
              ),
            ],
          ),
          if (!_transparent) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Text(s.backgroundColor),
                const SizedBox(width: 12),
                InkWell(
                  onTap: _pickColor,
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: _color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: theme.colorScheme.outlineVariant,
                        width: 2,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(_hex(_color), style: theme.textTheme.bodySmall),
              ],
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            _transparent
                ? CanvasBackground.transparentBackground
                : CanvasBackground(transparent: false, color: _color),
          ),
          child: Text(s.apply),
        ),
      ],
    );
  }

  String _hex(Color color) {
    final value = color.toARGB32() & 0x00FFFFFF;
    return '#${value.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }
}

class _ExportOptionsDialog extends StatefulWidget {
  const _ExportOptionsDialog({
    required this.jpeg,
    required this.initiallyIncludeBackground,
  });

  final bool jpeg;
  final bool initiallyIncludeBackground;

  @override
  State<_ExportOptionsDialog> createState() => _ExportOptionsDialogState();
}

class _ExportOptionsDialogState extends State<_ExportOptionsDialog> {
  late bool _includeBackground = widget.initiallyIncludeBackground;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    return AlertDialog(
      title: Text(s.exportDialogTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.jpeg ? s.exportJpeg : s.exportPng),
          const SizedBox(height: 10),
          if (!widget.jpeg) ...[
            CheckboxListTile(
              shape: standaloneTileShape(Theme.of(context).colorScheme),
              tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
              value: _includeBackground,
              onChanged: (value) =>
                  setState(() => _includeBackground = value ?? false),
              title: Text(s.includeBackground),
            ),
            const SizedBox(height: 10),
          ],
          Text(
            widget.jpeg ? s.jpegBackgroundHint : s.pngTransparencyHint,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _includeBackground),
          child: Text(s.export),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Canvas input and painting
// -----------------------------------------------------------------------------

class _CanvasSurface extends StatefulWidget {
  const _CanvasSurface({
    required this.controller,
    required this.selection,
    required this.crop,
    required this.isDark,
    required this.onBlocked,
    required this.onFill,
    required this.onText,
    required this.onEyedropperEmpty,
    required this.onAxisMoved,
  });

  final ValueChanged<SymmetrySettings> onAxisMoved;
  final DrawingController controller;
  final SelectionGesture selection;
  final CropController crop;
  final bool isDark;
  final VoidCallback onBlocked;
  final ValueChanged<Offset> onFill;
  final ValueChanged<Offset> onText;
  final VoidCallback onEyedropperEmpty;

  @override
  State<_CanvasSurface> createState() => _CanvasSurfaceState();
}

class _CanvasSurfaceState extends State<_CanvasSurface> {
  final ValueNotifier<Offset?> _hover = ValueNotifier(null);
  final Map<int, Offset> _touchPositions = {};
  final Set<int> _touchIds = {};

  int? _drawPointer;
  int? _eyedropperPointer;
  int? _fillPointer;

  /// The pointer dragging the selection or crop overlay.
  int? _selectPointer;
  bool _selectIsTouch = false;
  CanvasDrag? _drag;

  /// The overlay that takes drags instead of the brush, if any.
  late final SymmetryAxisDrag _axisDrag = SymmetryAxisDrag(
    controller,
    onDone: (value) => widget.onAxisMoved(value),
  );

  CanvasDrag? get _overlay => widget.crop.active
      ? widget.crop
      : controller.axisMoving
      ? _axisDrag
      : controller.selectActive
      ? widget.selection
      : null;
  Offset _fillStart = Offset.zero;
  PointerDeviceKind? _drawKind;
  bool _drawIsTouch = false;
  bool _navigation = false;
  Offset _navCenter = Offset.zero;

  /// When a stylus last touched or hovered over the canvas. A palm often lands
  /// right after the pen lifts, so touches are ignored for a moment.
  Duration? _stylusSeenAt;
  static const Duration _palmGrace = Duration(milliseconds: 300);
  double _navAngle = 0;
  int? _rotatePointer;
  Offset _rotateLast = Offset.zero;
  double _navSpan = 0;
  bool _suppressTouchDraw = false;
  int? _panPointer;
  Offset _panLast = Offset.zero;
  double _trackpadScale = 1;
  double _trackpadRotation = 0;
  Timer? _stationarySprayTimer;
  Offset? _lastDrawDocPoint;
  double _lastDrawPressure = 1;
  double _lastDrawTilt = 0;

  DrawingController get controller => widget.controller;

  @override
  void dispose() {
    _stopStationarySpray();
    _hover.dispose();
    super.dispose();
  }

  void _startStationarySpray() {
    _stationarySprayTimer?.cancel();
    _stationarySprayTimer = Timer.periodic(const Duration(milliseconds: 35), (
      _,
    ) {
      if (_drawPointer == null ||
          !controller.isDrawing ||
          controller.selectedTool != EditorTool.airbrush) {
        _stopStationarySpray();
        return;
      }
      final point = _lastDrawDocPoint;
      if (point != null) {
        controller.pulseStationarySpray(
          point,
          pressure: _lastDrawPressure,
          tilt: _lastDrawTilt,
        );
      }
    });
  }

  void _stopStationarySpray() {
    _stationarySprayTimer?.cancel();
    _stationarySprayTimer = null;
  }

  static const int _domEraserButton = 0x20;

  static bool _isStylus(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;

  static double _pressure(PointerEvent event) {
    if (!_isStylus(event.kind)) return 1;
    final range = event.pressureMax - event.pressureMin;
    if (range <= 0) return 1;
    return ((event.pressure - event.pressureMin) / range)
        .clamp(0.05, 1.0)
        .toDouble();
  }

  static double _tilt(PointerEvent event) {
    if (!_isStylus(event.kind)) return 0;
    // Browsers report tilt towards the left or the top as negative.
    return event.tilt.abs().clamp(0.0, math.pi / 2).toDouble();
  }

  /// Forgets touches already down: they are the hand holding the stylus.
  void _dropTouches() {
    if (_panPointer != null && _touchIds.contains(_panPointer)) {
      _panPointer = null;
    }
    _touchPositions.clear();
    _touchIds.clear();
    _navigation = false;
    _suppressTouchDraw = false;
  }

  void _onPointerDown(PointerDownEvent event) {
    _hover.value = null;
    final kind = event.kind;

    if (kind == PointerDeviceKind.trackpad) return;
    if (_isStylus(kind)) {
      _stylusSeenAt = event.timeStamp;
      _dropTouches();
    }
    controller.snap.touch = kind == PointerDeviceKind.touch;

    if (kind == PointerDeviceKind.touch) {
      // Palm rejection: while a stylus (or mouse) is drawing, touch input is
      // ignored so a resting hand cannot move the viewport under the pen.
      if ((_drawPointer != null && !_drawIsTouch) ||
          (_selectPointer != null && !_selectIsTouch)) {
        return;
      }
      final seen = _stylusSeenAt;
      if (seen != null && event.timeStamp - seen < _palmGrace) return;
      _touchPositions[event.pointer] = event.localPosition;
      _touchIds.add(event.pointer);
      if (_touchIds.length >= 2) {
        _startNavigation();
        return;
      }
      if (_suppressTouchDraw) return;
      // Selecting does not depend on finger drawing being on.
      if (!controller.fingerDrawing &&
          _overlay == null &&
          !controller.textActive) {
        // Only the stylus draws; one finger moves the view.
        _panPointer = event.pointer;
        _panLast = event.localPosition;
        return;
      }
    }

    if (kind == PointerDeviceKind.mouse) {
      if ((event.buttons & kMiddleMouseButton) != 0) {
        _panPointer = event.pointer;
        _panLast = event.localPosition;
        return;
      }
      if ((event.buttons & kPrimaryMouseButton) == 0) return;
      if (HardwareKeyboard.instance.isAltPressed) {
        // Alt+drag rotates the view around the canvas center.
        _rotatePointer = event.pointer;
        _rotateLast = event.localPosition;
        return;
      }
    }

    final overlay = _overlay;
    if (overlay != null) {
      final takesOver =
          _selectPointer != null && _selectIsTouch && _isStylus(kind);
      if (_selectPointer == null || takesOver) {
        if (takesOver) _drag?.cancel();
        _selectPointer = event.pointer;
        _selectIsTouch = kind == PointerDeviceKind.touch;
        _drag = overlay..start(event.localPosition);
      }
      return;
    }

    if (controller.selectedTool == EditorTool.eyedropper) {
      _eyedropperPointer = event.pointer;
      return;
    }

    // A text can be edited on another layer than the active one.
    if (!controller.canDrawOnActiveLayer && !controller.textActive) {
      widget.onBlocked();
      return;
    }

    // Fill and text happen on release, so a pinch can still take over.
    if ((controller.fillActive || controller.textActive) &&
        kind != PointerDeviceKind.invertedStylus) {
      if (_drawPointer == null) {
        _fillPointer = event.pointer;
        _fillStart = event.localPosition;
      }
      return;
    }

    if (_drawPointer != null) {
      if (_isStylus(kind) && !_isStylus(_drawKind ?? kind)) {
        if (_drawIsTouch) controller.cancelStroke();
        _drawPointer = null;
      } else {
        return;
      }
    }

    final documentPoint = controller.viewport.toDocument(event.localPosition);
    if (!controller.document.bounds.contains(documentPoint)) return;

    _drawPointer = event.pointer;
    _drawKind = kind;
    _drawIsTouch = kind == PointerDeviceKind.touch;
    _lastDrawDocPoint = documentPoint;
    _lastDrawPressure = _pressure(event);
    _lastDrawTilt = _tilt(event);

    final began = controller.beginStroke(
      documentPoint,
      pressure: _lastDrawPressure,
      tilt: _lastDrawTilt,
      // Browsers report the eraser end of a pen as a button, not a kind.
      toolOverride:
          kind == PointerDeviceKind.invertedStylus ||
              (_isStylus(kind) && (event.buttons & _domEraserButton) != 0)
          ? EditorTool.eraser
          : null,
    );
    if (!began) {
      _drawPointer = null;
      _drawKind = null;
      _stopStationarySpray();
    } else if (controller.selectedTool == EditorTool.airbrush) {
      _startStationarySpray();
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    final kind = event.kind;

    if (_isStylus(kind)) _stylusSeenAt = event.timeStamp;
    if (kind == PointerDeviceKind.touch) {
      // A rejected palm must not take part in gestures.
      if (!_touchIds.contains(event.pointer)) return;
      _touchPositions[event.pointer] = event.localPosition;
      if (_navigation) {
        _updateNavigation();
        return;
      }
      if (_suppressTouchDraw) return;
    }

    if (event.pointer == _panPointer) {
      controller.panBy(event.localPosition - _panLast);
      _panLast = event.localPosition;
      return;
    }

    if (event.pointer == _rotatePointer) {
      final center = controller.viewport.viewSize.center(Offset.zero);
      final before = _rotateLast - center;
      final after = event.localPosition - center;
      if (before.distance > 1 && after.distance > 1) {
        controller.rotateAt(
          center,
          math.atan2(after.dy, after.dx) - math.atan2(before.dy, before.dx),
        );
      }
      _rotateLast = event.localPosition;
      return;
    }

    if (event.pointer == _selectPointer) {
      _drag?.update(event.localPosition);
      return;
    }

    if (event.pointer == _drawPointer) {
      final docPoint = controller.viewport.toDocument(event.localPosition);
      _lastDrawDocPoint = docPoint;
      _lastDrawPressure = _pressure(event);
      _lastDrawTilt = _tilt(event);
      controller.extendStroke(
        docPoint,
        constrain: HardwareKeyboard.instance.isShiftPressed,
        snapping: !HardwareKeyboard.instance.isAltPressed,
        pressure: _lastDrawPressure,
        tilt: _lastDrawTilt,
      );
      return;
    }

    if (kind != PointerDeviceKind.touch) {
      _hover.value = event.localPosition;
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    _stopStationarySpray();
    final kind = event.kind;
    if (_isStylus(kind)) _stylusSeenAt = event.timeStamp;

    if (kind == PointerDeviceKind.touch) {
      _touchPositions.remove(event.pointer);
      _touchIds.remove(event.pointer);
      if (_navigation) {
        if (_touchIds.length < 2) {
          _navigation = false;
          if (_touchIds.isEmpty) _suppressTouchDraw = false;
        }
        return;
      }
      if (_touchIds.isEmpty) _suppressTouchDraw = false;
    }

    if (event.pointer == _eyedropperPointer) {
      _eyedropperPointer = null;
      unawaited(_pickColor(event.localPosition));
      return;
    }

    if (event.pointer == _selectPointer) {
      _selectPointer = null;
      _drag?.end(event.localPosition);
      return;
    }

    if (event.pointer == _fillPointer) {
      _fillPointer = null;
      if ((event.localPosition - _fillStart).distance <= kTouchSlop) {
        (controller.textActive ? widget.onText : widget.onFill)(
          controller.viewport.toDocument(event.localPosition),
        );
      }
      return;
    }

    if (event.pointer == _drawPointer) {
      controller.endStroke(
        documentPoint: controller.viewport.toDocument(event.localPosition),
        // A lifted pointer reports no pressure; it would thin the last sample.
        pressure: _lastDrawPressure,
        tilt: _lastDrawTilt,
        constrain: HardwareKeyboard.instance.isShiftPressed,
        snapping: !HardwareKeyboard.instance.isAltPressed,
      );
      _drawPointer = null;
      _drawKind = null;
      if (kind != PointerDeviceKind.touch) {
        _hover.value = event.localPosition;
      }
      return;
    }

    if (event.pointer == _panPointer) {
      _panPointer = null;
    }
    if (event.pointer == _rotatePointer) {
      _rotatePointer = null;
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _stopStationarySpray();
    final kind = event.kind;

    if (kind == PointerDeviceKind.touch) {
      _touchPositions.remove(event.pointer);
      _touchIds.remove(event.pointer);
      if (_navigation) {
        if (_touchIds.length < 2) {
          _navigation = false;
          if (_touchIds.isEmpty) _suppressTouchDraw = false;
        }
        return;
      }
      if (_touchIds.isEmpty) _suppressTouchDraw = false;
    }

    if (event.pointer == _drawPointer) {
      controller.cancelStroke();
      _drawPointer = null;
      _drawKind = null;
    }
    if (event.pointer == _eyedropperPointer) _eyedropperPointer = null;
    if (event.pointer == _fillPointer) _fillPointer = null;
    if (event.pointer == _selectPointer) {
      _drag?.cancel();
      _selectPointer = null;
    }
    if (event.pointer == _panPointer) _panPointer = null;
    if (event.pointer == _rotatePointer) _rotatePointer = null;
  }

  void _startNavigation() {
    _eyedropperPointer = null;
    _fillPointer = null;
    // Two fingers move the view; they never change the selection.
    if (_selectPointer != null && _selectIsTouch) {
      _drag?.cancel();
      _selectPointer = null;
    }
    if (_drawPointer != null && _drawIsTouch) {
      _drawPointer = null;
      _drawKind = null;
      controller.cancelStroke();
    }
    _panPointer = null;
    _suppressTouchDraw = true;
    _navigation = true;
    _recalculateNavigation();
  }

  void _recalculateNavigation() {
    if (_touchPositions.isEmpty) return;
    var center = Offset.zero;
    for (final point in _touchPositions.values) {
      center += point;
    }
    center /= _touchPositions.length.toDouble();
    var span = 0.0;
    for (final point in _touchPositions.values) {
      span += (point - center).distance;
    }
    _navCenter = center;
    _navSpan = math.max(1.0, span / _touchPositions.length);
    if (_touchIds.length >= 2) {
      final a = _touchPositions[_touchIds.elementAt(0)];
      final b = _touchPositions[_touchIds.elementAt(1)];
      if (a != null && b != null) {
        _navAngle = math.atan2(b.dy - a.dy, b.dx - a.dx);
      }
    }
  }

  void _updateNavigation() {
    if (_touchPositions.length < 2) return;
    final oldCenter = _navCenter;
    final oldSpan = _navSpan;
    final oldAngle = _navAngle;
    _recalculateNavigation();
    final delta = _navCenter - oldCenter;
    if (delta != Offset.zero) controller.panBy(delta);
    var twist = _navAngle - oldAngle;
    // Wrap to (-pi, pi] so crossing the atan2 seam does not flip the view.
    if (twist > math.pi) twist -= 2 * math.pi;
    if (twist < -math.pi) twist += 2 * math.pi;
    if (twist != 0 && _touchIds.length == 2) {
      controller.rotateAt(_navCenter, twist);
    }
    if (oldSpan > 0.5) {
      final factor = (_navSpan / oldSpan).clamp(0.4, 2.5).toDouble();
      if ((factor - 1).abs() > 0.001) {
        controller.zoomAt(_navCenter, factor);
      }
    }
  }

  Future<void> _pickColor(Offset screenPoint) async {
    final documentPoint = controller.viewport.toDocument(screenPoint);
    if (!controller.document.bounds.contains(documentPoint)) return;
    final result = await controller.pickColorAt(documentPoint);
    if (!mounted) return;
    if (result == null) widget.onEyedropperEmpty();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      final scroll = event as PointerScrollEvent;
      if (HardwareKeyboard.instance.isShiftPressed) {
        controller.panBy(Offset(-scroll.scrollDelta.dy, 0));
        return;
      }
      final factor = math
          .exp(-scroll.scrollDelta.dy * 0.0015)
          .clamp(0.5, 2.0)
          .toDouble();
      controller.zoomAt(scroll.localPosition, factor);
    });
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.precise,
      onExit: (_) => _hover.value = null,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        onPointerHover: (event) {
          if (_isStylus(event.kind)) _stylusSeenAt = event.timeStamp;
          if (event.kind != PointerDeviceKind.touch) {
            _hover.value = event.localPosition;
          }
        },
        onPointerSignal: _onPointerSignal,
        onPointerPanZoomStart: (_) {
          _trackpadScale = 1;
          _trackpadRotation = 0;
          _hover.value = null;
        },
        onPointerPanZoomUpdate: (event) {
          final factor = event.scale / _trackpadScale;
          _trackpadScale = event.scale;
          if (factor.isFinite && (factor - 1).abs() > 0.0001) {
            controller.zoomAt(event.localPosition, factor);
          }
          final twist = event.rotation - _trackpadRotation;
          _trackpadRotation = event.rotation;
          if (twist.isFinite && twist != 0) {
            controller.rotateAt(event.localPosition, twist);
          }
          if (event.panDelta != Offset.zero) {
            controller.panBy(event.panDelta);
          }
        },
        onPointerPanZoomEnd: (_) {
          _trackpadScale = 1;
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: CustomPaint(
                painter: _DocumentPainter(
                  controller: controller,
                  selection: widget.selection.selection,
                  isDark: widget.isDark,
                ),
                isComplex: true,
                willChange: true,
                child: const SizedBox.expand(),
              ),
            ),
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: SymmetryGuidePainter(
                    controller: controller,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: SelectionPainter(
                    gesture: widget.selection,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: SnapGuidePainter(
                    controller: controller,
                    color: Theme.of(context).colorScheme.tertiary,
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: CropPainter(
                    crop: widget.crop,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _CursorPainter(
                    controller: controller,
                    hover: _hover,
                    isDark: widget.isDark,
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DocumentPainter extends CustomPainter {
  _DocumentPainter({
    required this.controller,
    required this.selection,
    required this.isDark,
  }) : super(repaint: Listenable.merge([controller.canvasTick, selection]));

  final DrawingController controller;
  final SelectionController selection;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final viewport = controller.viewport;
    if (size.isEmpty) return;

    final document = controller.document;
    final colors = isDark ? _darkColors : _lightColors;
    final scale = viewport.scale;
    final docRect = Rect.fromLTWH(
      0,
      0,
      document.width.toDouble(),
      document.height.toDouble(),
    );

    canvas.save();
    canvas.clipRect(Offset.zero & size);

    // Everything below is drawn in document space; the view transform
    // (translate, rotate, scale) is applied once.
    canvas.translate(viewport.origin.dx, viewport.origin.dy);
    canvas.rotate(viewport.rotation);
    canvas.scale(scale);

    canvas.drawRect(
      docRect.inflate(1 / scale).shift(Offset(0, 2 / scale)),
      Paint()
        ..color = isDark ? const Color(0x66000000) : const Color(0x22000000),
    );

    canvas.save();
    canvas.clipRect(docRect);

    if (document.background.transparent) {
      _paintChecker(
        canvas,
        docRect,
        colors,
        scale,
        viewport.visibleDocumentRect,
      );
    } else {
      canvas.drawRect(docRect, Paint()..color = document.background.color);
    }

    final group = DocumentRenderer.isolatesLayers(document);
    if (kPerfDiagnostics) controller.debugBeginFrame();
    if (group) canvas.saveLayer(docRect, Paint());
    controller.paintDocumentLayers(
      canvas,
      layerPainter: selection.paintLayer,
      externalLayers: selection.transformedLayers,
    );
    if (group) canvas.restore();
    controller.paintMaskOverlay(canvas);

    canvas.restore();

    canvas.drawRect(
      docRect.deflate(0.5 / scale),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1 / scale
        ..color = colors.border,
    );
    canvas.restore();
  }

  /// Draws the transparency checkerboard in document space with cells that stay
  /// 16 screen pixels wide at any zoom. Only the cells visible on screen are
  /// drawn: one base fill plus the alternate cells.
  void _paintChecker(
    Canvas canvas,
    Rect docRect,
    _CanvasColors colors,
    double scale,
    Rect visibleDocRect,
  ) {
    final cell = 16.0 / scale;
    canvas.drawRect(docRect, Paint()..color = colors.checkerA);
    final visible = docRect.intersect(visibleDocRect);
    if (visible.isEmpty) return;
    final firstCol = (visible.left / cell).floor();
    final firstRow = (visible.top / cell).floor();
    final darkPaint = Paint()..color = colors.checkerB;
    for (var row = firstRow; row * cell < visible.bottom; row++) {
      for (var col = firstCol; col * cell < visible.right; col++) {
        if ((col + row).isEven) continue;
        canvas.drawRect(
          Rect.fromLTWH(col * cell, row * cell, cell, cell),
          darkPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DocumentPainter oldDelegate) {
    return oldDelegate.isDark != isDark || oldDelegate.controller != controller;
  }
}

class _CursorPainter extends CustomPainter {
  _CursorPainter({
    required this.controller,
    required this.hover,
    required this.isDark,
  }) : super(repaint: Listenable.merge([hover, controller.canvasTick]));

  final DrawingController controller;
  final ValueNotifier<Offset?> hover;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final position = hover.value;
    if (position == null) return;
    final documentPoint = controller.viewport.toDocument(position);
    if (!controller.document.bounds.contains(documentPoint)) return;
    if (controller.selectedTool == EditorTool.eyedropper) {
      _paintEyedropper(canvas, position);
      return;
    }
    if (controller.shapeKind != null ||
        controller.fillActive ||
        controller.textActive ||
        controller.selectActive) {
      _paintEyedropper(canvas, position); // Plain crosshair.
      return;
    }

    final brush = controller.currentBrush;
    final diameter = math.max(2.0, brush.size * controller.viewport.scale);
    final radius = diameter / 2;
    final dark = isDark;

    if (brush.tool == EditorTool.pixel) {
      final rect = Rect.fromCenter(
        center: position,
        width: diameter,
        height: diameter,
      );
      _strokeRect(canvas, rect, dark);
      return;
    }

    final outer = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..color = dark ? Colors.black : Colors.white;
    final inner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..color = dark ? Colors.white : Colors.black;

    canvas.drawCircle(position, radius + 0.6, outer);
    canvas.drawCircle(position, radius, inner);

    if (diameter < 10) {
      canvas.drawCircle(
        position,
        1.5,
        Paint()..color = dark ? Colors.white : Colors.black,
      );
    }
  }

  void _paintEyedropper(Canvas canvas, Offset position) {
    final color = isDark ? Colors.white : Colors.black;
    final paint = Paint()
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke
      ..color = color;
    canvas.drawLine(
      position - const Offset(7, 0),
      position + const Offset(7, 0),
      paint,
    );
    canvas.drawLine(
      position - const Offset(0, 7),
      position + const Offset(0, 7),
      paint,
    );
    canvas.drawCircle(position, 2, Paint()..color = color);
  }

  void _strokeRect(Canvas canvas, Rect rect, bool dark) {
    canvas.drawRect(
      rect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..color = dark ? Colors.black : Colors.white,
    );
    canvas.drawRect(
      rect.deflate(0.6),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..color = dark ? Colors.white : Colors.black,
    );
  }

  @override
  bool shouldRepaint(covariant _CursorPainter oldDelegate) {
    return oldDelegate.isDark != isDark ||
        oldDelegate.controller != controller ||
        oldDelegate.hover != hover;
  }
}

class _CanvasColors {
  const _CanvasColors({
    required this.checkerA,
    required this.checkerB,
    required this.border,
  });

  final Color checkerA;
  final Color checkerB;
  final Color border;
}

const _lightColors = _CanvasColors(
  checkerA: Color(0xFFFFFFFF),
  checkerB: Color(0xFFE7E7E2),
  border: Color(0x33000000),
);

const _darkColors = _CanvasColors(
  checkerA: Color(0xFF2B2B2F),
  checkerB: Color(0xFF232327),
  border: Color(0x55FFFFFF),
);

class _WorkspacePainter extends CustomPainter {
  const _WorkspacePainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    const step = 24.0;
    final points = <Offset>[];
    for (var y = step; y < size.height; y += step) {
      for (var x = step; x < size.width; x += step) {
        points.add(Offset(x, y));
      }
    }
    canvas.drawPoints(
      ui.PointMode.points,
      points,
      Paint()
        ..color = workspaceDotColorFor(
          isDark ? Brightness.dark : Brightness.light,
        )
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _WorkspacePainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

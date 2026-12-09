# Sketch

A clean, fast Flutter drawing application with stylus support, real zoom/pan,
layers, multiple brush engines and versioned project files.

The audit, architecture decisions and milestone checklist live in
[`docs/IMPLEMENTATION_PLAN.md`](docs/IMPLEMENTATION_PLAN.md). The Windows
performance and memory investigation is documented in
[`docs/PERFORMANCE_REPORT.md`](docs/PERFORMANCE_REPORT.md).

## Current features

- **Brushes:** soft/hard pencil, ink pen, marker, highlighter, airbrush, pixel
  brush and a true eraser. Per-brush size, opacity, hardness, stabilizer,
  spacing, pressure and tilt settings, built-in presets and a recent-brush list.
- **Color:** HSV + HEX picker, recent colors and an eyedropper that samples the
  composited canvas (including layers and background).
- **Viewport:** pinch-to-zoom around the gesture focal point, two-finger pan,
  mouse-wheel zoom, trackpad pan/zoom, zoom controls, fit-to-screen and reset.
  Drawing is accurate at every zoom level; touch navigation never leaves stray
  strokes.
- **Layers:** create, rename, duplicate, reorder, show/hide, lock/unlock, delete,
  clear, per-layer opacity, live thumbnails, conservative merge down and scoped
  erasing. Layer operations are undoable.
- **Projects:** new-project sheet with size presets, custom dimensions,
  orientation and solid/transparent backgrounds; versioned `.sketch` format
  (v2) with automatic v1 migration; autosave, dirty-state indicator, backup and
  save-error handling; project import/export.
- **Export:** PNG with optional alpha and JPEG flattened onto a background.
- **UI:** responsive editor chrome for desktop and phones, safe areas, keyboard
  shortcuts, tooltips, light/dark/OLED themes and a first-run gesture hint.
- **Persistence:** the existing project library key is preserved and migrated;
  drawings are stored as versioned JSON with a backup copy.

## Architecture

```
lib/
  main.dart                     bootstrap
  src/
    app.dart                    MaterialApp + app scope
    settings.dart               theme/font/accent/language settings
    theme.dart                  design system
    strings.dart                RU / EN / DE
    models/                     document, layers, strokes, brushes, JSON + v1 migration
    editor/                     viewport transform, stroke input, bounded history,
                                drawing controller + per-layer picture caches
    rendering/                  brush engines, layer compositor, eyedropper sampling
    storage/                    project library, brush preferences, hints
    export/                     PNG / JPEG / project bytes
    ui/                         library, editor, panels, color picker, dialogs
```

Key rules:

- Stroke coordinates are **document pixels**; only the viewport knows about the
  screen. Pointer input is converted exactly once.
- Document, layers and strokes are immutable. History stores document snapshots
  that share unchanged stroke containers.
- Each layer is composited safely, so an eraser (`dstOut`) only removes pixels
  from the active layer.
- Static layers have a bounded raster snapshot for interactive drawing, with
  vector-quality refresh after 350 ms idle when zoomed above 100%. Layers that are not cached fall back
  to `ui.Picture` replay.
- Pointer samples ping a repaint-only notifier and do not rebuild the widget
  tree. Autosave is deferred while a stroke is active and serializes only the
  changed project.

## Verification

```bash
dart format lib test
flutter analyze
flutter test
flutter build windows --debug
```

The test suite covers viewport transforms, stroke interpolation, history,
serialization and v1 migration, layer compositing/eraser isolation, project
store persistence, PNG/JPEG export and responsive editor widget flows.

## Known limitations

- Not implemented yet: raster image import, selection/lasso, shapes, bucket fill,
  canvas resize/crop/rotate, reference images, symmetry, text and two-finger
  rotation.
- Storage uses the legacy `SharedPreferences` project library plus a backup.
  Moving very large libraries to atomic per-project files is planned.
- Airbrush long active strokes still cost more than pencil/ink; a 1000-stroke
  document measured ~18 ms average in the final window of a synthetic live
  stroke. Physical low-memory devices were not profiled.
- Raster preview snapshots are document-resolution; committed content can look
  softer while actively drawing at high zoom. A vector-quality refresh runs
  after 350 ms idle when zoomed above 100%.
- Watercolor is intentionally not advertised; the brush set favors predictable,
  performant engines.

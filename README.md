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
  clear, per-layer opacity, live thumbnails and scoped erasing. Layer operations
  are undoable.
- **Blend modes and alpha lock:** 12 blend modes per layer; "lock transparency"
  restricts strokes and fills to painted pixels (the eraser works as usual).
  A project using either is saved as v4, so v3-only builds refuse it. Builds
  that read v4 but predate these features still ignore and drop them.
- **Merge:** merge down and merge visible (in place or into a new layer) keep the
  picture. Plain layers stay vector; otherwise (opacity, blend mode, eraser,
  under-fill or locked strokes above) the result is an image, and anything
  outside the canvas is discarded.
- **Selection:** rectangle and lasso (add, subtract, invert, all layers),
  move, rotate, scale and flip with a preview, then copy, cut, paste, duplicate
  or delete. Whole strokes and images are selected, not parts of them.
- **Canvas:** crop, resize with an anchor, scale the image, flip and rotate
  by 90° or 180°; each is one undo step. Sides from 16 to 4096 px.
- **Projects:** new-project sheet with size presets, custom dimensions,
  orientation and solid/transparent backgrounds; versioned `.sketch` format
  (v3; v4 when it holds images or fills, v5 with text) with automatic migration of older
  versions; autosave, dirty-state indicator, backup and save-error handling;
  project import/export.
- **Raster:** bucket fill (tolerance, gap closing, all layers or active layer)
  and PNG/JPEG/WebP import from a file or the clipboard. Limit: 24 MP of images
  and fills per project on Android/iOS, 48 MP elsewhere.
- **Export:** PNG with optional alpha and JPEG flattened onto a background.
- **UI:** responsive editor chrome for desktop and phones, safe areas, keyboard
  shortcuts, tooltips, light/dark/OLED themes and a first-run gesture hint.
- **Persistence:** the existing project library key is preserved and migrated;
  drawings are stored as versioned JSON with a backup copy.

- **Text:** editable text objects in layers: five bundled fonts, size, color,
  bold, italic, alignment, line and letter spacing. Tap a text to edit it; move,
  rotate and scale it with the selection tool. Glyphs stay vector sharp. Only
  characters of the bundled fonts are accepted (no emoji or CJK), so a project
  looks the same on every device. A project with text is saved as v5 (locally
  `<id>.sketch5`; the last v3/v4 file is kept as a backup), so older builds
  refuse it.

### Bundled text fonts

Unmodified files from the projects or
[google/fonts](https://github.com/google/fonts); all support Latin and Cyrillic.

| Font | License | License file |
|---|---|---|
| Montserrat | SIL OFL 1.1 | `assets/fonts/Montserrat/OFL.txt` |
| Raleway | SIL OFL 1.1 | `assets/fonts/Raleway/OFL.txt` |
| Roboto Mono | SIL OFL 1.1 | `assets/fonts/RobotoMono/OFL.txt` |
| Lora | SIL OFL 1.1 | `assets/fonts/Lora/OFL.txt` |
| Caveat | SIL OFL 1.1 | `assets/fonts/Caveat/OFL.txt` |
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
- While the view is still, strokes are drawn over per-layer snapshots made in
  physical screen pixels (bounded memory), so older lines stay sharp. During
  pan/zoom/rotation document-resolution snapshots are used until 350 ms idle.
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

- Not implemented yet: layer groups and masks and reference images.
- Erasers drawn over a text stay where they are when its content is edited.
- Storage uses the legacy `SharedPreferences` project library plus a backup.
  Moving very large libraries to atomic per-project files is planned.
- Web: projects are stored in IndexedDB (older `localStorage` copies move there
  when opened). Static layers are drawn from document rasters while the view
  moves.
  Safari runs CanvasKit only (no skwasm); iPad and Android pens are untested.
- Airbrush long active strokes still cost more than pencil/ink; a 1000-stroke
  document measured ~18 ms average in the final window of a synthetic live
  stroke. Physical low-memory devices were not profiled.
- Content can look softer during pan/zoom/rotation. Layers with very heavy
  airbrush content (8000+ points) keep only a document-resolution snapshot.
- Watercolor is intentionally not advertised; the brush set favors predictable,
  performant engines.

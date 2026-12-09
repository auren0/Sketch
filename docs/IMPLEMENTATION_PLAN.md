# Sketch — Implementation Plan

> Living document. Updated at the end of every milestone.
> Last audit: 2026-11-13 · Flutter 3.47.9 · Dart 3.13.7

## 1. Audit of the existing application

### What already works

- Flutter application `Sketch` with Material 3 theming (light / dark / OLED),
  three fonts, six accent colors and RU / EN / DE localization.
- Project library backed by `SharedPreferences` (`liniya_projects_v1`):
  create, list, open, delete, import and export a `.sketch` JSON document.
- Drawing with pen, pencil, marker and eraser.
- Pressure-aware width for stylus input (touch/mouse fallback).
- Quadratic stroke smoothing and an incremental raster cache.
- Undo/redo for strokes and "clear canvas" (operation log, not snapshots).
- Auto-save after every stroke, on app background and on exit.
- A local, tree-shaken Fluent icon font and bundled fonts.

### Technical debt that blocks reliable drawing

1. **One 2,641-line file** mixes models, storage, rendering, input and UI.
   There is no testable boundary between them.
2. **Document space == screen space.** Pointer positions are used directly as
   stroke coordinates; the raster cache is rebuilt at widget size × DPR.
   Any resize or future zoom invalidates artwork alignment.
3. **Flat canvas only.** Erasing clears the single raster cache. Layers cannot
   be represented without an architectural change.
4. **Raster cache tied to viewport size.** It is rebuilt on every resize and is
   not a document-resolution asset. Exporting at a different size is impossible
   without quality loss.
5. **No viewport transform**; therefore no zoom, pan, fit or accurate
   hit-testing at non-1× scales.
6. **Four tools with hard-coded drawing math.** No extensible brush parameters,
   no opacity/hardness/smoothing/spacing, no presets, no color picker, no
   eyedropper.
7. **No formula for undo of layer/property operations.** The operation log only
   knows `add stroke` and `clear`.
8. **Unversioned project JSON.** Old files would break on model changes.
9. **No tests.** No coordinate-transform, serialization, layer, history or
   gesture coverage.
10. **Storage write failures are swallowed**; a corrupted project is silently
    skipped. No backup or dirty-state feedback.
11. **Export is JSON only.** No PNG/JPEG, no import of raster images.
12. **Rendering work is not isolated per layer** and panels rebuild on every
    controller notification.

### Reusable components

- `AppSettings`, `AppScope`, `AppStrings`, theme builder and `SettingsPage`
  (preserve visual identity and localization).
- `ProjectStore` queue concept (writes serialized through a future chain).
- Fluent icon font, `_Panel` visual language, tooltips and responsive
  top/bottom control placement.
- Existing stroke smoothing/pressure math as a starting point for the new
  renderer.

### Risks

| Risk | Mitigation |
| --- | --- |
| Refactor breaks existing projects | Versioned JSON + automatic v1 migration; keep `.sketch` extension and `liniya_projects_v1` key |
| Drawing latency regresses | Document-space vector strokes, per-layer `ui.Picture` cache, `RepaintBoundary`, canvas-only invalidation, no full-tree rebuild per pointer sample |
| Zoom/pan corrupts stroke coordinates | One `CanvasViewport` owns the affine transform and its inverse; all input is converted once at the boundary |
| Eraser clears other layers | Every layer is composited inside its own `saveLayer`; eraser uses `BlendMode.dstOut` |
| Hidden/locked layers receive input | `canDrawOnActiveLayer` guard + visible lock/hidden indicators |
| Large projects exhaust memory | Layer pictures instead of full-resolution raster caches; bounded history (60 snapshots, shared stroke containers); document size capped at 4096 px |
| SharedPreferences is weak storage | Serialized writes, backup copy, corrupt-entry isolation, dirty indicator, debounced autosave + lifecycle save. File-based project library is a follow-up milestone |
| Merge/flatten silently changes artwork | Merge down is refused when layers have opacity ≠ 1 or upper contains eraser strokes; destructive actions require confirmation |

## 2. Target architecture

```
lib/
  main.dart                         bootstrap only
  src/
    app.dart                        MaterialApp, scope
    settings.dart                   AppSettings, theme/font/accent enums
    theme.dart                      ThemeData builder
    strings.dart                    RU/EN/DE strings
    models/
      brush.dart                    BrushKind, EditorTool, BrushSpec, presets
      stroke.dart                   StrokePoint, Stroke (+ JSON, legacy names)
      layer.dart                    SketchLayer
      document.dart                 CanvasBackground, SketchDocument (+ JSON/migration)
    editor/
      canvas_viewport.dart          document ⇄ screen transform, zoom/fit/pan
      history.dart                  bounded snapshot history
      drawing_controller.dart       document state, tools, strokes, layer commands, layer picture caches
      stroke_input.dart             pressure normalization, smoothing, interpolation
    rendering/
      stroke_renderer.dart          brush engines
      document_renderer.dart        layer compositing, export image, thumbnails
    storage/
      project_store.dart            versioned library, queue, backup, migration
    export/
      document_exporter.dart        PNG/JPEG bytes + file picker integration
    ui/
      projects_page.dart            library, cards with thumbnails
      settings_page.dart            preserved settings UI
      drawing_page.dart             editor shell, input routing, autosave, shortcuts
      new_project_sheet.dart        size presets, orientation, background
      color_picker_dialog.dart      HSV + HEX + recents + eyedropper
      panels/brush_panel.dart       brush parameters, recents, previews
      panels/layers_panel.dart      layer CRUD/reorder/opacity/thumbnails
      panels/tool_rail.dart         brush/tool selector
      panels/zoom_controls.dart     +/−/reset/fit + percentage
      widgets/sketch_panel.dart     shared floating-panel styling
      widgets/layer_thumbnail.dart
test/
  models/...  viewport, serialization, migration
  editor/...  history, controller layer/stroke behavior
  ui/...      responsive smoke + drawing gesture
```

### Key decisions

- **Vector stroke layers (raster cached per layer).** Layers store immutable
  stroke lists. Each layer has a `ui.Picture` base cache plus a small pending
  stroke tail; only the edited layer is re-recorded. Export re-renders vectors
  at full document resolution. This keeps layers editable, thumbnails cheap, and
  memory far below full-resolution raster copies. A raster/image layer is a
  later extension.
- **Document units are pixels.** Viewport scale maps document pixels to logical
  screen pixels. Brush sizes, layer opacity, history and persistence all use
  document units. Stroke coordinates are never stored in screen space.
- **Snapshot history.** Every mutating command stores the previous immutable
  document snapshot. Stroke containers are shared between snapshots, so history
  is cheap. Limit: 60 snapshots. Sliders group changes into one history entry.
- **Input boundary.** The editor surface converts screen → document exactly once.
  Two-finger touch and trackpad gestures are routed to viewport navigation and
  cancel any in-progress touch stroke. Stylus drawing takes priority.
- **Eyedropper** samples a 1×1 render of the composited document, so layer
  opacity, background and eraser results are respected.
- **Merge down** is intentionally conservative: only allowed when both layers are
  fully opaque and the upper layer has no eraser strokes. Other cases show a
  clear explanation instead of producing wrong artwork.

## 3. Roadmap and acceptance criteria

### M0 — Foundations (Priority 0) — DONE when code compiles + tests pass
- Split monolith into model/viewport/input/render/history/storage/UI modules.
- Document-space stroke coordinates; viewport transform with inverse.
- Versioned model and legacy migration.
- Unit tests for viewport, history, serialization.
- **Acceptance:** existing projects still open; drawing still works; tests green.

### M1 — Brushes and color (Priority 1)
- Pencil, ink, marker, highlighter, airbrush, pixel, true eraser.
- Per-brush size/opacity/hardness/smoothing/spacing/pressure; color per brush.
- HSV + HEX + recent colors picker; eyedropper; brush previews; recent presets.
- Pressure/tilt capture; touch/mouse fallback; input smoothing + interpolation.
- **Acceptance:** at least 3 visually distinct brushes, true layer eraser,
  smooth fast strokes, undo/redo.

### M2 — Viewport (Priority 2)
- Pinch zoom at focal point, two-finger pan, wheel zoom, trackpad pan/zoom.
- Zoom +/−, percentage, reset, fit; min/max zoom.
- No stray touch strokes during navigation; accurate drawing at all scales.
- Brush cursor preview transforms with zoom.
- **Acceptance:** draw accurately at 25%, 100%, 400%; pan/zoom/reset/fit.

### M3 — Layers (Priority 3)
- Create/rename/duplicate/reorder/delete/clear; show/hide; lock; opacity.
- Live thumbnails; active layer indicator; correct compositing; eraser scoped to
  active layer; undo/redo of layer actions; persistence of entire stack.
- Conservative merge down with warning.
- **Acceptance:** three layers with independent content, reorder/hide/lock/opacity,
  erase only active layer, undo/redo, survive save/reopen.

### M4 — Projects and export (Priority 4)
- New project sheet: presets, orientation, custom dimensions, solid/transparent.
- Versioned `.sketch` save/open (v1 migration), autosave, dirty indicator,
  corruption recovery and save-error handling.
- PNG export with alpha, JPEG export with background; correct layer compositing.
- **Acceptance:** save → restart → reopen recovers everything; PNG visually correct.

### M5 — Editing (Priority 5)
- Selection/lasso, transform, shapes, bucket fill, canvas resize/crop/rotate,
  image import, text. **Not started.** Planned after core release hardening.

### M6 — UX polish (Priority 6) — partially addressed in editor shell
- Responsive tool rail/panels, safe areas, shortcuts, tooltips, onboarding hint,
  dark/light theme, error/dirty/saving feedback. Some items remain for M6.

### M7 — Reliability/performance (Priority 7) — ongoing
- Unit/widget tests, bounded history, cache invalidation, lifecycle and resize
  handling, profiler pass on real devices, low-memory review.

## 4. Progress checklist

- [x] Audit existing implementation and risks
- [x] Architecture and milestone plan
- [x] **M0 foundations** — module split, document-space vectors, viewport,
      versioned model, history, tests
- [x] **M1 brushes and color** — 6 brushes + true layer eraser, per-brush
      settings, presets/recents, HSV/HEX color picker, eyedropper, pressure/tilt,
      stabilization and interpolation
- [x] **M2 viewport** — pinch zoom at focal point, two-finger pan, wheel and
      trackpad gestures, zoom controls, fit/reset, brush cursor, palm rejection
- [x] **M3 layers** — full CRUD/reorder/visibility/lock/opacity, live thumbnails,
      conservative merge down, per-layer compositing, scoped eraser, undo/redo,
      persistence
- [x] **M4 projects and export (core)** — new-project sheet with presets,
      dimensions, orientation and background; versioned `.sketch` v2 with v1
      migration; autosave, dirty indicator, backup, save-error handling; PNG
      (alpha) and JPEG (flattened) export; project-file import/export
- [ ] **M4 follow-up** — raster image import (PNG/JPEG/WebP) with placement and
      scaling; file-per-project storage instead of `SharedPreferences`
- [ ] **M5 editing** — selection/lasso, transform, shapes, bucket fill, canvas
      resize/crop/rotate, reference images, symmetry, text
- [x] **M6 UX (core)** — responsive editor chrome, safe areas, shortcuts,
      tooltips, dark/light themes, onboarding hint, save/export/error feedback
- [ ] **M6 polish follow-up** — full accessibility audit and desktop hover/keyboard
      polish for every control
- [x] **M7 Windows performance/memory pass** — documented in
      `docs/PERFORMANCE_REPORT.md`: mask-free brushes, ribbon strokes, bounded
      raster layer cache, interactive raster/vector quality policy, autosave
      deferral, project-store raw cache, preview bounds. 1000-stroke/30s/3-layer
      scenarios measured in profile mode; real OS mouse drawing verified.
- [ ] **M7 follow-up** — physical-device stylus/low-memory profiling and
      incremental airbrush rendering

## 4a. First-release acceptance status

1. [x] Canvas creation, at least three distinct brushes and a true eraser.
2. [x] Size/color/opacity controls and interpolated, stabilized strokes.
3. [x] Pinch zoom, two-finger pan, reset, fit and accurate drawing at any zoom.
4. [x] Three-layer workflows: create/reorder/hide/lock/opacity and active-layer
       erasing (covered by unit, compositing and widget tests).
5. [x] Undo/redo for strokes and core layer actions.
6. [x] Editable project save/reopen with complete layer stack and settings
       (covered by project-store persistence tests).
7. [x] PNG export with alpha (pixel-verified in tests) and JPEG export.
8. [x] No analyzer issues, 51 automated tests pass, Windows/Android/Web builds
       succeed, and narrow layouts have no overflow. Physical-device stylus and
       low-memory behavior remain unverified.

## 5. Verification

Last verified on 2026-11-13:

```
dart format lib test        # formatted, 0 errors
flutter analyze             # No issues found
flutter test                # 65 tests passed
flutter build windows --debug
                            # ✓ Built build\windows\x64\runner\Debug\sketch.exe
flutter build windows --release
                            # ✓ Built build\windows\x64\runner\Release\sketch.exe
flutter build apk --debug
                            # ✓ Built build\app\outputs\flutter-apk\app-debug.apk
flutter build web --release
                            # ✓ Built build\web
```

Manual smoke: both debug and release Windows executables were launched with the
real four-project library, stayed running for the smoke interval, and were
stopped. The debug session emitted **zero** `SetInheritedOpacity` validation
errors after the marker rendering correction. No visual device screenshot or
physical stylus tablet was available in this environment.

### Impeller validation warning (resolved)

The debug warning was traced to the **marker brush**: a single `MaskFilter.blur`
path inside any `saveLayer` with inherited alpha (stroke group or layer opacity)
creates Impeller mask-blur contents that do not accept inherited opacity. It was
not caused by `saveLayer` in general, layer compositing, picture caching or
`BlendMode.dstOut` erasing; those scenarios produced zero validation logs.

Diagnostic matrix (Windows debug, Impeller enabled):

| Scenario | Logs |
| --- | --- |
| Minimal Flutter app | 0 |
| Empty Sketch library / empty canvas | 0 |
| Existing project previews before fix | 8 |
| Marker, stroke opacity 0.78, default hardness | 2 |
| Marker, hardness 1 (no mask filter) | 0 |
| Marker, layer opacity 0.5, hardness 0.92 | 2 |
| Ink/pencil/airbrush/eraser with mask + layer opacity | 0 |
| Marker after correction (all opacity/hardness variants) | 0 |
| Full editor diagnostic with cache, layers, active marker, eraser, zoom | 0 |
| Actual application startup after correction | 0 |

Correction: marker softness is now produced by layered, mask-free constant-width
passes instead of `MaskFilter.blur`. The core pass compensates for halo coverage
so centre opacity remains exactly equal to the requested stroke alpha. Highlighter
opacity is also applied directly to its single path paint, removing an
unnecessary `saveLayer`. `saveLayer` remains in use for genuine group opacity,
layer isolation and erasing; no transparency or eraser behaviour was disabled.

## 7. Milestone 5 — Stability, File-Per-Project Storage & UI/UX (Completed 2026-11-24)

- **Flutter Framework Assertion**: Fixed repeated `ListTile background color or ink splashes may be invisible` assertion across all panels by replacing inner `DecoratedBox` with `Material(shape: RoundedRectangleBorder(...), clipBehavior: Clip.antiAlias, color: ...)`. Verified in Light, Dark, and OLED themes.
- **File-Per-Project Storage**: Replaced monolithic `SharedPreferences` library with `_NativeProjectStorage` (atomic `.tmp` writes + `.bak` backups in `<appSupport>/projects/<id>.sketch`) with corrupt project isolation and legacy migration.
- **Zero Autosave Rebuilds**: Decoupled autosave and export state from `_DrawingPageState.setState()` using `ValueNotifier<_SaveState>`, avoiding full-page widget rebuilds during autosave.
- **Zoom & UI Decoupling**: Isolated zoom percentage notifications in `DrawingController` via `zoomPercentNotifier` and `ValueListenableBuilder<int>` in `ZoomControls`.
- **Project Preview Caching**: Bound `_ProjectPreviewPainter` with `ui.Picture` LRU caching to eliminate vector redraw overhead during library scrolling.
- **Toolbar & Layers UX**: Divided `ToolRail` into Drawing Tools and Editor Panels with `PanelDivider`; styled panels with `isPanel: true`; added close button in Layers header and `Escape` key panel dismiss.

## 8. Known limitations / next steps

- Two-finger **rotation** is intentionally not enabled: it adds gesture
  ambiguity and has no acceptance requirement. Add only with a dedicated
  rotation handle/gesture and tests.
- Raster image import, selection/lasso, shapes, bucket fill, canvas resize/crop
  and text are **not implemented**. They are the next milestone after core
  release hardening.
- Watercolor is not advertised: the current brush set prioritizes predictable,
  performant engines. Airbrush is implemented as a deterministic particle
  brush; physical-device profiling is still required.
- Physical stylus pressure/tilt behavior and low-memory behavior could not be
  verified without hardware. Windows performance and memory were profiled; see
  `docs/PERFORMANCE_REPORT.md`.
- Airbrush long active strokes remain the most expensive drawing path; extreme
  3 ×1000-stroke documents are near but not always within the 16.7 ms budget.
- Raster layer previews are document-resolution; when zoomed above 100%,
  committed content is rendered from vectors again after 350 ms idle, which
  trades one refresh frame for crisp high-zoom output.
- Marker soft edges are approximated by mask-free layered passes instead of
  `MaskFilter.blur`. This is deliberate: Impeller 3.47 cannot apply inherited
  layer/stroke opacity to mask-blurred marker paths. Re-run the diagnostic
  matrix in section 5 if a future Flutter version changes mask-blur opacity
  support.

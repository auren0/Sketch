# Sketch — Windows Performance & Memory Investigation

> Measured on 2026-11-13. Windows 11, Flutter 3.47.9, Dart 3.13.7,
> Impeller enabled (OpenGLES), release/profile Windows builds.
> Reproducible benchmark: `tool/bench_editor.dart` (profile mode).
> No synthetic values are used; all numbers below came from actual runs.

## 1. Symptoms before optimization

- Four existing projects in the library: release process at **~1.3 GB working
  set**, **~2.76 GB private bytes**, and **4.7 s CPU during an 8 s sample**
  while sitting idle on the project library.
- Empty library: **~110 MB**, 0% CPU. The problem was not the Flutter baseline.
- Opening/rendering project previews with pencil/eraser strokes caused the
  process to grow to **~1.1–1.5 GB** and keep the CPU busy.
- Active-stroke benchmark on an **empty** canvas:
  - pencil: **630 ms average frame**, p95 **1502 ms**, RSS **91 → 1585 MB**;
  - eraser: **305 ms average frame**, p95 **810 ms**, RSS **91 → 984 MB**;
  - marker: 3.1 ms, RSS 125 MB.
- Zoom/pan of a 1000-stroke document failed: the profile app lost the
  connection (resource exhaustion) before producing a result.

## 2. Root causes (supported by isolation)

1. **Per-entity `MaskFilter.blur`.** Soft pencil/eraser/ink/airbrush rendering
   applied a mask blur to every path segment or spray dot. Each entity created
   native mask-blur work; long strokes and project previews allocated enormous
   GPU/native resources. This was the dominant cause of both the 1.5 GB RSS and
   the 300–630 ms frames. Removing mask filters reduced the same pencil run from
   630 ms to **5.9 ms** and from **1.58 GB to ~127 MB** before any cache work.
2. **O(n) segment rendering for active variable-width strokes.** Each frame
   rebuilt one draw call per point/segment. A 1000-point stroke was ~1000
   entities plus caps/texture work.
3. **Full vector document replay on every pointer sample.** Static layer
   pictures were replayed for every sample; a 1000-stroke document measured
   **~209 ms/frame** after mask removal.
4. **Project previews painted all vector strokes synchronously** at up to 700
   strokes per card. With mask filters this produced ~1.1–1.5 GB; it also made
   the library CPU-bound on first paint.
5. **Autosave decoded and re-encoded the entire project library** on the UI
   isolate. For a 4 × 500-stroke synthetic library (2.76 MB), the old path
   measured **59–74 ms parsing + 70–77 ms encoding ≈ 129–151 ms CPU per save**
   before the platform write. Real Windows write of 2.87 MB measured **62 ms**
   (asynchronous platform write).
6. **Smaller allocations:** a new `Paint` per checkerboard cell; temporary
   allocations in the preview/checker paths. These were secondary.

Not the primary causes: `BlendMode.dstOut` itself, layer isolation, picture
disposal, undo snapshots, or `saveLayer` in general. Marker (mask-free) ran at
3.1 ms while eraser/pencil (mask-based) ran at 305–630 ms.

## 3. Implemented optimizations

1. **Mask-free brush rendering.** Soft edges use layered low-alpha halo
   ribbons/passes and alpha compensation instead of `MaskFilter`. Marker and
   highlighter apply opacity directly to their single path paint. Airbrush dots
   are no longer mask-blurred. Eraser still uses `BlendMode.dstOut`, now with
   mask-free soft halo passes.
2. **Variable-width ribbon paths.** A stroke now renders as one filled outline
   plus two round caps instead of one path per segment. Pressure variation and
   visual output are preserved; command count per stroke is constant.
3. **Bounded raster layer cache.** Layers with at least 32 strokes are rendered
   once into a `ui.Image` (document resolution, max dimension 2560) in addition
   to their `ui.Picture`. Raster memory is capped at **128 MB**; extra layers
   fall back to vector pictures. Images and pictures are disposed on layer
   replacement, removal, reload and controller disposal.
4. **Interactive raster preview, vector quality on idle.** While drawing,
   panning or zooming, static layers use the raster image and flattened layers
   are composited without a `saveLayer`. When zoom is above 100%, **350 ms**
   without interaction triggers one repaint from vector pictures, so committed
   content is crisp at high zoom. At or below 100% the document-resolution
   snapshot already matches the display and is kept. Active stroke and pending
   vector strokes still use isolation.
5. **Autosave does not run while the pointer is down.** The autosave timer
   re-arms until the active stroke ends.
6. **Project library raw cache.** `ProjectStore` keeps the encoded library in
   memory and serializes only the changed project. Backup + main writes and
   corruption handling are preserved. Synthetic save: **14 ms** instead of
   ~129–151 ms CPU.
7. **Project preview bounds.** Previews are painted at card size and limited to
   250 strokes; they do not render the whole document at full resolution.
8. **Allocation cleanup.** Checkerboard paint objects are reused per paint;
   static checker/preview work is reduced.
9. **No change to export.** Export still renders vectors at full document
   resolution, so raster caching does not reduce exported quality.

## 4. Benchmark results (profile mode, FrameTiming)

Command shape:

```bash
flutter run --profile -d windows -t tool/bench_editor.dart \
  --dart-define=SCENARIO=<scenario> --dart-define=FRAMES=<n>
```

`buildAvg` / `rasterAvg` / `totalAvg` are ms. `over16` counts samples above
the 16.7 ms 60 FPS budget; p95 is total-span p95.

| Scenario | Frames | Build avg | Raster avg | Total avg | p95 | over16 | RSS start→end |
|---|---:|---:|---:|---:|---:|---:|---:|
| Pencil, empty | 300 | 1.38 | 3.39 | **6.15** | 9.34 | 2 | 92→132 MB |
| Marker, empty | 120 | 0.74 | 1.45 | **3.11** | 4.57 | 0 | 91→121 MB |
| Airbrush, empty | 60 | 0.90 | 5.51 | **10.27** | 19.87 | 22 | 91→133 MB |
| Eraser, empty | 60 | 0.65 | 1.29 | **2.92** | 4.41 | 0 | 91→124 MB |
| Pencil, 100 strokes | 120 | 1.03 | 2.79 | **5.39** | 8.02 | 1 | 91→140 MB |
| Pencil, 1000 strokes | 120 | 1.42 | 5.58 | **10.76** | 16.40 | 5 | 95→186 MB |
| Pencil, 30 s continuous | 1800 | 1.40 | 2.91 | **5.35** | 6.96 | 0 | 91→139 MB |
| 3 transparent layers × 1000 strokes | 120 | 1.58 | 11.34 | **23.39** | 44.30 | 9 | 99→304 MB |
| Zoom/pan, 1000 strokes | 120 | 0.13 | 2.39 | **5.61** | 13.98 | 4 | 95→193 MB |

Before/after headline:

| Measurement | Before | After |
|---|---:|---:|
| Pencil empty: total frame avg | 630.24 ms | **6.15 ms** |
| Pencil empty: RSS | 1585 MB | **132 MB** |
| Eraser empty: total frame avg | 304.69 ms | **2.92 ms** |
| Eraser empty: RSS | 984 MB | **124 MB** |
| Zoom/pan 1000 strokes: frame avg | no result / OOM | **5.61 ms** |
| 1000-stroke static: frame avg | ~209 ms* | **5.61 ms** |
| Project library release WS | 1300 MB | **154.5 MB** |
| Project library release CPU | 4.7 s / 8 s | **16 ms / 8 s** |

\* measured after mask removal but before raster caching, so the baseline is
optimistic; the pre-mask version could not complete due resource exhaustion.

## 5. Real Windows interaction

The actual editor (`DrawingPage`) was driven through OS mouse events with
`user32` (foreground window, click on the tool rail, left-button drag over a
1000-stroke document). FrameTiming was collected inside the app.

- Pencil (tool selected by a real click): sustained windows
  **build 0.55–1.58 ms, raster 3.23–4.73 ms, total 5.80–6.91 ms**,
  `over16 = 0` in all sustained windows. RSS 182–232 MB.
- Airbrush (tool selected by a real click): as the active stroke grew,
  total frame time rose from **3.41 ms to 17.61 ms**; the final window had
  p95 **41.29 ms** and 22/40 samples over 16.7 ms. RSS 196–233 MB.
- Both runs show an initial cold-frame spike (roughly 80–130 ms) while the
  first raster cache/quality frame is built. Subsequent interaction is smooth.
- The automation generated pointer events at ~40 Hz because of PowerShell loop
  overhead, so this validates rendering latency, not a 60 Hz input cadence.

## 6. Memory measurements

| Scenario | RSS before | RSS after | Dart heap (VM) | Notes |
|---|---:|---:|---:|---|
| Empty library, release | 110.2 MB | **104.4 MB** | n/a (release) | 104–136 MB across runs; no regression |
| 4 real projects, release library | 1300.5 MB | **154.5 MB** | n/a (release) | CPU 4.7 s/8 s → 16 ms/8 s |
| Same, debug library | ~1505 MB | **346 MB** | n/a | CPU 0 after fix |
| Editor with 1000 strokes, profile | 1585 MB (pencil active, before) | **189 MB open / 223 MB final** | 17–31 MB | externalUsage 0 |
| Editor close/reopen cycle (release) | — | home 102, open 166–220, closed 175–201, final 186 MB | n/a | no linear growth over 4 cycles |
| Editor close/reopen cycle (profile) | — | home 123, open 237, final 223 MB | 17.0→30.8 MB | capacity 20–40 MB |

- The Dart heap stays in the **17–31 MB** range across open/close cycles; the
  measured 1.5 GB problem was native/graphics memory, not Dart heap.
- Raster cache bytes are bounded by **128 MB** and are released on controller
  disposal (verified by tests).
- RSS after closing the editor does not immediately return to the home value;
  Windows retains allocator/engine resources. Repeated cycles did not show
  linear unbounded growth, but native graphics memory cannot be released to
  the OS on demand. This is stated as a retained-RSS limitation, not claimed as
  a fully released working set.

## 7. Storage

- Synthetic 4 × 500-stroke library, 2.76 MB:
  - old reconstruct path: parse 59–74 ms + encode 70–77 ms = **129–151 ms**
    of UI-isolate work per save;
  - new path: **14 ms** (one project encode + in-memory cache update).
- Real Windows `SharedPreferences` write of 2.87 MB: **62 ms** wall time,
  platform write; not run while the pointer is down.
- Remaining: the entire library + backup is still written on each autosave.
  Moving to one atomic file per project remains the next storage optimization.

## 8. Tests and verification actually run

```bash
dart format lib test tool
flutter analyze
flutter test
flutter build windows --debug
flutter build windows --release
flutter build apk --debug
flutter build web --release
```

- `flutter analyze`: **No issues found** (after removing temporary diagnostics).
- `flutter test`: **65 tests passed**.
- Windows debug/release, Android debug APK and Web release builds succeeded.
- Added raster-cache tests (image vs picture pixel equivalence, layer isolation,
  flattened eraser isolation, disposal), autosave timing guard, marker alpha and
  storage benchmark tests.
- Actual Windows drawing was verified with real OS mouse events (see §5).
- No physical tablet/stylus was available; low-memory mobile behavior and 60 Hz
  live input remain unverified.

## 9. Remaining bottlenecks / next steps

1. **Airbrush long active strokes** still redraw all accumulated spray dots
   each frame; final live window reached 17.6 ms average / 41 ms p95. Incremental
   spray caching or a density budget is the next rendering optimization.
2. **Extreme multi-layer documents** (3 ×1000 strokes) average ~20 ms with p95
   ~48 ms. Further work: active-layer-only overlay or per-layer widget isolation.
3. **Cold open** of a 1000-stroke document has a one-off 80–130 ms spike while
   building raster snapshots. Prewarm on editor entry or build asynchronously.
4. **Raster preview quality at high zoom** is intentionally traded for
   interaction speed; idle above 100% zoom returns to vector pictures after 350 ms.
5. **Project library still loads full documents** and storage still rewrites
   the whole library + backup. File-per-project storage and a lightweight index
   are the next architectural step.
6. **No physical-device profiling**; GPU/native memory is inferred from process
   RSS because VM `externalUsage` reports 0 and Windows does not expose a
   per-process graphics heap through the available tools.

## 10. Phase 2 — Critical Runtime Stability, Performance & UI/UX Update (2026-11-24)

### 10.1. ListTile / DecoratedBox Framework Assertion Fix
- **Root Cause**: `SketchPanel` wrapped its content in an inner `DecoratedBox` specifying a background `color`, `borderRadius`, and `border`. Flutter asserts when `ListTile` or `SwitchListTile` paints its background or ink splashes on the nearest `Material` ancestor because an intervening `DecoratedBox` with a non-null background color conceals those effects.
- **Solution**:
  - Replaced the inner `DecoratedBox` in `SketchPanel` with `Material(shape: RoundedRectangleBorder(...), clipBehavior: Clip.antiAlias, color: ...)`.
  - Retained outer `DecoratedBox` exclusively for the drop shadow (`boxShadow`).
  - Added comprehensive widget regression tests (`test/widget/panel_list_tile_test.dart`) verifying `BrushPanel` and its `SwitchListTile` controls across Light, Dark, and OLED themes with zero framework exceptions.

### 10.2. Real-World UI Lag & Widget Rebuild Elimination
- **Autosave Rebuild Decoupling**: Previously, `_performSave()` invoked `setState()` twice per autosave (at start `_saving = true` and at completion `_saving = false`), causing full-tree rebuilds of `DrawingPage`, `LayoutBuilder`, `ToolRail`, and chrome. This was decoupled using `ValueNotifier<_SaveState>` in `_DrawingPageState`. Autosave status indicator in `_TopControls` updates via targeted `ValueListenableBuilder<_SaveState>` without triggering any page or canvas rebuilds.
- **Granular Zoom Notifications**: Added `zoomPercentNotifier` to `DrawingController`. `ZoomControls` now listens specifically to percentage changes via `ValueListenableBuilder<int>`. Panning and continuous zooming no longer broadcast full `DrawingController.notifyListeners()`, eliminating unnecessary rebuilds of `ToolRail` and `_TopControls`.
- **Project Preview `ui.Picture` Caching**: In `_ProjectPreviewPainter` (`ProjectsPage`), vector previews and checkerboards are recorded once into `ui.Picture` and cached in an LRU cache (up to 64 items) keyed by `${document.id}_${updatedAt}_${isDark}_${size}`. Scrolling the project grid no longer replays hundreds of vector strokes per card.
- **Layer Thumbnail Optimization**: `LayerThumbnailPainter` in `LayersPanel` eliminated its unconditional `super(repaint: controller)` subscription. It now repaints only when layer strokes, visibility, opacity, or theme brightness change. Empty layers are skipped immediately, and `saveLayer(document.bounds)` is bypassed entirely when no eraser strokes are present.

### 10.3. Storage Migration: File-Per-Project Architecture
- **Problem**: Monolithic `SharedPreferences.setStringList` serialized and rewrote the entire multi-megabyte project list twice per autosave, causing Windows Task Manager disk write spikes and I/O churn.
- **Solution**:
  - Implemented `_NativeProjectStorage` storing each project as an independent file: `<appSupport>/projects/<id>.sketch`.
  - Added atomic replacement (`<id>.sketch.tmp` written and flushed, then renamed) and backup creation (`<id>.sketch.bak`).
  - Corrupt or invalid project files are isolated into `<id>.sketch.corrupt` without blocking the rest of the library.
  - Seamless migration from legacy monolithic `liniya_projects_v1` on initial launch.
  - Transparent fallback to `_WebProjectStorage` on Web or headless unit test environments where native filesystem APIs are unavailable.
  - Disk write footprint per stroke dropped from megabytes of monolithic data to a few kilobytes for the modified document file.
  - Avoided redundant writes when document version or brush preferences are unchanged.

### 10.4. UI/UX & Toolbar Redesign
- **Toolbar Layout**: Visually partitioned `ToolRail` into **Drawing Tools Group** (pencil, ink, marker, highlighter, airbrush, pixel, eraser, eyedropper, color) and **Editor Panels Group** (brush settings, layers) separated by `PanelDivider`.
- **Panel Button Affordance**: Added `isPanel: true` state to `SketchIconButton`. Active panels display `secondaryContainer` styling with a subtle outline, preventing confusing tool-selection mimicry.
- **Orientation-Aware Dividers**: Fixed `PanelDivider` layout logic (horizontal separator line in vertical rail, vertical line in horizontal row).
- **Layers Panel Dismissal**: Added an explicit close button (`FluentIcons.dismiss_24_regular`, tooltip `s.close`) in the Layers panel header, aligned with the title. Added keyboard shortcut `Escape` to close active panels or dismiss hints.

### 10.5. Verification Summary
- **Analyzer**: `flutter analyze` — 0 issues found.
- **Tests**: `flutter test` — **70 unit and widget tests passed** (including storage migrations, benchmarks, and panel regression tests).
- **Windows Builds**:
  - `flutter build windows --debug`: Success (`build\windows\x64\runner\Debug\sketch.exe`).
  - `flutter build windows --release`: Success (`build\windows\x64\runner\Release\sketch.exe`).

## 11. Phase 3 — Critical Performance Recovery & Airbrush Repair (2026-11-24)

### 11.1. User Environment & Hardware Baseline
- **Operating System**: Windows 11 Home 10.0.26300 (64-bit).
- **CPU**: Intel Core i5-14400F (10 cores, 16 threads).
- **RAM**: 32 GB.
- **GPU**: NVIDIA GeForce RTX 4060 (Driver 32.0.16.2101).
- **Display**: 1920x1080 @ **300 Hz** (3.33 ms frame budget at native refresh!).
- **Investigation Finding**: User was running the unoptimized Debug executable (`build\windows\x64\runner\Debug\sketch.exe`, PID 28160, ~1.11 GB RSS, 7+ minutes accumulated CPU time) instead of the optimized Release build (`build\windows\x64\runner\Release\sketch.exe`). On a 300 Hz display, Debug mode JIT execution, reflection, and continuous framework assertions overwhelm the 3.33 ms frame budget.

### 11.2. Airbrush Repair: Continuous Spraying & Stationary Accumulation
- **Root Cause**:
  1. `StrokeRenderer._samplePath` had a hard limit `maxSamples = 900`.
  2. `StrokeRenderer._paintAirbrush` had a hard cutoff `const maxDots = 7000; if (dots >= maxDots) break;`.
  3. `StrokeSampler` had an artificial point budget `maxPoints = 48000; if (points.length >= maxPoints) return;`.
  4. Moving back and forth generated ~400 samples per fast stroke segment. In 2–4 seconds of drawing, points hit the cap and the renderer completely froze, silently discarding all subsequent input while the mouse button remained pressed.
  5. Stationary points (`distance <= 0.0001`) were skipped in `_samplePath`, making stationary spray impossible.
- **Solution**:
  - Removed artificial `maxPoints` cutoff from `StrokeSampler` (`int? maxPoints = null` by default), allowing continuous drawing without arbitrary point limits.
  - Implemented stationary pulse handling in `_samplePath` and `addStationary` in `StrokeSampler`.
  - Implemented deterministic incremental chunking in `DrawingController`: every 36 points are baked into a lightweight `ui.Picture` using a state-preserved `StrokeRandom`.
  - In `paintActiveStroke`, baked chunk pictures are drawn in O(1) (~0.02 ms), and only the dynamic live tail (0–35 points) is painted dynamically. Total frame render time stays below 0.5 ms even after 60 seconds of drawing (200,000+ points).
  - Added a stationary spray timer (35 ms periodic interval in `_CanvasSurfaceState`) so holding the cursor stationary continuously accumulates paint.
  - Added dedicated regression and stress tests (`test/airbrush_continuous_stroke_test.dart`) covering 200,000+ point strokes, 500-step back-and-forth movement, and 120-pulse stationary accumulation.

### 11.3. Settings Navigation & Desktop Page Transitions
- **Root Cause**: On Windows, Flutter defaults to `FadeForwardsPageTransitionsBuilder`, which scales (`0.92 -> 1.0`) and fades the entire 1920x1080 window, forcing an offscreen texture layer for every frame of the transition. Furthermore, `DocumentRenderer.paintLayer` called `canvas.saveLayer(document.bounds)` unconditionally for every layer of every project preview card in the background.
- **Solution**:
  - Configured `DesktopFadePageTransitionsBuilder` for desktop platforms (`TargetPlatform.windows`, `linux`, `macOS`), providing a smooth, lightweight fade transition (`Curves.easeOutCubic`) without full-screen scaling layers.
  - Optimized `DocumentRenderer.paintLayer`: bypassed `canvas.saveLayer` whenever `layer.opacity >= 0.999` and no eraser strokes are present.
  - Benchmarked 20 consecutive navigation cycles (`test/settings_navigation_benchmark_test.dart`) with zero dropped frames.

### 11.4. Storage I/O Audit & Recovery Verification
- **Redundant Write Elimination**: `_lastSavedJsonById` in `_NativeProjectStorage` checks the encoded JSON before saving. Unchanged documents produce 0 disk writes during autosave cycles (verified by file modification timestamp test).
- **Directory Access Timeouts**: Added 500 ms timeouts to directory lookups to eliminate hangs in headless and test environments.
- **Automated Crash Recovery**: If a `.sketch` file is corrupted or truncated, `ProjectStore` automatically restores the project from `<id>.sketch.bak`.
- **Corrupt File Isolation**: Unrecoverable corrupt files are quarantined into `<id>.sketch.corrupt` so subsequent application starts load cleanly without failing.
- **All tests verified**: 7 storage unit and regression tests in `test/project_store_test.dart`.

### 11.5. Performance Diagnostics Mode (HUD)
- **Settings Toggle**: Added `performanceOverlayEnabled` setting in `AppSettings` (persisted in `SharedPreferences` under `sketch_diagnostics_v1`, default `false`).
- **Settings UI**: Added "Диагностика производительности" section with an adaptive switch in `SettingsPage`.
- **Lightweight Non-Intrusive HUD**: Implemented `PerformanceHud` (`lib/src/ui/widgets/performance_hud.dart`) using Flutter's native `WidgetsBinding.instance.addTimingsCallback`. Displays live FPS, UI thread latency (ms), and Raster thread latency (ms) in a throttled, semi-transparent pill overlay. Runs with zero disk I/O and zero console log spam.
- **Test Coverage**: Verified in `test/diagnostics_overlay_test.dart`.

### 11.6. Verification Summary
- **Static Analysis**: `flutter analyze` — **No issues found** (0 errors, 0 warnings, 0 hints).
- **Test Suite**: `flutter test` — **79 tests passed** (100% pass rate).
- **Windows Release Build**: Verified clean compilation of `build\windows\x64\runner\Release\sketch.exe`.

## 12. Phase 4 — Windows Release 2.24 GB Memory & Impeller Isolation Investigation (2026-11-25)

### 12.1. Hardware & Test Conditions
- **GPU**: NVIDIA GeForce RTX 4060 (Driver `32.0.16.2101`), **1920x1080 @ 300 Hz** (3.33 ms refresh budget).
- **Flutter SDK**: 3.47.9 stable, Dart 3.13.7, Windows 11 64-bit.
- **User Project Dataset (`%APPDATA%\com.example\sketch\`)**:
  - 8 `.sketch` files (~30.3 MB JSON total), **420,055 points**, including **180,825 airbrush points** across 18–60 strokes per project (every project had `< 250` strokes, so `maxStrokes: 250` rendered all strokes).
  - `shared_preferences.json`: **34.97 MB** (`34,973,672` bytes) due to leftover `liniya_projects_backup_v1` (16.68 MB) and `liniya_projects_migrated_v1` (16.68 MB) legacy keys.
  - `flutter.sketch_diagnostics_v1`: `True` (Performance HUD active).

### 12.2. Isolation Experiments (One Variable at a Time)

#### Experiment A — Minimal Independent Flutter Windows Release App (`1920x1080 @ 300 Hz`, 20 nav cycles)
| Configuration | Active Backend (`shaderFilter`) | Startup Window | Idle WS / Private | Idle CPU | GPU Ded / Shr | 20 Nav Cycles Frames (`UI p50 / p99`, `Raster p50 / p99`) | Post-Nav WS / Private |
|---|---|---:|---:|---:|---:|---|---|
| Minimal App (Impeller default) | `OpenGLESSDF` (`true`) | 1315 ms | 104.9 / 154.7 MB | ~0% (1.69s) | 47.8 / 8.7 MB | 4,251 frames: UI 0.14 / 0.59 ms, Raster 0.50 / 1.32 ms | 123.2 / 262.2 MB |
| Minimal App + `--no-enable-impeller` | **`OpenGLESSDF` (`true`)** | 1312 ms | 105.7 / 152.6 MB | ~0% (1.62s) | 47.8 / 8.7 MB | — (`--no-enable-impeller` ignored by Win32 Release embedder) | — |
| Minimal App + `ImpellerSwitch::Disabled` | Skia (`false`) | **293 ms** | **90.3 / 104.2 MB** | ~0% (0.30s) | **20.7 / 2.6 MB** | 4,250 frames: UI 0.13 / 0.56 ms, Raster **0.34 / 0.85 ms** | **100.6 / 128.7 MB** |

- **Critical Discovery**: Passing `--no-enable-impeller` to `flutter run -d windows --release` or `sketch.exe` **does not disable Impeller** on Windows Release (verified by `[IMPORTANT:flutter/shell/platform/embedder/embedder_surface_gl_impeller.cc(126)] Using the Impeller rendering backend (OpenGLESSDF)` and `ui.ImageFilter.isShaderFilterSupported == true`). Switching to Skia requires `project.set_impeller_switch(flutter::ImpellerSwitch::Disabled)` in C++.
- Neither Impeller nor Skia reproduced 2.24 GB or severe UI lag on the minimal app.

#### Experiment B & C — Sketch Release Before Fixes (Impeller vs Skia vs Empty Library)
| Configuration | Startup | Idle WS / Private | GPU Ded / Shr | Idle CPU Delta | 20 Nav Cycles CPU Delta | IO Read |
|---|---:|---:|---:|---:|---:|---:|
| Sketch Release **Impeller** (8 real projects) | 1930 ms | **2291–2363 / 2376–2465 MB** | 71.9 / **664.6 MB** | **+24.61 s** over 13s (~200% core!) | **+27.09 s** (32.33→59.42s) | 69.36 MB |
| Sketch Release **Skia** (`ImpellerSwitch::Disabled`, 8 real projects) | 885 ms | **348–382 / 378–410 MB** | 30.3 / **22.9 MB** | +0.46 s over 13s | +16.86 s (4.48→21.34s) | 69.36 MB |
| Sketch Release **Impeller** (Empty Library `SKETCH_EMPTY_DIAG`) | 1842 ms | **185.6–187.5 / 230–233 MB** | 47.8 / 15.9 MB | **+0.07 s** over 9s (~0%) | +7.53 s (2.30→9.83s) | 40.48 MB (35 MB prefs) |

### 12.3. Confirmed Root Causes
1. **Unbounded Vector `ui.Picture` Previews in `ProjectsPage`**: After Phase 3 removed `maxSamples`/`maxDots` from `_paintAirbrush`, `_ProjectPreviewPainter` still cached raw vector `ui.Picture` display lists for all 8 project cards (~180,825 airbrush points expanding to millions of `drawCircle` ops). Under **Impeller**, caching and re-tessellating those vector `ui.Picture`s allocated **~2.0 GB native/private RAM + 664 MB Shared GPU memory**.
2. **Continuous Idle Repaint Loop + Full Preview Replay**: With `PerformanceHud` enabled (`sketch_diagnostics_v1 = True`), `_onTimings` triggered `setState` every 300 ms, which repainted the window and forced Impeller to replay all 8 vector preview `ui.Picture`s continuously while idle (**+24.61 s CPU burn over 13 s idle**, 1.4–12.7% GPU utilization, sawtooth memory 2285–2363 MB).
3. **35 MB Legacy `SharedPreferences` Payloads**: `shared_preferences.json` still contained 33.36 MB of leftover `liniya_projects_backup_v1` and `liniya_projects_migrated_v1` strings loaded into memory on startup and rewritten on settings changes.
4. **Editor Heavy Airbrush Layers**: Layers with `< 32` strokes but `10k–60k` airbrush points skipped `_shouldRasterize` and lacked active chunk compaction.

### 12.4. Evidence-Based Fixes Applied
1. **Rasterized Project Previews & Scaled Airbrush Sampling** (`projects_page.dart`, `document_renderer.dart`, `stroke_renderer.dart`): `_ProjectPreviewPainter` converts each preview once to a bounded `ui.Image` (max 512 px side via `toImageSync`) and immediately disposes the temporary `ui.Picture`. Added `previewScale` to `StrokeRenderer.paint` so airbrush previews cap at `1200` samples and reuse a single `Paint()` instance.
2. **Editor Point-Count Rasterization & Active Chunk Compaction** (`drawing_controller.dart`): Rasterizes layers when `strokes.length >= 32 || pointCount >= 4000`, disposes redundant vector `base` `ui.Picture` when `pointCount >= 8000`, and compacts every 16 active airbrush `chunkPictures` into an incremental `ui.Image? bakedChunksImage`.
3. **Safe Legacy `SharedPreferences` Cleanup** (`project_store.dart`): When `.sketch` files already exist, archives leftover `liniya_projects_backup_v1` / `liniya_projects_migrated_v1` once to `projects/legacy_shared_prefs_backup.json` and removes both keys from `SharedPreferences`.
4. **Zero-Idle-Frame `PerformanceHud`** (`performance_hud.dart`): Wrapped HUD in `RepaintBoundary`, fixed FPS calculation (`count * 1000 / elapsedMs`), and ignored self-triggered HUD-only frames so idle screens schedule **0 frames/sec**.

### 12.5. Post-Fix Verification (Windows Release Impeller Default, Real 8-Project Library)
| Metric | Before Fixes (Impeller) | After Fixes (Impeller Default) | Change |
|---|---:|---:|---|
| Startup Visible Window | 1930 ms | **1233 ms** (steady state) | **-36%** |
| Startup IO Read | 69.36 MB | **36.02 MB** | **-33.34 MB** |
| `shared_preferences.json` Size | 34,973,672 B (34.97 MB) | **3,552 B (3.5 KB)** | **-99.99%** (archived safely) |
| Idle Working Set (60s check) | 2291–2363 MB | **357.5–382.5 MB** (flat across 60 samples) | **-84% (~2.0 GB saved)** |
| Idle Private Bytes | 2376–2465 MB | **477.7–504.2 MB** | **-80%** |
| Idle GPU Shared Memory | 664.6–687.9 MB | **0.3 MB** (settled) / 59 MB initial | **-99.9%** |
| Idle CPU Burn | +24.61 s over 13s (~200% core) | **+0.23 s over 60 samples (~0.15%)** | **~1000x reduction** |
| Idle GPU Utilization | 0.4%–12.7% | **0%** continuously | Clean idle |
| 20 Nav Cycles CPU Delta | +27.09 s | **+9.88 s** | **-63.5%** |
| Post-20-Nav Working Set | 979.7 MB | **281.1 MB** | **-71%** |

- **Static Analysis & Tests**: `dart format lib test tool`, `flutter analyze` (`No issues found!`), `flutter test` (**80/80 tests passed**, including new legacy `SharedPreferences` cleanup test and compacted airbrush stroke test).
- **Executable for User Verification**:
  ```powershell
  c:\Users\auren\Documents\Local-Projects\sketch\build\windows\x64\runner\Release\sketch.exe
  ```
  Or via Flutter CLI:
  ```powershell
  flutter run -d windows --release
  ```

## 13. Phase 5 — Window Resize Memory Fix, Project Open/Close & Autosave-Only UX (2026-11-25)

### 13.1. Window Resize Reproduction & Root Cause
- **Minimal Flutter Windows Release App (Impeller, 15s continuous resize)**:
  - `before_resize`: WS 105.5 MB, Private 152.1 MB, CPU 1.81 s.
  - `resize_9s..15s`: WS flat at **116.4–117.7 MB**; engine-managed Impeller surface pool peaked at Private 582.8 MB and dropped to **260.9 MB** after 10 s idle (+1.17 s CPU).
- **Sketch Release Before Fix (`ProjectsPage`, 15s continuous resize)**:
  - `before_resize`: WS 349.8 MB, Private 464.8 MB, CPU 2.53 s.
  - `resize_15s`: **WS 2005.2 MB, Private 2342.2 MB, CPU 42.14 s** (+39.6 s CPU!).
  - `after_10s_idle`: **WS 2103.7 MB, Private 2428.1 MB** (stuck >2.1 GB).
- **Root Cause**: `_ProjectPreviewPainter` keyed its raster `ui.Image` cache on exact card pixel `size` (`cached.width == size.width && cached.height == size.height`), synchronously allocating 8 new GPU `ui.Image` textures via `picture.toImageSync` on every pixel step of window resizing.

### 13.2. Implemented Fixes
1. **Resize-Invariant Preview Cache** (`lib/src/ui/projects_page.dart`): `ProjectPreviewPainter` renders each document once into a canonical bounded `ui.Image` (max 384 px side, keyed only by `${document.id}_${updatedAt}`) and scales it via `canvas.drawImageRect` on paint. Window resizing allocates **0** `ui.Image`s. Stale versions and LRU evictions (`maxCacheSize = 64`) call `image.dispose()`.
2. **Project Open & Close Optimization** (`lib/src/ui/projects_page.dart`, `lib/src/ui/drawing_page.dart`, `lib/src/storage/project_store.dart`):
   - `DrawingPage` pops with the latest `SketchDocument`; `ProjectsPage` updates its in-memory list directly without re-reading/re-decoding 30.3 MB of `.sketch` files from disk on every close.
   - `DrawingPage._exit()` skips saving when unchanged (`!_isDirty`).
   - `_NativeProjectStorage.save` offloads JSON encoding of documents with `>= 500` points to a background isolate via `compute()`.
   - Heavy projects (`>= 4000` points) defer initial layer rasterization until the push route transition completes (220 ms fallback), keeping route animations smooth.
3. **Autosave-Only Workflow & Status Indicator** (`lib/src/ui/drawing_page.dart`, `lib/src/strings.dart`):
   - 1500 ms debounce after editing stops; never serializes during active drawing; bounded automatic retries (up to 3× with 2s/4s/8s backoff) on failure; lifecycle flush (`inactive`/`paused`/`hidden`/`detached`); concurrent-save protection so newer edits never turn the dot green prematurely.
   - Removed all manual Save toolbar buttons and menu items (PNG/JPEG/`.sketch` Export preserved).
   - Updated `_StatusDot` (green = saved, orange = unsaved/saving, red = failed) with localized status label and `Last saved: dd.MM.yyyy, HH:mm:ss` restored on project reopen (RU/EN/DE).

### 13.3. Post-Fix Verification (Windows Release Impeller, 3×15s Resize Cycles + Max/Min/Restore)
| Phase | Working Set | Private Bytes | CPU | GPU Ded / Shr |
|---|---:|---:|---:|---:|
| Idle before resize (8 s) | 360.9 MB | 494.7 MB | 2.62 s | 123.9 / 64.9 MB |
| After resize cycle 1 (15 s) / 5 s idle | **222.1 MB** / 222.1 MB | 556.9 / **412.0 MB** | 8.89 s | 175.8 / **20.5 MB** |
| After resize cycle 2 (15 s) / 5 s idle | **228.0 MB** / 228.0 MB | 536.2 / **429.2 MB** | 15.28 s | 187.1 / **20.5 MB** |
| After resize cycle 3 (15 s) / 5 s idle | **233.9 MB** / 232.9 MB | 568.0 / **436.1 MB** | 21.55 s | 187.1 / **20.5 MB** |
| After maximize/restore/minimize + 15 s idle | **233.8 MB** | **509.0 MB** | 21.59 s (+0.00 s idle) | 262.1 / **20.8 MB** |

- **Static Analysis & Tests**: `dart format lib test`, `flutter analyze` (`No issues found!`), `flutter test` (**87/87 tests passed**, including `test/autosave_and_resize_test.dart`).
- **Builds Verified**: Windows Release (`build\windows\x64\runner\Release\sketch.exe`) and Web Release (`build\web`). Android APK build was not executed in this pass (cross-platform `compute()` from `flutter/foundation.dart` used with no platform-breaking imports).

## 14. Stress test on real hardware (2026-12-22)

Profile and debug builds only. In the editor press F9 and "Stress test", or run
it alone, together with timings of single GPU operations:

```
flutter run --profile -d windows -t tool/stress_app.dart
flutter build web --profile --wasm -t tool/stress_app.dart
```

It works on a throwaway document, prints every line with the prefix `[Stress]`
and saves `sketch_stress_<time>.txt` to the downloads folder. `wall` is the time
the whole phase took, `queue` the wait between the end of the build and the
start of rasterization: that is where `toImageSync` tiles are rasterized, so
their cost is invisible in the build and raster times.

Multi-threaded skwasm needs a cross-origin isolated page. `firebase.json` sends
`Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: credentialless`; any other host has to send them
too. The report states whether they were in effect. A Google sign-in popup on
the web, should it be added, will not work with this opener policy.

## 15. Phase 2 stage 2 — live stroke, tile pyramid, meshes, memory (2026-12-22)

`tool/stress_app.dart`, profile builds, same PC, 1264 px wide view, DPR 1.0.
Web = skwasm, multi-threaded, headless Chrome. Frame times are ms avg/p95.

| Phase | Windows before | Windows after | Web before | Web after |
|---|---:|---:|---:|---:|
| Long pencil stroke, second half | 132.7/168.6 | **3.3/6.5** | 107.6/138.1 | **3.2/3.7** (20 frames timed) |
| Long ink stroke, second half | 59.8/86.4 | **3.3/5.3** | 37.6/46.6 | **3.8/8.5** |
| Zoom out 4x→1x, 5 layers | 418.8/930.4 | **3.2/4.4** | 315.9/582.6 | **3.5/3.7** |
| Zoom out 4x→1x, 10 layers | 449.9/759 | **3.3/5.2** | 523.9/798.8 | **3.3/3.6** |
| Pan at 4x, 5 layers | 19.3/17.1 | **3.6/8.5** | 129.1/163.0 | **5.5/9.6** |
| Open, 1/5/10 layers (total) | 2367/2176/1935 | **1291/1211/1234** | 1915/3390/2272 | **1147/1237/1382** |
| Sharp at 4x, 1/5/10 layers (total) | 457/359/388 | 394/415/430 | 499/489/409 | 493/559/612 |
| Sharp at 1x, 1/5/10 layers (total) | 1249/984/– | **161/164/163** | 957/2324/2133 | **186/170/176** |

The Windows baseline never got below some 14 ms per frame that day, whatever it
drew, so small Windows times are not comparable; the large ones are.

- **Live stroke** (`live_stroke.dart`): the finished part collects in tiles, one
  set per coat of paint; only the last points are drawn on every frame.
- **Tile pyramid** (`tile_pyramid.dart`): tiles of the scales seen last plus an
  overview of the whole canvas. Tiles are baked in slices whose size follows the
  measured raster time, visible ones first. Stale tiles stay until replaced.
- **Meshes** (`stroke_mesh.dart`): pencil, ink and eraser strokes are baked with
  `drawVertices` and a one-pixel feather. 300 strokes into a tile on Windows:
  pencil 913 → 55 ms, ink 386 → 24 ms. Paths remain for the live stroke and for
  light documents on native platforms.
- **Images that are not on screen** (export, eyedropper, fill, merge, previews)
  use meshes on the web and for heavy documents (`DocumentRenderer.isHeavy`), as
  the editor does.
- **Mesh against path.** On a GPU, 1.6–1.8 % of the pixels around one stroke and
  9–10 % around ten dense ones differ by more than 8/255. Compared with 8x8
  samples per pixel the paths are further off (1.8 %) than the meshes (Windows
  1.05 %, web 0.33 %). `stroke_mesh_test.dart` checks seams, spikes and steps at
  4x.
- **Skwasm `Aborted()`.** Its heap ends at 2 GB; cached paths took some 2.7 MB
  per long pencil stroke, up to 1500 of them. Caches are now limited in bytes.
  700 such strokes open, export and preview with a heap of 248 MB. Lazy images
  must not nest either: they are rasterized recursively on a 64 KB stack
  (`tile_image.dart`).
- **Memory limits** follow the physical memory (`device_memory.dart`); tiles on
  screen and the overview are always kept. Memory pressure drops the rest.
- **Pixel alignment.** One logical pixel of panning at DPR 1.25 cost half to two
  thirds of the sharpness. The view is now shown at the nearest whole physical
  pixel of its tiles while the exact position is kept.
- Impeller returns GPU buffers only when a frame is presented; benchmarks that
  render images without frames pile up gigabytes.
## 16. Sharpness while zooming (2026-12-26)

Stretched tiles stand in during a zoom because tiles of the new scale cannot be
baked for every frame. Drawing everything from the strokes instead was measured
and rejected: on an RTX 4060 (Windows, profile) zoom frames went from 3.3 ms to
about 26 ms with 150 strokes, 90-110 ms with 500 and 500-800 ms (with gigabytes
of memory) with 1500.

`TilePyramid` therefore draws from the strokes only up to a `strokeWork` of 32
per frame: small drawings on the web, and views zoomed far into large ones.
`soft` counts the layer draws of a phase that used stretched tiles (360 = three
layers in all 120 frames). Frame times are ms avg/p95.

| Zoom 1x to 4x, 3 layers | Before | After |
|---|---|---|
| Web (skwasm), 25 strokes | 3.5/4.8, soft 360 | 3.6/5.3, soft **0** |
| Web, 40 strokes | 3.9/6.1, soft 360 | 3.3/4.0, soft **48** |
| Web, 150 strokes, zoom out after pan | 3.3/4.0, soft 360 | 5.2/6.2, soft **243** |
| Windows, 150 strokes, zoom out after pan | 3.3/5.1, soft 360 | 5.6/11.6, soft **234** |
| Android (Impeller, 60 Hz), 150 strokes | 16.7/22.2, soft 360 | 16.9/21.6, soft **225** |
| 1500 strokes, any platform | soft 360 | unchanged |

On Windows, drawings below 64 strokes and 6000 points are painted as vectors and
were sharp already; the same holds on Android. `STRESS_NAV=25,40,150,1500` with
`tool/stress_app.dart` repeats the measurement.

## 17. Layer groups and masks (2026-12-26)

Only groups with opacity, a blend mode or a mask are composited on their own;
all others pass through and cost nothing. Content and masks have tiles of their
own, so an edit of a mask bakes only the tiles under it again.

`tool/stress_app.dart` with `STRESS_NAV=150,1500`, Windows, profile, Impeller,
RTX 4060, 3 layers with 1500 strokes, ms avg/p95. "In a group" is the same
drawing with `STRESS_GROUPS=true`: two of the layers have a mask and are in a
group with 90% opacity and a mask, 40 strokes per mask.

| Phase | Before | After | In a group |
|---|---|---|---|
| Zoom 1x to 4x | 3.5/5.5 | 3.3/4.7 | 3.3/4.8 |
| Zoom out directly | 4.3/5.7 | 3.4/5.1 | 3.3/5.0 |
| Pan at 4x | 4.3/11.4 | 5.1/12.1 | 4.3/7.3 |
| Zoom out after pan | 3.4/4.9 | 3.4/5.2 | 3.3/5.1 |
| Draw on top | 4.6/8.1 | 3.4/6.2 | 3.4/6.4 |
| Open, until sharp | 2275 | 1481 | 1721 |
| Tile cache after the test | 68 MB | 70 MB | 110 MB |

The differences between before and after are noise: both bake the same tiles for
the same phases. `tool/bench_scenarios.dart` (Skia, software) run in turns on
both versions agrees within the spread of its runs, e.g. five layers with blend
modes 34.3 and 43.9 ms before, 30.1 and 38.8 ms after.

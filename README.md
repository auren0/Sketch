# Sketch

A clean, fast drawing app with stylus support, built with Flutter. It runs on
Windows, Android and the web, works fully offline and keeps your drawings on
your device. Google Drive sync is there if you want it.

## Download

Get the Windows and Android builds from
[GitHub Releases](https://github.com/auren0/Sketch/releases).

- **Windows (x64):** unzip the archive and run `Sketch.exe`. Keep the files next
  to it.
- **Android:** open the APK and allow installing from unknown sources when asked.

Google Drive sync is optional; the app works without signing in. To set it up for
your own build, see [`docs/SYNC_SETUP.md`](docs/SYNC_SETUP.md).

## Features

- **Brushes:** pencil, ink pen, marker, highlighter, airbrush, pixel brush and a
  true eraser. Size, opacity, hardness, stabilizer, spacing, pressure and tilt
  per brush, built-in presets and recent brushes.
- **Color:** HSV and HEX picker, recent colors, eyedropper over the composited
  canvas.
- **Layers:** create, rename, duplicate, reorder, hide, lock, clear and merge,
  per-layer opacity, 12 blend modes and alpha lock.
- **Groups and masks:** nested groups (up to 8 levels) with their own opacity,
  blend mode, visibility and lock; masks on layers and groups that are painted
  with the usual tools; clipping to the layer below.
- **Selection and transform:** rectangle and lasso (add, subtract, invert, all
  layers), move, rotate, scale and flip with a preview, then copy, cut, paste,
  duplicate or delete.
- **Fill:** bucket fill with tolerance and gap closing, on the active layer or
  from all layers.
- **Image import:** PNG, JPEG and WebP from a file or the clipboard.
- **Text:** editable text objects with five bundled fonts, size, color, bold,
  italic, alignment, line and letter spacing.
- **Shapes:** line, rectangle, ellipse and triangle.
- **Symmetry:** vertical, horizontal, quad and radial.
- **Snapping:** guides while moving and transforming.
- **Canvas:** crop, resize with an anchor, scale the image, flip and rotate by
  90° or 180°. Sides from 16 to 4096 px.
- **Viewport:** pinch, wheel and trackpad zoom, two-finger pan and rotation,
  fit to screen.
- **Projects:** size presets and custom sizes, solid or transparent background,
  autosave with a backup copy, batch actions.
- **Export:** PNG with optional transparency, JPEG, and project files (one at a
  time or as a ZIP).
- **Google Drive sync (optional):** offline-first, talks to your own Drive
  directly. No Firebase and no server in between. Windows and Android.
- **Languages:** English, Russian, German.
- **Themes:** system, light, dark and OLED black, with accent colors.

## Platforms

| Platform | Notes |
|---|---|
| Windows | Desktop build with keyboard shortcuts and clipboard import. |
| Android | Touch and stylus. |
| Web | WebAssembly (skwasm) where the browser supports it, CanvasKit otherwise, e.g. in Safari on iPad. No Google Drive sync. |

A Linux runner is in the repository, but it is not regularly tested.

## Screenshots

Put the images into [`docs/screenshots/`](docs/screenshots/) under these names.

<img src="docs/screenshots/01-canvas.png" alt="Canvas with the tool rail" width="800">

<img src="docs/screenshots/02-layers.png" alt="Layers panel" width="800">

<img src="docs/screenshots/03-blend-modes.png" alt="Blend mode picker" width="800">

<img src="docs/screenshots/04-projects.png" alt="Projects page" width="800">

<img src="docs/screenshots/05-settings.png" alt="Settings" width="800">

## Build and run

Requires a current stable Flutter SDK (Dart 3.13 or newer).

```bash
flutter pub get

flutter run -d windows
flutter run -d <android-device-id>
flutter run -d chrome

flutter build windows --release
flutter build apk --release
flutter build web --release --wasm
```

Multi-threaded skwasm needs a cross-origin isolated page. `firebase.json` shows
the `Cross-Origin-Opener-Policy` and `Cross-Origin-Embedder-Policy` headers; any
other host has to send them too.

### Google Drive sync

Sync needs your own OAuth client IDs. Copy `google_oauth.example.json` to
`google_oauth.json` (ignored by git), fill it in and pass it to the build:

```bash
flutter run -d windows --dart-define-from-file=google_oauth.json
flutter build apk --release --dart-define-from-file=google_oauth.json
```

The full setup is in [`docs/SYNC_SETUP.md`](docs/SYNC_SETUP.md). Without the file
the app builds and works, and the Sync section says sign-in is not configured.

## File formats

An exported project is a `.sketch` file with versioned JSON inside. In the local
library the extension follows the format version:

| Local file | Format | Used when the project has |
|---|---|---|
| `.sketch` | v3 | strokes and layers only |
| `.sketch4` | v4 | images, fills, blend modes or alpha lock |
| `.sketch5` | v5 | text |
| `.sketch6` | v6 | groups, masks or clipped layers |

Older versions of a project are migrated automatically. **Older builds of the
app cannot open newer formats.** On the web, projects are stored in IndexedDB.

## Project structure

```
lib/
  main.dart            bootstrap
  fluent_icons.dart    Fluent UI System Icons
  src/
    models/            documents, layers, strokes, brushes, JSON and migration
    editor/            viewport, input, history, controller, tile rendering
    rendering/         brush engines, stroke meshes, layer compositor
    storage/           project library (files on native, IndexedDB on web)
    sync/              Google Drive sync and sign-in
    import/ export/    images in; PNG, JPEG, project files and ZIP out
    platform/          device memory
    ui/                projects page, editor, panels, dialogs, settings
    strings.dart       EN / RU / DE
    theme.dart         themes and design system
test/                  unit and widget tests
tool/                  benchmarks and the stress test
docs/                  plans, performance report, sync setup
```

Ground rules of the code:

- Stroke coordinates are document pixels. Only the viewport knows about the
  screen.
- Documents, layers and strokes are immutable, and history shares unchanged
  stroke lists between snapshots.
- Large drawings (and every drawing on the web) are shown from screen-resolution
  tiles, baked in small slices. While zooming, views with little content are
  drawn straight from the strokes.

## Checks

```bash
flutter analyze
flutter test
```

Performance can be measured with `flutter run --profile -t tool/stress_app.dart`
(see [`docs/PERFORMANCE_REPORT.md`](docs/PERFORMANCE_REPORT.md)).

## Known limitations

- No reference images yet.
- Moving or transforming a selection does not take the mask of the layer along.
- Large drawings look soft while zooming and for a fraction of a second after,
  until the sharp tiles are ready.
- Text accepts only characters of the bundled fonts (no emoji or CJK).
- Erasers drawn over a text stay where they are when its content is edited.
- Images and fills are limited to 24 MP per project on Android and iPad, 48 MP
  elsewhere.

## Bundled fonts

Unmodified files from the projects or
[google/fonts](https://github.com/google/fonts); all support Latin and Cyrillic.

| Font | License | License file |
|---|---|---|
| Montserrat | SIL OFL 1.1 | `assets/fonts/Montserrat/OFL.txt` |
| Raleway | SIL OFL 1.1 | `assets/fonts/Raleway/OFL.txt` |
| Roboto Mono | SIL OFL 1.1 | `assets/fonts/RobotoMono/OFL.txt` |
| Lora | SIL OFL 1.1 | `assets/fonts/Lora/OFL.txt` |
| Caveat | SIL OFL 1.1 | `assets/fonts/Caveat/OFL.txt` |

## License

The code is released under the [MIT License](LICENSE). Bundled fonts keep their
own licenses (see above).

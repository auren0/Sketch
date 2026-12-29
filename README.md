<div align="center">

<img src="docs/images/logo.png" alt="Sketch logo" width="128">

<h1>Sketch</h1>

A fast cross-platform drawing app for Windows, Android and Web, with layers, groups, masks and optional Google Drive sync.

English | [Русский](README.ru.md)

[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Android%20%7C%20Web-lightgrey)
![Flutter](https://img.shields.io/badge/Flutter-02569B?logo=flutter&logoColor=white)
[![Release](https://img.shields.io/github/v/release/auren0/Sketch)](https://github.com/auren0/Sketch/releases)
[![Stars](https://img.shields.io/github/stars/auren0/Sketch?style=flat)](https://github.com/auren0/Sketch/stargazers)

</div>

---

Sketch is a drawing app for anyone who wants to sketch, paint or take visual notes with a stylus, a finger or a mouse. It is offline-first: drawings stay on your device and no account is needed. If you want them on several devices, Windows and Android can sync through your own Google Drive, without Firebase or any server in between.

## Features

**Drawing**
- Pencil, ink pen, marker, highlighter, airbrush, pixel brush and a true eraser
- Size, opacity, hardness, stabilizer, spacing, pressure and tilt per brush, with presets and recent brushes
- Line, rectangle, ellipse and triangle shapes
- HSV and HEX color picker, recent colors, eyedropper

**Layers**
- Create, rename, duplicate, reorder, hide, lock, clear and merge
- Nested groups (up to 8 levels) and masks on layers and groups
- 12 blend modes, opacity, alpha lock and clipping to the layer below

**Selection and transform**
- Rectangle and lasso selection: add, subtract, invert, all layers
- Move, rotate, scale and flip with a preview; copy, cut, paste, duplicate, delete

**Fill and image import**
- Bucket fill with tolerance and gap closing, from the active layer or all layers
- PNG, JPEG and WebP import from a file or the clipboard

**Text**
- Editable text objects with five bundled fonts, color, styles, alignment and spacing

**Symmetry and snapping**
- Vertical, horizontal, quad and radial symmetry
- Snapping guides while moving and transforming

**Canvas and projects**
- Crop, resize with an anchor, scale the image, flip and rotate; sides from 16 to 4096 px
- Zoom, pan and rotate the view with gestures, wheel or trackpad
- Size presets, solid or transparent background, autosave with a backup copy, batch actions

**Export and sync**
- PNG (optionally transparent), JPEG and project files, one at a time or as a ZIP
- Optional offline-first Google Drive sync on Windows and Android

**Languages and themes**
- English, Russian and German
- System, light, dark and OLED black themes with accent colors

**Known limitations:** there are no reference images yet, text is limited to the characters of the bundled fonts (no emoji or CJK), and moving a selection does not move the layer mask with it. Large drawings can look soft for a moment while zooming.

## Screenshots

<div align="center">
<table>
  <tr>
    <td align="center"><img src="docs/screenshots/01-canvas.png" alt="Canvas with the tool rail" width="400"><br>Canvas</td>
    <td align="center"><img src="docs/screenshots/02-layers.png" alt="Layers panel" width="400"><br>Layers</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/03-blend-modes.png" alt="Blend mode picker" width="400"><br>Blend modes</td>
    <td align="center"><img src="docs/screenshots/04-projects.png" alt="Projects page" width="400"><br>Projects</td>
  </tr>
  <tr>
    <td align="center" colspan="2"><img src="docs/screenshots/05-settings.png" alt="Settings" width="400"><br>Settings</td>
  </tr>
</table>
</div>

## Download

Get the builds from [GitHub Releases](https://github.com/auren0/Sketch/releases).

| Platform | File |
|---|---|
| Windows (x64), recommended | `Sketch-<version>-windows-setup.exe` |
| Windows (x64), portable | `Sketch-<version>-windows-x64.zip` |
| Android, most phones | `Sketch-<version>-android-arm64-v8a.apk` |
| Android, if unsure | `Sketch-<version>-android.apk` (universal) |

- **Windows:** run the installer; it installs for the current user without administrator rights, and uninstalling keeps your drawings. For the portable version, unzip the archive and run `Sketch.exe`, keeping the other files next to it.
- **Android:** open the APK and allow installing from unknown sources when asked.

## Build from source

You need a current stable Flutter SDK (Dart 3.13 or newer).

```bash
flutter pub get

flutter build windows --release
flutter build apk --release
flutter build web --release --wasm
```

For development, use `flutter run -d windows`, `-d chrome` or `-d <android-device-id>`. Checks are `flutter analyze` and `flutter test`.

- **Google Drive sync** needs your own OAuth client IDs. Copy `google_oauth.example.json` to `google_oauth.json`, fill it in and add `--dart-define-from-file=google_oauth.json` to the run or build command. See [docs/SYNC_SETUP.md](docs/SYNC_SETUP.md). Without the file the app works, only sign-in is unavailable.
- **Web:** there is no Drive sync. Multi-threaded rendering needs the `Cross-Origin-Opener-Policy` and `Cross-Origin-Embedder-Policy` headers, as in [firebase.json](firebase.json).
- macOS, iOS and Linux are not officially built.
- **Windows installer:** build the release, copy `msvcp140.dll`, `vcruntime140.dll` and `vcruntime140_1.dll` into `build/windows/x64/runner/Release`, then run `ISCC.exe /DAppVersion=<version from pubspec.yaml> installer\installer.iss` ([Inno Setup](https://jrsoftware.org/isinfo.php) 6.3+). The result is written to `build_release/`.

## File formats

An exported project is a `.sketch` file with versioned JSON inside. In the local library the extension follows the format version:

| Extension | Used when the project has |
|---|---|
| `.sketch` | strokes and layers only |
| `.sketch4` | images, fills, blend modes or alpha lock |
| `.sketch5` | text |
| `.sketch6` | groups, masks or clipped layers |

Older projects are migrated automatically and backups are kept. **Older builds of the app cannot open newer files.** On the web, projects are stored in IndexedDB.

## Project structure

```
lib/src/    models, editor, rendering, storage, sync, import, export, ui
test/       unit and widget tests
tool/       benchmarks and the stress test
docs/       plans, performance report, sync setup, screenshots
```

## License

Sketch is released under the [MIT License](LICENSE). The bundled fonts (Montserrat, Raleway, Roboto Mono, Lora, Caveat) are under the SIL OFL 1.1; the license texts are in [assets/fonts](assets/fonts).

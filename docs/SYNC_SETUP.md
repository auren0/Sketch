# Google Drive sync: setup

Sync is optional and only starts from Settings > Sync. Data goes to the hidden
`appDataFolder` of the user's own Drive (scope `drive.appdata` only).

## Google Cloud (once)
1. Create a project, enable **Google Drive API**.
2. OAuth consent screen: External, add scope `.../auth/drive.appdata`, add test users
   (or publish; `drive.appdata` is a non-sensitive scope).
3. Credentials -> create OAuth client IDs:
   - **Web application** (used as `serverClientId` on Android).
   - **Android**: package name from `android/app/build.gradle*`, SHA-1 of the debug and release keystores.
   - **Desktop app** (Windows loopback flow): gives client ID + secret.
4. Copy `google_oauth.example.json` to `google_oauth.json` (git-ignored) and fill it in.

## Run / build
    flutter run -d windows --dart-define-from-file=google_oauth.json
    flutter build windows --release --dart-define-from-file=google_oauth.json
    flutter build apk --release --dart-define-from-file=google_oauth.json

Without the file the app builds and works; the Sync section explains that sign-in is not configured.

## Notes
- Web: programmatic Google sign-in is not shipped (google_sign_in web needs a rendered button + separate scope step); the section says so.
- Cloud file per project: `<projectId>.sketch.gz` (gzip of project JSON: v3, or v4 when the project has images or fills). Metadata (project id, revision, tombstone) is in the file's `appProperties`.
- Images and fills (v4) are separate files named `<projectId>.<sha256>`, marked with the `assetOf` and `hash` `appProperties`. Each is uploaded once, before the project file, and deleted during sync when the project no longer uses it.
- Builds without v4 support cannot open such projects: they report a sync error and do not overwrite them.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/document.dart';
import '../storage/project_store.dart';
import 'auth/auth_service.dart';
import 'drive_rest_backend.dart';
import 'sync_engine.dart';
import 'sync_models.dart';

enum SyncPhase { signedOut, idle, syncing, offline, error, authRequired }

/// Adapter: the engine reads/writes projects through the regular
/// [ProjectStore] but its writes are not announced as user edits.
class ProjectStoreSyncAdapter implements SyncLocalStore {
  ProjectStoreSyncAdapter(this.store);
  final ProjectStore store;

  @override
  Future<List<LocalProjectMeta>> listMeta() async {
    final docs = await store.load();
    return [
      for (final d in docs)
        LocalProjectMeta(d.id, d.updatedAt.millisecondsSinceEpoch),
    ];
  }

  @override
  Future<SketchDocument?> load(String id) => store.loadOne(id);

  @override
  Future<void> save(SketchDocument doc) =>
      ProjectStore.runAsSyncWrite(() => store.save(doc));

  @override
  Future<void> delete(String id) =>
      ProjectStore.runAsSyncWrite(() => store.delete(id));
}

class PrefsSyncStateStore implements SyncStateStore {
  static const _key = 'sketch_sync_state_v1';

  @override
  Future<SyncState> load() async {
    final prefs = await SharedPreferences.getInstance();
    return SyncState.decode(prefs.getString(_key));
  }

  @override
  Future<void> save(SyncState state) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, state.encode());
  }
}

/// Optional Google Drive sync. Does nothing until the user signs in from
/// Settings. All work is asynchronous and never touches the drawing path.
class SyncService extends ChangeNotifier with WidgetsBindingObserver {
  SyncService({required this.auth, ProjectStore? store})
    : _store = store ?? ProjectStore();

  /// Set by the app shell. Null in tests/headless runs: UI hides sync parts.
  static SyncService? instance;

  static const _enabledKey = 'sketch_sync_enabled_v1';
  static const pollInterval = Duration(seconds: 8);
  static const uploadDebounce = Duration(seconds: 3);

  final AuthService auth;
  final ProjectStore _store;

  SyncEngine? _engine;
  StreamSubscription<ProjectChange>? _changesSub;
  Timer? _pollTimer;
  Timer? _debounce;
  bool _foreground = true;
  bool _busy = false;
  int _failures = 0;
  DateTime _notBefore = DateTime.fromMillisecondsSinceEpoch(0);

  SyncPhase phase = SyncPhase.signedOut;
  DateTime? lastSyncAt;
  String? lastError;

  /// Per-project status for the library cards.
  final ValueNotifier<Map<String, ProjectSyncStatus>> statuses = ValueNotifier(
    const {},
  );

  /// Bumped when sync changed local projects; the library reloads on change.
  final ValueNotifier<int> libraryRevision = ValueNotifier(0);

  bool get available => auth.unavailable == null;
  AuthUnavailable? get unavailable => auth.unavailable;
  String? get account => auth.accountLabel;
  bool get signedIn => auth.isSignedIn && phase != SyncPhase.signedOut;

  /// Restores a previous session silently. Never shows UI.
  Future<void> init() async {
    WidgetsBinding.instance.addObserver(this);
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_enabledKey) != true || !available) return;
    if (await auth.restore()) {
      _startEngine();
      _setPhase(SyncPhase.idle);
      unawaited(syncNow());
    }
  }

  void _startEngine() {
    _engine = SyncEngine(
      backend: DriveRestBackend(accessToken: auth.accessToken),
      local: ProjectStoreSyncAdapter(_store),
      stateStore: PrefsSyncStateStore(),
      onStatus: _onProjectStatus,
    );
    _changesSub ??= ProjectStore.changes.listen(_onLocalChange);
    _startPolling();
  }

  /// Interactive sign-in from Settings. The first sync merges, never replaces.
  Future<void> signIn() async {
    await auth.signIn();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, true);
    _failures = 0;
    _startEngine();
    _setPhase(SyncPhase.idle);
    unawaited(syncNow());
  }

  /// Signs out. Local projects are kept untouched.
  Future<void> signOut() async {
    _pollTimer?.cancel();
    _debounce?.cancel();
    await _changesSub?.cancel();
    _changesSub = null;
    await _engine?.reset();
    _engine = null;
    await auth.signOut();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, false);
    statuses.value = const {};
    lastError = null;
    _setPhase(SyncPhase.signedOut);
  }

  void _onProjectStatus(String id, ProjectSyncStatus status) {
    statuses.value = {...statuses.value, id: status};
  }

  void _onLocalChange(ProjectChange change) {
    final engine = _engine;
    if (engine == null) return;
    unawaited(
      change.deleted
          ? engine.markDeleted(change.id)
          : engine.markDirty(change.id),
    );
    final current = statuses.value;
    if (!change.deleted) {
      statuses.value = {...current, change.id: ProjectSyncStatus.syncing};
    }
    _debounce?.cancel();
    _debounce = Timer(uploadDebounce, () => unawaited(_run(full: false)));
  }

  /// Manual "Sync now": full reconcile.
  Future<void> syncNow() => _run(full: true);

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) {
      if (_foreground) unawaited(_run(full: false));
    });
  }

  Future<void> _run({required bool full}) async {
    final engine = _engine;
    if (engine == null || _busy) return;
    if (!full && DateTime.now().isBefore(_notBefore)) return;
    _busy = true;
    _setPhase(SyncPhase.syncing, quiet: !full && !engine.hasPendingWork);
    try {
      final report = full
          ? await engine.syncAll()
          : await engine.syncIncremental();
      _failures = 0;
      lastSyncAt = DateTime.now();
      lastError = null;
      if (report.libraryChanged) libraryRevision.value++;
      _setPhase(report.failed == 0 ? SyncPhase.idle : SyncPhase.error);
    } on SyncOfflineException {
      _backoff();
      _setPhase(SyncPhase.offline);
    } on SyncAuthException catch (e) {
      lastError = e.message;
      _pollTimer?.cancel();
      _setPhase(SyncPhase.authRequired);
    } on SyncRetryableException catch (e) {
      lastError = e.toString();
      _backoff();
      _setPhase(SyncPhase.error);
    } catch (e) {
      lastError = e.toString();
      _backoff();
      _setPhase(SyncPhase.error);
    } finally {
      _busy = false;
    }
  }

  /// Exponential pause after failures: 8s, 16s ... up to 5 minutes.
  void _backoff() {
    _failures++;
    final seconds = math.min(300, 8 * math.pow(2, _failures - 1).toInt());
    _notBefore = DateTime.now().add(Duration(seconds: seconds));
  }

  void _setPhase(SyncPhase next, {bool quiet = false}) {
    if (phase == next) return;
    phase = next;
    if (!quiet) notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    _foreground = active;
    if (_engine == null) return;
    if (active) {
      _startPolling();
      unawaited(_run(full: false)); // catch up right away
    } else {
      _pollTimer?.cancel(); // no polling while backgrounded
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _debounce?.cancel();
    _changesSub?.cancel();
    statuses.dispose();
    libraryRevision.dispose();
    super.dispose();
  }
}

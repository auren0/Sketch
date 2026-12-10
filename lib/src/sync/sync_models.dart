import 'dart:convert';
import 'dart:typed_data';

/// Per-project state shown in the UI.
enum ProjectSyncStatus { synced, syncing, offline, error }

/// A project file stored in the Drive appDataFolder. Metadata lives in the
/// file's `appProperties`, so there is no separate manifest to race on.
class RemoteFile {
  const RemoteFile({
    required this.fileId,
    required this.projectId,
    required this.name,
    required this.updatedAtMs,
    required this.deleted,
  });

  final String fileId;
  final String projectId;
  final String name;

  /// Project `updatedAt` (UTC ms) at upload time. This is the revision.
  final int updatedAtMs;

  /// Tombstone flag: the project was deleted on some device.
  final bool deleted;
}

class RemoteChanges {
  const RemoteChanges({
    required this.changed,
    required this.removedFileIds,
    required this.newPageToken,
  });

  final List<RemoteFile> changed;
  final List<String> removedFileIds;
  final String newPageToken;
}

/// Minimal Drive operations the sync engine needs. Implemented by the REST
/// client for production and by a fake in tests.
abstract interface class DriveBackend {
  Future<List<RemoteFile>> listAll();
  Future<String> startPageToken();
  Future<RemoteChanges> changes(String pageToken);
  Future<Uint8List> download(String fileId);

  /// Image files of a project: hash to file id.
  Future<Map<String, String>> listAssets(String projectId);
  Future<void> uploadAsset(String projectId, String hash, Uint8List bytes);

  /// Current metadata of a project file, or null when it is gone.
  Future<RemoteFile?> stat(String fileId);
  Future<void> deleteFile(String fileId);
  Future<RemoteFile> upload({
    String? fileId,
    required String projectId,
    required String name,
    required int updatedAtMs,
    required bool deleted,
    required Uint8List bytes,
  });
}

/// Transport failed (no network, DNS, timeout). Changes stay queued.
class SyncOfflineException implements Exception {
  SyncOfflineException([this.message = 'offline']);
  final String message;
  @override
  String toString() => 'SyncOfflineException: $message';
}

/// Token missing/revoked: the user must sign in again.
class SyncAuthException implements Exception {
  SyncAuthException([this.message = 'auth']);
  final String message;
  @override
  String toString() => 'SyncAuthException: $message';
}

/// Retryable server answer: 403 rate limit, 429, 5xx.
class SyncRetryableException implements Exception {
  SyncRetryableException(this.statusCode, [this.message = '']);
  final int statusCode;
  final String message;
  @override
  String toString() => 'SyncRetryableException($statusCode): $message';
}

/// Page token no longer valid (Drive answers 410): do a full reconcile.
class SyncTokenExpiredException implements Exception {}

class ProjectLink {
  const ProjectLink({
    required this.fileId,
    required this.remoteUpdatedMs,
    required this.localUpdatedMs,
    this.hasAssets = false,
  });

  /// The cloud may hold image files for this project.
  final bool hasAssets;

  /// Drive file id of the project's file.
  final String fileId;

  /// Remote revision at the last successful sync.
  final int remoteUpdatedMs;

  /// Local `updatedAt` at the last successful sync.
  final int localUpdatedMs;

  Map<String, dynamic> toJson() => {
    'f': fileId,
    'r': remoteUpdatedMs,
    'l': localUpdatedMs,
    if (hasAssets) 'a': true,
  };

  factory ProjectLink.fromJson(Map<String, dynamic> json) => ProjectLink(
    fileId: json['f'] as String,
    remoteUpdatedMs: (json['r'] as num).toInt(),
    localUpdatedMs: (json['l'] as num).toInt(),
    hasAssets: json['a'] == true,
  );
}

/// Durable sync bookkeeping (survives restarts, so offline edits sync later).
class SyncState {
  SyncState({
    this.pageToken,
    Map<String, ProjectLink>? links,
    Set<String>? dirty,
    Set<String>? deleted,
  }) : links = links ?? {},
       dirty = dirty ?? {},
       deleted = deleted ?? {};

  String? pageToken;
  final Map<String, ProjectLink> links;

  /// Projects saved locally and not yet uploaded.
  final Set<String> dirty;

  /// Projects deleted locally whose tombstone is not yet uploaded.
  final Set<String> deleted;

  String encode() => jsonEncode({
    't': pageToken,
    'links': links.map((k, v) => MapEntry(k, v.toJson())),
    'dirty': dirty.toList(),
    'deleted': deleted.toList(),
  });

  factory SyncState.decode(String? raw) {
    if (raw == null || raw.isEmpty) return SyncState();
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return SyncState(
        pageToken: json['t'] as String?,
        links: {
          for (final e in (json['links'] as Map? ?? const {}).entries)
            e.key as String: ProjectLink.fromJson(
              Map<String, dynamic>.from(e.value as Map),
            ),
        },
        dirty: {...?(json['dirty'] as List?)?.cast<String>()},
        deleted: {...?(json['deleted'] as List?)?.cast<String>()},
      );
    } catch (_) {
      return SyncState();
    }
  }
}

class SyncReport {
  int uploaded = 0;
  int downloaded = 0;
  int conflicts = 0;
  int deletedLocal = 0;
  int deletedRemote = 0;
  int failed = 0;

  /// True when local projects were added/changed/removed (library refresh).
  bool get libraryChanged =>
      downloaded > 0 || conflicts > 0 || deletedLocal > 0;
}

import '../sync/sync_models.dart';
import '../sync/sync_service.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../fluent_icons.dart';
import '../export/batch_exporter.dart';
import '../export/document_exporter.dart';
import '../models/document.dart';
import '../rendering/raster_images.dart';
import '../models/ids.dart';
import '../rendering/document_renderer.dart';
import '../settings.dart';
import '../storage/project_store.dart';
import '../strings.dart';
import 'drawing_page.dart';
import 'new_project_sheet.dart';
import 'rename_project_dialog.dart';
import 'settings_page.dart';

/// Self-contained projects with images can be large.
const int _maxProjectFileBytes = 256 * 1024 * 1024;

class BatchImportResult {
  const BatchImportResult({required this.imported, required this.failedCount});

  final List<SketchDocument> imported;
  final int failedCount;
}

/// Validates and imports one or more raw `.sketch` payloads individually.
///
/// Invalid files never abort the rest of the batch, and duplicate project IDs
/// are always reassigned a fresh unique ID so existing projects are preserved.
Future<BatchImportResult> importProjectPayloads({
  required List<Uint8List> payloads,
  required ProjectStore store,
  required Set<String> existingIds,
  required String fallbackName,
  required String defaultLayerName,
}) async {
  final imported = <SketchDocument>[];
  final usedIds = Set<String>.of(existingIds);
  var failedCount = 0;

  for (final bytes in payloads) {
    try {
      if (bytes.length > _maxProjectFileBytes) {
        failedCount++;
        continue;
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) {
        failedCount++;
        continue;
      }
      final parsed = SketchDocument.fromJson(
        Map<String, dynamic>.from(decoded),
        fallbackName: fallbackName,
        defaultLayerName: defaultLayerName,
      );
      final targetId = usedIds.contains(parsed.id) || parsed.id.trim().isEmpty
          ? newId()
          : parsed.id;
      usedIds.add(targetId);

      final doc = parsed.copyWith(id: targetId, updatedAt: DateTime.now());
      await store.save(doc);
      imported.add(doc);
    } catch (error) {
      debugPrint('Batch project import entry failed: $error');
      failedCount++;
    }
  }

  return BatchImportResult(imported: imported, failedCount: failedCount);
}

class ProjectsPage extends StatefulWidget {
  const ProjectsPage({super.key, required this.settings, this.store});

  final AppSettings settings;
  final ProjectStore? store;

  @override
  State<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends State<ProjectsPage> {
  late final ProjectStore store;
  late Future<List<SketchDocument>> projects;
  List<SketchDocument>? _loadedProjects;

  bool _selectionMode = false;
  final Set<String> _selectedIds = <String>{};
  int? _anchorIndex;

  @override
  void initState() {
    super.initState();
    store = widget.store ?? ProjectStore();
    projects = _loadProjects();
    SyncService.instance?.libraryRevision.addListener(_onSyncLibraryChanged);
  }

  void _onSyncLibraryChanged() {
    if (mounted) reload();
  }

  @override
  void dispose() {
    SyncService.instance?.libraryRevision.removeListener(_onSyncLibraryChanged);
    super.dispose();
  }

  Future<List<SketchDocument>> _loadProjects() async {
    final s = AppStrings(widget.settings.language);
    final loaded = await store.load(
      fallbackName: s.importedProject,
      defaultLayerName: s.layerNumber(1),
    );
    _loadedProjects = loaded;
    return loaded;
  }

  void reload() {
    setState(() {
      projects = _loadProjects();
    });
  }

  void _upsertLoadedProjects(Iterable<SketchDocument> updatedItems) {
    final current = _loadedProjects;
    if (current == null) {
      reload();
      return;
    }
    final byId = <String, SketchDocument>{
      for (final item in current) item.id: item,
    };
    for (final updated in updatedItems) {
      byId[updated.id] = updated;
    }
    final next = byId.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    setState(() {
      _loadedProjects = next;
      projects = Future.value(next);
    });
  }

  void _removeLoadedProjects(Set<String> removedIds) {
    if (removedIds.isEmpty) return;
    final current = _loadedProjects;
    if (current == null) {
      reload();
      return;
    }
    final next = current
        .where((item) => !removedIds.contains(item.id))
        .toList();
    setState(() {
      _loadedProjects = next;
      projects = Future.value(next);
      _selectedIds.removeAll(removedIds);
      if (_selectedIds.isEmpty) {
        _selectionMode = false;
        _anchorIndex = null;
      }
    });
  }

  void _enterSelectionMode([String? initialId, int? index]) {
    setState(() {
      _selectionMode = true;
      if (initialId != null) {
        _selectedIds.add(initialId);
        _anchorIndex = index;
      }
    });
  }

  void _exitSelectionMode() {
    if (!_selectionMode && _selectedIds.isEmpty) return;
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
      _anchorIndex = null;
    });
  }

  void _toggleSelectAll(List<SketchDocument> items) {
    if (items.isEmpty) return;
    setState(() {
      if (_selectedIds.length == items.length) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(items.map((p) => p.id));
      }
    });
  }

  void _handleCardTap(int index, List<SketchDocument> items) {
    final project = items[index];
    final keyboard = HardwareKeyboard.instance;
    final isCtrlOrMeta = keyboard.isControlPressed || keyboard.isMetaPressed;
    final isShift = keyboard.isShiftPressed;

    if (isShift && items.isNotEmpty) {
      final anchor = (_anchorIndex ?? index).clamp(0, items.length - 1);
      final start = math.min(anchor, index);
      final end = math.max(anchor, index);
      setState(() {
        _selectionMode = true;
        _anchorIndex ??= index;
        for (var i = start; i <= end; i++) {
          _selectedIds.add(items[i].id);
        }
      });
      return;
    }

    if (isCtrlOrMeta || _selectionMode) {
      setState(() {
        _selectionMode = true;
        if (!_selectedIds.remove(project.id)) {
          _selectedIds.add(project.id);
        }
        _anchorIndex = index;
      });
      return;
    }

    unawaited(openProject(project));
  }

  void _handleCardLongPress(int index, List<SketchDocument> items) {
    final project = items[index];
    _enterSelectionMode(project.id, index);
  }

  Future<void> createProject() async {
    final s = AppStrings(widget.settings.language);
    final project = await showNewProjectSheet(
      context,
      initialName: s.newDrawing,
      layerName: s.layerNumber(1),
    );
    if (!mounted || project == null) return;

    try {
      await store.save(project);
      if (!mounted) return;
      _upsertLoadedProjects([project]);
      await openProject(project);
    } catch (error) {
      debugPrint('Could not create project: $error');
      if (!mounted) return;
      _showMessage(s.saveFailed);
      reload();
    }
  }

  Future<void> openProject(SketchDocument project) async {
    // Queued before any save of the editor session.
    unawaited(store.collectGarbage(project));
    final updated = await Navigator.of(context).push<SketchDocument>(
      MaterialPageRoute<SketchDocument>(
        builder: (_) => DrawingPage(project: project, onChanged: store.save),
      ),
    );
    if (!mounted) return;
    if (updated != null) {
      _upsertLoadedProjects([updated]);
    }
  }

  Future<void> importProject() async {
    final s = AppStrings(widget.settings.language);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['sketch', 'json'],
      );
      if (!mounted || files.isEmpty) return;

      final payloads = <Uint8List>[];
      var readFailures = 0;
      for (final file in files) {
        try {
          final length = await file.length();
          if (length != null && length > _maxProjectFileBytes) {
            readFailures++;
            continue;
          }
          final bytes = await file.readAsBytes();
          payloads.add(bytes);
        } catch (error) {
          debugPrint('Could not read imported file ${file.name}: $error');
          readFailures++;
        }
      }

      final loaded = _loadedProjects ?? await projects;
      final existingIds = {for (final item in loaded) item.id};
      final result = await importProjectPayloads(
        payloads: payloads,
        store: store,
        existingIds: existingIds,
        fallbackName: s.importedProject,
        defaultLayerName: s.layerNumber(1),
      );
      if (!mounted) return;

      final totalFailed = result.failedCount + readFailures;
      if (result.imported.isNotEmpty) {
        _upsertLoadedProjects(result.imported);
      }

      if (result.imported.length == 1 && totalFailed == 0) {
        _showMessage(s.projectImported);
        await openProject(result.imported.single);
      } else if (result.imported.isEmpty && totalFailed > 0) {
        _showMessage(s.importFailed);
      } else {
        _showMessage(s.batchImportSummary(result.imported.length, totalFailed));
      }
    } catch (error) {
      debugPrint('Project import failed: $error');
      if (!mounted) return;
      _showMessage(s.importFailed);
    }
  }

  Future<void> exportProjectFile(SketchDocument project) async {
    final s = AppStrings(widget.settings.language);
    try {
      final bytes = await DocumentExporter.encodeProject(project);
      final uri = await FilePicker.saveFile(
        dialogTitle: s.exportProject,
        fileName: '${DocumentExporter.safeFileName(project.name)}.sketch',
        bytes: bytes,
      );
      if (mounted && uri != null) _showMessage(s.exportSaved);
    } catch (error) {
      debugPrint('Project export failed: $error');
      if (!mounted) return;
      _showMessage(s.exportFailed);
    }
  }

  Future<void> _exportSelected(List<SketchDocument> items) async {
    final selected = items
        .where((item) => _selectedIds.contains(item.id))
        .toList();
    if (selected.isEmpty) return;

    final s = AppStrings(widget.settings.language);
    final options = await _showBatchExportDialog(s);
    if (!mounted || options == null) return;

    String? targetDirectory;
    if (!kIsWeb && !options.asZip) {
      targetDirectory = await FilePicker.getDirectoryPath(
        dialogTitle: s.batchExportTitle,
      );
      if (!mounted || targetDirectory == null) return;
    }

    var cancelled = false;
    final progress = ValueNotifier<({int done, int total, String name})>((
      done: 0,
      total: selected.length,
      name: selected.first.name,
    ));

    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: Text(s.batchExportTitle),
          content: ValueListenableBuilder<({int done, int total, String name})>(
            valueListenable: progress,
            builder: (context, value, _) {
              final ratio = value.total > 0 ? value.done / value.total : 0.0;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.batchExportProgress(value.done, value.total)),
                  if (value.name.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      value.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: ratio),
                ],
              );
            },
          ),
          actions: [
            StatefulBuilder(
              builder: (context, setButtonState) => TextButton(
                onPressed: cancelled
                    ? null
                    : () {
                        cancelled = true;
                        setButtonState(() {});
                      },
                child: Text(s.cancel),
              ),
            ),
          ],
        ),
      ),
    );

    BatchExportResult result;
    try {
      if (kIsWeb || options.asZip) {
        result = await BatchExporter.exportToZip(
          projects: selected,
          format: options.format,
          isCancelled: () => cancelled,
          onProgress: (done, total, name) {
            progress.value = (done: done, total: total, name: name);
          },
        );
      } else {
        result = await BatchExporter.exportToDirectory(
          projects: selected,
          format: options.format,
          directoryPath: targetDirectory!,
          isCancelled: () => cancelled,
          onProgress: (done, total, name) {
            progress.value = (done: done, total: total, name: name);
          },
        );
      }
    } finally {
      progress.dispose();
      if (mounted && Navigator.of(context, rootNavigator: true).canPop()) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    if (!mounted) return;

    if ((kIsWeb || options.asZip) &&
        !result.cancelled &&
        result.zipBytes != null) {
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_'
          '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final savedUri = await FilePicker.saveFile(
        dialogTitle: s.batchExportTitle,
        fileName: 'sketch_export_$stamp.zip',
        bytes: result.zipBytes!,
      );
      if (!mounted) return;
      if (savedUri == null) return;
    }

    _showMessage(
      s.batchExportSummary(
        result.exportedCount,
        result.failedCount,
        cancelled: result.cancelled,
      ),
    );
    if (!result.cancelled && result.exportedCount > 0) {
      _exitSelectionMode();
    }
  }

  Future<({BatchExportFormat format, bool asZip})?> _showBatchExportDialog(
    AppStrings s,
  ) {
    var format = BatchExportFormat.png;
    var asZip = kIsWeb || defaultTargetPlatform == TargetPlatform.android;
    return showDialog<({BatchExportFormat format, bool asZip})>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(s.batchExportTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s.exportFormatLabel,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    avatar: const Icon(FluentIcons.image_24_regular, size: 18),
                    label: const Text('PNG'),
                    selected: format == BatchExportFormat.png,
                    onSelected: (_) =>
                        setDialogState(() => format = BatchExportFormat.png),
                  ),
                  ChoiceChip(
                    avatar: const Icon(FluentIcons.image_24_regular, size: 18),
                    label: const Text('JPEG'),
                    selected: format == BatchExportFormat.jpeg,
                    onSelected: (_) =>
                        setDialogState(() => format = BatchExportFormat.jpeg),
                  ),
                  ChoiceChip(
                    avatar: const Icon(
                      FluentIcons.document_24_regular,
                      size: 18,
                    ),
                    label: const Text('.sketch'),
                    selected: format == BatchExportFormat.sketch,
                    onSelected: (_) =>
                        setDialogState(() => format = BatchExportFormat.sketch),
                  ),
                ],
              ),
              if (!kIsWeb) ...[
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      avatar: const Icon(
                        FluentIcons.folder_open_24_regular,
                        size: 18,
                      ),
                      label: Text(s.exportDestinationFolder),
                      selected: !asZip,
                      onSelected: (_) => setDialogState(() => asZip = false),
                    ),
                    ChoiceChip(
                      avatar: const Icon(
                        FluentIcons.folder_zip_24_regular,
                        size: 18,
                      ),
                      label: Text(s.exportZipArchive),
                      selected: asZip,
                      onSelected: (_) => setDialogState(() => asZip = true),
                    ),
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
              onPressed: () =>
                  Navigator.pop(context, (format: format, asZip: asZip)),
              child: Text(s.export),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteSelected() async {
    final ids = Set<String>.of(_selectedIds);
    if (ids.isEmpty) return;

    final s = AppStrings(widget.settings.language);
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.deleteSelectedTitle(ids.length)),
        content: Text(s.deleteSelectedBody(ids.length)),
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
            child: Text(s.delete),
          ),
        ],
      ),
    );

    if (approved != true || !mounted) return;

    final deletedIds = <String>{};
    var failedCount = 0;
    for (final id in ids) {
      try {
        await store.delete(id);
        ProjectPreviewPainter.evictProject(id);
        deletedIds.add(id);
      } catch (error) {
        debugPrint('Batch project delete failed for $id: $error');
        failedCount++;
      }
    }

    if (!mounted) return;
    _removeLoadedProjects(deletedIds);
    _showMessage(s.batchDeleteSummary(deletedIds.length, failedCount));
  }

  Future<void> renameProject(SketchDocument project) async {
    final s = AppStrings(widget.settings.language);
    final name = await showRenameProjectDialog(context, project.name);
    if (!mounted || name == null) return;
    // A sync download may have replaced the project while the dialog was open.
    final current = _loadedProjects
        ?.where((item) => item.id == project.id)
        .firstOrNull;
    if (current == null || name == current.name) return;
    final renamed = current.copyWith(name: name, updatedAt: DateTime.now());
    try {
      await store.save(renamed);
      if (mounted) _upsertLoadedProjects([renamed]);
    } catch (error) {
      debugPrint('Could not rename project: $error');
      if (!mounted) return;
      _showMessage(s.saveFailed);
      reload();
    }
  }

  Future<void> deleteProject(SketchDocument project) async {
    final s = AppStrings(widget.settings.language);
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.deleteProjectTitle),
        content: Text(s.deleteProjectBody(project.name)),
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
            child: Text(s.delete),
          ),
        ],
      ),
    );

    if (approved != true) return;
    try {
      await store.delete(project.id);
      ProjectPreviewPainter.evictProject(project.id);
      if (!mounted) return;
      _removeLoadedProjects({project.id});
    } catch (error) {
      debugPrint('Project delete failed: $error');
      if (!mounted) return;
      _showMessage(s.saveFailed);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(settings: widget.settings),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = AppStrings.of(context);
    final loaded = _loadedProjects ?? const <SketchDocument>[];
    final allSelected =
        loaded.isNotEmpty && _selectedIds.length == loaded.length;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _exitSelectionMode,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: _selectionMode
              ? AppBar(
                  leading: IconButton(
                    tooltip: s.exitSelection,
                    onPressed: _exitSelectionMode,
                    icon: const Icon(FluentIcons.dismiss_24_regular),
                  ),
                  title: Text(s.selectedCount(_selectedIds.length)),
                  actions: [
                    IconButton(
                      tooltip: allSelected ? s.clearSelection : s.selectAll,
                      onPressed: loaded.isEmpty
                          ? null
                          : () => _toggleSelectAll(loaded),
                      icon: Icon(
                        allSelected
                            ? FluentIcons.select_all_off_24_regular
                            : FluentIcons.select_all_on_24_regular,
                      ),
                    ),
                    IconButton(
                      tooltip: s.export,
                      onPressed: _selectedIds.isEmpty
                          ? null
                          : () => unawaited(_exportSelected(loaded)),
                      icon: const Icon(FluentIcons.arrow_export_24_regular),
                    ),
                    IconButton(
                      tooltip: s.delete,
                      onPressed: _selectedIds.isEmpty
                          ? null
                          : () => unawaited(_deleteSelected()),
                      icon: Icon(
                        FluentIcons.delete_24_regular,
                        color: _selectedIds.isEmpty
                            ? null
                            : theme.colorScheme.error,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                )
              : AppBar(
                  titleSpacing: 20,
                  title: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        FluentIcons.draw_image_24_regular,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      const Text('Sketch'),
                    ],
                  ),
                  actions: [
                    IconButton(
                      tooltip: s.selectProjects,
                      onPressed: () => _enterSelectionMode(),
                      icon: const Icon(FluentIcons.multiselect_ltr_24_regular),
                    ),
                    IconButton(
                      tooltip: s.settings,
                      onPressed: _openSettings,
                      icon: const Icon(FluentIcons.settings_24_regular),
                    ),
                    IconButton(
                      tooltip: s.importProject,
                      onPressed: importProject,
                      icon: const Icon(FluentIcons.folder_open_24_regular),
                    ),
                    const SizedBox(width: 8),
                  ],
                ),
          body: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s.myProjects,
                                  style: theme.textTheme.headlineSmall,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  s.projectsSubtitle,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          FilledButton.icon(
                            onPressed: createProject,
                            icon: const Icon(FluentIcons.add_24_regular),
                            label: Text(s.newProject),
                          ),
                        ],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    sliver: FutureBuilder<List<SketchDocument>>(
                      future: projects,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const SliverToBoxAdapter(
                            child: Center(
                              child: Padding(
                                padding: EdgeInsets.all(48),
                                child: CircularProgressIndicator(),
                              ),
                            ),
                          );
                        }

                        if (snapshot.hasError) {
                          return SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 48),
                              child: Column(
                                children: [
                                  Icon(
                                    FluentIcons.error_circle_24_regular,
                                    size: 48,
                                    color: theme.colorScheme.error,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(s.loadProjectsFailed),
                                  const SizedBox(height: 12),
                                  FilledButton(
                                    onPressed: reload,
                                    child: Text(s.retry),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }

                        final items = snapshot.data ?? const <SketchDocument>[];
                        if (items.isEmpty) {
                          return const SliverToBoxAdapter(
                            child: _EmptyProjects(),
                          );
                        }

                        return SliverGrid.builder(
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 320,
                                mainAxisExtent: 196,
                                crossAxisSpacing: 16,
                                mainAxisSpacing: 16,
                              ),
                          itemCount: items.length,
                          itemBuilder: (context, index) {
                            final project = items[index];
                            final selected = _selectedIds.contains(project.id);
                            return _ProjectCard(
                              project: project,
                              selectionMode: _selectionMode,
                              selected: selected,
                              onTap: () => _handleCardTap(index, items),
                              onLongPress: () =>
                                  _handleCardLongPress(index, items),
                              onRename: () => renameProject(project),
                              onExport: () => exportProjectFile(project),
                              onDelete: () => deleteProject(project),
                            );
                          },
                        );
                      },
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 32 + MediaQuery.viewPaddingOf(context).bottom,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({
    required this.project,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    required this.onRename,
    required this.onExport,
    required this.onDelete,
  });

  final SketchDocument project;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onRename;
  final VoidCallback onExport;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = AppStrings.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Card(
      clipBehavior: Clip.antiAlias,
      shape: selected
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(28),
              side: BorderSide(color: theme.colorScheme.primary, width: 2.5),
            )
          : null,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    child: CustomPaint(
                      painter: ProjectPreviewPainter(
                        document: project,
                        isDark: isDark,
                      ),
                    ),
                  ),
                  if (selected)
                    ColoredBox(
                      color: theme.colorScheme.primary.withValues(alpha: 0.14),
                    ),
                  if (SyncService.instance case final sync?)
                    Positioned(
                      bottom: 8,
                      left: 8,
                      child: _SyncBadge(sync: sync, projectId: project.id),
                    ),
                  if (selectionMode)
                    Positioned(
                      top: 10,
                      left: 10,
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: selected
                              ? theme.colorScheme.primary
                              : theme.colorScheme.surface.withValues(
                                  alpha: 0.86,
                                ),
                          border: Border.all(
                            color: selected
                                ? theme.colorScheme.primary
                                : theme.colorScheme.outline,
                            width: 1.6,
                          ),
                        ),
                        child: selected
                            ? Icon(
                                FluentIcons.checkmark_24_regular,
                                size: 16,
                                color: theme.colorScheme.onPrimary,
                              )
                            : null,
                      ),
                    ),
                  if (!selectionMode)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Material(
                        color: theme.colorScheme.surface.withValues(
                          alpha: 0.86,
                        ),
                        shape: const CircleBorder(),
                        child: PopupMenuButton<String>(
                          tooltip: s.more,
                          icon: const Icon(
                            FluentIcons.more_vertical_24_regular,
                            size: 18,
                          ),
                          itemBuilder: (context) => [
                            PopupMenuItem(
                              value: 'rename',
                              child: Row(
                                children: [
                                  const Icon(
                                    FluentIcons.edit_24_regular,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 10),
                                  Text(s.rename),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'export',
                              child: Row(
                                children: [
                                  const Icon(
                                    FluentIcons.arrow_export_24_regular,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 10),
                                  Text(s.exportProject),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Row(
                                children: [
                                  const Icon(
                                    FluentIcons.delete_24_regular,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 10),
                                  Text(s.delete),
                                ],
                              ),
                            ),
                          ],
                          onSelected: (value) {
                            if (value == 'rename') onRename();
                            if (value == 'export') onExport();
                            if (value == 'delete') onDelete();
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    project.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${s.modified(_date(project.updatedAt))} · '
                    '${s.pixels(project.width, project.height)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _date(DateTime value) {
    final date = value.toLocal();
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$day.$month.${date.year}, $hour:$minute';
  }
}

/// Renders a project card preview using a resize-invariant raster [ui.Image]
/// cached at a fixed canonical thumbnail resolution.
///
/// Resizing the application window never invalidates or regenerates cached
/// [ui.Image] textures; the cached image is scaled cleanly to the current card
/// bounds via [Canvas.drawImageRect].
class ProjectPreviewPainter extends CustomPainter {
  ProjectPreviewPainter({required this.document, required this.isDark})
    : super(repaint: RasterImageCache.thumbnails);

  final SketchDocument document;
  final bool isDark;

  static final Map<String, ui.Image> _cache = {};
  static const int maxCacheSize = 64;
  static const double _maxThumbnailSide = 384.0;

  static int _debugGenerationCount = 0;
  static int _debugDisposedCount = 0;

  @visibleForTesting
  static int get debugGenerationCount => _debugGenerationCount;

  @visibleForTesting
  static int get debugDisposedCount => _debugDisposedCount;

  @visibleForTesting
  static int get debugCacheLength => _cache.length;

  /// Disposes and removes any cached preview thumbnail for [projectId].
  static void evictProject(String projectId) {
    final prefix = '${projectId}_';
    final keys = _cache.keys.where((k) => k.startsWith(prefix)).toList();
    for (final key in keys) {
      _cache.remove(key)?.dispose();
      _debugDisposedCount++;
    }
  }

  @visibleForTesting
  static void debugClearCache() {
    for (final image in _cache.values) {
      image.dispose();
      _debugDisposedCount++;
    }
    _cache.clear();
  }

  @visibleForTesting
  static void debugResetStats() {
    debugClearCache();
    _debugGenerationCount = 0;
    _debugDisposedCount = 0;
  }

  static final Paint _imagePaint = Paint()
    ..filterQuality = FilterQuality.medium;
  static final Paint _checkerLightA = Paint()..color = const Color(0xFFF6F6F2);
  static final Paint _checkerLightB = Paint()..color = const Color(0xFFEAEAE5);
  static final Paint _checkerDarkA = Paint()..color = const Color(0xFF26262A);
  static final Paint _checkerDarkB = Paint()..color = const Color(0xFF1E1E22);

  /// The image is owned by the cache only when it is in it.
  ui.Image _obtainThumbnail() {
    final key = '${document.id}_${document.updatedAt.millisecondsSinceEpoch}';
    final existing = _cache.remove(key);
    if (existing != null) {
      // Refresh LRU order.
      _cache[key] = existing;
      return existing;
    }

    // Evict any stale version of the same project id before adding the new one.
    final prefix = '${document.id}_';
    final staleKeys = _cache.keys.where((k) => k.startsWith(prefix)).toList();
    for (final staleKey in staleKeys) {
      _cache.remove(staleKey)?.dispose();
      _debugDisposedCount++;
    }

    final docMax = math.max(document.width, document.height).toDouble();
    final scale = docMax > 0 ? math.min(1.0, _maxThumbnailSide / docMax) : 1.0;
    final targetWidth = math.max(1, (document.width * scale).round());
    final targetHeight = math.max(1, (document.height * scale).round());

    // A preview with images still decoding is drawn once and not cached.
    final pending = [
      for (final item in document.rasterItems)
        if (!RasterImageCache.thumbnails.isSettled(item.asset.hash)) item,
    ];
    final complete = pending.isEmpty;
    if (!complete) unawaited(RasterImageCache.thumbnails.load(pending));

    final recorder = ui.PictureRecorder();
    final recordingCanvas = Canvas(recorder);
    // Previews are intentionally approximate and bounded: rasterized once to a
    // fixed canonical ui.Image so window resizing allocates zero GPU textures.
    DocumentRenderer.paintPreview(
      recordingCanvas,
      document,
      Size(targetWidth.toDouble(), targetHeight.toDouble()),
      maxStrokes: 250,
      images: RasterImageCache.thumbnails,
    );

    final picture = recorder.endRecording();
    final image = picture.toImageSync(targetWidth, targetHeight);
    picture.dispose();
    _debugGenerationCount++;

    if (!complete) return image;

    while (_cache.length >= maxCacheSize) {
      final oldestKey = _cache.keys.first;
      _cache.remove(oldestKey)?.dispose();
      _debugDisposedCount++;
    }
    _cache[key] = image;
    return image;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final lightPaint = isDark ? _checkerDarkA : _checkerLightA;
    final darkPaint = isDark ? _checkerDarkB : _checkerLightB;
    canvas.drawRect(Offset.zero & size, lightPaint);
    const cell = 10.0;
    for (var y = 0.0; y < size.height; y += cell) {
      final rowEven = ((y / cell).floor() % 2) == 0;
      for (var x = rowEven ? cell : 0.0; x < size.width; x += cell * 2) {
        canvas.drawRect(
          Rect.fromLTWH(
            x,
            y,
            math.min(cell, size.width - x),
            math.min(cell, size.height - y),
          ),
          darkPaint,
        );
      }
    }

    final image = _obtainThumbnail();
    final imgW = image.width.toDouble();
    final imgH = image.height.toDouble();
    final fitScale = math.min(size.width / imgW, size.height / imgH);
    final dstW = imgW * fitScale;
    final dstH = imgH * fitScale;
    final dstRect = Rect.fromLTWH(
      (size.width - dstW) / 2,
      (size.height - dstH) / 2,
      dstW,
      dstH,
    );

    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, imgW, imgH),
      dstRect,
      _imagePaint,
    );
    if (!_cache.containsValue(image)) image.dispose();
  }

  @override
  bool shouldRepaint(covariant ProjectPreviewPainter oldDelegate) {
    return !identical(oldDelegate.document, document) ||
        oldDelegate.isDark != isDark;
  }
}

class _EmptyProjects extends StatelessWidget {
  const _EmptyProjects();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = AppStrings.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 72),
      child: Column(
        children: [
          Icon(
            FluentIcons.color_24_regular,
            size: 64,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: 18),
          Text(s.emptyTitle, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 6),
          Text(
            s.emptyBody,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// Tiny per-project sync indicator (synced / syncing / offline / error).
class _SyncBadge extends StatelessWidget {
  const _SyncBadge({required this.sync, required this.projectId});

  final SyncService sync;
  final String projectId;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([sync, sync.statuses]),
      builder: (context, _) {
        if (!sync.signedIn) return const SizedBox.shrink();
        final s = AppStrings.of(context);
        final scheme = Theme.of(context).colorScheme;
        final status = sync.statuses.value[projectId];
        if (status == null) return const SizedBox.shrink();
        final (IconData icon, String label, Color color) = switch (status) {
          ProjectSyncStatus.synced => (
            FluentIcons.cloud_checkmark_24_regular,
            s.projectSyncSynced,
            scheme.primary,
          ),
          ProjectSyncStatus.syncing => (
            FluentIcons.cloud_sync_24_regular,
            s.projectSyncSyncing,
            scheme.onSurfaceVariant,
          ),
          ProjectSyncStatus.offline => (
            FluentIcons.cloud_off_24_regular,
            s.projectSyncOffline,
            scheme.onSurfaceVariant,
          ),
          ProjectSyncStatus.error => (
            FluentIcons.error_circle_24_regular,
            s.projectSyncError,
            scheme.error,
          ),
        };
        return Tooltip(
          message: label,
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scheme.surface.withValues(alpha: 0.86),
            ),
            child: Icon(icon, size: 16, color: color),
          ),
        );
      },
    );
  }
}

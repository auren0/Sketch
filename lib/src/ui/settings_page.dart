import 'dart:async';

import 'package:flutter/material.dart';

import '../../fluent_icons.dart';
import '../app_version.dart';
import '../settings.dart';
import '../storage/project_store.dart';
import '../strings.dart';
import '../sync/auth/auth_service.dart';
import '../sync/sync_service.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.settings});

  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final s = AppStrings(settings.language);
        final theme = Theme.of(context);

        return Scaffold(
          appBar: AppBar(title: Text(s.settings)),
          body: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  20,
                  8,
                  20,
                  32 + MediaQuery.viewPaddingOf(context).bottom,
                ),
                children: [
                  _SettingsSection(
                    icon: FluentIcons.local_language_24_regular,
                    title: s.languageLabel,
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final language in AppLanguage.values)
                          ChoiceChip(
                            avatar: const Icon(
                              FluentIcons.local_language_24_regular,
                              size: 18,
                            ),
                            label: Text(language.nativeLabel),
                            selected: settings.language == language,
                            onSelected: (_) =>
                                unawaited(settings.setLanguage(language)),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _SettingsSection(
                    icon: FluentIcons.dark_theme_24_regular,
                    title: s.theme,
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final mode in AppTheme.values)
                          ChoiceChip(
                            avatar: Icon(mode.icon, size: 18),
                            label: Text(s.themeLabel(mode)),
                            selected: settings.theme == mode,
                            onSelected: (_) =>
                                unawaited(settings.setTheme(mode)),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (SyncService.instance case final sync?)
                    _SyncSection(sync: sync, strings: s),
                  if (SyncService.instance != null) const SizedBox(height: 12),
                  _SettingsSection(
                    icon: FluentIcons.text_font_24_regular,
                    title: s.font,
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final font in AppFont.values)
                          ChoiceChip(
                            avatar: Icon(font.icon, size: 18),
                            label: Text(font.label),
                            selected: settings.font == font,
                            onSelected: (_) =>
                                unawaited(settings.setFont(font)),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _SettingsSection(
                    icon: FluentIcons.text_bold_24_regular,
                    title: s.weight,
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final weight in AppWeight.values)
                          ChoiceChip(
                            avatar: Icon(weight.icon, size: 18),
                            label: Text(s.weightLabel(weight)),
                            selected: settings.weight == weight,
                            onSelected: (_) =>
                                unawaited(settings.setWeight(weight)),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _SettingsSection(
                    icon: FluentIcons.color_24_regular,
                    title: s.accent,
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final accent in AppAccent.values)
                          ChoiceChip(
                            avatar: Container(
                              width: 18,
                              height: 18,
                              decoration: BoxDecoration(
                                color: accent.color,
                                shape: BoxShape.circle,
                              ),
                            ),
                            label: Text(s.accentLabel(accent)),
                            selected: settings.accent == accent,
                            onSelected: (_) =>
                                unawaited(settings.setAccent(accent)),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _SettingsSection(
                    icon: FluentIcons.eye_24_regular,
                    title: s.preview,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.previewText,
                          style: theme.textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Aa Bb Cc · 0123 · ${s.previewText}',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _SettingsSection(
                    icon: FluentIcons.settings_24_regular,
                    title: s.diagnostics,
                    child: SwitchListTile.adaptive(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      title: Text(s.performanceOverlay),
                      subtitle: Text(s.performanceOverlayDesc),
                      value: settings.performanceOverlayEnabled,
                      onChanged: (val) =>
                          unawaited(settings.setPerformanceOverlayEnabled(val)),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _SettingsSection(
                    icon: FluentIcons.align_center_horizontal_24_regular,
                    title: s.snapping,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.snappingDescription,
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 12),
                        FilterChip(
                          avatar: const Icon(
                            FluentIcons.align_center_horizontal_24_regular,
                            size: 18,
                          ),
                          label: Text(s.snapping),
                          selected: settings.snapping,
                          onSelected: (value) =>
                              unawaited(settings.setSnapping(value)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _SettingsSection(
                    icon: FluentIcons.info_24_regular,
                    title: s.tips,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        await EditorPreferences().setTourSeen(false);
                        messenger
                          ..hideCurrentSnackBar()
                          ..showSnackBar(
                            SnackBar(content: Text(s.tipsWillShow)),
                          );
                      },
                      icon: const Icon(
                        FluentIcons.arrow_counterclockwise_24_regular,
                      ),
                      label: Text(s.showTipsAgain),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Sketch $appVersion',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.icon,
    required this.title,
    required this.child,
  });

  final IconData icon;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Text(title, style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 14),
            child,
          ],
        ),
      ),
    );
  }
}

/// Optional Google Drive sync. Sign-in only ever starts from this screen.
class _SyncSection extends StatefulWidget {
  const _SyncSection({required this.sync, required this.strings});

  final SyncService sync;
  final AppStrings strings;

  @override
  State<_SyncSection> createState() => _SyncSectionState();
}

class _SyncSectionState extends State<_SyncSection> {
  bool _working = false;
  String? _message;

  Future<void> _signIn() async {
    setState(() {
      _working = true;
      _message = null;
    });
    try {
      await widget.sync.signIn();
    } catch (error) {
      debugPrint('Google sign-in failed: $error');
      if (mounted) {
        setState(() => _message = widget.strings.syncSignInFailed);
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _syncNow() async {
    final messenger = ScaffoldMessenger.of(context);
    await widget.sync.syncNow();
    final message = switch (widget.sync.phase) {
      SyncPhase.offline => widget.strings.syncOfflineExplain,
      SyncPhase.error => widget.strings.syncFailedExplain,
      _ => null,
    };
    if (message == null || !mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _phaseText(AppStrings s) => switch (widget.sync.phase) {
    SyncPhase.syncing => s.syncStateSyncing,
    SyncPhase.offline => s.syncStateOffline,
    SyncPhase.error => s.syncStateError,
    SyncPhase.authRequired => s.syncStateAuthRequired,
    _ => s.syncStateIdle,
  };

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    final sync = widget.sync;
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final theme = Theme.of(context);
        final unavailable = sync.unavailable;
        final signedIn = sync.signedIn;
        return _SettingsSection(
          icon: FluentIcons.cloud_sync_24_regular,
          title: s.syncTitle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(s.syncDescription, style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              if (unavailable != null)
                Text(
                  unavailable == AuthUnavailable.platform
                      ? s.syncUnavailablePlatform
                      : s.syncUnavailableNotConfigured,
                  style: theme.textTheme.bodyMedium,
                )
              else if (!signedIn)
                FilledButton.icon(
                  onPressed: _working ? null : _signIn,
                  icon: const Icon(FluentIcons.person_arrow_right_24_regular),
                  label: Text(s.syncSignIn),
                )
              else ...[
                Text(
                  s.syncSignedInAs(sync.account ?? ''),
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 4),
                Text(_phaseText(s), style: theme.textTheme.bodySmall),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: sync.phase == SyncPhase.syncing
                          ? null
                          : () => unawaited(
                              sync.phase == SyncPhase.authRequired
                                  ? _signIn()
                                  : _syncNow(),
                            ),
                      icon: const Icon(FluentIcons.arrow_sync_24_regular),
                      label: Text(
                        sync.phase == SyncPhase.authRequired
                            ? s.syncSignIn
                            : s.syncNow,
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(sync.signOut()),
                      icon: const Icon(FluentIcons.sign_out_24_regular),
                      label: Text(s.syncSignOut),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(s.syncSignOutHint, style: theme.textTheme.bodySmall),
              ],
              if (_message != null) ...[
                const SizedBox(height: 8),
                Text(
                  _message!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'settings.dart';
import 'sync/auth/auth_factory.dart';
import 'sync/sync_service.dart';
import 'theme.dart';
import 'ui/projects_page.dart';
import 'ui/widgets/performance_hud.dart';

class SketchApp extends StatefulWidget {
  const SketchApp({super.key});

  @override
  State<SketchApp> createState() => _SketchAppState();
}

class _SketchAppState extends State<SketchApp> {
  late final AppSettings settings;
  late final SyncService syncService;

  @override
  void initState() {
    super.initState();
    settings = AppSettings();
    syncService = SyncService(auth: createAuthService());
    SyncService.instance = syncService;
    unawaited(syncService.init());
  }

  @override
  void dispose() {
    if (identical(SyncService.instance, syncService)) {
      SyncService.instance = null;
    }
    syncService.dispose();
    settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      settings: settings,
      child: AnimatedBuilder(
        animation: settings,
        builder: (context, _) {
          final isSystem = settings.theme == AppTheme.system;
          ThemeData build(AppTheme mode) => buildSketchTheme(
            mode,
            settings.font,
            settings.weight,
            settings.accent,
          );
          final theme = build(isSystem ? AppTheme.light : settings.theme);
          final darkTheme = isSystem ? build(AppTheme.dark) : theme;

          return MaterialApp(
            title: 'Sketch',
            debugShowCheckedModeBanner: false,
            theme: theme,
            darkTheme: darkTheme,
            themeMode: ThemeMode.system,
            locale: Locale(settings.language.code),
            supportedLocales: const [Locale('ru'), Locale('en'), Locale('de')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            builder: (context, child) => Stack(
              children: [
                ?child,
                if (settings.performanceOverlayEnabled) const PerformanceHud(),
              ],
            ),
            home: ProjectsPage(settings: settings),
          );
        },
      ),
    );
  }
}

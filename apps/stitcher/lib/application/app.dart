import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';

import '../design/theme.dart';
import '../features/onboarding/onboarding_screen.dart';
import 'home_shell.dart';
import 'project_index_bootstrap.dart';
import 'providers.dart';

class StitcherApp extends ConsumerWidget {
  const StitcherApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keep shared-intent intake alive while settings are loading and while
    // onboarding is visible. HomeShell consumes the retained batches later.
    ref.watch(sharedImageIntakeProvider.select((state) => state.isDraining));
    // Folder watching is an app lifecycle concern, not a Settings-route
    // concern. Start restoration even while onboarding is still visible.
    ref.watch(watchedFoldersProvider.select((state) => state.loaded));
    final indexBootstrap = ref.watch(appIndexBootstrapProvider);
    final settings = ref.watch(appSettingsProvider);
    final themeMode = ref.watch(themeModeProvider);
    final home = !settings.loaded
        ? const _StartupLoading()
        : settings.onboardingCompleted ||
              indexBootstrap.phase == ProjectIndexBootstrapPhase.failed
        ? const HomeShell()
        : const OnboardingScreen();
    return MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      home: home,
    );
  }
}

class _StartupLoading extends StatelessWidget {
  const _StartupLoading();

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      body: Center(
        child: Semantics(
          liveRegion: true,
          label: strings.loadingSettings,
          child: const CircularProgressIndicator(),
        ),
      ),
    );
  }
}

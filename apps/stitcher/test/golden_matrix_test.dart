import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/home_shell.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/design/theme.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

/// Golden captures of the product surfaces at the three form factors plus a
/// dark-mode desktop baseline. The default test font (Ahem-like block glyphs)
/// keeps renders deterministic across platforms, but glyph rasterization still
/// differs on non-Linux hosts, so goldens are asserted on Linux only.
void main() {
  final skipNonLinux = !Platform.isLinux;

  for (final (label, width) in [
    ('phone', 390.0),
    ('tablet', 800.0),
    ('desktop', 1280.0),
  ]) {
    testWidgets('home shell golden at $label width', (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(Size(width, 800));
      await _pumpHomeShell(tester, theme: AppTheme.light);
      await expectLater(
        find.byType(HomeShell),
        matchesGoldenFile('goldens/home_shell_$label.png'),
      );
    }, skip: skipNonLinux);
  }

  testWidgets('home shell dark theme golden at desktop width', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    await _pumpHomeShell(tester, theme: AppTheme.dark);
    await expectLater(
      find.byType(HomeShell),
      matchesGoldenFile('goldens/home_shell_desktop_dark.png'),
    );
  }, skip: skipNonLinux);
}

Future<void> _pumpHomeShell(
  WidgetTester tester, {
  required ThemeData theme,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        platformServicesProvider.overrideWithValue(
          PlatformServiceBundle(
            platform: StitchPlatform.linux,
            platformLabel: 'Test Linux',
            capabilities: const {},
          ),
        ),
        stitchEngineProvider.overrideWithValue(
          const UnavailableStitchEngineGateway('test'),
        ),
        appIndexRepositoryProvider.overrideWithValue(
          AppIndexRepository.disabled(),
        ),
      ],
      child: MaterialApp(
        theme: theme,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: const HomeShell(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

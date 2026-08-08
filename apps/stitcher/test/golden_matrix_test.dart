import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/home_shell.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

/// Golden captures of the product surfaces at the three form factors. The
/// default test font (Ahem-like block glyphs) keeps renders deterministic
/// across platforms, but glyph rasterization still differs on non-Linux
/// hosts, so goldens are asserted on the Linux CI runner only.
void main() {
  if (Platform.operatingSystem != 'linux') {
    return;
  }
  for (final (label, width) in [
    ('phone', 390.0),
    ('tablet', 800.0),
    ('desktop', 1280.0),
  ]) {
    testWidgets('home shell golden at $label width', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 800));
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
          child: const MaterialApp(
            localizationsDelegates: [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            home: HomeShell(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(HomeShell),
        matchesGoldenFile('goldens/home_shell_$label.png'),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
    });
  }
}

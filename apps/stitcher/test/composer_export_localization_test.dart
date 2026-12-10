import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/composer/composer_screen.dart';
import 'package:stitcher/features/export/export_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher/l10n/app_localizations_es.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  testWidgets('composer plural text follows a live locale switch', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    final locale = ValueNotifier(const Locale('en'));
    addTearDown(locale.dispose);

    await _pumpWithLocale(
      tester,
      locale: locale,
      child: const ComposerScreen(
        draftSources: [
          PlatformAsset(
            id: 'one',
            displayName: 'one.png',
            localPath: '/tmp/one.png',
            originalReference: '/tmp/one.png',
            sourcePlatform: StitchPlatform.linux,
            mimeType: 'image/png',
          ),
          PlatformAsset(
            id: 'two',
            displayName: 'two.png',
            localPath: '/tmp/two.png',
            originalReference: '/tmp/two.png',
            sourcePlatform: StitchPlatform.linux,
            mimeType: 'image/png',
          ),
        ],
      ),
    );

    expect(find.text('2 sources'), findsOneWidget);
    expect(find.text('File'), findsOneWidget);

    locale.value = const Locale('es');
    await tester.pumpAndSettle();

    expect(find.text('2 fuentes'), findsOneWidget);
    expect(find.text('Archivo'), findsOneWidget);
    expect(find.text('Disposición'), findsOneWidget);
    expect(find.text('2 sources'), findsNothing);
  });

  testWidgets('export workflow follows a live locale switch', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    final locale = ValueNotifier(const Locale('en'));
    addTearDown(locale.dispose);

    await _pumpWithLocale(tester, locale: locale, child: const ExportScreen());

    expect(find.text('Create a project before exporting'), findsOneWidget);

    locale.value = const Locale('es');
    await tester.pumpAndSettle();

    expect(find.text('Crea un proyecto antes de exportar'), findsOneWidget);
    expect(find.text('Formato'), findsOneWidget);
    expect(find.text('Dimensiones originales'), findsOneWidget);
    expect(find.text('Create a project before exporting'), findsNothing);
  });

  test('Spanish plural and parameterized messages preserve their values', () {
    final strings = AppLocalizationsEs();

    expect(strings.composerSourcesCount(0), 'Ninguna fuente');
    expect(strings.composerSourcesCount(1), '1 fuente');
    expect(strings.composerSourcesCount(3), '3 fuentes');
    expect(strings.composerCanvasDimensions(12, 34), 'Lienzo: 12 × 34 px');
  });
}

Future<void> _pumpWithLocale(
  WidgetTester tester, {
  required ValueNotifier<Locale> locale,
  required Widget child,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        stitchEngineProvider.overrideWithValue(
          const UnavailableStitchEngineGateway(),
        ),
        platformServicesProvider.overrideWithValue(
          PlatformServiceBundle.unsupported('Test'),
        ),
      ],
      child: ValueListenableBuilder<Locale>(
        valueListenable: locale,
        builder: (context, value, _) => MaterialApp(
          locale: value,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: child,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

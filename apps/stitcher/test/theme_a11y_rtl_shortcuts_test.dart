import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/home_shell.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/design/theme.dart';
import 'package:stitcher/design/tokens.dart';
import 'package:stitcher/features/annotation_editor/annotation_editor_screen.dart';
import 'package:stitcher/features/automatic_discovery/discovery_screen.dart';
import 'package:stitcher/features/composer/composer_screen.dart';
import 'package:stitcher/features/export/export_screen.dart';
import 'package:stitcher/features/onboarding/onboarding_screen.dart';
import 'package:stitcher/features/seam_editor/seam_editor_screen.dart';
import 'package:stitcher/features/settings/settings_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher/l10n/app_localizations_en.dart';
import 'package:stitcher/l10n/app_localizations_es.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  group('WCAG 2.2 AA theme contrast invariants', () {
    for (final (name, theme) in [
      ('AppTheme.light', AppTheme.light),
      ('AppTheme.dark', AppTheme.dark),
    ]) {
      test(
        '$name clears 4.5:1 text contrast and 3.0:1 control boundary contrast',
        () {
          final colors = theme.colorScheme;
          final semantic = theme.extension<StitcherSemanticColors>();
          expect(
            semantic,
            isNotNull,
            reason: '$name must attach StitcherSemanticColors',
          );

          final textPairs = <(String, Color, Color)>[
            ('onSurface / surface', colors.onSurface, colors.surface),
            (
              'onSurface / scaffoldBackgroundColor',
              colors.onSurface,
              theme.scaffoldBackgroundColor,
            ),
            (
              'onSurface / surfaceContainerLowest',
              colors.onSurface,
              colors.surfaceContainerLowest,
            ),
            (
              'onSurface / surfaceContainerLow',
              colors.onSurface,
              colors.surfaceContainerLow,
            ),
            (
              'onSurface / surfaceContainer',
              colors.onSurface,
              colors.surfaceContainer,
            ),
            (
              'onSurface / surfaceContainerHigh',
              colors.onSurface,
              colors.surfaceContainerHigh,
            ),
            (
              'onSurface / surfaceContainerHighest',
              colors.onSurface,
              colors.surfaceContainerHighest,
            ),
            (
              'onSurfaceVariant / surface',
              colors.onSurfaceVariant,
              colors.surface,
            ),
            (
              'onSurfaceVariant / scaffoldBackgroundColor',
              colors.onSurfaceVariant,
              theme.scaffoldBackgroundColor,
            ),
            (
              'onSurfaceVariant / surfaceContainer',
              colors.onSurfaceVariant,
              colors.surfaceContainer,
            ),
            ('onPrimary / primary', colors.onPrimary, colors.primary),
            (
              'onPrimaryContainer / primaryContainer',
              colors.onPrimaryContainer,
              colors.primaryContainer,
            ),
            ('onSecondary / secondary', colors.onSecondary, colors.secondary),
            (
              'onSecondaryContainer / secondaryContainer',
              colors.onSecondaryContainer,
              colors.secondaryContainer,
            ),
            ('onTertiary / tertiary', colors.onTertiary, colors.tertiary),
            (
              'onTertiaryContainer / tertiaryContainer',
              colors.onTertiaryContainer,
              colors.tertiaryContainer,
            ),
            ('onError / error', colors.onError, colors.error),
            (
              'onErrorContainer / errorContainer',
              colors.onErrorContainer,
              colors.errorContainer,
            ),
            ('primary / surface', colors.primary, colors.surface),
            ('accepted / surface', semantic!.accepted, colors.surface),
            (
              'onAcceptedContainer / acceptedContainer',
              semantic.onAcceptedContainer,
              semantic.acceptedContainer,
            ),
            ('review / surface', semantic.review, colors.surface),
            (
              'onReviewContainer / reviewContainer',
              semantic.onReviewContainer,
              semantic.reviewContainer,
            ),
            ('rejected / surface', semantic.rejected, colors.surface),
            (
              'onRejectedContainer / rejectedContainer',
              semantic.onRejectedContainer,
              semantic.rejectedContainer,
            ),
          ];

          for (final (label, fg, bg) in textPairs) {
            final ratio = _contrastRatio(fg, bg);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  '$name $label contrast ratio was ${ratio.toStringAsFixed(2)}:1 (< 4.5:1)',
            );
          }

          final boundaryPairs = <(String, Color, Color)>[
            ('outline / surface', colors.outline, colors.surface),
            (
              'outline / surfaceContainer',
              colors.outline,
              colors.surfaceContainer,
            ),
            ('controlBorder / surface', semantic.controlBorder, colors.surface),
          ];
          for (final (label, fg, bg) in boundaryPairs) {
            final ratio = _contrastRatio(fg, bg);
            expect(
              ratio,
              greaterThanOrEqualTo(3.0),
              reason:
                  '$name $label boundary ratio was ${ratio.toStringAsFixed(2)}:1 (< 3.0:1)',
            );
          }
        },
      );
    }
  });

  group('Reduced motion', () {
    testWidgets('StitcherMotion.duration returns Duration.zero when disabled', (
      tester,
    ) async {
      late Duration reducedDuration;
      late Duration standardDuration;

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) {
              reducedDuration = StitcherMotion.duration(
                context,
                StitcherMotion.medium,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(reducedDuration, Duration.zero);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: false),
          child: Builder(
            builder: (context) {
              standardDuration = StitcherMotion.duration(
                context,
                StitcherMotion.medium,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(standardDuration, StitcherMotion.medium);
    });

    testWidgets('OnboardingScreen jumps immediately under reduced motion', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appIndexRepositoryProvider.overrideWithValue(
              AppIndexRepository.disabled(),
            ),
          ],
          child: const MaterialApp(
            localizationsDelegates: _delegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: _reducedMotionBuilder,
            home: OnboardingScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('onboarding-dot-2')));
      await tester.pump();
      expect(find.text('Edit & Export'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Localization plurals', () {
    test('discoverySkippedTitle formats singular and plural in EN and ES', () {
      final en = AppLocalizationsEn();
      expect(en.discoverySkippedTitle(1), '1 screenshot could not be read');
      expect(en.discoverySkippedTitle(3), '3 screenshots could not be read');

      final es = AppLocalizationsEs();
      expect(es.discoverySkippedTitle(1), 'No se pudo leer 1 captura');
      expect(es.discoverySkippedTitle(3), 'No se pudieron leer 3 capturas');
    });
  });

  group('RTL layout and directional invariants', () {
    testWidgets(
      'HomeShell renders cleanly under RTL at phone and desktop widths',
      (tester) async {
        addTearDown(tester.view.reset);
        for (final size in const [Size(390, 844), Size(1280, 800)]) {
          _setLogicalSize(tester, size);
          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey('rtl-home-$size'),
              overrides: [
                stitchEngineProvider.overrideWithValue(
                  const UnavailableStitchEngineGateway('test'),
                ),
                platformServicesProvider.overrideWithValue(
                  PlatformServiceBundle.unsupported('Test'),
                ),
                appIndexRepositoryProvider.overrideWithValue(
                  AppIndexRepository.disabled(),
                ),
              ],
              child: const MaterialApp(
                localizationsDelegates: _delegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: _rtlBuilder,
                home: HomeShell(),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(HomeShell), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'ComposerScreen renders cleanly under RTL at phone and desktop widths',
      (tester) async {
        addTearDown(tester.view.reset);
        final gateway = _ReadyUiGateway();
        for (final size in const [Size(390, 844), Size(1280, 800)]) {
          _setLogicalSize(tester, size);
          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey('rtl-composer-$size'),
              overrides: [
                stitchEngineProvider.overrideWithValue(gateway),
                platformServicesProvider.overrideWithValue(
                  PlatformServiceBundle.unsupported('Test'),
                ),
              ],
              child: MaterialApp(
                localizationsDelegates: _delegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: _rtlBuilder,
                home: ComposerScreen(
                  project: _project,
                  descriptor: _descriptor,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('composer-toolbar-seams')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('composer-zoom-reset')), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'SeamEditorScreen preserves physical LTR nudge pad orientation inside RTL',
      (tester) async {
        addTearDown(tester.view.reset);
        _setLogicalSize(tester, const Size(1200, 800));
        final gateway = _ReadyUiGateway();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              stitchEngineProvider.overrideWithValue(gateway),
              platformServicesProvider.overrideWithValue(
                PlatformServiceBundle.unsupported('Test'),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: _delegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: _rtlBuilder,
              home: SeamEditorScreen(
                project: _project,
                descriptor: _descriptor,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final controls = find.descendant(
          of: find.byKey(const Key('seam-controls-scroll')),
          matching: find.byType(Scrollable),
        );
        final nudgePad = find.byKey(const Key('seam-nudge-pad'));
        await tester.scrollUntilVisible(nudgePad, 160, scrollable: controls);
        await tester.ensureVisible(nudgePad);
        await tester.pumpAndSettle();

        final leftButton = find.byKey(const Key('seam-nudge:-1:0:10'));
        final rightButton = find.byKey(const Key('seam-nudge:1:0:10'));
        expect(leftButton, findsOneWidget);
        expect(rightButton, findsOneWidget);
        expect(
          Directionality.of(tester.element(rightButton)),
          TextDirection.ltr,
          reason:
              'physical pixel nudging must stay LTR even when the app is RTL',
        );
        expect(
          tester.getCenter(leftButton).dx,
          lessThan(tester.getCenter(rightButton).dx),
          reason: 'left (-X) nudge must stay physically left of right (+X)',
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('HomeShell shortcuts and compact auto-select', () {
    testWidgets('Ctrl+, switches HomeShell directly to Settings', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      _setLogicalSize(tester, const Size(1280, 800));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            stitchEngineProvider.overrideWithValue(
              const UnavailableStitchEngineGateway('test'),
            ),
            platformServicesProvider.overrideWithValue(
              PlatformServiceBundle.unsupported('Test'),
            ),
            appIndexRepositoryProvider.overrideWithValue(
              AppIndexRepository.disabled(),
            ),
          ],
          child: const MaterialApp(
            localizationsDelegates: _delegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: HomeShell(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsNothing);

      await _sendCtrl(tester, LogicalKeyboardKey.comma);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
    });

    testWidgets(
      'compact auto-select opens Recent only for confident groups and yields to user tab choice',
      (tester) async {
        addTearDown(tester.view.reset);
        _setLogicalSize(tester, const Size(390, 844));

        // 1. Confident discovery (>= 0.5) auto-switches compact shell to Recent.
        await _pumpHomeWithDiscovery(tester, confidence: 0.91);
        expect(find.byKey(const ValueKey('Recent')), findsOneWidget);
        expect(find.byType(DiscoveryScreen), findsOneWidget);

        // User explicitly taps Projects -> stays on Projects.
        await tester.tap(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text('Projects'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('Projects')), findsOneWidget);

        // 2. Low-confidence discovery (< 0.5) stays on Projects.
        await _pumpHomeWithDiscovery(
          tester,
          confidence: 0.3,
          scopeKey: const ValueKey('low-confidence'),
        );
        expect(find.byKey(const ValueKey('Projects')), findsOneWidget);

        // 3. Expanded desktop width (>= 1024) never auto-checks or switches.
        _setLogicalSize(tester, const Size(1280, 800));
        final discoveryService = _CountingDiscoveryService();
        await _pumpHomeWithDiscovery(
          tester,
          confidence: 0.95,
          discoveryService: discoveryService,
          scopeKey: const ValueKey('desktop-no-auto'),
        );
        expect(find.byKey(const ValueKey('Projects')), findsOneWidget);
        expect(discoveryService.callCount, 0);
      },
    );
  });

  group('ComposerScreen keyboard shortcuts', () {
    testWidgets(
      'Ctrl+1/2/3/E/Shift+S/W and zoom shortcuts drive all composer actions',
      (tester) async {
        addTearDown(tester.view.reset);
        _setLogicalSize(tester, const Size(1280, 800));
        final gateway = _ReadyUiGateway();

        late BuildContext rootContext;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              stitchEngineProvider.overrideWithValue(gateway),
              platformServicesProvider.overrideWithValue(
                PlatformServiceBundle.unsupported('Test'),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: _delegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Builder(
                builder: (context) {
                  rootContext = context;
                  return const Scaffold(body: Text('Root host'));
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final container = ProviderScope.containerOf(rootContext);
        container.read(currentProjectProvider.notifier).state = _project;
        final navigator = Navigator.of(rootContext);
        final pushed = navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) =>
                ComposerScreen(project: _project, descriptor: _descriptor),
          ),
        );
        await tester.pumpAndSettle();

        // Zoom in (Ctrl+=), zoom out (Ctrl+-), reset (Ctrl+0).
        expect(find.text('100%'), findsOneWidget);
        await _sendCtrl(tester, LogicalKeyboardKey.equal);
        expect(find.text('125%'), findsOneWidget);
        await _sendCtrl(tester, LogicalKeyboardKey.equal);
        expect(find.text('156%'), findsOneWidget);
        await _sendCtrl(tester, LogicalKeyboardKey.minus);
        expect(find.text('125%'), findsOneWidget);
        await _sendCtrl(tester, LogicalKeyboardKey.digit0);
        expect(find.text('100%'), findsOneWidget);

        // Ctrl+1 -> SeamEditorScreen
        await _sendCtrl(tester, LogicalKeyboardKey.digit1);
        await tester.pumpAndSettle();
        expect(find.byType(SeamEditorScreen), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Ctrl+2 -> AnnotationEditorScreen
        await _sendCtrl(tester, LogicalKeyboardKey.digit2);
        await tester.pumpAndSettle();
        expect(find.byType(AnnotationEditorScreen), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Ctrl+3 -> Crop dialog
        await _sendCtrl(tester, LogicalKeyboardKey.digit3);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('crop-apply')), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('crop-apply')), findsNothing);

        // Ctrl+E -> ExportScreen
        await _sendCtrl(tester, LogicalKeyboardKey.keyE);
        await tester.pumpAndSettle();
        expect(find.byType(ExportScreen), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Ctrl+Shift+S -> Save As (ExportScreen)
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byType(ExportScreen), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Ctrl+W -> closes ComposerScreen and clears currentProjectProvider
        await _sendCtrl(tester, LogicalKeyboardKey.keyW);
        await tester.pumpAndSettle();
        await pushed;
        expect(find.byType(ComposerScreen), findsNothing);
        expect(container.read(currentProjectProvider), isNull);
      },
    );
  });

  group('SettingsScreen ThemeMode persistence', () {
    testWidgets(
      'theme selector updates themeModeProvider and persists scalar themeMode setting',
      (tester) async {
        final repository = _MemorySettingsRepository();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appIndexRepositoryProvider.overrideWithValue(repository),
              platformServicesProvider.overrideWithValue(
                PlatformServiceBundle.unsupported('Test'),
              ),
            ],
            child: const MaterialApp(
              localizationsDelegates: _delegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SettingsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final container = ProviderScope.containerOf(
          tester.element(find.byType(SettingsScreen)),
        );
        expect(
          container.read(themePreferenceProvider),
          AppThemePreference.system,
        );
        expect(container.read(themeModeProvider), ThemeMode.system);

        final selector = find.byKey(const Key('settings-theme-selector'));
        await tester.tap(
          find.descendant(of: selector, matching: find.text('Dark')),
        );
        await tester.pumpAndSettle();
        expect(
          container.read(themePreferenceProvider),
          AppThemePreference.dark,
        );
        expect(container.read(themeModeProvider), ThemeMode.dark);
        expect(await repository.readSetting('themeMode'), 'dark');

        await tester.tap(
          find.descendant(of: selector, matching: find.text('Light')),
        );
        await tester.pumpAndSettle();
        expect(
          container.read(themePreferenceProvider),
          AppThemePreference.light,
        );
        expect(container.read(themeModeProvider), ThemeMode.light);
        expect(await repository.readSetting('themeMode'), 'light');

        // Fresh ProviderScope restores previously persisted 'dark' setting.
        final restoredRepo = _MemorySettingsRepository({'themeMode': 'dark'});
        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('restored-theme'),
            overrides: [
              appIndexRepositoryProvider.overrideWithValue(restoredRepo),
              platformServicesProvider.overrideWithValue(
                PlatformServiceBundle.unsupported('Test'),
              ),
            ],
            child: const MaterialApp(
              localizationsDelegates: _delegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SettingsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final restoredContainer = ProviderScope.containerOf(
          tester.element(find.byType(SettingsScreen)),
        );
        expect(restoredContainer.read(themeModeProvider), ThemeMode.dark);
      },
    );
  });
}

const _delegates = [
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

void _setLogicalSize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
}

Widget _rtlBuilder(BuildContext context, Widget? child) =>
    Directionality(textDirection: TextDirection.rtl, child: child!);

Widget _reducedMotionBuilder(BuildContext context, Widget? child) => MediaQuery(
  data: MediaQuery.of(context).copyWith(disableAnimations: true),
  child: child!,
);

double _channelLuminance(double channel) {
  return channel <= 0.04045
      ? channel / 12.92
      : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
}

double _relativeLuminance(Color color) {
  return 0.2126 * _channelLuminance(color.r) +
      0.7152 * _channelLuminance(color.g) +
      0.0722 * _channelLuminance(color.b);
}

double _contrastRatio(Color foreground, Color background) {
  final l1 = _relativeLuminance(foreground);
  final l2 = _relativeLuminance(background);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

Future<void> _sendCtrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

Future<void> _pumpHomeWithDiscovery(
  WidgetTester tester, {
  required double confidence,
  _CountingDiscoveryService? discoveryService,
  Key? scopeKey,
}) async {
  final service = discoveryService ?? _CountingDiscoveryService();
  final services = PlatformServiceBundle(
    platform: StitchPlatform.linux,
    platformLabel: 'Test Linux',
    capabilities: const {PlatformCapability.canDiscoverScreenshots},
    mediaDiscoveryService: service,
  );
  await tester.pumpWidget(
    ProviderScope(
      key: scopeKey,
      overrides: [
        platformServicesProvider.overrideWithValue(services),
        stitchEngineProvider.overrideWithValue(
          _AutoSelectGateway(confidence: confidence),
        ),
        appIndexRepositoryProvider.overrideWithValue(
          AppIndexRepository.disabled(),
        ),
      ],
      child: const MaterialApp(
        localizationsDelegates: _delegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeShell(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final _project = ProjectSummary(
  id: 'shortcut-project',
  displayName: 'Shortcut test',
  projectPath: '/projects/shortcut-project',
  lastOpenedAtUtc: DateTime.utc(2026, 7, 21),
  sourceCount: 2,
);

const _descriptor = ProjectDescriptor(
  projectId: 'shortcut-project',
  projectPath: '/projects/shortcut-project',
  sourceCount: 2,
  stitchCount: 1,
  annotationCount: 0,
  documentWidth: 500,
  documentHeight: 900,
  canvasWidth: 500,
  canvasHeight: 900,
  schemaVersion: '5',
  engineVersion: 'test',
  compositionMode: CompositionMode.smartVertical,
  floatingControlMode: FloatingControlMode.removeRepeated,
  sources: [
    ProjectSourceDescriptor(
      sourceId: 'source-a',
      thumbnailPath: '',
      width: 500,
      height: 500,
      sourcePlatform: 'linux',
    ),
    ProjectSourceDescriptor(
      sourceId: 'source-b',
      thumbnailPath: '',
      width: 500,
      height: 500,
      sourcePlatform: 'linux',
    ),
  ],
  joins: [
    JoinDescriptor(
      joinId: 'join-a',
      aboveSourceId: 'source-a',
      belowSourceId: 'source-b',
      status: JoinStatus.accepted,
      enabled: true,
      confidence: 0.94,
      offsetX: 0,
      offsetY: 300,
      manualOffsetX: 0,
      manualOffsetY: 0,
      floatingMasks: [],
    ),
  ],
);

class _ReadyUiGateway extends UnavailableStitchEngineGateway {
  _ReadyUiGateway() : super('test');

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Ready';

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async => _descriptor;

  @override
  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) => Future<String>.error(StateError('No fixture preview'));

  @override
  Future<SeamPreviewDescriptor> requestSelectedSeamPreview(
    String projectId,
    String seamId,
  ) async => const SeamPreviewDescriptor(
    path: '/tmp/seam.png',
    cacheIdentity: 'seam-1',
    cachePath: '/tmp/seam.png',
    width: 200,
    height: 80,
    viewport: PreviewViewport(x: 0, y: 0, width: 200, height: 80),
    overlap: PreviewViewport(x: 0, y: 0, width: 200, height: 80),
    seamPath: [(0, 40), (199, 40)],
    floatingMasks: [],
  );
}

class _CountingDiscoveryService implements MediaDiscoveryService {
  int callCount = 0;

  @override
  Future<ScreenshotDiscoveryResult> discoverRecentScreenshots({
    int limit = 20,
    List<String> additionalFolders = const [],
  }) async {
    callCount += 1;
    return const ScreenshotDiscoveryResult(
      assets: [
        PlatformAsset(
          id: 'shot-1',
          displayName: 'shot-1.png',
          localPath: '/missing/shot-1.png',
          originalReference: '/missing/shot-1.png',
          sourcePlatform: StitchPlatform.linux,
        ),
        PlatformAsset(
          id: 'shot-2',
          displayName: 'shot-2.png',
          localPath: '/missing/shot-2.png',
          originalReference: '/missing/shot-2.png',
          sourcePlatform: StitchPlatform.linux,
        ),
      ],
    );
  }
}

class _AutoSelectGateway extends UnavailableStitchEngineGateway {
  final double confidence;

  const _AutoSelectGateway({required this.confidence});

  @override
  Stream<GroupingOperationUpdate> groupAssets(
    List<ProjectSourceDraft> assets,
  ) async* {
    yield GroupingOperationUpdate(
      status: const OperationStatus(
        operationId: 'group-auto',
        phase: OperationPhase.succeeded,
        progress: 1,
      ),
      result: ScreenshotGroupingResult(
        groups: [
          ScreenshotGroup(
            sourceIds: const ['shot-1', 'shot-2'],
            confidence: confidence,
          ),
        ],
        ungroupedSourceIds: const [],
      ),
    );
  }
}

class _MemorySettingsRepository extends AppIndexRepository {
  final Map<String, Object?> _settings;

  _MemorySettingsRepository([Map<String, Object?> initial = const {}])
    : _settings = Map<String, Object?>.of(initial),
      super.disabled();

  @override
  Future<Object?> readSetting(String key) async => _settings[key];

  @override
  Future<Map<String, Object?>> readSettings(Iterable<String> keys) async => {
    for (final key in keys) key: _settings[key],
  };

  @override
  Future<void> writeSetting(String key, Object? value) async {
    if (value == null) {
      _settings.remove(key);
    } else {
      _settings[key] = value;
    }
  }
}

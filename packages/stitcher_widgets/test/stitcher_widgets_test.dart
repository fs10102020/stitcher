import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

void main() {
  group('StitcherBreakpoints', () {
    test('compact ends at 599 and expands at 600', () {
      expect(599 < StitcherBreakpoints.compact, isTrue);
      expect(600 >= StitcherBreakpoints.compact, isTrue);
    });

    test('expanded band starts at 1024', () {
      expect(1023 < StitcherBreakpoints.expanded, isTrue);
      expect(1024 >= StitcherBreakpoints.expanded, isTrue);
    });

    test('content is capped at the desktop maximum', () {
      expect(StitcherBreakpoints.maxContentWidth, 1200);
    });
  });

  group('ConstrainedContent', () {
    testWidgets('caps the child width at the configured maximum', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ConstrainedContent(
              maxWidth: 400,
              padding: EdgeInsets.zero,
              child: SizedBox(width: 800, height: 10),
            ),
          ),
        ),
      );
      final box = tester.renderObject<RenderBox>(find.byType(SizedBox));
      expect(box.size.width, 400);
    });
  });

  group('StatusBanner', () {
    testWidgets(
      'exposes a live region by default without duplicating ancestor labels',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: StatusBanner(
                  title: 'Analysis complete',
                  message: 'Ready to stitch',
                  icon: Icons.check,
                ),
              ),
            ),
          );

          final bannerSemantics = tester.widget<Semantics>(
            find
                .descendant(
                  of: find.byType(StatusBanner),
                  matching: find.byType(Semantics),
                )
                .first,
          );
          expect(bannerSemantics.container, isTrue);
          expect(bannerSemantics.properties.liveRegion, isTrue);
          expect(
            bannerSemantics.properties.label,
            isNull,
            reason:
                'ancestor Semantics must not duplicate child text into a double announcement',
          );

          final liveNode = tester.getSemantics(find.byType(StatusBanner));
          expect(liveNode.flagsCollection.isLiveRegion, isTrue);
          expect(find.text('Analysis complete'), findsOneWidget);
          expect(find.text('Ready to stitch'), findsOneWidget);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets('static banners opt out of liveRegion announcements', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: StatusBanner(
                title: 'Session only',
                message: 'Preferences reset on close',
                liveRegion: false,
              ),
            ),
          ),
        );

        final node = tester.getSemantics(find.byType(StatusBanner));
        expect(node.flagsCollection.isLiveRegion, isFalse);
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
      'error and non-error banners apply distinct color scheme palettes and action',
      (tester) async {
        final theme = ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F5E78)),
        );
        var tapped = false;

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Column(
                children: [
                  StatusBanner(
                    key: const Key('error-banner'),
                    title: 'Problem',
                    message: 'Details',
                    icon: Icons.error_outline,
                    isError: true,
                    action: TextButton(
                      onPressed: () => tapped = true,
                      child: const Text('Retry'),
                    ),
                  ),
                  const StatusBanner(
                    key: Key('info-banner'),
                    title: 'Notice',
                    message: 'All good',
                    icon: Icons.info_outline,
                  ),
                ],
              ),
            ),
          ),
        );

        final errorMaterial = tester.widget<Material>(
          find
              .descendant(
                of: find.byKey(const Key('error-banner')),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(errorMaterial.color, theme.colorScheme.errorContainer);
        final errorShape = errorMaterial.shape as RoundedRectangleBorder;
        expect(
          errorShape.side.color,
          theme.colorScheme.error.withValues(alpha: 0.55),
        );

        final errorTitle = tester.widget<Text>(find.text('Problem'));
        final errorMessage = tester.widget<Text>(find.text('Details'));
        expect(errorTitle.style?.color, theme.colorScheme.onErrorContainer);
        expect(errorMessage.style?.color, theme.colorScheme.onErrorContainer);

        final infoMaterial = tester.widget<Material>(
          find
              .descendant(
                of: find.byKey(const Key('info-banner')),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(infoMaterial.color, theme.colorScheme.secondaryContainer);
        final infoShape = infoMaterial.shape as RoundedRectangleBorder;
        expect(
          infoShape.side.color,
          theme.colorScheme.outline.withValues(alpha: 0.55),
        );
        final infoTitle = tester.widget<Text>(find.text('Notice'));
        expect(infoTitle.style?.color, theme.colorScheme.onSecondaryContainer);

        await tester.tap(find.text('Retry'));
        expect(tapped, isTrue);
      },
    );
  });

  group('PreviewMessage', () {
    testWidgets(
      'defaults liveRegion to loading state and avoids duplicate ancestor labels',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: Column(
                  children: [
                    PreviewMessage(
                      key: Key('loading-preview'),
                      title: 'Loading',
                      message: 'Rendering preview',
                      loading: true,
                    ),
                    PreviewMessage(
                      key: Key('static-preview'),
                      title: 'Unavailable',
                      message: 'Create a project first',
                    ),
                    PreviewMessage(
                      key: Key('explicit-live-preview'),
                      title: 'Failed',
                      message: 'Could not decode',
                      liveRegion: true,
                    ),
                  ],
                ),
              ),
            ),
          );

          expect(
            tester
                .getSemantics(find.byKey(const Key('loading-preview')))
                .flagsCollection
                .isLiveRegion,
            isTrue,
          );
          expect(
            tester
                .getSemantics(find.byKey(const Key('static-preview')))
                .flagsCollection
                .isLiveRegion,
            isFalse,
          );
          expect(
            tester
                .getSemantics(find.byKey(const Key('explicit-live-preview')))
                .flagsCollection
                .isLiveRegion,
            isTrue,
          );
          expect(find.byType(CircularProgressIndicator), findsOneWidget);

          final rootSemantics = tester.widget<Semantics>(
            find
                .descendant(
                  of: find.byKey(const Key('static-preview')),
                  matching: find.byType(Semantics),
                )
                .first,
          );
          expect(rootSemantics.properties.label, isNull);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets('withRefresh and withRetry wire action callbacks', (
      tester,
    ) async {
      var refreshCalls = 0;
      var retryCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                PreviewMessage.withRefresh(
                  title: 'Preview failed',
                  message: 'Try refreshing',
                  refreshLabel: 'Refresh preview',
                  onRefresh: () => refreshCalls += 1,
                ),
                PreviewMessage.withRetry(
                  message: 'File missing',
                  retryLabel: 'Retry',
                  onRetry: () => retryCalls += 1,
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.text('Refresh preview'));
      await tester.tap(find.text('Retry'));
      expect(refreshCalls, 1);
      expect(retryCalls, 1);
    });
  });

  group('SectionHeading', () {
    testWidgets('marks its title as a semantic heading landmark', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: SectionHeading(title: 'Appearance')),
          ),
        );

        final node = tester.getSemantics(find.byType(SectionHeading));
        expect(node.flagsCollection.isHeader, isTrue);
        expect(find.text('Appearance'), findsOneWidget);
      } finally {
        handle.dispose();
      }
    });
  });

  group('StitcherMark', () {
    testWidgets('excludes decorative marks and labels semantic marks', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  StitcherMark(key: Key('decorative-mark'), size: 32),
                  StitcherMark(
                    key: Key('labeled-mark'),
                    size: 48,
                    semanticLabel: 'Stitcher emblem',
                  ),
                ],
              ),
            ),
          ),
        );

        expect(
          find.descendant(
            of: find.byKey(const Key('decorative-mark')),
            matching: find.byType(ExcludeSemantics),
          ),
          findsOneWidget,
        );
        final labeledNode = tester.getSemantics(
          find.byKey(const Key('labeled-mark')),
        );
        expect(labeledNode.flagsCollection.isImage, isTrue);
        expect(labeledNode.label, 'Stitcher emblem');
      } finally {
        handle.dispose();
      }
    });
  });

  group('MockupThumbnailFrame', () {
    testWidgets('paints all four built-in presets and zero-frame fallback', (
      tester,
    ) async {
      const presets = [
        ('phone-portrait', 1170, 2430, 60.0, 120.0, 1050.0, 2190.0, 64.0),
        ('tablet-landscape', 2400, 1740, 110.0, 110.0, 2180.0, 1520.0, 40.0),
        ('browser-window', 1600, 1120, 48.0, 112.0, 1504.0, 960.0, 18.0),
        ('desktop-laptop', 2000, 1320, 220.0, 90.0, 1560.0, 980.0, 16.0),
        ('custom-fallback', 0, 0, 10.0, 10.0, 100.0, 100.0, 8.0),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Wrap(
              children: [
                for (final (id, fw, fh, left, top, sw, sh, radius) in presets)
                  SizedBox(
                    width: 160,
                    height: 120,
                    child: MockupThumbnailFrame(
                      presetId: id,
                      frameWidth: fw,
                      frameHeight: fh,
                      screenLeft: left,
                      screenTop: top,
                      screenWidth: sw,
                      screenHeight: sh,
                      cornerRadius: radius,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );

      expect(find.byType(MockupThumbnailFrame), findsNWidgets(presets.length));
      expect(tester.takeException(), isNull);
    });
  });

  group('EngineStatusLabel', () {
    test('routes availability enum values to localized callbacks', () {
      expect(
        EngineStatusLabel.localized(
          EngineAvailability.ready,
          () => 'Ready',
          () => 'Unavailable',
        ),
        'Ready',
      );
      expect(
        EngineStatusLabel.localized(
          EngineAvailability.unavailable,
          () => 'Ready',
          () => 'Unavailable',
        ),
        'Unavailable',
      );
    });
  });
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/application/home_shell.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/bridge/generated/operation.dart' as generated;
import 'package:stitcher/bridge/stitch_engine_gateway.dart';
import 'package:stitcher/features/automatic_discovery/discovery_screen.dart';
import 'package:stitcher/features/composer/composer_screen.dart';
import 'package:stitcher/features/manual_import/manual_import_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test('camelCase grouping JSON preserves explainable evidence', () {
    final result = ScreenshotGroupingResult.fromJson({
      'groups': [
        {
          'sourceIds': ['second', 'first'],
          'confidence': 0.91,
        },
      ],
      'ungroupedSourceIds': ['ambiguous'],
      'pairEvidence': [
        {
          'aboveSourceId': 'second',
          'belowSourceId': 'first',
          'timeScore': 0.8,
          'dimensionScore': 1.0,
          'screenshotPrior': 0.9,
          'colorSimilarity': 0.7,
          'edgeOverlapScore': 0.6,
          'visualScore': 0.75,
          'combinedScore': 0.82,
          'alignment': {
            'offsetX': 2,
            'offsetY': 110,
            'confidence': 0.88,
            'ambiguity': 0.04,
            'overlapHeight': 90,
            'status': 'reviewRecommended',
          },
          'decision': 'selected',
          'detail': null,
        },
      ],
      'rejectedAlternatives': <Object?>[],
    });

    expect(result.groups.single.sourceIds, const ['second', 'first']);
    expect(result.pairEvidence.single.decision, GroupingPairDecision.selected);
    expect(
      result.pairEvidence.single.alignment?.status,
      JoinStatus.reviewRecommended,
    );
  });

  testWidgets('shows Rust-ordered groups and keeps ambiguous assets separate', (
    tester,
  ) async {
    final gateway = _CompletedGroupingGateway(_groupingResult);
    await tester.pumpWidget(_discoveryApp(gateway));
    await tester.pumpAndSettle();

    final second = find.byKey(const ValueKey('discovery-group-0-asset-second'));
    final first = find.byKey(const ValueKey('discovery-group-0-asset-first'));
    expect(second, findsOneWidget);
    expect(first, findsOneWidget);
    expect(tester.getTopLeft(second).dx, lessThan(tester.getTopLeft(first).dx));
    expect(
      find.byKey(const ValueKey('discovery-ungrouped-asset-ambiguous')),
      findsOneWidget,
    );
    expect(gateway.receivedIds, const ['first', 'second', 'ambiguous']);

    await tester.tap(find.byKey(const ValueKey('discovery-review-selected')));
    await tester.pumpAndSettle();

    final composer = tester.widget<ComposerScreen>(find.byType(ComposerScreen));
    expect(composer.draftSources.map((asset) => asset.id), const [
      'second',
      'first',
    ]);
  });

  testWidgets('discovery tiles use Rust thumbnail paths instead of sources', (
    tester,
  ) async {
    final gateway = _ThumbnailGroupingGateway(_groupingResult);
    await tester.pumpWidget(_discoveryApp(gateway));
    await tester.pumpAndSettle();

    expect(gateway.requestedThumbnailPaths.toSet(), {
      '/missing/first.png',
      '/missing/second.png',
      '/missing/ambiguous.png',
    });
    expect(
      find.byKey(const ValueKey('discovery-thumbnail-/cache/first.png')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('discovery-thumbnail-/missing/first.png')),
      findsNothing,
    );
  });

  testWidgets(
    'compact launch presents a confident discovery result with actions',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            platformServicesProvider.overrideWithValue(_platformServices),
            stitchEngineProvider.overrideWithValue(
              _CompletedGroupingGateway(_groupingResult),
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

      expect(find.byKey(const ValueKey('Recent')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('discovery-create-selected')),
        findsOneWidget,
      );
      expect(find.byType(ComposerScreen), findsNothing);
    },
  );

  testWidgets('manual review receives only ungrouped screenshots', (
    tester,
  ) async {
    await tester.pumpWidget(
      _discoveryApp(_CompletedGroupingGateway(_groupingResult)),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const ValueKey('discovery-review-ungrouped')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('discovery-review-ungrouped')));
    await tester.pumpAndSettle();

    final manualImport = tester.widget<ManualImportScreen>(
      find.byType(ManualImportScreen),
    );
    expect(manualImport.initialAssets.map((asset) => asset.id), const [
      'ambiguous',
    ]);
  });

  testWidgets('create project receives only the selected Rust-ordered group', (
    tester,
  ) async {
    await tester.pumpWidget(
      _discoveryApp(_CompletedGroupingGateway(_groupingResult)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('discovery-create-selected')));
    await tester.pumpAndSettle();

    final manualImport = tester.widget<ManualImportScreen>(
      find.byType(ManualImportScreen),
    );
    expect(manualImport.initialAssets.map((asset) => asset.id), const [
      'second',
      'first',
    ]);
  });

  testWidgets(
    'grouping failures are surfaced instead of combining all assets',
    (tester) async {
      await tester.pumpWidget(_discoveryApp(const _FailedGroupingGateway()));
      await tester.pumpAndSettle();

      expect(
        find.text('Image processing reported: Visual grouping failed safely.'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('discovery-review-selected')),
        findsNothing,
      );
    },
  );

  testWidgets('discovery skipped banner renders singular and plural counts', (
    tester,
  ) async {
    for (final (skipped, expectedTitle) in [
      (
        const [
          DiscoverySkippedItem(
            reference: '/shots/bad.avif',
            displayName: 'bad.avif',
            code: 'unsupported_media_type',
            message: 'Unsupported image format.',
          ),
        ],
        '1 screenshot could not be read',
      ),
      (
        const [
          DiscoverySkippedItem(
            reference: '/shots/bad1.avif',
            displayName: 'bad1.avif',
            code: 'unsupported_media_type',
            message: 'Unsupported image format.',
          ),
          DiscoverySkippedItem(
            reference: '/shots/bad2.png',
            displayName: 'bad2.png',
            code: 'media_too_large',
            message: 'Image exceeds size cap.',
          ),
          DiscoverySkippedItem(
            reference: '/shots/bad3.png',
            displayName: 'bad3.png',
            code: 'unreadable',
            message: 'Image could not be decoded.',
          ),
        ],
        '3 screenshots could not be read',
      ),
    ]) {
      final services = PlatformServiceBundle(
        platform: StitchPlatform.linux,
        platformLabel: 'Test Linux',
        capabilities: const {PlatformCapability.canDiscoverScreenshots},
        mediaDiscoveryService: _SkippedDiscoveryService(skipped),
      );
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(expectedTitle),
          overrides: [
            platformServicesProvider.overrideWithValue(services),
            stitchEngineProvider.overrideWithValue(
              _CompletedGroupingGateway(_groupingResult),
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
            home: Scaffold(body: DiscoveryScreen(embedded: true)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(expectedTitle), findsOneWidget);
    }
  });

  test(
    'disposing active discovery cancels its Rust grouping operation',
    () async {
      final gateway = _CancellableGroupingGateway();
      final container = ProviderContainer(
        overrides: [
          platformServicesProvider.overrideWithValue(_platformServices),
          stitchEngineProvider.overrideWithValue(gateway),
        ],
      );
      final subscription = container.listen(
        recentScreenshotsProvider,
        (_, _) {},
        fireImmediately: true,
      );

      await gateway.started.future;
      subscription.close();
      container.dispose();
      await _waitFor(() => gateway.cancelledOperationId != null);
      expect(gateway.cancelledOperationId, 'grouping-operation');
      gateway.release.complete();
    },
  );

  test(
    'grouping cleanup awaits cancellation before forgetting the handle',
    () async {
      final calls = <String>[];
      final allowCancellation = Completer<void>();
      final cleanup = cleanupBridgeOperation(
        operationId: 'grouping-operation',
        observedTerminal: false,
        cancel: (operationId) async {
          calls.add('cancel-start');
          await allowCancellation.future;
          calls.add('cancel-finished');
        },
        forget: (operationId) async => calls.add('forget'),
      );

      await Future<void>.delayed(Duration.zero);
      expect(calls, const ['cancel-start']);
      allowCancellation.complete();
      await cleanup;
      expect(calls, const ['cancel-start', 'cancel-finished', 'forget']);

      const alreadyRemoved = generated.BridgeError(
        code: 'operationNotFound',
        message: 'operation not found',
        recoverable: true,
      );
      await cleanupBridgeOperation(
        operationId: 'grouping-operation',
        observedTerminal: false,
        cancel: (_) => Future<void>.error(alreadyRemoved),
        forget: (_) => Future<void>.error(alreadyRemoved),
      );
    },
  );

  test(
    'failed and cancelled consumer exits still forget operation entries',
    () async {
      for (final phase in [OperationPhase.failed, OperationPhase.cancelled]) {
        var cancelCount = 0;
        var forgetCount = 0;
        try {
          await for (final status in pollBridgeOperation(
            operationId: 'terminal-operation',
            queuedMessage: 'queued',
            pollInterval: Duration.zero,
            poll: () async => [
              OperationStatus(
                operationId: 'terminal-operation',
                phase: phase,
                progress: 1,
                message: phase.name,
              ),
            ],
            cancel: (_) async => cancelCount += 1,
            forget: (_) async => forgetCount += 1,
          )) {
            if (status.phase == phase) throw const _ConsumerExit();
          }
        } on _ConsumerExit {
          // Models feature consumers that throw immediately on failure or
          // cancellation instead of requesting another stream event.
        }

        expect(cancelCount, 0, reason: '$phase was already terminal');
        expect(
          forgetCount,
          1,
          reason: '$phase must release its registry entry',
        );
      }
    },
  );
}

class _ConsumerExit implements Exception {
  const _ConsumerExit();
}

Widget _discoveryApp(
  StitchEngineGateway gateway, {
  Size size = const Size(1280, 800),
}) {
  return ProviderScope(
    overrides: [
      platformServicesProvider.overrideWithValue(_platformServices),
      stitchEngineProvider.overrideWithValue(gateway),
    ],
    child: MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(size: size),
        child: child!,
      ),
      home: const Scaffold(body: DiscoveryScreen(embedded: true)),
    ),
  );
}

const _assets = [
  PlatformAsset(
    id: 'first',
    displayName: 'First.png',
    localPath: '/missing/first.png',
    originalReference: '/missing/first.png',
    sourcePlatform: StitchPlatform.linux,
    width: 100,
    height: 200,
    mimeType: 'image/png',
  ),
  PlatformAsset(
    id: 'second',
    displayName: 'Second.png',
    localPath: '/missing/second.png',
    originalReference: '/missing/second.png',
    sourcePlatform: StitchPlatform.linux,
    width: 100,
    height: 200,
    mimeType: 'image/png',
  ),
  PlatformAsset(
    id: 'ambiguous',
    displayName: 'Ambiguous.png',
    localPath: '/missing/ambiguous.png',
    originalReference: '/missing/ambiguous.png',
    sourcePlatform: StitchPlatform.linux,
    width: 100,
    height: 200,
    mimeType: 'image/png',
  ),
];

const _groupingResult = ScreenshotGroupingResult(
  groups: [
    ScreenshotGroup(sourceIds: ['second', 'first'], confidence: 0.91),
  ],
  ungroupedSourceIds: ['ambiguous'],
);

final _platformServices = PlatformServiceBundle(
  platform: StitchPlatform.linux,
  platformLabel: 'Test Linux',
  capabilities: const {PlatformCapability.canDiscoverScreenshots},
  mediaDiscoveryService: const _DiscoveryService(),
);

class _DiscoveryService implements MediaDiscoveryService {
  const _DiscoveryService();

  @override
  Future<ScreenshotDiscoveryResult> discoverRecentScreenshots({
    int limit = 20,
    List<String> additionalFolders = const [],
  }) async => const ScreenshotDiscoveryResult(assets: _assets);
}

class _SkippedDiscoveryService implements MediaDiscoveryService {
  final List<DiscoverySkippedItem> skipped;

  const _SkippedDiscoveryService(this.skipped);

  @override
  Future<ScreenshotDiscoveryResult> discoverRecentScreenshots({
    int limit = 20,
    List<String> additionalFolders = const [],
  }) async => ScreenshotDiscoveryResult(assets: const [], skipped: skipped);
}

class _CompletedGroupingGateway extends UnavailableStitchEngineGateway {
  final ScreenshotGroupingResult result;
  List<String> receivedIds = const [];

  _CompletedGroupingGateway(this.result);

  @override
  Stream<GroupingOperationUpdate> groupAssets(
    List<ProjectSourceDraft> assets,
  ) async* {
    receivedIds = [for (final asset in assets) asset.id];
    yield const GroupingOperationUpdate(
      status: OperationStatus(
        operationId: 'grouping-operation',
        phase: OperationPhase.queued,
        progress: 0,
      ),
    );
    yield GroupingOperationUpdate(
      status: const OperationStatus(
        operationId: 'grouping-operation',
        phase: OperationPhase.succeeded,
        progress: 1,
      ),
      result: result,
    );
  }
}

class _ThumbnailGroupingGateway extends _CompletedGroupingGateway {
  final List<String> requestedThumbnailPaths = [];

  _ThumbnailGroupingGateway(super.result);

  @override
  Future<String> requestDiscoveryThumbnail(
    String sourcePath, {
    int maxDimension = discoveryThumbnailMaxDimension,
  }) async {
    requestedThumbnailPaths.add(sourcePath);
    return '/cache/${sourcePath.split('/').last}';
  }
}

class _FailedGroupingGateway extends UnavailableStitchEngineGateway {
  const _FailedGroupingGateway();

  @override
  Stream<GroupingOperationUpdate> groupAssets(
    List<ProjectSourceDraft> assets,
  ) async* {
    yield const GroupingOperationUpdate(
      status: OperationStatus(
        operationId: 'grouping-operation',
        phase: OperationPhase.failed,
        progress: 1,
        message: 'Visual grouping failed safely.',
        failureCode: 'grouping_failed',
      ),
    );
  }
}

class _CancellableGroupingGateway extends UnavailableStitchEngineGateway {
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();
  String? cancelledOperationId;

  @override
  Stream<GroupingOperationUpdate> groupAssets(
    List<ProjectSourceDraft> assets,
  ) async* {
    yield const GroupingOperationUpdate(
      status: OperationStatus(
        operationId: 'grouping-operation',
        phase: OperationPhase.running,
        progress: 0.25,
      ),
    );
    started.complete();
    await release.future;
  }

  @override
  Future<void> cancelOperation(String operationId) async {
    cancelledOperationId = operationId;
  }
}

Future<void> _waitFor(bool Function() condition) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('Condition was not reached before the test timeout.');
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/providers.dart';
import '../../design/tokens.dart';
import '../../design/widgets/app_scaffold.dart';
import '../composer/composer_screen.dart';
import '../manual_import/manual_import_screen.dart';

class RecentScreenshotDiscovery {
  final List<PlatformAsset> assets;
  final ScreenshotGroupingResult grouping;
  final List<DiscoverySkippedItem> skipped;

  const RecentScreenshotDiscovery({
    required this.assets,
    required this.grouping,
    this.skipped = const [],
  });

  List<PlatformAsset> assetsFor(ScreenshotGroup group) {
    final assetsById = {for (final asset in assets) asset.id: asset};
    return List.unmodifiable([
      for (final sourceId in group.sourceIds) assetsById[sourceId]!,
    ]);
  }

  List<PlatformAsset> get ungroupedAssets {
    final assetsById = {for (final asset in assets) asset.id: asset};
    return List.unmodifiable([
      for (final sourceId in grouping.ungroupedSourceIds) assetsById[sourceId]!,
    ]);
  }
}

final recentScreenshotsProvider =
    FutureProvider.autoDispose<RecentScreenshotDiscovery>((ref) async {
      var disposed = false;
      String? activeOperationId;
      var terminal = false;
      StreamSubscription<GroupingOperationUpdate>? subscription;
      final engine = ref.watch(stitchEngineProvider);
      ref.onDispose(() {
        disposed = true;
        unawaited(subscription?.cancel());
        final operationId = activeOperationId;
        if (operationId != null && !terminal) {
          unawaited(
            engine.cancelOperation(operationId).catchError((Object _) {}),
          );
        }
      });

      // The revision changes both when the configured folders change and when
      // a watcher reports filesystem activity. Keeping it as a dependency
      // makes active discovery views refresh without feature-level listeners.
      ref.watch(watchedFoldersProvider.select((folders) => folders.revision));
      final watchedFolders = ref.read(watchedFoldersProvider.notifier);
      await watchedFolders.ready;
      if (disposed) {
        return const RecentScreenshotDiscovery(
          assets: [],
          grouping: ScreenshotGroupingResult.empty(),
        );
      }
      final services = ref.watch(platformServicesProvider);
      final discovery = services.mediaDiscoveryService;
      if (!services.supports(PlatformCapability.canDiscoverScreenshots) ||
          discovery == null) {
        throw const PlatformServiceException(
          code: 'discovery_unavailable',
          message:
              'Recent screenshot discovery is unavailable on this platform.',
        );
      }
      final result = await discovery.discoverRecentScreenshots(
        limit: 40,
        additionalFolders: ref.read(watchedFoldersProvider).watchedFolders,
      );
      if (disposed) {
        return const RecentScreenshotDiscovery(
          assets: [],
          grouping: ScreenshotGroupingResult.empty(),
        );
      }
      final assets = result.assets;
      if (assets.isEmpty) {
        return RecentScreenshotDiscovery(
          assets: const [],
          grouping: const ScreenshotGroupingResult.empty(),
          skipped: List.unmodifiable(result.skipped),
        );
      }

      final groupingCompleter = Completer<ScreenshotGroupingResult>();
      subscription = engine
          .groupAssets([
            for (final asset in assets)
              ProjectSourceDraft(
                id: asset.id,
                displayName: asset.displayName,
                localPath: asset.localPath,
                originalReference: asset.originalReference,
                capturedAtUtc: asset.capturedAtUtc,
                width: asset.width,
                height: asset.height,
                mimeType: asset.mimeType,
                sourcePlatform: asset.sourcePlatform.name,
              ),
          ])
          .listen(
            (update) {
              if (groupingCompleter.isCompleted || disposed) return;
              activeOperationId =
                  update.status.operationId ?? activeOperationId;
              switch (update.status.phase) {
                case OperationPhase.failed:
                  terminal = true;
                  groupingCompleter.completeError(
                    StitchEngineException(
                      code: update.status.failureCode ?? 'grouping_failed',
                      message: update.status.message.isEmpty
                          ? 'Recent screenshots could not be grouped.'
                          : update.status.message,
                      recoverable: true,
                    ),
                  );
                  unawaited(subscription?.cancel());
                  return;
                case OperationPhase.cancelled:
                  terminal = true;
                  groupingCompleter.completeError(
                    const StitchEngineException(
                      code: 'grouping_cancelled',
                      message: 'Screenshot grouping was cancelled.',
                      recoverable: true,
                    ),
                  );
                  unawaited(subscription?.cancel());
                  return;
                case OperationPhase.succeeded:
                  terminal = true;
                  final grouped = update.result;
                  if (grouped == null) {
                    groupingCompleter.completeError(
                      const StitchEngineException(
                        code: 'grouping_result_missing',
                        message: 'Recent screenshots could not be grouped.',
                        recoverable: true,
                      ),
                    );
                  } else {
                    groupingCompleter.complete(grouped);
                  }
                  unawaited(subscription?.cancel());
                  return;
                case OperationPhase.idle:
                case OperationPhase.queued:
                case OperationPhase.running:
                  break;
              }
            },
            onError: (Object error, StackTrace stack) {
              terminal = true;
              if (!groupingCompleter.isCompleted) {
                groupingCompleter.completeError(error, stack);
              }
            },
            onDone: () {
              terminal = true;
              if (!groupingCompleter.isCompleted) {
                groupingCompleter.completeError(
                  const StitchEngineException(
                    code: 'grouping_result_missing',
                    message: 'Recent screenshots could not be grouped.',
                    recoverable: true,
                  ),
                );
              }
            },
          );
      final grouping = await groupingCompleter.future;
      return RecentScreenshotDiscovery(
        assets: List.unmodifiable(assets),
        grouping: grouping,
        skipped: result.skipped,
      );
    });

class DiscoveryScreen extends ConsumerWidget {
  final bool embedded;

  const DiscoveryScreen({super.key, this.embedded = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = AppLocalizations.of(context);
    final result = ref.watch(recentScreenshotsProvider);
    final body = result.when(
      loading: () => const _LoadingDiscovery(),
      error: (error, _) => _DiscoveryError(
        key: const Key('discovery-error'),
        message:
            error is PlatformServiceException &&
                error.code == 'discovery_unavailable'
            ? strings.discoveryUnavailableTitle
            : error is PlatformServiceException
            ? _localizedDiscoveryPlatformError(strings, error)
            : error is StitchEngineException
            ? _localizedDiscoveryEngineError(strings, error)
            : error is EngineUnavailableException
            ? strings.discoveryEngineUnavailable
            : strings.discoveryLoadFailed,
        onRetry: () => ref.invalidate(recentScreenshotsProvider),
      ),
      data: (discovery) => _DiscoveryResults(
        discovery: discovery,
        onCreate: (assets) async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ManualImportScreen(initialAssets: assets),
            ),
          );
        },
        onReview: (assets) async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ComposerScreen(draftSources: assets),
            ),
          );
        },
        onRefresh: () async {
          await ref
              .refresh(recentScreenshotsProvider.future)
              .then<void>((_) {});
        },
      ),
    );

    if (embedded) return body;
    return AppScaffold(
      title: strings.recentScreenshotsTitle,
      actions: [
        IconButton(
          tooltip: strings.refreshRecentScreenshots,
          onPressed: () => ref.invalidate(recentScreenshotsProvider),
          icon: const Icon(Icons.refresh),
        ),
      ],
      body: body,
    );
  }
}

class _LoadingDiscovery extends StatelessWidget {
  const _LoadingDiscovery();

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Semantics(
      container: true,
      liveRegion: true,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(strings.discoveryScanningStatus),
          ],
        ),
      ),
    );
  }
}

class _DiscoveryError extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _DiscoveryError({
    super.key,
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ConstrainedContent(
      maxWidth: 680,
      child: Center(
        child: StatusBanner(
          title: strings.discoveryUnavailableTitle,
          message: message,
          icon: Icons.photo_library_outlined,
          isError: true,
          action: TextButton(
            onPressed: onRetry,
            child: Text(strings.discoveryRetry),
          ),
        ),
      ),
    );
  }
}

String _localizedDiscoveryPlatformError(
  AppLocalizations strings,
  PlatformServiceException error,
) => switch (error.code) {
  'media_permission_denied' ||
  'permission_denied' ||
  'permission_required' => strings.discoveryPermissionRequired,
  _ => strings.discoveryPlatformActionFailed,
};

String _localizedDiscoveryEngineError(
  AppLocalizations strings,
  StitchEngineException error,
) => switch (error.code) {
  'grouping_cancelled' ||
  'operationCancelled' => strings.discoveryGroupingCancelled,
  'grouping_result_missing' ||
  'grouping_result_invalid' => strings.discoveryGroupingIncomplete,
  _ => strings.discoveryEngineErrorWithDetail(error.message),
};

class _DiscoverySkippedBanner extends StatelessWidget {
  final List<DiscoverySkippedItem> skipped;

  const _DiscoverySkippedBanner({required this.skipped});

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final first = skipped.first;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: StatusBanner(
        title: strings.discoverySkippedTitle(skipped.length),
        message: strings.discoverySkippedDetail(
          first.displayName ?? first.reference,
          _localizedSkippedCode(strings, first.code),
        ),
        icon: Icons.warning_amber_outlined,
        isError: true,
      ),
    );
  }
}

String _localizedSkippedCode(AppLocalizations strings, String code) =>
    switch (code) {
      'unsupported_media_type' ||
      'unsupported_image_data' => strings.discoverySkippedUnsupportedFormat,
      'media_too_large' => strings.discoverySkippedTooLarge,
      _ => strings.discoverySkippedUnreadable,
    };

class _DiscoveryResults extends StatefulWidget {
  final RecentScreenshotDiscovery discovery;
  final Future<void> Function(List<PlatformAsset>) onCreate;
  final Future<void> Function(List<PlatformAsset>) onReview;
  final Future<void> Function() onRefresh;

  const _DiscoveryResults({
    required this.discovery,
    required this.onCreate,
    required this.onReview,
    required this.onRefresh,
  });

  @override
  State<_DiscoveryResults> createState() => _DiscoveryResultsState();
}

class _DiscoveryResultsState extends State<_DiscoveryResults> {
  int _selectedGroup = 0;

  @override
  void didUpdateWidget(covariant _DiscoveryResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selectedGroup >= widget.discovery.grouping.groups.length) {
      _selectedGroup = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final discovery = widget.discovery;
    final assets = discovery.assets;
    if (assets.isEmpty) {
      return RefreshIndicator(
        onRefresh: widget.onRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 24),
          children: [
            if (discovery.skipped.isNotEmpty)
              _DiscoverySkippedBanner(skipped: discovery.skipped),
            const SizedBox(height: 96),
            ExcludeSemantics(
              child: Icon(
                Icons.photo_library_outlined,
                size: 64,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Semantics(
              header: true,
              child: Text(
                strings.noRecentScreenshots,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: 8),
            Text(strings.discoveryPullToRefresh, textAlign: TextAlign.center),
          ],
        ),
      );
    }

    final groups = discovery.grouping.groups;
    final selectedAssets = groups.isEmpty
        ? const <PlatformAsset>[]
        : discovery.assetsFor(groups[_selectedGroup]);
    final ungrouped = discovery.ungroupedAssets;

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ConstrainedContent(
        maxWidth: StitcherBreakpoints.maxContentWidth,
        padding: EdgeInsets.zero,
        child: ListView(
          key: const ValueKey('discovery-grouped-results'),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 24),
          children: [
            if (discovery.skipped.isNotEmpty)
              _DiscoverySkippedBanner(skipped: discovery.skipped),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  strings.recentScreenshotCount(assets.length),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (groups.isNotEmpty) ...[
                  OutlinedButton.icon(
                    key: const ValueKey('discovery-create-selected'),
                    onPressed: () => widget.onCreate(selectedAssets),
                    icon: const Icon(Icons.layers_outlined),
                    label: Text(strings.discoveryCreateProject),
                  ),
                  FilledButton.icon(
                    key: const ValueKey('discovery-review-selected'),
                    onPressed: () => widget.onReview(selectedAssets),
                    icon: const Icon(Icons.preview_outlined),
                    label: Text(strings.discoveryReview),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            if (groups.isEmpty)
              StatusBanner(
                title: strings.discoveryNoConfidentSequences,
                message: strings.discoveryNoConfidentSequencesMessage,
                icon: Icons.rule_folder_outlined,
                liveRegion: false,
              )
            else ...[
              if (groups.first.confidence >= 0.5) ...[
                StatusBanner(
                  title: strings.discoveryAutomaticSuggestionTitle,
                  message: strings.discoveryAutomaticSuggestionMessage,
                  icon: Icons.view_agenda_outlined,
                  liveRegion: false,
                ),
                const SizedBox(height: 12),
              ],
              Semantics(
                header: true,
                child: Text(
                  strings.discoverySuggestedSequences,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                strings.discoverySuggestedSequencesHint,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              for (var index = 0; index < groups.length; index++)
                _ScreenshotGroupCard(
                  key: ValueKey('discovery-group-card-$index'),
                  groupNumber: index + 1,
                  confidence: groups[index].confidence,
                  assets: discovery.assetsFor(groups[index]),
                  selected: index == _selectedGroup,
                  onSelected: () => setState(() => _selectedGroup = index),
                ),
            ],
            if (ungrouped.isNotEmpty) ...[
              const SizedBox(height: 16),
              _UngroupedAssetsCard(
                assets: ungrouped,
                onReview: () => widget.onCreate(ungrouped),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ScreenshotGroupCard extends StatelessWidget {
  final int groupNumber;
  final double confidence;
  final List<PlatformAsset> assets;
  final bool selected;
  final VoidCallback onSelected;

  const _ScreenshotGroupCard({
    super.key,
    required this.groupNumber,
    required this.confidence,
    required this.assets,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final foreground = selected
        ? colorScheme.onSecondaryContainer
        : colorScheme.onSurface;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: strings.discoverySequenceSemantics(
        groupNumber,
        assets.length,
        (confidence * 100).round(),
      ),
      child: Card(
        clipBehavior: Clip.antiAlias,
        color: selected ? colorScheme.secondaryContainer : null,
        child: InkWell(
          onTap: onSelected,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ExcludeSemantics(
                      child: Icon(
                        selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: selected ? colorScheme.primary : foreground,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        strings.discoverySequenceCardTitle(
                          groupNumber,
                          assets.length,
                        ),
                        style: Theme.of(
                          context,
                        ).textTheme.titleMedium?.copyWith(color: foreground),
                      ),
                    ),
                    Text(
                      strings.discoveryConfidenceLabel(
                        (confidence * 100).round(),
                      ),
                      style: StitcherTypography.tabular(
                        Theme.of(
                          context,
                        ).textTheme.labelMedium?.copyWith(color: foreground),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 112,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: assets.length,
                    separatorBuilder: (_, _) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: ExcludeSemantics(
                        child: Icon(
                          Icons.arrow_forward,
                          size: 18,
                          color: foreground,
                        ),
                      ),
                    ),
                    itemBuilder: (context, index) => _OrderedAssetTile(
                      key: ValueKey(
                        'discovery-group-${groupNumber - 1}-asset-'
                        '${assets[index].id}',
                      ),
                      asset: assets[index],
                      order: index + 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OrderedAssetTile extends StatelessWidget {
  final PlatformAsset asset;
  final int order;

  const _OrderedAssetTile({
    super.key,
    required this.asset,
    required this.order,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Semantics(
      label: strings.discoveryPositionLabel(order, asset.displayName),
      child: SizedBox(
        width: 96,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: _DiscoveryThumbnail(
                      sourcePath: asset.localPath,
                      cacheWidth: 192,
                    ),
                  ),
                  PositionedDirectional(
                    start: 4,
                    top: 4,
                    child: CircleAvatar(
                      radius: 12,
                      child: Text(
                        strings.commonNumber(order),
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              asset.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _DiscoveryThumbnail extends ConsumerWidget {
  final String sourcePath;
  final int cacheWidth;
  final double borderRadius;

  const _DiscoveryThumbnail({
    required this.sourcePath,
    required this.cacheWidth,
    this.borderRadius = StitcherTokens.radiusControl,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final thumbnail = ref.watch(discoveryThumbnailProvider(sourcePath));
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: thumbnail.when(
        data: (path) => path.isEmpty
            ? _discoveryThumbnailPlaceholder(context, failed: true)
            : Image.file(
                File(path),
                key: ValueKey('discovery-thumbnail-$path'),
                fit: BoxFit.cover,
                cacheWidth: cacheWidth,
                errorBuilder: (_, _, _) =>
                    _discoveryThumbnailPlaceholder(context, failed: true),
              ),
        loading: () => _discoveryThumbnailPlaceholder(context),
        error: (_, _) => _discoveryThumbnailPlaceholder(context, failed: true),
      ),
    );
  }
}

Widget _discoveryThumbnailPlaceholder(
  BuildContext context, {
  bool failed = false,
}) {
  return ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: Center(
      child: failed
          ? const ExcludeSemantics(
              child: Icon(Icons.image_not_supported_outlined),
            )
          : const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
    ),
  );
}

class _UngroupedAssetTile extends StatelessWidget {
  final PlatformAsset asset;

  const _UngroupedAssetTile({super.key, required this.asset});

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: SizedBox.square(
        dimension: 48,
        child: _DiscoveryThumbnail(
          sourcePath: asset.localPath,
          cacheWidth: 96,
          borderRadius: StitcherTokens.radiusControl,
        ),
      ),
      title: Text(asset.displayName),
      subtitle: asset.width != null && asset.height != null
          ? Text(strings.discoveryAssetDimensions(asset.width!, asset.height!))
          : null,
    );
  }
}

class _UngroupedAssetsCard extends StatelessWidget {
  final List<PlatformAsset> assets;
  final VoidCallback onReview;

  const _UngroupedAssetsCard({required this.assets, required this.onReview});

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Card(
      key: const ValueKey('discovery-ungrouped-section'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                strings.discoveryNeedsManualReview(assets.length),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              strings.discoveryUngroupedDescription,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            for (final asset in assets)
              _UngroupedAssetTile(
                key: ValueKey('discovery-ungrouped-asset-${asset.id}'),
                asset: asset,
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('discovery-review-ungrouped'),
              onPressed: onReview,
              icon: const Icon(Icons.rule_folder_outlined),
              label: Text(strings.discoveryReviewManually),
            ),
          ],
        ),
      ),
    );
  }
}

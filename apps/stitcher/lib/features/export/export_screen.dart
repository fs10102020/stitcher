import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/providers.dart';
import '../../design/widgets/app_scaffold.dart';

final exportFormatProvider = StateProvider.autoDispose<ExportFormat>((ref) {
  return ExportFormat.png;
});

final exportQualityProvider = StateProvider.autoDispose<double>((ref) => 95);
final includeBordersProvider = StateProvider.autoDispose<bool>((ref) => false);
final flattenAnnotationsProvider = StateProvider.autoDispose<bool>(
  (ref) => true,
);
final exportMaxDimensionProvider = StateProvider.autoDispose<int>((ref) => 0);
final exportSliceHeightProvider = StateProvider.autoDispose<int>((ref) => 0);

final exportControllerProvider =
    StateNotifierProvider.autoDispose<ExportController, ExportUiState>((ref) {
      return ExportController(ref.read(processingOperationProvider.notifier));
    });

class ExportUiState {
  final OperationStatus operation;
  final String? destination;
  final String? errorMessage;

  const ExportUiState({
    this.operation = const OperationStatus(),
    this.destination,
    this.errorMessage,
  });

  ExportUiState copyWith({
    OperationStatus? operation,
    String? destination,
    String? errorMessage,
    bool clearError = false,
  }) {
    return ExportUiState(
      operation: operation ?? this.operation,
      destination: destination ?? this.destination,
      errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
    );
  }
}

class ExportController extends StateNotifier<ExportUiState> {
  final ProcessingOperationController _operations;

  ExportController([ProcessingOperationController? operations])
    : _operations = operations ?? ProcessingOperationController(),
      super(const ExportUiState());

  void _updateOperation(OperationStatus status) {
    _operations.update(status);
    state = state.copyWith(operation: status);
  }

  Future<void> start({
    required ProjectSummary project,
    required ExportFormat format,
    required StitchEngineGateway engine,
    required ExportDestinationService destinationService,
    required AppLocalizations strings,
    ExportOptions? options,
    bool finalizeToPlatform = false,
  }) async {
    if (_operations.isBusy) return;
    _operations.reset();
    state = state.copyWith(
      operation: const OperationStatus(),
      clearError: true,
    );
    try {
      final destination = await destinationService.selectExportPath(
        suggestedName: project.displayName,
        extension: _extension(format),
      );
      if (destination == null) return;
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.queued,
          message: strings.exportPreparing,
        ),
      );
      state = state.copyWith(destination: destination);
      await for (final update in engine.exportProject(
        project.id,
        destination: destination,
        format: format,
        options: options,
      )) {
        _updateOperation(update);
      }
      if (_operations.state.phase == OperationPhase.succeeded &&
          finalizeToPlatform) {
        final durableDestination = await destinationService
            .finalizeEngineOutput(destination);
        state = state.copyWith(destination: durableDestination);
      }
    } on EngineUnavailableException catch (error) {
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.failed,
          message: strings.exportUnavailable,
          failureCode: 'engine_unavailable',
        ),
      );
      state = state.copyWith(
        errorMessage: strings.exportEngineErrorWithDetail(error.message),
      );
    } on PlatformServiceException catch (error) {
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.failed,
          message: strings.exportDestinationFailed,
          failureCode: error.code,
        ),
      );
      state = state.copyWith(
        errorMessage: strings.exportDestinationErrorWithDetail(error.message),
      );
    } catch (_) {
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.failed,
          message: strings.exportFailed,
          failureCode: 'unknown_export_failure',
        ),
      );
      state = state.copyWith(
        errorMessage: strings.exportDestinationNotReplaced,
      );
    }
  }

  Future<void> cancel(StitchEngineGateway engine) async {
    await _operations.cancel(engine);
  }
}

class ExportScreen extends ConsumerStatefulWidget {
  final ProjectSummary? project;

  const ExportScreen({super.key, this.project});

  @override
  ConsumerState<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends ConsumerState<ExportScreen> {
  String? _previewPath;
  String? _previewError;
  bool _previewLoading = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(_requestPreview);
  }

  @override
  void didUpdateWidget(covariant ExportScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project?.id != widget.project?.id) {
      Future.microtask(_requestPreview);
    }
  }

  Future<void> _requestPreview() async {
    final strings = AppLocalizations.of(context);
    final project = widget.project;
    final engine = ref.read(stitchEngineProvider);
    if (project == null || engine.availability != EngineAvailability.ready) {
      if (!mounted) return;
      setState(() {
        _previewPath = null;
        _previewError = null;
        _previewLoading = false;
      });
      return;
    }
    setState(() {
      _previewLoading = true;
      _previewError = null;
    });
    try {
      final path = await engine.requestPreviewPath(
        project.id,
        maxDimension: 4096,
      );
      if (!mounted) return;
      setState(() {
        _previewPath = path;
        _previewLoading = false;
      });
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() {
        _previewLoading = false;
        _previewError = strings.exportEngineErrorWithDetail(error.message);
      });
    } on EngineUnavailableException catch (error) {
      if (!mounted) return;
      setState(() {
        _previewLoading = false;
        _previewError = strings.exportEngineErrorWithDetail(error.message);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _previewLoading = false;
        _previewError = strings.exportPreviewLoadFailed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final project = widget.project;
    final format = ref.watch(exportFormatProvider);
    final quality = ref.watch(exportQualityProvider);
    final includeBorders = ref.watch(includeBordersProvider);
    final flattenAnnotations = ref.watch(flattenAnnotationsProvider);
    final maxDimension = ref.watch(exportMaxDimensionProvider);
    final sliceHeight = ref.watch(exportSliceHeightProvider);
    final memoryBudgetMiB = ref.watch(memoryBudgetMiBProvider);
    final exportState = ref.watch(exportControllerProvider);
    final operation = ref.watch(processingOperationProvider);
    final engine = ref.watch(stitchEngineProvider);
    final services = ref.watch(platformServicesProvider);
    final supportedFormats =
        services.supports(PlatformCapability.canExportSlicedImages)
        ? ExportFormat.values
        : ExportFormat.values
              .where((format) => format != ExportFormat.slicedPng)
              .toList(growable: false);
    final canExport =
        project != null &&
        engine.availability == EngineAvailability.ready &&
        services.exportDestinationService != null;

    Future<void> runPlatformAction(Future<void> Function() action) async {
      try {
        await action();
      } on PlatformServiceException catch (error) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.exportDestinationErrorWithDetail(error.message),
            ),
          ),
        );
      } catch (_) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings.homePlatformActionFailed)),
        );
      }
    }

    return AppScaffold(
      title: strings.exportTitle,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final expanded = constraints.maxWidth >= 900;
          final preview = _ExportPreview(
            path: _previewPath,
            loading: _previewLoading,
            error: _previewError,
            onRetry: _requestPreview,
          );
          final options = _ExportOptions(
            format: format,
            supportedFormats: supportedFormats,
            quality: quality,
            includeBorders: includeBorders,
            flattenAnnotations: flattenAnnotations,
            maxDimension: maxDimension,
            sliceHeight: sliceHeight,
            memoryBudgetMiB: memoryBudgetMiB,
            compact: !expanded,
            onFormatChanged: (value) {
              ref.read(exportFormatProvider.notifier).state = value;
            },
            onQualityChanged: (value) {
              ref.read(exportQualityProvider.notifier).state = value;
            },
            onIncludeBordersChanged: (value) {
              ref.read(includeBordersProvider.notifier).state = value;
            },
            onFlattenAnnotationsChanged: (value) {
              ref.read(flattenAnnotationsProvider.notifier).state = value;
            },
            onMaxDimensionChanged: (value) {
              ref.read(exportMaxDimensionProvider.notifier).state = value;
            },
            onSliceHeightChanged: (value) {
              ref.read(exportSliceHeightProvider.notifier).state = value;
            },
          );

          return ConstrainedContent(
            maxWidth: 1100,
            padding: EdgeInsets.all(expanded ? 24 : 16),
            child: ListView(
              children: [
                if (!canExport) ...[
                  StatusBanner(
                    title: project == null
                        ? strings.exportCreateProjectBeforeExporting
                        : strings.exportUnavailable,
                    message: project == null
                        ? strings.exportReviewedSelectionNotProject
                        : _localizedEngineAvailability(
                            strings,
                            engine.availability,
                          ),
                    icon: Icons.download_for_offline_outlined,
                  ),
                  const SizedBox(height: 16),
                ],
                if (exportState.errorMessage case final String message) ...[
                  StatusBanner(
                    title: strings.exportProblemTitle,
                    message: message,
                    icon: Icons.error_outline,
                    isError: true,
                  ),
                  const SizedBox(height: 16),
                ],
                if (expanded)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: preview),
                      const SizedBox(width: 20),
                      Expanded(child: options),
                    ],
                  )
                else ...[
                  preview,
                  const SizedBox(height: 16),
                  options,
                ],
                const SizedBox(height: 20),
                if (operation.phase != OperationPhase.idle)
                  _OperationProgress(
                    status: operation,
                    onCancel: operation.canCancel
                        ? () async {
                            await ref
                                .read(exportControllerProvider.notifier)
                                .cancel(engine);
                          }
                        : null,
                  ),
                if (operation.phase != OperationPhase.idle)
                  const SizedBox(height: 16),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (operation.phase == OperationPhase.succeeded)
                      if (exportState.destination case final String path) ...[
                        if (services.supports(
                          PlatformCapability.canOpenContainingFolder,
                        ))
                          OutlinedButton.icon(
                            onPressed: () => runPlatformAction(
                              () => services.openLocationService!
                                  .openContainingFolder(path),
                            ),
                            icon: const Icon(Icons.folder_open_outlined),
                            label: Text(strings.exportShowInFolder),
                          ),
                        if (services.supports(PlatformCapability.canShareFiles))
                          OutlinedButton.icon(
                            onPressed: () => runPlatformAction(
                              () => services.shareService!.shareFile(path),
                            ),
                            icon: const Icon(Icons.share_outlined),
                            label: Text(strings.exportShare),
                          ),
                      ],
                    Tooltip(
                      message: canExport
                          ? strings.exportChooseDestinationTooltip
                          : strings.exportUnavailableTooltip,
                      child: FilledButton.icon(
                        key: const Key('export-button'),
                        onPressed: !canExport || operation.canCancel
                            ? null
                            : () async {
                                await ref
                                    .read(exportControllerProvider.notifier)
                                    .start(
                                      project: project,
                                      format: format,
                                      engine: engine,
                                      destinationService:
                                          services.exportDestinationService!,
                                      strings: strings,
                                      options: ExportOptions(
                                        quality: format == ExportFormat.jpeg
                                            ? quality.round()
                                            : null,
                                        includeBorders: includeBorders,
                                        flattenAnnotations: flattenAnnotations,
                                        memoryBudgetMiB: memoryBudgetMiB,
                                        maxDimension: maxDimension == 0
                                            ? null
                                            : maxDimension,
                                        sliceHeight: sliceHeight == 0
                                            ? null
                                            : sliceHeight,
                                      ),
                                      finalizeToPlatform: services.supports(
                                        PlatformCapability
                                            .requiresExportFinalization,
                                      ),
                                    );
                              },
                        icon: const Icon(Icons.download),
                        label: Text(strings.exportAction),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _ExportPreview extends StatelessWidget {
  final String? path;
  final bool loading;
  final String? error;
  final VoidCallback? onRetry;

  const _ExportPreview({
    required this.path,
    required this.loading,
    required this.error,
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final previewPath = path;
    final Widget content;
    if (previewPath != null && previewPath.isNotEmpty) {
      content = Image.file(
        File(previewPath),
        fit: BoxFit.contain,
        errorBuilder: (context, error, stack) => _PreviewMessage(
          message: strings.exportPreviewFileUnavailable,
          onRetry: onRetry,
        ),
      );
    } else {
      content = _PreviewMessage(
        message: loading
            ? strings.exportRenderingPreview
            : error ?? strings.exportBoundedPreviewUnavailable,
        loading: loading,
        onRetry: onRetry,
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              strings.exportPreviewTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            AspectRatio(
              aspectRatio: 4 / 3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: content,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewMessage extends StatelessWidget {
  final String message;
  final bool loading;
  final VoidCallback? onRetry;

  const _PreviewMessage({
    required this.message,
    this.loading = false,
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading)
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            const Icon(Icons.image_not_supported_outlined, size: 52),
          const SizedBox(height: 8),
          Text(message, textAlign: TextAlign.center),
          if (!loading && onRetry != null) ...[
            const SizedBox(height: 8),
            TextButton(onPressed: onRetry, child: Text(strings.commonRetry)),
          ],
        ],
      ),
    );
  }
}

class _ExportOptions extends StatelessWidget {
  final ExportFormat format;
  final List<ExportFormat> supportedFormats;
  final double quality;
  final bool includeBorders;
  final bool flattenAnnotations;
  final int maxDimension;
  final int sliceHeight;
  final int memoryBudgetMiB;
  final bool compact;
  final ValueChanged<ExportFormat> onFormatChanged;
  final ValueChanged<double> onQualityChanged;
  final ValueChanged<bool> onIncludeBordersChanged;
  final ValueChanged<bool> onFlattenAnnotationsChanged;
  final ValueChanged<int> onMaxDimensionChanged;
  final ValueChanged<int> onSliceHeightChanged;

  const _ExportOptions({
    required this.format,
    required this.supportedFormats,
    required this.quality,
    required this.includeBorders,
    required this.flattenAnnotations,
    required this.maxDimension,
    required this.sliceHeight,
    required this.memoryBudgetMiB,
    required this.compact,
    required this.onFormatChanged,
    required this.onQualityChanged,
    required this.onIncludeBordersChanged,
    required this.onFlattenAnnotationsChanged,
    required this.onMaxDimensionChanged,
    required this.onSliceHeightChanged,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              strings.exportFormatTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            if (compact)
              DropdownButtonFormField<ExportFormat>(
                initialValue: format,
                isExpanded: true,
                onChanged: (value) {
                  if (value != null) onFormatChanged(value);
                },
                decoration: InputDecoration(
                  labelText: strings.exportOutputFormatLabel,
                ),
                items: [
                  for (final option in supportedFormats)
                    DropdownMenuItem(
                      value: option,
                      child: Text(_formatLabel(strings, option)),
                    ),
                ],
              )
            else
              SegmentedButton<ExportFormat>(
                segments: [
                  for (final option in supportedFormats)
                    ButtonSegment(
                      value: option,
                      label: Text(_formatLabel(strings, option)),
                    ),
                ],
                selected: {format},
                onSelectionChanged: (selection) =>
                    onFormatChanged(selection.first),
              ),
            if (format == ExportFormat.jpeg) ...[
              const SizedBox(height: 20),
              Text(strings.exportJpegQuality(quality.round())),
              Slider(
                value: quality,
                min: 10,
                max: 100,
                divisions: 18,
                label: strings.commonPercent(quality.round()),
                onChanged: onQualityChanged,
              ),
            ],
            if (format == ExportFormat.pdf ||
                format == ExportFormat.slicedPng) ...[
              const SizedBox(height: 16),
              Text(
                format == ExportFormat.pdf
                    ? strings.exportPdfDescription
                    : strings.exportSlicedPngDescription,
              ),
            ],
            const SizedBox(height: 16),
            DropdownButtonFormField<int>(
              initialValue: maxDimension,
              isExpanded: true,
              onChanged: (value) {
                if (value != null) onMaxDimensionChanged(value);
              },
              decoration: InputDecoration(
                labelText: strings.exportMaximumDimensionLabel,
                helperText: strings.exportMaximumDimensionHelper,
              ),
              items: [
                DropdownMenuItem(
                  value: 0,
                  child: Text(strings.exportOriginalDimensions),
                ),
                for (final dimension in const [2048, 4096, 8192, 16384])
                  DropdownMenuItem(
                    value: dimension,
                    child: Text(strings.commonPixelValue(dimension)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              initialValue: sliceHeight,
              isExpanded: true,
              onChanged: (value) {
                if (value != null) onSliceHeightChanged(value);
              },
              decoration: InputDecoration(
                labelText: strings.exportSliceHeightLabel,
                helperText: strings.exportSliceHeightHelper,
              ),
              items: [
                DropdownMenuItem(
                  value: 0,
                  child: Text(strings.exportEngineDefault),
                ),
                for (final height in const [2048, 4096, 8192, 16384])
                  DropdownMenuItem(
                    value: height,
                    child: Text(strings.commonPixelValue(height)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(strings.settingsMemoryBudgetTitle),
              subtitle: Text(
                strings.exportMemoryBudgetFromSettings(memoryBudgetMiB),
              ),
              leading: const Icon(Icons.memory_outlined),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(strings.exportBackgroundTitle),
              subtitle: Text(strings.exportWhiteBackgroundDescription),
              leading: const Icon(Icons.format_color_fill_outlined),
            ),
            const Divider(height: 32),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(strings.exportIncludeBorders),
              value: includeBorders,
              onChanged: onIncludeBordersChanged,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(strings.exportFlattenAnnotations),
              subtitle: Text(strings.exportFlattenAnnotationsDescription),
              value: flattenAnnotations,
              onChanged: onFlattenAnnotationsChanged,
            ),
          ],
        ),
      ),
    );
  }
}

class _OperationProgress extends StatelessWidget {
  final OperationStatus status;
  final VoidCallback? onCancel;

  const _OperationProgress({required this.status, this.onCancel});

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final terminal =
        status.phase == OperationPhase.succeeded ||
        status.phase == OperationPhase.failed ||
        status.phase == OperationPhase.cancelled;
    return Semantics(
      liveRegion: true,
      label: _localizedOperationMessage(strings, status.phase),
      value: status.progress == null
          ? null
          : strings.commonPercentSemantics((status.progress! * 100).round()),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_localizedOperationMessage(strings, status.phase)),
                    const SizedBox(height: 8),
                    if (terminal)
                      Row(
                        children: [
                          Icon(
                            status.phase == OperationPhase.succeeded
                                ? Icons.check_circle_outline
                                : Icons.info_outline,
                          ),
                          const SizedBox(width: 8),
                          Text(_localizedOperationPhase(strings, status.phase)),
                        ],
                      )
                    else
                      TweenAnimationBuilder<double>(
                        tween: Tween<double>(
                          begin: 0,
                          end: status.progress?.clamp(0, 1).toDouble() ?? 0,
                        ),
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutCubic,
                        builder: (context, value, child) =>
                            LinearProgressIndicator(
                              value: status.progress == null ? null : value,
                            ),
                      ),
                  ],
                ),
              ),
              if (onCancel != null) ...[
                const SizedBox(width: 12),
                TextButton(
                  onPressed: onCancel,
                  child: Text(strings.commonCancel),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

String _formatLabel(AppLocalizations strings, ExportFormat format) =>
    switch (format) {
      ExportFormat.png => strings.exportFormatPng,
      ExportFormat.jpeg => strings.exportFormatJpeg,
      ExportFormat.pdf => strings.exportFormatPdf,
      ExportFormat.slicedPng => strings.exportFormatSlicedPng,
    };

String _localizedOperationMessage(
  AppLocalizations strings,
  OperationPhase phase,
) => switch (phase) {
  OperationPhase.idle => strings.exportPhaseIdle,
  OperationPhase.queued => strings.exportOperationQueued,
  OperationPhase.running => strings.exportOperationRunning,
  OperationPhase.succeeded => strings.exportOperationSucceeded,
  OperationPhase.failed => strings.exportOperationFailed,
  OperationPhase.cancelled => strings.exportOperationCancelled,
};

String _localizedOperationPhase(
  AppLocalizations strings,
  OperationPhase phase,
) => switch (phase) {
  OperationPhase.idle => strings.exportPhaseIdle,
  OperationPhase.queued => strings.exportPhaseQueued,
  OperationPhase.running => strings.exportPhaseRunning,
  OperationPhase.succeeded => strings.exportPhaseSucceeded,
  OperationPhase.failed => strings.exportPhaseFailed,
  OperationPhase.cancelled => strings.exportPhaseCancelled,
};

String _localizedEngineAvailability(
  AppLocalizations strings,
  EngineAvailability availability,
) => switch (availability) {
  EngineAvailability.ready => strings.composerEngineReady,
  EngineAvailability.connecting => strings.composerEngineConnecting,
  EngineAvailability.unavailable => strings.composerEngineUnavailable,
};

String _extension(ExportFormat format) => switch (format) {
  ExportFormat.png => 'png',
  ExportFormat.jpeg => 'jpg',
  ExportFormat.pdf => 'pdf',
  ExportFormat.slicedPng => 'png',
};

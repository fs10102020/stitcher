import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/operation_consumer.dart';
import '../../application/providers.dart';
import '../../design/tokens.dart';
import '../../design/widgets/app_scaffold.dart';

final exportFormatProvider = StateProvider.autoDispose<ExportFormat>((ref) {
  return ExportFormat.png;
});

final exportQualityProvider = StateProvider.autoDispose<double>(
  (ref) => defaultJpegQuality.toDouble(),
);
final includeBordersProvider = StateProvider.autoDispose<bool>((ref) => false);
final flattenAnnotationsProvider = StateProvider.autoDispose<bool>(
  (ref) => true,
);
final exportMaxDimensionProvider = StateProvider.autoDispose<int>((ref) => 0);
final exportSliceHeightProvider = StateProvider.autoDispose<int>((ref) => 0);

/// Largest offered scaled-export dimension that stays below the JPEG
/// 65 535-pixel axis cap, used by the dimension-limit recommendation.
const _jpegSafeMaxDimension = 16384;

/// Largest offered scaled-export dimension that stays below the WebP
/// 16 383-pixel axis cap, used by the WebP dimension-limit recommendation.
const _webpSafeMaxDimension = 8192;
const _webpAxisLimit = 16383;
const _jpegAxisLimit = 65535;

final exportControllerProvider =
    StateNotifierProvider<ExportController, ExportUiState>((ref) {
      return ExportController(ref.read(processingOperationProvider.notifier));
    });

class ExportUiState {
  final String? projectId;
  final OperationStatus operation;
  final String? destination;
  final SlicedExportReceipt? slicedReceipt;
  final String? errorMessage;
  final String? errorCode;
  final bool busy;
  final bool completed;
  final bool finalizing;

  const ExportUiState({
    this.projectId,
    this.operation = const OperationStatus(),
    this.destination,
    this.slicedReceipt,
    this.errorMessage,
    this.errorCode,
    this.busy = false,
    this.completed = false,
    this.finalizing = false,
  });

  ExportUiState copyWith({
    String? projectId,
    OperationStatus? operation,
    String? destination,
    SlicedExportReceipt? slicedReceipt,
    String? errorMessage,
    String? errorCode,
    bool clearError = false,
    bool? busy,
    bool? completed,
    bool? finalizing,
  }) {
    return ExportUiState(
      projectId: projectId ?? this.projectId,
      operation: operation ?? this.operation,
      destination: destination ?? this.destination,
      slicedReceipt: slicedReceipt ?? this.slicedReceipt,
      errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
      errorCode: clearError ? null : errorCode ?? this.errorCode,
      busy: busy ?? this.busy,
      completed: completed ?? this.completed,
      finalizing: finalizing ?? this.finalizing,
    );
  }
}

class ExportController extends StateNotifier<ExportUiState> {
  final ProcessingOperationController _operations;
  OperationConsumer<OperationStatus>? _consumer;
  bool _running = false;
  bool _cancelRequested = false;

  ExportController([ProcessingOperationController? operations])
    : _operations = operations ?? ProcessingOperationController(),
      super(const ExportUiState());

  void _updateOperation(OperationStatus status) {
    _operations.update(status);
    state = state.copyWith(operation: status);
  }

  void prepareForProject(String? projectId) {
    if (!_running && state.projectId != projectId) {
      state = ExportUiState(projectId: projectId);
    }
  }

  Future<void> start({
    required ProjectSummary project,
    required ExportFormat format,
    required StitchEngineGateway engine,
    required ExportDestinationService? destinationService,
    SlicedExportDestinationService? slicedDestinationService,
    required AppLocalizations strings,
    ExportOptions? options,
    bool finalizeToPlatform = false,
  }) async {
    if (_running || _operations.isBusy) return;
    _running = true;
    _cancelRequested = false;
    _operations.reset();
    state = ExportUiState(projectId: project.id, busy: true);
    String? slicedDirectory;
    var slicedFinalized = false;
    OperationStatus? lastStatus;
    try {
      final String? destination;
      if (format == ExportFormat.slicedPng) {
        final service = slicedDestinationService;
        if (service == null) {
          throw const PlatformServiceException(
            code: 'sliced_export_unsupported',
            message: 'Sliced PNG export is not available on this platform.',
          );
        }
        destination = await service.selectSlicedExportDirectory(
          suggestedName: project.displayName,
        );
        slicedDirectory = destination;
      } else {
        if (destinationService == null) {
          throw const PlatformServiceException(
            code: 'file_export_unsupported',
            message: 'File export is not available on this platform.',
          );
        }
        destination = await destinationService.selectExportPath(
          suggestedName: project.displayName,
          extension: _extension(format),
        );
      }
      if (destination == null) {
        state = ExportUiState(projectId: project.id);
        return;
      }
      if (_cancelRequested) {
        _updateOperation(
          OperationStatus(
            phase: OperationPhase.cancelled,
            message: strings.exportOperationCancelled,
          ),
        );
        state = state.copyWith(busy: false);
        return;
      }
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.queued,
          message: strings.exportPreparing,
        ),
      );
      OperationStatus? engineSuccess;
      final consumer = OperationConsumer<OperationStatus>(
        stream: engine.exportProject(
          project.id,
          destination: destination,
          format: format,
          options: options,
        ),
        cancelOperation: engine.cancelOperation,
        statusOf: (update) => update,
        onValue: (update) {
          if (update.phase == OperationPhase.succeeded) {
            engineSuccess = update;
          }
        },
        onStatus: (update) {
          lastStatus = update;
          // Hold back `succeeded` until platform finalization finishes.
          if (update.phase != OperationPhase.succeeded) {
            _updateOperation(update);
          }
        },
        incompleteCode: 'export_incomplete',
        incompleteMessage: 'The export operation ended without a result.',
        commitWins: true,
      );
      _consumer = consumer;
      if (_cancelRequested) {
        unawaited(consumer.cancel().catchError((Object _) {}));
      }
      try {
        await consumer.future;
      } on StitchEngineException catch (error) {
        if (error.code == 'operation_cancelled' ||
            error.code == 'operationCancelled') {
          _updateOperation(
            OperationStatus(
              phase: OperationPhase.cancelled,
              message: strings.exportOperationCancelled,
            ),
          );
          state = state.copyWith(busy: false);
          return;
        }
        rethrow;
      } finally {
        if (identical(_consumer, consumer)) _consumer = null;
      }

      if (engineSuccess == null) {
        throw StateError('The export operation ended without a result.');
      }

      if (format == ExportFormat.slicedPng) {
        _setFinalizing(strings.exportFinalizing);
        final receipt = await slicedDestinationService!
            .finalizeSlicedEngineOutput(destination);
        slicedFinalized = true;
        _updateOperation(engineSuccess!);
        state = state.copyWith(
          destination: receipt.collectionReference,
          slicedReceipt: receipt,
          busy: false,
          completed: true,
          finalizing: false,
        );
      } else {
        var durableDestination = destination;
        if (finalizeToPlatform) {
          _setFinalizing(strings.exportFinalizing);
          durableDestination = await destinationService!.finalizeEngineOutput(
            destination,
          );
        }
        _updateOperation(engineSuccess!);
        state = state.copyWith(
          destination: durableDestination,
          busy: false,
          completed: true,
          finalizing: false,
        );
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
        busy: false,
        finalizing: false,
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
        busy: false,
        finalizing: false,
      );
    } on StitchEngineException catch (error) {
      final failureCode = lastStatus?.phase == OperationPhase.failed
          ? lastStatus!.failureCode
          : error.code;
      _updateOperation(
        OperationStatus(
          phase: OperationPhase.failed,
          message: strings.exportFailed,
          failureCode: failureCode,
        ),
      );
      state = state.copyWith(
        errorMessage: error.message.isEmpty
            ? strings.exportDestinationNotReplaced
            : error.message,
        errorCode: failureCode,
        busy: false,
        finalizing: false,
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
        busy: false,
        finalizing: false,
      );
    } finally {
      if (slicedDirectory != null && !slicedFinalized) {
        try {
          await slicedDestinationService?.discardSlicedEngineOutput(
            slicedDirectory,
          );
        } catch (_) {
          // The export result already reports the primary failure.
        }
      }
      _running = false;
      _cancelRequested = false;
    }
  }

  void _setFinalizing(String message) {
    _updateOperation(
      OperationStatus(
        phase: OperationPhase.running,
        progress: 1,
        message: message,
      ),
    );
    state = state.copyWith(finalizing: true);
  }

  Future<void> cancel(StitchEngineGateway engine) async {
    _cancelRequested = true;
    if (state.finalizing) return;
    final consumer = _consumer;
    if (consumer != null) {
      try {
        await consumer.cancel();
      } on Object {
        // Best-effort cancellation; terminal commit-wins stream decides state.
      }
      return;
    }
    final operation = state.operation;
    final operationId = operation.operationId;
    if (!operation.canCancel || operationId == null) return;
    try {
      await engine.cancelOperation(operationId);
    } on Object {
      // Best-effort cancellation.
    }
  }
}

class ExportScreen extends ConsumerStatefulWidget {
  final ProjectSummary? project;

  const ExportScreen({super.key, this.project});

  @override
  ConsumerState<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends ConsumerState<ExportScreen> {
  List<ExportPreset> _presets = const [];
  String? _selectedPresetId;
  final TextEditingController _presetNameController = TextEditingController();
  String? _previewPath;
  String? _previewError;
  bool _previewLoading = false;
  ProjectDescriptor? _descriptor;
  bool _deletingOriginals = false;
  int? _deletedOriginalCount;
  late final StitchEngineGateway _engine;
  late final ExportController _controller;
  Future<void> _settingsWrites = Future.value();

  @override
  void initState() {
    super.initState();
    _engine = ref.read(stitchEngineProvider);
    _controller = ref.read(exportControllerProvider.notifier);
    Future.microtask(() => _controller.prepareForProject(widget.project?.id));
    Future.microtask(_requestPreview);
    Future.microtask(_restoreExportSettings);
    Future.microtask(_loadExportPresets);
  }

  Future<void> _loadExportPresets() async {
    try {
      final presets = await ref
          .read(appIndexRepositoryProvider)
          .listExportPresets();
      if (!mounted) return;
      setState(() => _presets = presets);
    } catch (_) {
      // Presets are a convenience; export works without them.
    }
  }

  Future<void> _applyExportPreset(ExportPreset preset) async {
    ref.read(exportFormatProvider.notifier).state = preset.format;
    if (preset.quality != null) {
      ref.read(exportQualityProvider.notifier).state = preset.quality!
          .toDouble();
    }
    ref.read(includeBordersProvider.notifier).state = preset.includeBorders;
    ref.read(flattenAnnotationsProvider.notifier).state =
        preset.flattenAnnotations;
    ref.read(exportMaxDimensionProvider.notifier).state =
        preset.maxDimension ?? 0;
    ref.read(exportSliceHeightProvider.notifier).state =
        preset.sliceHeight ?? 0;
    _persistExportSettings();
    setState(() => _selectedPresetId = preset.id);
  }

  Future<void> _saveCurrentPreset() async {
    final strings = AppLocalizations.of(context);
    final name = await _promptForPresetName();
    if (name == null || !mounted) return;
    final preset = ExportPreset(
      id: 'preset-${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      format: ref.read(exportFormatProvider),
      quality: ref.read(exportQualityProvider).round(),
      maxDimension: ref.read(exportMaxDimensionProvider) == 0
          ? null
          : ref.read(exportMaxDimensionProvider),
      sliceHeight: ref.read(exportSliceHeightProvider) == 0
          ? null
          : ref.read(exportSliceHeightProvider),
      includeBorders: ref.read(includeBordersProvider),
      flattenAnnotations: ref.read(flattenAnnotationsProvider),
    );
    try {
      await ref.read(appIndexRepositoryProvider).saveExportPreset(preset);
      await _loadExportPresets();
      if (mounted) setState(() => _selectedPresetId = preset.id);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(strings.exportPresetSaveFailed)));
    }
  }

  Future<void> _deleteSelectedPreset() async {
    final selectedId = _selectedPresetId;
    if (selectedId == null) return;
    try {
      await ref.read(appIndexRepositoryProvider).deleteExportPreset(selectedId);
      await _loadExportPresets();
      if (mounted) setState(() => _selectedPresetId = null);
    } catch (_) {
      // Deletion failure is non-fatal; the preset remains listed.
    }
  }

  Future<String?> _promptForPresetName() async {
    // The controller lives on the State so the dialog's exit animation never
    // touches a disposed controller; it is disposed with the screen.
    _presetNameController.clear();
    final strings = AppLocalizations.of(context);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.exportPresetSaveTitle),
        content: TextField(
          key: const Key('export-preset-name'),
          controller: _presetNameController,
          autofocus: true,
          maxLength: 40,
          decoration: InputDecoration(labelText: strings.exportPresetNameLabel),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(strings.commonCancel),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(_presetNameController.text.trim()),
            child: Text(strings.exportPresetSave),
          ),
        ],
      ),
    );
    return (result == null || result.isEmpty) ? null : result;
  }

  @override
  void dispose() {
    _presetNameController.dispose();
    unawaited(_controller.cancel(_engine).catchError((Object _) {}));
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ExportScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project?.id != widget.project?.id) {
      Future.microtask(() => _controller.prepareForProject(widget.project?.id));
      Future.microtask(_requestPreview);
      Future.microtask(_restoreExportSettings);
      setState(() {
        _descriptor = null;
        _deletingOriginals = false;
        _deletedOriginalCount = null;
      });
    }
  }

  Future<void> _requestPreview() async {
    final strings = AppLocalizations.of(context);
    final project = widget.project;
    final engine = ref.read(stitchEngineProvider);
    final memoryBudgetMiB = ref.read(memoryBudgetMiBProvider);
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
        memoryBudgetMiB: memoryBudgetMiB,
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

  void _persistExportSettings() {
    final project = widget.project;
    if (project == null) return;
    final engine = ref.read(stitchEngineProvider);
    if (engine.availability != EngineAvailability.ready) return;
    final format = ref.read(exportFormatProvider);
    final quality = ref.read(exportQualityProvider);
    final includeBorders = ref.read(includeBordersProvider);
    final flattenAnnotations = ref.read(flattenAnnotationsProvider);
    final maxDimension = ref.read(exportMaxDimensionProvider);
    final sliceHeight = ref.read(exportSliceHeightProvider);
    final memoryBudgetMiB = ref.read(memoryBudgetMiBProvider);
    _settingsWrites = _settingsWrites
        .then((_) async {
          await engine.setExportSettings(
            project.id,
            format,
            ExportOptions(
              quality: quality.round(),
              includeBorders: includeBorders,
              flattenAnnotations: flattenAnnotations,
              memoryBudgetMiB: memoryBudgetMiB,
              maxDimension: maxDimension == 0 ? null : maxDimension,
              sliceHeight: sliceHeight == 0 ? null : sliceHeight,
            ),
          );
        })
        .catchError((_) {});
  }

  Future<void> _restoreExportSettings() async {
    final project = widget.project;
    if (project == null) return;
    final engine = ref.read(stitchEngineProvider);
    if (engine.availability != EngineAvailability.ready) return;
    try {
      final descriptor = await engine.loadProject(project.id);
      if (!mounted || widget.project?.id != project.id) return;
      final supportsSliced = ref
          .read(platformServicesProvider)
          .supports(PlatformCapability.canExportSlicedImages);
      if (descriptor.savedExportFormat != ExportFormat.slicedPng ||
          supportsSliced) {
        ref.read(exportFormatProvider.notifier).state =
            descriptor.savedExportFormat;
      }
      ref.read(exportQualityProvider.notifier).state = descriptor
          .savedExportQuality
          .toDouble();
      ref.read(includeBordersProvider.notifier).state =
          descriptor.savedIncludeBorders;
      ref.read(flattenAnnotationsProvider.notifier).state =
          descriptor.savedFlattenAnnotations;
      ref.read(exportMaxDimensionProvider.notifier).state =
          descriptor.savedMaxDimension ?? 0;
      ref.read(exportSliceHeightProvider.notifier).state =
          descriptor.savedSliceHeight ?? 0;
      setState(() => _descriptor = descriptor);
    } catch (_) {
      // Export remains available with defaults if saved settings cannot load.
    }
  }

  List<String> _deletableOriginalReferences(PlatformServiceBundle services) {
    final deletion = services.deleteOriginalAssetsService;
    if (deletion == null) return const [];
    final references = <String>{};
    for (final source in _descriptor?.sources ?? const []) {
      final reference = source.originalReference;
      if (source.sourcePlatform == services.platform.name &&
          reference != null &&
          deletion.canDeleteReference(reference)) {
        references.add(reference);
      }
    }
    return references.toList(growable: false);
  }

  Future<void> _deleteOriginals(
    PlatformServiceBundle services,
    List<String> references,
  ) async {
    if (_deletingOriginals || references.isEmpty) return;
    setState(() => _deletingOriginals = true);
    try {
      final approved = await services.deleteOriginalAssetsService!
          .requestDeletion(references);
      if (!mounted || !approved) return;
      setState(() => _deletedOriginalCount = references.length);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(
              context,
            ).exportOriginalsMovedToTrash(references.length),
          ),
        ),
      );
    } on PlatformServiceException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(
              context,
            ).exportDestinationErrorWithDetail(error.message),
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).homePlatformActionFailed),
        ),
      );
    } finally {
      if (mounted) setState(() => _deletingOriginals = false);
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
    final sharedOperation = ref.watch(processingOperationProvider);
    final operation = exportState.projectId == project?.id
        ? exportState.operation
        : const OperationStatus();
    final engine = ref.watch(stitchEngineProvider);
    final services = ref.watch(platformServicesProvider);
    final supportedFormats =
        services.supports(PlatformCapability.canExportSlicedImages)
        ? ExportFormat.values
        : ExportFormat.values
              .where((item) => item != ExportFormat.slicedPng)
              .toList(growable: false);
    final hasDestinationService = format == ExportFormat.slicedPng
        ? services.slicedExportDestinationService != null
        : services.exportDestinationService != null;
    final canExport =
        project != null &&
        engine.availability == EngineAvailability.ready &&
        hasDestinationService &&
        !exportState.busy &&
        !_deletingOriginals &&
        !sharedOperation.canCancel;
    final deletableReferences =
        exportState.completed &&
            exportState.projectId == project?.id &&
            _deletedOriginalCount == null &&
            services.supports(PlatformCapability.canDeleteOriginalAssets)
        ? _deletableOriginalReferences(services)
        : const <String>[];
    final resultPath = exportState.slicedReceipt == null
        ? exportState.destination
        : exportState.slicedReceipt!.sliceReferences.first;
    final docWidth =
        _descriptor?.canvasWidth ?? _descriptor?.documentWidth ?? 0;
    final docHeight =
        _descriptor?.canvasHeight ?? _descriptor?.documentHeight ?? 0;
    final jpegLimitExceeded =
        exportState.errorCode == 'jpegDimensionLimit' ||
        (format == ExportFormat.jpeg &&
            (maxDimension == 0 || maxDimension > _jpegAxisLimit) &&
            (docWidth > _jpegAxisLimit || docHeight > _jpegAxisLimit));
    final webpLimitExceeded =
        !jpegLimitExceeded &&
        (exportState.errorCode == 'webpDimensionLimit' ||
            (format == ExportFormat.webp &&
                (maxDimension == 0 || maxDimension > _webpAxisLimit) &&
                (docWidth > _webpAxisLimit || docHeight > _webpAxisLimit)));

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
          final expanded = constraints.maxWidth >= StitcherBreakpoints.expanded;
          final preview = _ExportPreview(
            path: _previewPath,
            loading: _previewLoading,
            error: _previewError,
            onRetry: _requestPreview,
          );
          final options = _ExportPresetsBar(
            presets: _presets,
            selectedPresetId: _selectedPresetId,
            onPresetSelected: _applyExportPreset,
            onSavePreset: _saveCurrentPreset,
            onDeletePreset: _deleteSelectedPreset,
            enabled: !exportState.busy && !sharedOperation.canCancel,
          );
          final exportOptions = _ExportOptions(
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
              _persistExportSettings();
            },
            onQualityChanged: (value) {
              ref.read(exportQualityProvider.notifier).state = value;
              _persistExportSettings();
            },
            onIncludeBordersChanged: (value) {
              ref.read(includeBordersProvider.notifier).state = value;
              _persistExportSettings();
            },
            onFlattenAnnotationsChanged: (value) {
              ref.read(flattenAnnotationsProvider.notifier).state = value;
              _persistExportSettings();
            },
            onMaxDimensionChanged: (value) {
              ref.read(exportMaxDimensionProvider.notifier).state = value;
              _persistExportSettings();
            },
            onSliceHeightChanged: (value) {
              ref.read(exportSliceHeightProvider.notifier).state = value;
              _persistExportSettings();
            },
          );

          return ConstrainedContent(
            maxWidth: 1100,
            padding: EdgeInsets.all(expanded ? 24 : 16),
            child: ListView(
              key: const Key('export-scroll'),
              children: [
                options,
                const SizedBox(height: 8),
                if (!canExport) ...[
                  StatusBanner(
                    title: project == null
                        ? strings.exportCreateProjectBeforeExporting
                        : strings.exportUnavailable,
                    message: project == null
                        ? strings.exportReviewedSelectionNotProject
                        : !hasDestinationService
                        ? strings.exportDestinationUnavailable
                        : EngineStatusLabel.localized(
                            engine.availability,
                            () => strings.composerEngineReady,
                            () => strings.composerEngineUnavailable,
                          ),
                    icon: Icons.download_for_offline_outlined,
                    liveRegion: false,
                  ),
                  const SizedBox(height: 16),
                ],
                if (exportState.errorMessage case final String message) ...[
                  StatusBanner(
                    key: const Key('export-error'),
                    title: strings.exportProblemTitle,
                    message: message,
                    icon: Icons.error_outline,
                    isError: true,
                  ),
                  const SizedBox(height: 16),
                ],
                if (jpegLimitExceeded || webpLimitExceeded) ...[
                  _DimensionLimitRecommendations(
                    key: Key(
                      webpLimitExceeded
                          ? 'export-webp-limit-card'
                          : 'export-jpeg-limit-card',
                    ),
                    title: webpLimitExceeded
                        ? strings.exportWebpDimensionLimitTitle
                        : strings.exportJpegDimensionLimitTitle,
                    message: _descriptor == null
                        ? null
                        : webpLimitExceeded
                        ? strings.exportWebpDimensionLimitMessage(
                            docWidth,
                            docHeight,
                          )
                        : strings.exportJpegDimensionLimitMessage(
                            docWidth,
                            docHeight,
                          ),
                    canSlice: services.supports(
                      PlatformCapability.canExportSlicedImages,
                    ),
                    onSwitchToSlices: () {
                      ref.read(exportFormatProvider.notifier).state =
                          ExportFormat.slicedPng;
                      _persistExportSettings();
                    },
                    onSwitchToPdf: () {
                      ref.read(exportFormatProvider.notifier).state =
                          ExportFormat.pdf;
                      _persistExportSettings();
                    },
                    onScaleDown: () {
                      final safeDimension = webpLimitExceeded
                          ? _webpSafeMaxDimension
                          : _jpegSafeMaxDimension;
                      ref.read(exportMaxDimensionProvider.notifier).state =
                          safeDimension;
                      _persistExportSettings();
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            webpLimitExceeded
                                ? strings.exportWebpScaledTo(safeDimension)
                                : strings.exportJpegScaledTo(safeDimension),
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                ],
                if (expanded)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: preview),
                      const SizedBox(width: 20),
                      Expanded(child: exportOptions),
                    ],
                  )
                else ...[
                  preview,
                  const SizedBox(height: 16),
                  exportOptions,
                ],
                const SizedBox(height: 20),
                if (operation.phase != OperationPhase.idle) ...[
                  _OperationProgress(
                    status: operation,
                    onCancel: operation.canCancel && !exportState.finalizing
                        ? () async {
                            await ref
                                .read(exportControllerProvider.notifier)
                                .cancel(engine);
                          }
                        : null,
                  ),
                  const SizedBox(height: 16),
                ],
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (exportState.completed &&
                        exportState.projectId == project?.id)
                      const SizedBox.shrink(key: Key('export-completed')),
                    if (exportState.completed &&
                        exportState.projectId == project?.id)
                      if (resultPath case final String path) ...[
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
                        if (exportState.slicedReceipt == null &&
                            services.supports(PlatformCapability.canShareFiles))
                          OutlinedButton.icon(
                            onPressed: () => runPlatformAction(
                              () => services.shareService!.shareFile(path),
                            ),
                            icon: const Icon(Icons.share_outlined),
                            label: Text(strings.exportShare),
                          ),
                        if (deletableReferences.isNotEmpty)
                          TextButton.icon(
                            onPressed: _deletingOriginals
                                ? null
                                : () => _deleteOriginals(
                                    services,
                                    deletableReferences,
                                  ),
                            icon: _deletingOriginals
                                ? const SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.delete_outline),
                            label: Text(
                              strings.exportMoveOriginalsToTrash(
                                deletableReferences.length,
                              ),
                            ),
                          ),
                      ],
                    Tooltip(
                      message: canExport
                          ? strings.exportChooseDestinationTooltip
                          : strings.exportUnavailableTooltip,
                      child: FilledButton.icon(
                        key: const Key('export-button'),
                        onPressed: !canExport
                            ? null
                            : () async {
                                await ref
                                    .read(exportControllerProvider.notifier)
                                    .start(
                                      project: project,
                                      format: format,
                                      engine: engine,
                                      destinationService:
                                          services.exportDestinationService,
                                      slicedDestinationService: services
                                          .slicedExportDestinationService,
                                      strings: strings,
                                      options: ExportOptions(
                                        quality: quality.round(),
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
        errorBuilder: (context, error, stack) => PreviewMessage.withRetry(
          message: strings.exportPreviewFileUnavailable,
          retryLabel: strings.commonRetry,
          onRetry: onRetry,
        ),
      );
    } else {
      content = PreviewMessage.withRetry(
        message: loading
            ? strings.exportRenderingPreview
            : error ?? strings.exportPreviewUnavailable,
        loading: loading,
        retryLabel: strings.commonRetry,
        onRetry: onRetry,
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                strings.exportPreviewTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: 12),
            AspectRatio(
              aspectRatio: 4 / 3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLowest,
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outline,
                  ),
                  borderRadius: BorderRadius.circular(
                    StitcherTokens.radiusControl,
                  ),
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

class _ExportPresetsBar extends StatelessWidget {
  final List<ExportPreset> presets;
  final String? selectedPresetId;
  final bool enabled;
  final ValueChanged<ExportPreset> onPresetSelected;
  final VoidCallback onSavePreset;
  final VoidCallback onDeletePreset;

  const _ExportPresetsBar({
    required this.presets,
    required this.selectedPresetId,
    required this.enabled,
    required this.onPresetSelected,
    required this.onSavePreset,
    required this.onDeletePreset,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final selected = presets
        .where((preset) => preset.id == selectedPresetId)
        .firstOrNull;
    return Material(
      color: colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(StitcherTokens.radiusPanel),
        side: BorderSide(color: colors.outline),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.bookmark_outline,
                size: 18,
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: DropdownButtonHideUnderline(
                child: DropdownButton<ExportPreset>(
                  key: const Key('export-presets-dropdown'),
                  isExpanded: true,
                  hint: Text(strings.exportPresetsHint),
                  value: selected,
                  items: [
                    for (final preset in presets)
                      DropdownMenuItem(
                        value: preset,
                        child: Text(
                          preset.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: enabled
                      ? (preset) {
                          if (preset != null) onPresetSelected(preset);
                        }
                      : null,
                ),
              ),
            ),
            IconButton(
              key: const Key('export-preset-save'),
              tooltip: strings.exportPresetSaveTooltip,
              onPressed: enabled ? onSavePreset : null,
              icon: const Icon(Icons.add),
            ),
            IconButton(
              key: const Key('export-preset-delete'),
              tooltip: strings.exportPresetDeleteTooltip,
              onPressed: enabled && selected != null ? onDeletePreset : null,
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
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
            Semantics(
              header: true,
              child: Text(
                strings.exportFormatTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: 12),
            if (compact)
              DropdownButtonFormField<ExportFormat>(
                key: const Key('export-format-selector'),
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
                      child: Text(
                        _formatLabel(strings, option),
                        key: Key('export-format-option:${option.name}'),
                      ),
                    ),
                ],
              )
            else
              SegmentedButton<ExportFormat>(
                key: const Key('export-format-segments'),
                showSelectedIcon: false,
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
              Text(
                strings.exportJpegQuality(quality.round()),
                style: StitcherTypography.tabular(
                  Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              Slider(
                key: const Key('export-jpeg-quality'),
                value: quality,
                min: 10,
                max: 100,
                divisions: 18,
                label: strings.commonPercent(quality.round()),
                onChanged: onQualityChanged,
              ),
            ],
            if (format == ExportFormat.webp ||
                format == ExportFormat.pdf ||
                format == ExportFormat.slicedPng) ...[
              const SizedBox(height: 16),
              Text(switch (format) {
                ExportFormat.webp => strings.exportWebpDescription,
                ExportFormat.pdf => strings.exportPdfDescription,
                ExportFormat.slicedPng => strings.exportSlicedPngDescription,
                _ => '',
              }),
            ],
            const SizedBox(height: 16),
            DropdownButtonFormField<int>(
              key: const Key('export-max-dimension'),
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
              key: const Key('export-slice-height'),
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
                    child: Text(
                      strings.commonPixelValue(height),
                      key: Key('export-slice-height-option:$height'),
                    ),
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

class _DimensionLimitRecommendations extends StatelessWidget {
  final String title;
  final String? message;
  final bool canSlice;
  final VoidCallback onSwitchToSlices;
  final VoidCallback onSwitchToPdf;
  final VoidCallback onScaleDown;

  const _DimensionLimitRecommendations({
    super.key,
    required this.title,
    required this.message,
    required this.canSlice,
    required this.onSwitchToSlices,
    required this.onSwitchToPdf,
    required this.onScaleDown,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    return Card(
      color: colors.errorContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(StitcherTokens.radiusPanel),
        side: BorderSide(color: colors.error),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                ExcludeSemantics(
                  child: Icon(
                    Icons.photo_size_select_large,
                    color: colors.onErrorContainer,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ),
            if (message != null) ...[
              const SizedBox(height: 8),
              Text(message!, style: TextStyle(color: colors.onErrorContainer)),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (canSlice)
                  ActionChip(
                    avatar: const Icon(Icons.grid_view, size: 18),
                    label: Text(strings.exportJpegRecommendSlices),
                    onPressed: onSwitchToSlices,
                  ),
                ActionChip(
                  avatar: const Icon(Icons.picture_as_pdf, size: 18),
                  label: Text(strings.exportJpegRecommendPdf),
                  onPressed: onSwitchToPdf,
                ),
                ActionChip(
                  avatar: const Icon(Icons.zoom_out_map, size: 18),
                  label: Text(strings.exportJpegRecommendScale),
                  onPressed: onScaleDown,
                ),
              ],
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
      key: Key('export-operation:${status.phase.name}'),
      container: true,
      liveRegion: true,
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
                          ExcludeSemantics(
                            child: Icon(
                              status.phase == OperationPhase.succeeded
                                  ? Icons.check_circle_outline
                                  : Icons.info_outline,
                            ),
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
                        duration: StitcherMotion.duration(
                          context,
                          StitcherMotion.standard,
                        ),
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
      ExportFormat.webp => strings.exportFormatWebp,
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

String _extension(ExportFormat format) => switch (format) {
  ExportFormat.png => 'png',
  ExportFormat.jpeg => 'jpg',
  ExportFormat.webp => 'webp',
  ExportFormat.pdf => 'pdf',
  ExportFormat.slicedPng => 'png',
};

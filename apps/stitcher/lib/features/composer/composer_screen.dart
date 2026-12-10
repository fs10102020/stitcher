import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/operation_consumer.dart';
import '../../application/persistence/app_index_repository.dart';
import '../../application/providers.dart';
import '../../design/tokens.dart';
import '../../design/widgets/app_scaffold.dart';
import '../annotation_editor/annotation_editor_screen.dart';
import '../export/export_screen.dart';
import '../seam_editor/seam_editor_screen.dart';
import '../shared/desktop_image_drop_region.dart';

class ComposerScreen extends ConsumerStatefulWidget {
  final ProjectSummary? project;
  final List<PlatformAsset> draftSources;
  final ProjectDescriptor? descriptor;
  final bool recoveredFromBackup;

  const ComposerScreen({
    super.key,
    this.project,
    this.draftSources = const [],
    this.descriptor,
    this.recoveredFromBackup = false,
  });

  @override
  ConsumerState<ComposerScreen> createState() => _ComposerScreenState();
}

class _ComposerScreenState extends ConsumerState<ComposerScreen> {
  final TransformationController _transformController =
      TransformationController();
  final _PreviewViewport _previewViewport = _PreviewViewport();
  CompositionMode _mode = CompositionMode.smartVertical;
  String? _modeError;
  late ProjectSummary? _project;
  late ProjectDescriptor? _descriptor;
  late List<PlatformAsset> _draftSources;
  bool _dropBusy = false;
  String? _dropError;
  bool _sourceOrderBusy = false;
  String? _sourceOrderError;
  int _previewRevision = 0;
  OperationConsumer<OperationStatus>? _analysisConsumer;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _project = widget.project;
    _descriptor = widget.descriptor;
    _draftSources = List.of(widget.draftSources);
    _mode = widget.descriptor?.compositionMode ?? CompositionMode.smartVertical;
  }

  @override
  void dispose() {
    _disposed = true;
    _transformController.dispose();
    unawaited(_analysisConsumer?.cancel().catchError((Object _) {}));
    super.dispose();
  }

  Future<void> _openSeams() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            SeamEditorScreen(project: _project, descriptor: _descriptor),
      ),
    );
    await _refreshDescriptorAndPreview();
  }

  Future<void> _openAnnotations() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AnnotationEditorScreen(project: _project),
      ),
    );
    if (mounted) setState(() => _previewRevision += 1);
  }

  Future<void> _openExport() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ExportScreen(project: _project)),
    );
  }

  Future<void> _openCrop() async {
    final strings = AppLocalizations.of(context);
    final project = _project;
    final descriptor = _descriptor;
    if (project == null || descriptor == null) {
      if (!mounted) return;
      setState(() => _modeError = strings.composerCreateBeforeCropping);
      return;
    }
    final fullCanvas = CropRect(
      x: 0,
      y: 0,
      width: descriptor.documentWidth,
      height: descriptor.documentHeight,
    );
    final selection = await showDialog<_CropSelection>(
      context: context,
      builder: (context) => _CropDialog(
        canvasWidth: descriptor.documentWidth,
        canvasHeight: descriptor.documentHeight,
        initialCrop: descriptor.crop ?? fullCanvas,
      ),
    );
    if (selection == null || !mounted) return;
    try {
      final updated = await ref
          .read(stitchEngineProvider)
          .updateCrop(project.id, selection.crop);
      if (!mounted) return;
      _transformController.value = Matrix4.identity();
      setState(() {
        _descriptor = updated;
        _modeError = null;
        _previewRevision += 1;
      });
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() => _modeError = _composerEngineError(strings, error));
    } on EngineUnavailableException {
      if (!mounted) return;
      setState(() => _modeError = strings.composerEngineUnavailable);
    }
  }

  Future<void> _reorderSources(int oldIndex, int newIndex) async {
    final sources = _descriptor?.sources;
    if (sources == null ||
        sources.length < 2 ||
        _sourceOrderBusy ||
        _dropBusy) {
      return;
    }
    if (oldIndex == newIndex ||
        oldIndex < 0 ||
        oldIndex >= sources.length ||
        newIndex < 0 ||
        newIndex >= sources.length) {
      return;
    }
    final reordered = [...sources];
    final source = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, source);
    await _applySourceOrder([for (final item in reordered) item.sourceId]);
  }

  Future<void> _openSourceOrder() async {
    final strings = AppLocalizations.of(context);
    final descriptor = _descriptor;
    if (_dropBusy) return;
    if (descriptor == null || descriptor.sources.length < 2) {
      setState(() {
        _sourceOrderError = descriptor == null
            ? strings.composerCreateBeforeReordering
            : strings.composerNeedTwoSourcesToReorder;
      });
      return;
    }
    final selected = await showDialog<List<String>>(
      context: context,
      builder: (context) => _SourceOrderDialog(sources: descriptor.sources),
    );
    if (selected == null || !mounted) return;
    await _applySourceOrder(selected);
  }

  Future<void> _applySourceOrder(List<String> orderedSourceIds) async {
    final strings = AppLocalizations.of(context);
    final project = _project;
    final previous = _descriptor;
    if (project == null || previous == null || _sourceOrderBusy || _dropBusy) {
      return;
    }
    setState(() {
      _sourceOrderBusy = true;
      _sourceOrderError = null;
    });
    final operations = ref.read(processingOperationProvider.notifier);
    final projectList = ref.read(projectListProvider.notifier);
    final engine = ref.read(stitchEngineProvider);
    final enableFloatingDetection = ref.read(floatingUiRemovalEnabledProvider);
    final mode = _mode;
    OperationConsumer<OperationStatus>? analysisConsumer;
    try {
      var descriptor = await engine.reorderProjectSources(
        project.id,
        orderedSourceIds,
      );
      if (mounted) {
        setState(() {
          _descriptor = descriptor;
          _previewRevision += 1;
        });
      }
      await projectList.addOrReplace(
        ProjectSummary(
          id: project.id,
          displayName: project.displayName,
          projectPath: project.projectPath,
          thumbnailPath: project.thumbnailPath,
          lastOpenedAtUtc: DateTime.now().toUtc(),
          sourceCount: descriptor.sourceCount,
        ),
        processingState: ProjectProcessingState.analyzing,
      );

      if (mode == CompositionMode.smartVertical &&
          descriptor.sources.length > 1) {
        final consumer = analysisConsumer = OperationConsumer<OperationStatus>(
          stream: engine.analyzeProject(
            project.id,
            options: AnalyzeOptions(
              enableFloatingDetection: enableFloatingDetection,
            ),
          ),
          cancelOperation: engine.cancelOperation,
          statusOf: (status) => status,
          onValue: (_) {},
          onStatus: operations.update,
          incompleteCode: 'reorder_analysis_incomplete',
          incompleteMessage: 'Source reorder analysis ended without a result.',
        );
        _analysisConsumer = consumer;
        if (_disposed) unawaited(consumer.cancel().catchError((Object _) {}));
        try {
          await consumer.future;
        } finally {
          if (identical(_analysisConsumer, consumer)) _analysisConsumer = null;
        }
        descriptor = await engine.loadProject(project.id);
        if (mounted) {
          setState(() {
            _descriptor = descriptor;
            _previewRevision += 1;
          });
        }
        await projectList.addOrReplace(
          ProjectSummary(
            id: project.id,
            displayName: project.displayName,
            projectPath: project.projectPath,
            thumbnailPath: project.thumbnailPath,
            lastOpenedAtUtc: DateTime.now().toUtc(),
            sourceCount: descriptor.sourceCount,
          ),
          processingState: ProjectProcessingState.ready,
        );
      } else {
        await projectList.addOrReplace(
          ProjectSummary(
            id: project.id,
            displayName: project.displayName,
            projectPath: project.projectPath,
            thumbnailPath: project.thumbnailPath,
            lastOpenedAtUtc: DateTime.now().toUtc(),
            sourceCount: descriptor.sourceCount,
          ),
          processingState: ProjectProcessingState.ready,
        );
      }

      if (mounted && previous.crop != null && descriptor.crop == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings.composerReorderCropReset)),
        );
      }
    } on StitchEngineException catch (error) {
      if (error.code != 'operation_cancelled' &&
          error.code != 'operationCancelled') {
        await _markProjectProcessingFailed(project, projectList);
      }
      if (mounted) {
        setState(
          () => _sourceOrderError = _composerEngineError(strings, error),
        );
      }
    } on EngineUnavailableException {
      await _markProjectProcessingFailed(project, projectList);
      if (mounted) {
        setState(() => _sourceOrderError = strings.composerEngineUnavailable);
      }
    } catch (_) {
      await _markProjectProcessingFailed(project, projectList);
      if (mounted) {
        setState(() => _sourceOrderError = strings.composerReorderSaveFailed);
      }
    } finally {
      operations.resetIf(analysisConsumer?.operationId);
      if (mounted) setState(() => _sourceOrderBusy = false);
    }
  }

  Future<void> _markProjectProcessingFailed(
    ProjectSummary project,
    ProjectListController projectList,
  ) async {
    final descriptor = _descriptor;
    try {
      await projectList.addOrReplace(
        ProjectSummary(
          id: project.id,
          displayName: project.displayName,
          projectPath: project.projectPath,
          thumbnailPath: project.thumbnailPath,
          lastOpenedAtUtc: DateTime.now().toUtc(),
          sourceCount: descriptor?.sourceCount ?? project.sourceCount,
        ),
        processingState: ProjectProcessingState.failed,
      );
    } catch (_) {
      // The primary operation error is more useful than a disposable-index
      // write failure, which bootstrap will reconcile on the next launch.
    }
  }

  /// Saving the composed document means choosing an export destination; the
  /// portable project itself is already atomically saved after every edit.
  Future<void> _saveAsFromMenu() => _openExport();

  void _closeProjectFromMenu() {
    ref.read(currentProjectProvider.notifier).state = null;
    Navigator.of(context).maybePop();
  }

  Future<void> _setCompositionMode(CompositionMode mode) async {
    final strings = AppLocalizations.of(context);
    final previousMode = _mode;
    setState(() {
      _mode = mode;
      _modeError = null;
    });
    final project = _project;
    if (project == null) return;
    try {
      final descriptor = await ref
          .read(stitchEngineProvider)
          .setCompositionMode(project.id, mode);
      if (!mounted) return;
      setState(() {
        _descriptor = descriptor;
        _previewRevision += 1;
      });
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() {
        _mode = previousMode;
        _modeError = _composerEngineError(strings, error);
      });
    } on EngineUnavailableException {
      if (!mounted) return;
      setState(() {
        _mode = previousMode;
        _modeError = strings.composerEngineUnavailable;
      });
    }
  }

  Future<void> _refreshDescriptorAndPreview() async {
    final project = _project;
    if (project == null || !mounted) return;
    try {
      final descriptor = await ref
          .read(stitchEngineProvider)
          .loadProject(project.id);
      if (!mounted) return;
      setState(() {
        _descriptor = descriptor;
        _previewRevision += 1;
      });
    } catch (_) {
      if (mounted) setState(() => _previewRevision += 1);
    }
  }

  Future<void> _importDroppedPaths(List<String> paths) async {
    final strings = AppLocalizations.of(context);
    if (_dropBusy || _sourceOrderBusy || paths.isEmpty) return;
    final services = ref.read(platformServicesProvider);
    final importer = services.externalFileImportService;
    if (importer == null) return;
    final operations = ref.read(processingOperationProvider.notifier);
    final projectList = ref.read(projectListProvider.notifier);
    final engine = ref.read(stitchEngineProvider);
    final copySourcesIntoProject = ref.read(copySourcesIntoProjectProvider);
    final enableFloatingDetection = ref.read(floatingUiRemovalEnabledProvider);
    OperationConsumer<OperationStatus>? analysisConsumer;
    setState(() {
      _dropBusy = true;
      _dropError = null;
    });
    try {
      final assets = await importer.importPaths(paths);
      if (assets.isEmpty) {
        throw PlatformServiceException(
          code: 'dropped_images_missing',
          message: strings.importDropHint,
        );
      }
      final project = _project;
      if (project == null) {
        if (!mounted) {
          try {
            await services.temporaryAssetService?.releaseTemporaryAssets([
              for (final asset in assets)
                if (asset.isTemporary) asset.localPath,
            ]);
          } catch (_) {
            // Dropped temporary assets are cache-owned and cleanup is best effort.
          }
          return;
        }
        final merged = <String, PlatformAsset>{
          for (final asset in _draftSources) asset.localPath: asset,
          for (final asset in assets) asset.localPath: asset,
        };
        setState(() => _draftSources = merged.values.toList(growable: false));
        return;
      }

      final temporaryPaths = [
        for (final asset in assets)
          if (asset.isTemporary) asset.localPath,
      ];
      final copySources = copySourcesIntoProject || temporaryPaths.isNotEmpty;
      var descriptor = await engine.addProjectSources(project.id, [
        for (final asset in assets) _sourceDraft(asset),
      ], copySourcesIntoProject: copySources);
      await projectList.addOrReplace(
        ProjectSummary(
          id: project.id,
          displayName: project.displayName,
          projectPath: project.projectPath,
          thumbnailPath: project.thumbnailPath,
          lastOpenedAtUtc: DateTime.now().toUtc(),
          sourceCount: descriptor.sourceCount,
        ),
        processingState: ProjectProcessingState.analyzing,
      );
      final consumer = analysisConsumer = OperationConsumer<OperationStatus>(
        stream: engine.analyzeProject(
          project.id,
          options: AnalyzeOptions(
            enableFloatingDetection: enableFloatingDetection,
          ),
        ),
        cancelOperation: engine.cancelOperation,
        statusOf: (status) => status,
        onValue: (_) {},
        onStatus: operations.update,
        incompleteCode: 'analysis_incomplete',
        incompleteMessage: 'Source analysis ended without a result.',
      );
      _analysisConsumer = consumer;
      if (_disposed) unawaited(consumer.cancel().catchError((Object _) {}));
      try {
        await consumer.future;
      } finally {
        if (identical(_analysisConsumer, consumer)) _analysisConsumer = null;
      }
      descriptor = await engine.loadProject(project.id);
      final updated = ProjectSummary(
        id: project.id,
        displayName: project.displayName,
        projectPath: project.projectPath,
        thumbnailPath: project.thumbnailPath,
        lastOpenedAtUtc: DateTime.now().toUtc(),
        sourceCount: descriptor.sourceCount,
      );
      await projectList.addOrReplace(
        updated,
        processingState: ProjectProcessingState.ready,
      );
      if (mounted) ref.read(currentProjectProvider.notifier).state = updated;
      if (temporaryPaths.isNotEmpty && services.temporaryAssetService != null) {
        try {
          await services.temporaryAssetService!.releaseTemporaryAssets(
            temporaryPaths,
          );
        } catch (_) {
          // Durable project copies exist; cache cleanup is best effort.
        }
      }
      operations.resetIf(analysisConsumer.operationId);
      if (mounted) {
        setState(() {
          _project = updated;
          _descriptor = descriptor;
          _previewRevision += 1;
        });
      }
    } on PlatformServiceException catch (error) {
      if (mounted) {
        setState(() => _dropError = _composerPlatformError(strings, error));
      }
    } on StitchEngineException catch (error) {
      if (mounted) {
        setState(() => _dropError = _composerEngineError(strings, error));
      }
    } on EngineUnavailableException {
      if (mounted) {
        setState(() => _dropError = strings.composerEngineUnavailable);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _dropError = strings.composerDropImportFailed);
      }
    } finally {
      operations.resetIf(analysisConsumer?.operationId);
      if (mounted) setState(() => _dropBusy = false);
    }
  }

  void _zoomBy(double factor, {Offset? focalPoint}) {
    final current = _transformController.value.getMaxScaleOnAxis();
    if (!current.isFinite || current <= 0) return;
    final next = (current * factor).clamp(0.125, 4.0).toDouble();
    if ((next - current).abs() < 0.001) return;
    final scaleFactor = next / current;
    final focal =
        focalPoint ??
        Offset(
          _previewViewport.size.width / 2,
          _previewViewport.size.height / 2,
        );
    final nextMatrix = _transformController.value.clone();
    final zoomAroundFocal = Matrix4.identity()
      ..translateByDouble(focal.dx, focal.dy, 0, 1)
      ..scaleByDouble(scaleFactor, scaleFactor, 1, 1)
      ..translateByDouble(-focal.dx, -focal.dy, 0, 1);
    _transformController.value = zoomAroundFocal * nextMatrix;
  }

  void _zoomIn() => _zoomBy(1.25);

  void _zoomOut() => _zoomBy(0.8);

  void _zoomReset() => _transformController.value = Matrix4.identity();

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final engine = ref.watch(stitchEngineProvider);
    final services = ref.watch(platformServicesProvider);
    final memoryBudgetMiB = ref.watch(memoryBudgetMiBProvider);
    final title = _project?.displayName ?? strings.importReviewSelection;
    final screenExpanded =
        MediaQuery.sizeOf(context).width >= StitcherBreakpoints.expanded;
    return DesktopImageDropRegion(
      enabled:
          services.supports(PlatformCapability.canImportDroppedFiles) &&
          !_dropBusy &&
          !_sourceOrderBusy,
      dropTargetService: services.fileDropTargetService,
      onPaths: _importDroppedPaths,
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true):
              _SaveAsIntent(),
          SingleActivator(LogicalKeyboardKey.keyE, control: true):
              _ExportIntent(),
          SingleActivator(LogicalKeyboardKey.keyW, control: true):
              _CloseProjectIntent(),
          SingleActivator(LogicalKeyboardKey.digit1, control: true):
              _SeamsIntent(),
          SingleActivator(LogicalKeyboardKey.digit2, control: true):
              _AnnotationsIntent(),
          SingleActivator(LogicalKeyboardKey.digit3, control: true):
              _CropIntent(),
          SingleActivator(LogicalKeyboardKey.equal, control: true):
              _ZoomInIntent(),
          SingleActivator(LogicalKeyboardKey.add, control: true):
              _ZoomInIntent(),
          SingleActivator(LogicalKeyboardKey.numpadAdd, control: true):
              _ZoomInIntent(),
          SingleActivator(LogicalKeyboardKey.minus, control: true):
              _ZoomOutIntent(),
          SingleActivator(LogicalKeyboardKey.numpadSubtract, control: true):
              _ZoomOutIntent(),
          SingleActivator(LogicalKeyboardKey.digit0, control: true):
              _ZoomResetIntent(),
          SingleActivator(LogicalKeyboardKey.numpad0, control: true):
              _ZoomResetIntent(),
        },
        child: Actions(
          actions: {
            _SaveAsIntent: CallbackAction<_SaveAsIntent>(
              onInvoke: (_) => _saveAsFromMenu(),
            ),
            _ExportIntent: CallbackAction<_ExportIntent>(
              onInvoke: (_) => _openExport(),
            ),
            _SeamsIntent: CallbackAction<_SeamsIntent>(
              onInvoke: (_) => _openSeams(),
            ),
            _AnnotationsIntent: CallbackAction<_AnnotationsIntent>(
              onInvoke: (_) => _openAnnotations(),
            ),
            _CropIntent: CallbackAction<_CropIntent>(
              onInvoke: (_) => _openCrop(),
            ),
            _ZoomInIntent: CallbackAction<_ZoomInIntent>(
              onInvoke: (_) {
                _zoomIn();
                return null;
              },
            ),
            _ZoomOutIntent: CallbackAction<_ZoomOutIntent>(
              onInvoke: (_) {
                _zoomOut();
                return null;
              },
            ),
            _ZoomResetIntent: CallbackAction<_ZoomResetIntent>(
              onInvoke: (_) {
                _zoomReset();
                return null;
              },
            ),
            _CloseProjectIntent: CallbackAction<_CloseProjectIntent>(
              onInvoke: (_) {
                _closeProjectFromMenu();
                return null;
              },
            ),
          },
          child: Focus(
            autofocus: true,
            child: Column(
              children: [
                if (screenExpanded)
                  SafeArea(
                    bottom: false,
                    child: SizedBox(
                      width: double.infinity,
                      child: MenuBar(
                        children: [
                          SubmenuButton(
                            menuChildren: [
                              MenuItemButton(
                                onPressed: _saveAsFromMenu,
                                shortcut: const SingleActivator(
                                  LogicalKeyboardKey.keyS,
                                  control: true,
                                  shift: true,
                                ),
                                child: Text(strings.composerSaveAsMenu),
                              ),
                              MenuItemButton(
                                onPressed: _openExport,
                                shortcut: const SingleActivator(
                                  LogicalKeyboardKey.keyE,
                                  control: true,
                                ),
                                child: Text(strings.composerExportMenu),
                              ),
                              MenuItemButton(
                                onPressed: _closeProjectFromMenu,
                                shortcut: const SingleActivator(
                                  LogicalKeyboardKey.keyW,
                                  control: true,
                                ),
                                child: Text(strings.composerCloseProjectMenu),
                              ),
                            ],
                            child: Text(strings.composerFileMenu),
                          ),
                          SubmenuButton(
                            menuChildren: [
                              MenuItemButton(
                                onPressed: _openSeams,
                                shortcut: const SingleActivator(
                                  LogicalKeyboardKey.digit1,
                                  control: true,
                                ),
                                child: Text(strings.composerSeams),
                              ),
                              MenuItemButton(
                                onPressed: _openAnnotations,
                                shortcut: const SingleActivator(
                                  LogicalKeyboardKey.digit2,
                                  control: true,
                                ),
                                child: Text(strings.composerAnnotate),
                              ),
                              MenuItemButton(
                                onPressed: _openCrop,
                                shortcut: const SingleActivator(
                                  LogicalKeyboardKey.digit3,
                                  control: true,
                                ),
                                child: Text(strings.composerCrop),
                              ),
                              MenuItemButton(
                                onPressed: _openSourceOrder,
                                child: Text(
                                  strings.composerReorderSourcesTitle,
                                ),
                              ),
                            ],
                            child: Text(strings.composerEditMenu),
                          ),
                          SubmenuButton(
                            menuChildren: [
                              MenuItemButton(
                                onPressed: _zoomIn,
                                shortcut: const SingleActivator(
                                  LogicalKeyboardKey.equal,
                                  control: true,
                                ),
                                child: Text(strings.composerZoomIn),
                              ),
                              MenuItemButton(
                                onPressed: _zoomOut,
                                shortcut: const SingleActivator(
                                  LogicalKeyboardKey.minus,
                                  control: true,
                                ),
                                child: Text(strings.composerZoomOut),
                              ),
                              MenuItemButton(
                                onPressed: _zoomReset,
                                shortcut: const SingleActivator(
                                  LogicalKeyboardKey.digit0,
                                  control: true,
                                ),
                                child: Text(strings.composerZoomReset),
                              ),
                            ],
                            child: Text(strings.composerViewMenu),
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: AppScaffold(
                    title: title,
                    actions: [
                      if (!screenExpanded)
                        PopupMenuButton<CompositionMode>(
                          key: const Key('composer-mode-menu'),
                          tooltip: strings.composerCompositionLayoutTooltip,
                          icon: const Icon(Icons.layers_outlined),
                          initialValue: _mode,
                          onSelected: _setCompositionMode,
                          itemBuilder: (context) => [
                            PopupMenuItem(
                              key: const Key('composer-mode-smart-vertical'),
                              value: CompositionMode.smartVertical,
                              child: Text(strings.composerModeSmartVertical),
                            ),
                            PopupMenuItem(
                              key: const Key('composer-mode-vertical'),
                              value: CompositionMode.vertical,
                              child: Text(strings.composerModeVertical),
                            ),
                            PopupMenuItem(
                              key: const Key('composer-mode-horizontal'),
                              value: CompositionMode.horizontal,
                              child: Text(strings.composerModeHorizontal),
                            ),
                          ],
                        ),
                    ],
                    body: Column(
                      children: [
                        if (_dropBusy)
                          LinearProgressIndicator(
                            semanticsLabel:
                                strings.composerImportingDroppedImagesSemantics,
                          ),
                        if (_sourceOrderBusy)
                          LinearProgressIndicator(
                            semanticsLabel:
                                strings.composerUpdatingSourceOrderSemantics,
                          ),
                        if (_sourceOrderError case final String error)
                          Padding(
                            padding: const EdgeInsetsDirectional.fromSTEB(
                              16,
                              12,
                              16,
                              0,
                            ),
                            child: StatusBanner(
                              title: strings.composerSourceOrderProblemTitle,
                              message: error,
                              icon: Icons.reorder,
                              isError: true,
                            ),
                          ),
                        if (_dropError case final String error)
                          Padding(
                            padding: const EdgeInsetsDirectional.fromSTEB(
                              16,
                              12,
                              16,
                              0,
                            ),
                            child: StatusBanner(
                              title: strings.composerDropImportProblemTitle,
                              message: error,
                              icon: Icons.error_outline,
                              isError: true,
                            ),
                          ),
                        if (widget.recoveredFromBackup)
                          Padding(
                            padding: const EdgeInsetsDirectional.fromSTEB(
                              16,
                              12,
                              16,
                              0,
                            ),
                            child: StatusBanner(
                              title: strings.composerRecoveredBackupTitle,
                              message: strings.composerRecoveredBackupMessage,
                              icon: Icons.restore,
                            ),
                          ),
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final expanded =
                                  constraints.maxWidth >=
                                  StitcherBreakpoints.expanded;
                              return AnimatedSwitcher(
                                duration: StitcherMotion.duration(
                                  context,
                                  StitcherMotion.standard,
                                ),
                                switchInCurve: Curves.easeOutCubic,
                                switchOutCurve: Curves.easeInCubic,
                                child: expanded
                                    ? Column(
                                        key: const ValueKey(
                                          'expanded-composer',
                                        ),
                                        children: [
                                          _ComposerToolbar(
                                            onSeams: _openSeams,
                                            onAnnotations: _openAnnotations,
                                            onExport: _openExport,
                                            onCrop: _openCrop,
                                          ),
                                          const Divider(height: 1),
                                          Expanded(
                                            child: Row(
                                              children: [
                                                SizedBox(
                                                  width: 248,
                                                  child: _SourceRail(
                                                    project: _project,
                                                    draftSources: _draftSources,
                                                    descriptor: _descriptor,
                                                    busy: _sourceOrderBusy,
                                                    onReorder: _reorderSources,
                                                  ),
                                                ),
                                                const VerticalDivider(width: 1),
                                                Expanded(
                                                  child: _PreviewCanvas(
                                                    controller:
                                                        _transformController,
                                                    viewport: _previewViewport,
                                                    onZoomBy: _zoomBy,
                                                    onZoomReset: _zoomReset,
                                                    engine: engine,
                                                    project: _project,
                                                    descriptor: _descriptor,
                                                    memoryBudgetMiB:
                                                        memoryBudgetMiB,
                                                    revision: _previewRevision,
                                                  ),
                                                ),
                                                const VerticalDivider(width: 1),
                                                SizedBox(
                                                  width: 300,
                                                  child: _PropertiesPanel(
                                                    mode: _mode,
                                                    onModeChanged:
                                                        _setCompositionMode,
                                                    engine: engine,
                                                    descriptor: _descriptor,
                                                    modeError: _modeError,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      )
                                    : Column(
                                        key: const ValueKey('compact-composer'),
                                        children: [
                                          if (_descriptor
                                              case final ProjectDescriptor
                                                  descriptor
                                              when descriptor.joins.isNotEmpty)
                                            _JoinSummary(
                                              descriptor: descriptor,
                                            ),
                                          _CompactSourceOrder(
                                            project: _project,
                                            descriptor: _descriptor,
                                            draftSources: _draftSources,
                                            busy: _sourceOrderBusy,
                                            onPressed: _openSourceOrder,
                                          ),
                                          Expanded(
                                            child: _PreviewCanvas(
                                              controller: _transformController,
                                              viewport: _previewViewport,
                                              onZoomBy: _zoomBy,
                                              onZoomReset: _zoomReset,
                                              engine: engine,
                                              project: _project,
                                              descriptor: _descriptor,
                                              memoryBudgetMiB: memoryBudgetMiB,
                                              revision: _previewRevision,
                                            ),
                                          ),
                                          const Divider(height: 1),
                                          _ComposerToolbar(
                                            onSeams: _openSeams,
                                            onAnnotations: _openAnnotations,
                                            onExport: _openExport,
                                            onCrop: _openCrop,
                                          ),
                                        ],
                                      ),
                              );
                            },
                          ),
                        ),
                      ],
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

ProjectSourceDraft _sourceDraft(PlatformAsset asset) => ProjectSourceDraft(
  id: asset.id,
  displayName: asset.displayName,
  localPath: asset.localPath,
  originalReference: asset.originalReference,
  capturedAtUtc: asset.capturedAtUtc,
  width: asset.width,
  height: asset.height,
  mimeType: asset.mimeType,
  sourcePlatform: asset.sourcePlatform.name,
);

String _composerEngineError(
  AppLocalizations strings,
  StitchEngineException error,
) => switch (error.code) {
  'analysis_failed' => strings.composerAddedImagesAnalysisFailed,
  'reorder_analysis_failed' => strings.composerReorderAnalysisFailed,
  _ => strings.composerOperationFailedWithDetail(error.message),
};

String _composerPlatformError(
  AppLocalizations strings,
  PlatformServiceException error,
) => switch (error.code) {
  'dropped_images_missing' => strings.importDropHint,
  _ => strings.composerPlatformActionFailedWithDetail(error.message),
};

class _CropSelection {
  final CropRect? crop;

  const _CropSelection(this.crop);
}

class _CropDialog extends StatefulWidget {
  final int canvasWidth;
  final int canvasHeight;
  final CropRect initialCrop;

  const _CropDialog({
    required this.canvasWidth,
    required this.canvasHeight,
    required this.initialCrop,
  });

  @override
  State<_CropDialog> createState() => _CropDialogState();
}

class _CropDialogState extends State<_CropDialog> {
  late final TextEditingController _x;
  late final TextEditingController _y;
  late final TextEditingController _width;
  late final TextEditingController _height;
  String? _error;

  @override
  void initState() {
    super.initState();
    _x = TextEditingController(text: widget.initialCrop.x.toString());
    _y = TextEditingController(text: widget.initialCrop.y.toString());
    _width = TextEditingController(text: widget.initialCrop.width.toString());
    _height = TextEditingController(text: widget.initialCrop.height.toString());
  }

  @override
  void dispose() {
    _x.dispose();
    _y.dispose();
    _width.dispose();
    _height.dispose();
    super.dispose();
  }

  void _apply() {
    final strings = AppLocalizations.of(context);
    final values = [
      int.tryParse(_x.text),
      int.tryParse(_y.text),
      int.tryParse(_width.text),
      int.tryParse(_height.text),
    ];
    if (values.any((value) => value == null)) {
      setState(() => _error = strings.composerCropWholeNumberError);
      return;
    }
    final crop = CropRect(
      x: values[0]!,
      y: values[1]!,
      width: values[2]!,
      height: values[3]!,
    );
    final right = crop.x + crop.width;
    final bottom = crop.y + crop.height;
    if (crop.x < 0 ||
        crop.y < 0 ||
        crop.width <= 0 ||
        crop.height <= 0 ||
        right > widget.canvasWidth ||
        bottom > widget.canvasHeight) {
      setState(() => _error = strings.composerCropInsideCanvasError);
      return;
    }
    Navigator.of(context).pop(_CropSelection(crop));
  }

  void _reset() {
    Navigator.of(context).pop(const _CropSelection(null));
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final fields = [
      (const Key('crop-x'), strings.composerCropXLabel, _x),
      (const Key('crop-y'), strings.composerCropYLabel, _y),
      (const Key('crop-width'), strings.composerCropWidthLabel, _width),
      (const Key('crop-height'), strings.composerCropHeightLabel, _height),
    ];
    return AlertDialog(
      title: Text(strings.composerCropDocumentTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              strings.composerCanvasDimensions(
                widget.canvasWidth,
                widget.canvasHeight,
              ),
              style: StitcherTypography.tabular(
                Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final (key, label, controller) in fields)
                  SizedBox(
                    width: 180,
                    child: TextField(
                      key: key,
                      controller: controller,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(labelText: label),
                    ),
                  ),
              ],
            ),
            if (_error case final String error) ...[
              const SizedBox(height: 12),
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _reset,
          child: Text(strings.composerUseFullCanvas),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.commonCancel),
        ),
        FilledButton(
          key: const Key('crop-apply'),
          onPressed: _apply,
          child: Text(strings.composerApplyCrop),
        ),
      ],
    );
  }
}

class _SourceRail extends StatelessWidget {
  final ProjectSummary? project;
  final List<PlatformAsset> draftSources;
  final ProjectDescriptor? descriptor;
  final bool busy;
  final void Function(int oldIndex, int newIndex) onReorder;

  const _SourceRail({
    required this.project,
    required this.draftSources,
    required this.descriptor,
    required this.busy,
    required this.onReorder,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final persistedSources = descriptor?.sources ?? const [];
    final sourceCount = math.max(
      math.max(project?.sourceCount ?? 0, persistedSources.length),
      draftSources.length,
    );
    final persistedPlaceholderCount = math.max(
      0,
      sourceCount - draftSources.length,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeading(
          title: strings.composerSourcesCount(sourceCount),
          padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 16, 8),
        ),
        Expanded(
          child: sourceCount == 0
              ? Center(child: Text(strings.composerNoSourcesLoaded))
              : persistedSources.length == sourceCount
              ? ReorderableListView.builder(
                  buildDefaultDragHandles: !busy,
                  itemCount: persistedSources.length,
                  onReorderItem: busy ? (_, _) {} : onReorder,
                  itemBuilder: (context, index) => _SourceOrderTile(
                    key: ValueKey(persistedSources[index].sourceId),
                    source: persistedSources[index],
                    index: index,
                    enabled: !busy,
                  ),
                )
              : ListView.builder(
                  itemCount: sourceCount,
                  itemBuilder: (context, index) {
                    final draftIndex = index - persistedPlaceholderCount;
                    final name = draftIndex >= 0
                        ? draftSources[draftIndex].displayName
                        : strings.composerSourceNumber(index + 1);
                    return ListTile(
                      leading: CircleAvatar(
                        child: Text(strings.commonNumber(index + 1)),
                      ),
                      title: Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _CompactSourceOrder extends StatelessWidget {
  final ProjectSummary? project;
  final ProjectDescriptor? descriptor;
  final List<PlatformAsset> draftSources;
  final bool busy;
  final VoidCallback onPressed;

  const _CompactSourceOrder({
    required this.project,
    required this.descriptor,
    required this.draftSources,
    required this.busy,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final count = math.max(
      math.max(project?.sourceCount ?? 0, descriptor?.sources.length ?? 0),
      draftSources.length,
    );
    if (count == 0) return const SizedBox.shrink();
    final canReorder = project != null && (descriptor?.sources.length ?? 0) > 1;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: ListTile(
        key: const Key('composer-source-order'),
        dense: true,
        leading: const Icon(Icons.photo_library_outlined),
        title: Text(strings.composerSourcesCount(count)),
        subtitle: Text(
          canReorder
              ? strings.composerInspectAndReorderSources
              : strings.composerOrderEditableAfterCreation,
        ),
        trailing: canReorder ? const Icon(Icons.reorder) : null,
        enabled: canReorder && !busy,
        onTap: canReorder && !busy ? onPressed : null,
      ),
    );
  }
}

class _SourceOrderDialog extends StatefulWidget {
  final List<ProjectSourceDescriptor> sources;

  const _SourceOrderDialog({required this.sources});

  @override
  State<_SourceOrderDialog> createState() => _SourceOrderDialogState();
}

class _SourceOrderDialogState extends State<_SourceOrderDialog> {
  late final List<ProjectSourceDescriptor> _sources = [...widget.sources];

  void _reorder(int oldIndex, int newIndex) {
    if (oldIndex == newIndex) return;
    setState(() {
      final source = _sources.removeAt(oldIndex);
      _sources.insert(newIndex, source);
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(strings.composerReorderSourcesTitle),
      content: SizedBox(
        width: 440,
        height: math.min(520, 82 * _sources.length).toDouble(),
        child: ReorderableListView.builder(
          itemCount: _sources.length,
          onReorderItem: _reorder,
          itemBuilder: (context, index) => _SourceOrderTile(
            key: ValueKey(_sources[index].sourceId),
            source: _sources[index],
            index: index,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.commonCancel),
        ),
        FilledButton(
          key: const Key('source-order-save'),
          onPressed: () => Navigator.of(
            context,
          ).pop([for (final source in _sources) source.sourceId]),
          child: Text(strings.composerSaveOrder),
        ),
      ],
    );
  }
}

class _SourceOrderTile extends StatelessWidget {
  final ProjectSourceDescriptor source;
  final int index;
  final bool enabled;

  const _SourceOrderTile({
    super.key,
    required this.source,
    required this.index,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Card(
      margin: const EdgeInsetsDirectional.fromSTEB(8, 4, 8, 4),
      child: ListTile(
        enabled: enabled,
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(StitcherTokens.radiusControl),
          child: SizedBox(
            width: 44,
            height: 52,
            child: source.thumbnailPath.isEmpty
                ? _sourceFallback(context)
                : Image.file(
                    File(source.thumbnailPath),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => _sourceFallback(context),
                  ),
          ),
        ),
        title: Text(strings.composerSourceNumber(index + 1)),
        subtitle: Text(
          strings.composerSourceDimensions(source.width, source.height),
          style: StitcherTypography.tabular(
            Theme.of(context).textTheme.bodySmall,
          ),
        ),
        trailing: const ExcludeSemantics(child: Icon(Icons.drag_handle)),
      ),
    );
  }

  Widget _sourceFallback(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: const ExcludeSemantics(child: Icon(Icons.image_outlined)),
  );
}

class _PreviewViewport {
  Size size = Size.zero;
}

class _PreviewCanvas extends StatefulWidget {
  final TransformationController controller;
  final _PreviewViewport viewport;
  final void Function(double factor, {Offset? focalPoint}) onZoomBy;
  final VoidCallback onZoomReset;
  final StitchEngineGateway engine;
  final ProjectSummary? project;
  final ProjectDescriptor? descriptor;
  final int memoryBudgetMiB;
  final int revision;

  const _PreviewCanvas({
    required this.controller,
    required this.viewport,
    required this.onZoomBy,
    required this.onZoomReset,
    required this.engine,
    required this.project,
    required this.descriptor,
    required this.memoryBudgetMiB,
    required this.revision,
  });

  @override
  State<_PreviewCanvas> createState() => _PreviewCanvasState();
}

class _PreviewCanvasState extends State<_PreviewCanvas> {
  Future<String>? _previewPath;
  double _scale = 1;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleTransform);
    _handleTransform();
    _requestPreview();
  }

  @override
  void didUpdateWidget(covariant _PreviewCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_handleTransform);
      widget.controller.addListener(_handleTransform);
      _handleTransform();
    }
    if (oldWidget.project?.id != widget.project?.id ||
        oldWidget.project?.sourceCount != widget.project?.sourceCount ||
        oldWidget.memoryBudgetMiB != widget.memoryBudgetMiB ||
        oldWidget.revision != widget.revision ||
        !identical(oldWidget.engine, widget.engine)) {
      _requestPreview();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleTransform);
    super.dispose();
  }

  void _handleTransform() {
    final next = widget.controller.value.getMaxScaleOnAxis();
    if (!next.isFinite || (next - _scale).abs() < 0.001 || !mounted) return;
    setState(() => _scale = next.clamp(0.125, 4.0).toDouble());
  }

  void _requestPreview() {
    final project = widget.project;
    if (project == null ||
        widget.engine.availability != EngineAvailability.ready) {
      _previewPath = null;
      return;
    }
    _previewPath = widget.engine.requestPreviewPath(
      project.id,
      maxDimension: 4096,
      memoryBudgetMiB: widget.memoryBudgetMiB,
    );
  }

  void _refreshPreview() {
    setState(_requestPreview);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !event.scrollDelta.dy.isFinite) return;
    final factor = event.scrollDelta.dy < 0 ? 1.15 : 1 / 1.15;
    widget.onZoomBy(factor, focalPoint: event.localPosition);
  }

  Size _canvasSizeFor(BoxConstraints constraints) {
    final availableW = math.max(240.0, constraints.maxWidth - 48);
    final availableH = math.max(240.0, constraints.maxHeight - 48);
    final descriptor = widget.descriptor;
    if (descriptor != null &&
        descriptor.canvasWidth > 0 &&
        descriptor.canvasHeight > 0) {
      final ratio = descriptor.canvasWidth / descriptor.canvasHeight;
      if (availableW / availableH <= ratio) {
        return Size(availableW, (availableW / ratio).clamp(240.0, availableH));
      }
      return Size((availableH * ratio).clamp(240.0, availableW), availableH);
    }
    return Size(availableW, availableH);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final semantic = StitcherSemanticColors.of(context);
    return ColoredBox(
      color: semantic.canvasMat,
      child: LayoutBuilder(
        builder: (context, constraints) {
          widget.viewport.size = constraints.biggest;
          final canvasSize = _canvasSizeFor(constraints);
          return Stack(
            children: [
              Positioned.fill(
                child: Semantics(
                  label: _previewPath == null
                      ? strings.composerPreviewUnavailableSemantics
                      : strings.composerPreviewSemantics,
                  child: Listener(
                    onPointerSignal: _handlePointerSignal,
                    child: InteractiveViewer(
                      transformationController: widget.controller,
                      minScale: 0.125,
                      maxScale: 4,
                      boundaryMargin: const EdgeInsets.all(240),
                      child: Center(
                        child: Container(
                          width: canvasSize.width,
                          height: canvasSize.height,
                          decoration: BoxDecoration(
                            color: colors.surface,
                            borderRadius: BorderRadius.circular(
                              StitcherTokens.radiusControl,
                            ),
                            border: Border.all(color: colors.outline),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: AnimatedSwitcher(
                            duration: StitcherMotion.duration(
                              context,
                              StitcherMotion.medium,
                            ),
                            switchInCurve: Curves.easeOut,
                            switchOutCurve: Curves.easeIn,
                            child: KeyedSubtree(
                              key: ValueKey(_previewPath),
                              child: _buildPreview(context),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              PositionedDirectional(
                end: 12,
                bottom: 12,
                child: Material(
                  color: colors.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      StitcherTokens.radiusPanel,
                    ),
                    side: BorderSide(color: colors.outline),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        key: const Key('composer-zoom-out'),
                        tooltip: strings.composerZoomOut,
                        onPressed: () => widget.onZoomBy(0.8),
                        icon: const Icon(Icons.remove),
                      ),
                      Tooltip(
                        message: strings.composerZoomFit,
                        child: TextButton(
                          key: const Key('composer-zoom-reset'),
                          onPressed: widget.onZoomReset,
                          child: Text(
                            strings.composerZoom((_scale * 100).round()),
                            style: StitcherTypography.tabular(
                              Theme.of(context).textTheme.labelMedium,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        key: const Key('composer-zoom-in'),
                        tooltip: strings.composerZoomIn,
                        onPressed: () => widget.onZoomBy(1.25),
                        icon: const Icon(Icons.add),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildPreview(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final previewPath = _previewPath;
    if (previewPath == null) {
      final message =
          widget.project == null &&
              widget.engine.availability == EngineAvailability.ready
          ? strings.composerCreateForPreview
          : EngineStatusLabel.localized(
              widget.engine.availability,
              () => strings.composerEngineReady,
              () => strings.composerEngineUnavailable,
            );
      return PreviewMessage(
        title: strings.composerPreviewUnavailableTitle,
        message: message,
      );
    }

    return FutureBuilder<String>(
      future: previewPath,
      builder: (context, snapshot) {
        late final Widget content;
        late final Key contentKey;
        if (snapshot.connectionState != ConnectionState.done) {
          contentKey = const ValueKey('preview-loading');
          content = Center(
            child: Semantics(
              liveRegion: true,
              label: strings.composerRenderingPreviewSemantics,
              child: const CircularProgressIndicator(),
            ),
          );
        } else if (snapshot.hasError || snapshot.data == null) {
          final message = switch (snapshot.error) {
            final StitchEngineException error => _composerEngineError(
              strings,
              error,
            ),
            EngineUnavailableException() => strings.composerEngineUnavailable,
            _ => strings.composerPreviewRenderFailed,
          };
          contentKey = const ValueKey('preview-error');
          content = PreviewMessage.withRefresh(
            title: strings.composerPreviewFailedTitle,
            message: message,
            refreshLabel: strings.composerRefreshPreview,
            onRefresh: _refreshPreview,
          );
        } else {
          final path = snapshot.data!;
          contentKey = ValueKey('preview-image:$path');
          content = Image.file(
            File(path),
            fit: BoxFit.contain,
            errorBuilder: (context, error, stackTrace) =>
                PreviewMessage.withRefresh(
                  title: strings.composerPreviewFailedTitle,
                  message: strings.composerPreviewFileOpenFailed,
                  refreshLabel: strings.composerRefreshPreview,
                  onRefresh: _refreshPreview,
                ),
          );
        }
        return AnimatedSwitcher(
          duration: StitcherMotion.duration(context, StitcherMotion.medium),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          child: KeyedSubtree(key: contentKey, child: content),
        );
      },
    );
  }
}

class _PropertiesPanel extends StatelessWidget {
  final CompositionMode mode;
  final ValueChanged<CompositionMode> onModeChanged;
  final StitchEngineGateway engine;
  final ProjectDescriptor? descriptor;
  final String? modeError;

  const _PropertiesPanel({
    required this.mode,
    required this.onModeChanged,
    required this.engine,
    this.descriptor,
    this.modeError,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (modeError case final String message) ...[
          StatusBanner(
            title: strings.composerUpdateFailedTitle,
            message: message,
            icon: Icons.error_outline,
            isError: true,
          ),
          const SizedBox(height: 12),
        ],
        SectionHeading(
          title: strings.composerLayoutTitle,
          padding: const EdgeInsets.only(bottom: 8),
        ),
        RadioGroup<CompositionMode>(
          groupValue: mode,
          onChanged: (value) {
            if (value != null) onModeChanged(value);
          },
          child: Column(
            children: [
              for (final option in CompositionMode.values)
                RadioListTile<CompositionMode>(
                  contentPadding: EdgeInsets.zero,
                  value: option,
                  title: Text(_modeLabel(strings, option)),
                ),
            ],
          ),
        ),
        if (descriptor case final ProjectDescriptor descriptor
            when descriptor.joins.isNotEmpty)
          _JoinSummary(descriptor: descriptor),
        if (engine.availability != EngineAvailability.ready) ...[
          const Divider(height: 32),
          StatusBanner(
            title: strings.composerEngineStatusTitle,
            message: strings.composerEngineUnavailable,
            icon: Icons.build_circle_outlined,
            liveRegion: false,
          ),
        ],
      ],
    );
  }
}

class _JoinSummary extends StatelessWidget {
  final ProjectDescriptor descriptor;

  const _JoinSummary({required this.descriptor});

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final semantic = StitcherSemanticColors.of(context);
    final accepted = descriptor.joins
        .where((join) => join.status == JoinStatus.accepted)
        .length;
    final review = descriptor.joins
        .where((join) => join.status == JoinStatus.reviewRecommended)
        .length;
    final rejected = descriptor.joins.where((join) => join.isRejected).length;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                strings.composerJoinAnalysisTitle,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _JoinChip(
                  label: strings.composerAcceptedJoins(accepted),
                  color: semantic.accepted,
                ),
                _JoinChip(
                  label: strings.composerReviewJoins(review),
                  color: semantic.review,
                ),
                _JoinChip(
                  label: strings.composerRejectedJoins(rejected),
                  color: semantic.rejected,
                ),
              ],
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: descriptor.joins.length,
                itemBuilder: (context, index) {
                  final join = descriptor.joins[index];
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: ExcludeSemantics(
                      child: Icon(
                        _joinIcon(join.status),
                        color: _joinColor(semantic, join.status),
                      ),
                    ),
                    title: Text(strings.composerJoinNumber(index + 1)),
                    subtitle: Text(_joinStatusLabel(strings, join.status)),
                    trailing: Text(
                      strings.commonPercent((join.confidence * 100).round()),
                      style: StitcherTypography.tabular(
                        Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _JoinChip extends StatelessWidget {
  final String label;
  final Color color;

  const _JoinChip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Chip(
      avatar: AnimatedSwitcher(
        duration: StitcherMotion.duration(context, StitcherMotion.medium),
        transitionBuilder: (child, animation) =>
            ScaleTransition(scale: animation, child: child),
        child: CircleAvatar(
          key: ValueKey(label),
          backgroundColor: color,
          radius: 6,
        ),
      ),
      label: Text(label),
    );
  }
}

IconData _joinIcon(JoinStatus status) => switch (status) {
  JoinStatus.accepted => Icons.check_circle,
  JoinStatus.reviewRecommended => Icons.warning_amber,
  _ => Icons.cancel,
};

Color _joinColor(StitcherSemanticColors semantic, JoinStatus status) =>
    switch (status) {
      JoinStatus.accepted => semantic.accepted,
      JoinStatus.reviewRecommended => semantic.review,
      _ => semantic.rejected,
    };

String _joinStatusLabel(AppLocalizations strings, JoinStatus status) =>
    switch (status) {
      JoinStatus.accepted => strings.composerJoinAccepted,
      JoinStatus.reviewRecommended => strings.composerJoinReviewRecommended,
      JoinStatus.rejectedInsufficientOverlap =>
        strings.composerJoinRejectedInsufficientOverlap,
      JoinStatus.rejectedAmbiguous => strings.composerJoinRejectedAmbiguous,
      JoinStatus.rejectedUnrelated => strings.composerJoinRejectedUnrelated,
      JoinStatus.rejectedUnsupportedGeometry =>
        strings.composerJoinRejectedUnsupportedGeometry,
    };

class _ComposerToolbar extends StatelessWidget {
  final VoidCallback onSeams;
  final VoidCallback onAnnotations;
  final VoidCallback onExport;
  final VoidCallback onCrop;

  const _ComposerToolbar({
    required this.onSeams,
    required this.onAnnotations,
    required this.onExport,
    required this.onCrop,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: _ToolbarButton(
                key: const Key('composer-toolbar-seams'),
                icon: Icons.content_cut,
                label: strings.composerSeams,
                shortcut: strings.composerSeamsShortcut,
                onPressed: onSeams,
              ),
            ),
            Expanded(
              child: _ToolbarButton(
                key: const Key('composer-toolbar-annotate'),
                icon: Icons.edit_outlined,
                label: strings.composerAnnotate,
                shortcut: strings.composerAnnotationsShortcut,
                onPressed: onAnnotations,
              ),
            ),
            Expanded(
              child: _ToolbarButton(
                key: const Key('composer-toolbar-crop'),
                icon: Icons.crop,
                label: strings.composerCrop,
                shortcut: strings.composerCropShortcut,
                onPressed: onCrop,
              ),
            ),
            Expanded(
              child: _ToolbarButton(
                key: const Key('composer-toolbar-export'),
                icon: Icons.download_outlined,
                label: strings.composerExport,
                shortcut: strings.composerExportShortcut,
                onPressed: onExport,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolbarButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final String shortcut;
  final VoidCallback? onPressed;

  const _ToolbarButton({
    super.key,
    required this.icon,
    required this.label,
    required this.shortcut,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Tooltip(
      message: strings.composerToolbarTooltip(label, shortcut),
      child: InkWell(
        onTap: onPressed,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ExcludeSemantics(
                child: Icon(
                  icon,
                  color: onPressed == null
                      ? Theme.of(context).disabledColor
                      : null,
                ),
              ),
              const SizedBox(height: 4),
              Text(label, style: Theme.of(context).textTheme.labelMedium),
            ],
          ),
        ),
      ),
    );
  }
}

String _modeLabel(AppLocalizations strings, CompositionMode mode) =>
    switch (mode) {
      CompositionMode.smartVertical => strings.composerModeSmartVertical,
      CompositionMode.vertical => strings.composerModeVertical,
      CompositionMode.horizontal => strings.composerModeHorizontal,
    };

class _ExportIntent extends Intent {
  const _ExportIntent();
}

class _SaveAsIntent extends Intent {
  const _SaveAsIntent();
}

class _CloseProjectIntent extends Intent {
  const _CloseProjectIntent();
}

class _SeamsIntent extends Intent {
  const _SeamsIntent();
}

class _AnnotationsIntent extends Intent {
  const _AnnotationsIntent();
}

class _CropIntent extends Intent {
  const _CropIntent();
}

class _ZoomInIntent extends Intent {
  const _ZoomInIntent();
}

class _ZoomOutIntent extends Intent {
  const _ZoomOutIntent();
}

class _ZoomResetIntent extends Intent {
  const _ZoomResetIntent();
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/providers.dart';
import '../../design/tokens.dart';
import '../../design/widgets/app_scaffold.dart';

final annotationToolProvider = StateProvider.autoDispose<AnnotationTool>((ref) {
  return AnnotationTool.none;
});

final annotationColorProvider = StateProvider.autoDispose<Color>((ref) {
  return Colors.red;
});

final annotationStrokeWidthProvider = StateProvider.autoDispose<double>((ref) {
  return 4;
});

class AnnotationEditorScreen extends ConsumerStatefulWidget {
  final ProjectSummary? project;

  /// Optional in-memory provider used by deterministic widget goldens. The
  /// product path remains the bounded Rust preview file.
  final ImageProvider<Object>? previewImageProvider;

  const AnnotationEditorScreen({
    super.key,
    this.project,
    this.previewImageProvider,
  });

  @override
  ConsumerState<AnnotationEditorScreen> createState() =>
      _AnnotationEditorScreenState();
}

class _AnnotationEditorScreenState
    extends ConsumerState<AnnotationEditorScreen> {
  final _canvasKey = GlobalKey<_AnnotationCanvasState>();
  final Map<AnnotationTool, String> _toolText = {
    AnnotationTool.text: '',
    AnnotationTool.watermark: '',
  };
  bool _saving = false;
  bool _pickingImage = false;
  double _opacity = 1;
  double _fontSize = 24;
  double _blurRadius = 4;
  double _pixelateBlockSize = 8;
  bool _fillEnabled = false;
  Color _fillColor = Colors.red;
  String? _imageAssetPath;
  _EditorAnnotation? _selectedAnnotation;
  final Set<String> _newAnnotationAssets = {};
  final Set<String> _retiredAnnotationAssets = {};
  StitchEngineGateway? _engineForCleanup;

  bool _isEnabled(StitchEngineGateway engine) =>
      widget.project != null && engine.availability == EngineAvailability.ready;

  Future<void> _save(StitchEngineGateway engine) async {
    final project = widget.project;
    final canvas = _canvasKey.currentState;
    if (project == null || canvas == null || !_isEnabled(engine) || _saving) {
      return;
    }
    setState(() => _saving = true);
    var saved = false;
    try {
      await engine.updateAnnotations(project.id, canvas.annotationsJson());
      saved = true;
      await _finishAssetChanges(engine, canvas.imageAssetPaths());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).annotationSaveSuccess),
        ),
      );
    } on StitchEngineException catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).annotationSaveFailed),
        ),
      );
    } on EngineUnavailableException catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).composerEngineUnavailable),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).annotationSaveFailed),
        ),
      );
    } finally {
      if (!saved) {
        try {
          await _discardNewAssets(engine);
        } catch (_) {
          // Keep the editor usable; reconciliation can retry failed cleanup.
        }
      }
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _selectTool(AnnotationTool tool) async {
    if (tool == AnnotationTool.imageOverlay) {
      final relativePath = await _pickAndCopyAnnotationImage();
      if (relativePath == null || !mounted) return;
      setState(() {
        _imageAssetPath = relativePath;
        _selectedAnnotation = null;
      });
    } else {
      setState(() => _selectedAnnotation = null);
    }
    _canvasKey.currentState?.clearSelection();
    ref.read(annotationToolProvider.notifier).state = tool;
  }

  Future<void> _replaceSelectedImage() async {
    final previousPath = _selectedAnnotation == null
        ? null
        : _imagePathFromAnnotationText(_selectedAnnotation!.text);
    final relativePath = await _pickAndCopyAnnotationImage();
    if (relativePath == null || !mounted) return;
    if (previousPath != null && previousPath != relativePath) {
      _retiredAnnotationAssets.add(previousPath);
    }
    setState(() => _imageAssetPath = relativePath);
    _canvasKey.currentState?.updateSelectedText('image:$relativePath');
  }

  Future<String?> _pickAndCopyAnnotationImage() async {
    final project = widget.project;
    final engine = ref.read(stitchEngineProvider);
    final services = ref.read(platformServicesProvider);
    final importer = services.importService;
    if (project == null ||
        importer == null ||
        !_isEnabled(engine) ||
        _pickingImage) {
      if (importer == null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).annotationImageOverlayUnavailable,
            ),
          ),
        );
      }
      return null;
    }

    setState(() => _pickingImage = true);
    try {
      final picked = await importer.pickImages(allowMultiple: false);
      if (picked.isEmpty) return null;
      final pickedAsset = picked.first;
      final relativePath = await engine.importAnnotationAsset(
        project.id,
        pickedAsset.localPath,
      );
      _newAnnotationAssets.add(relativePath);
      if (pickedAsset.isTemporary) {
        try {
          await services.temporaryAssetService?.releaseTemporaryAssets([
            pickedAsset.localPath,
          ]);
        } catch (_) {
          // The durable project copy is authoritative; stale picker-cache
          // cleanup can be retried by the platform adapter later.
        }
      }
      if (!mounted) {
        _newAnnotationAssets.remove(relativePath);
        await engine.deleteAnnotationAsset(project.id, relativePath);
        return null;
      }
      return relativePath;
    } on PlatformServiceException catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).annotationImageOverlayAddFailed,
            ),
          ),
        );
      }
    } on FileSystemException catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).annotationImageOverlayCopyFailed,
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).annotationImageOverlayAddFailed,
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _pickingImage = false);
    }
    return null;
  }

  Future<void> _finishAssetChanges(
    StitchEngineGateway engine,
    Set<String> referencedPaths,
  ) async {
    final projectId = widget.project?.id;
    if (projectId == null) return;
    final stale = {
      ..._newAnnotationAssets.where((path) => !referencedPaths.contains(path)),
      ..._retiredAnnotationAssets.where(
        (path) => !referencedPaths.contains(path),
      ),
    };
    await Future.wait([
      for (final path in stale) engine.deleteAnnotationAsset(projectId, path),
    ]);
    _newAnnotationAssets.clear();
    _retiredAnnotationAssets.clear();
  }

  Future<void> _discardNewAssets(StitchEngineGateway engine) async {
    final projectId = widget.project?.id;
    if (projectId == null) return;
    final assets = _newAnnotationAssets.toList(growable: false);
    await Future.wait([
      for (final path in assets) engine.deleteAnnotationAsset(projectId, path),
    ]);
    _newAnnotationAssets.clear();
  }

  @override
  void dispose() {
    final engine = _engineForCleanup;
    if (widget.project != null && !_saving && engine != null) {
      unawaited(_discardNewAssets(engine).catchError((Object _) {}));
    }
    super.dispose();
  }

  void _onSelectionChanged(_EditorAnnotation? annotation) {
    if (!mounted) return;
    setState(() => _selectedAnnotation = annotation?.copy());
  }

  bool _isEditingText() {
    final focused = FocusManager.instance.primaryFocus?.context;
    return focused?.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  Widget build(BuildContext context) {
    final engine = ref.watch(stitchEngineProvider);
    final memoryBudgetMiB = ref.watch(memoryBudgetMiBProvider);
    _engineForCleanup = engine;
    final strings = AppLocalizations.of(context);
    final activeTool = ref.watch(annotationToolProvider);
    final activeColor = ref.watch(annotationColorProvider);
    final strokeWidth = ref.watch(annotationStrokeWidthProvider);
    final enabled = _isEnabled(engine);
    final selected = _selectedAnnotation;
    final propertiesTool = selected?.tool ?? activeTool;
    final propertiesStrokeWidth = selected?.strokeWidth ?? strokeWidth;
    final propertiesOpacity = selected?.opacity ?? _opacity;
    final propertiesFontSize = selected?.fontSize ?? _fontSize;
    final propertiesFillColor = selected?.fillColor ?? _fillColor;
    final propertiesFillEnabled = selected != null
        ? selected.fillColor != null
        : _fillEnabled;
    final propertiesText = selected?.text ?? _toolText[propertiesTool] ?? '';
    final propertiesBlurRadius = selected?.blurRadius ?? _blurRadius;
    final propertiesPixelateBlockSize =
        selected?.pixelateBlockSize ?? _pixelateBlockSize;

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.keyZ, control: true):
            _AnnotationUndoIntent(),
        SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true):
            _AnnotationRedoIntent(),
        SingleActivator(LogicalKeyboardKey.keyY, control: true):
            _AnnotationRedoIntent(),
        SingleActivator(LogicalKeyboardKey.keyS, control: true):
            _AnnotationSaveIntent(),
        SingleActivator(LogicalKeyboardKey.delete): _AnnotationDeleteIntent(),
        SingleActivator(LogicalKeyboardKey.backspace):
            _AnnotationDeleteIntent(),
        SingleActivator(LogicalKeyboardKey.escape): _AnnotationEscapeIntent(),
      },
      child: Actions(
        actions: {
          _AnnotationUndoIntent: CallbackAction<_AnnotationUndoIntent>(
            onInvoke: (_) {
              if (enabled && !_isEditingText()) {
                _canvasKey.currentState?.undo();
              }
              return null;
            },
          ),
          _AnnotationRedoIntent: CallbackAction<_AnnotationRedoIntent>(
            onInvoke: (_) {
              if (enabled && !_isEditingText()) {
                _canvasKey.currentState?.redo();
              }
              return null;
            },
          ),
          _AnnotationSaveIntent: CallbackAction<_AnnotationSaveIntent>(
            onInvoke: (_) {
              if (enabled && !_saving) {
                unawaited(_save(engine));
              }
              return null;
            },
          ),
          _AnnotationDeleteIntent: CallbackAction<_AnnotationDeleteIntent>(
            onInvoke: (_) {
              if (enabled && !_isEditingText() && _selectedAnnotation != null) {
                _canvasKey.currentState?.removeSelected();
              }
              return null;
            },
          ),
          _AnnotationEscapeIntent: CallbackAction<_AnnotationEscapeIntent>(
            onInvoke: (_) {
              _canvasKey.currentState?.clearSelection();
              if (ref.read(annotationToolProvider) != AnnotationTool.none) {
                ref.read(annotationToolProvider.notifier).state =
                    AnnotationTool.none;
              }
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: AppScaffold(
            title: strings.annotationEditorTitle,
            actions: [
              IconButton(
                tooltip: strings.annotationUndoShortcut,
                onPressed: enabled
                    ? () => _canvasKey.currentState?.undo()
                    : null,
                icon: const Icon(Icons.undo),
              ),
              IconButton(
                tooltip: strings.annotationRedoShortcut,
                onPressed: enabled
                    ? () => _canvasKey.currentState?.redo()
                    : null,
                icon: const Icon(Icons.redo),
              ),
              IconButton(
                key: const Key('annotation-save'),
                tooltip: strings.annotationSaveShortcut,
                onPressed: enabled && !_saving ? () => _save(engine) : null,
                icon: _saving
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
              ),
            ],
            body: LayoutBuilder(
              builder: (context, constraints) {
                final expanded =
                    constraints.maxWidth >= StitcherBreakpoints.expanded;
                final canvas = _AnnotationCanvas(
                  key: _canvasKey,
                  engine: engine,
                  project: widget.project,
                  memoryBudgetMiB: memoryBudgetMiB,
                  activeTool: activeTool,
                  activeColor: activeColor,
                  strokeWidth: strokeWidth,
                  fillColor: _fillEnabled ? _fillColor : null,
                  fontSize: _fontSize,
                  opacity: _opacity,
                  blurRadius: _blurRadius,
                  pixelateBlockSize: _pixelateBlockSize,
                  annotationText: _toolText[activeTool] ?? '',
                  imageAssetPath: _imageAssetPath,
                  previewImageProvider: widget.previewImageProvider,
                  onSelectionChanged: _onSelectionChanged,
                );
                final properties = _AnnotationProperties(
                  activeTool: propertiesTool,
                  enabled: enabled,
                  isSelection: selected != null,
                  selectionId: selected?.id,
                  strokeWidth: propertiesStrokeWidth,
                  opacity: propertiesOpacity,
                  fontSize: propertiesFontSize,
                  blurRadius: propertiesBlurRadius,
                  pixelateBlockSize: propertiesPixelateBlockSize,
                  fillEnabled: propertiesFillEnabled,
                  fillColor: propertiesFillColor,
                  text: propertiesText,
                  imageAssetPath: propertiesTool == AnnotationTool.imageOverlay
                      ? _imagePathFromAnnotationText(propertiesText) ??
                            _imageAssetPath
                      : null,
                  pickingImage: _pickingImage,
                  onDelete: enabled && selected != null
                      ? () => _canvasKey.currentState?.removeSelected()
                      : null,
                  onStrokeWidthChanged: (value) {
                    if (selected != null) {
                      _canvasKey.currentState?.updateSelectedStrokeWidth(value);
                    } else {
                      ref.read(annotationStrokeWidthProvider.notifier).state =
                          value;
                    }
                  },
                  onOpacityChanged: (value) {
                    if (selected != null) {
                      _canvasKey.currentState?.updateSelectedOpacity(value);
                    } else {
                      setState(() => _opacity = value);
                    }
                  },
                  onFontSizeChanged: (value) {
                    if (selected != null) {
                      _canvasKey.currentState?.updateSelectedFontSize(value);
                    } else {
                      setState(() => _fontSize = value);
                    }
                  },
                  onBlurRadiusChanged: (value) {
                    if (selected != null) {
                      _canvasKey.currentState?.updateSelectedBlurRadius(value);
                    } else {
                      setState(() => _blurRadius = value);
                    }
                  },
                  onPixelateBlockSizeChanged: (value) {
                    if (selected != null) {
                      _canvasKey.currentState?.updateSelectedPixelateBlockSize(
                        value,
                      );
                    } else {
                      setState(() => _pixelateBlockSize = value);
                    }
                  },
                  onFillEnabledChanged: (value) {
                    if (selected != null) {
                      _canvasKey.currentState?.updateSelectedFillColor(
                        value ? propertiesFillColor : null,
                      );
                    } else {
                      setState(() => _fillEnabled = value);
                    }
                  },
                  onFillColorChanged: (value) {
                    if (selected != null) {
                      _canvasKey.currentState?.updateSelectedFillColor(value);
                    } else {
                      setState(() {
                        _fillColor = value;
                        _fillEnabled = true;
                      });
                    }
                  },
                  onTextChanged: (value) {
                    if (selected != null) {
                      _canvasKey.currentState?.updateSelectedText(value);
                    } else {
                      setState(() => _toolText[propertiesTool] = value);
                    }
                  },
                  onChooseImage: selected?.tool == AnnotationTool.imageOverlay
                      ? _replaceSelectedImage
                      : () async {
                          final relativePath =
                              await _pickAndCopyAnnotationImage();
                          if (relativePath != null && mounted) {
                            setState(() => _imageAssetPath = relativePath);
                          }
                        },
                );
                return Column(
                  children: [
                    _AnnotationToolbar(
                      activeTool: activeTool,
                      activeColor: selected?.color ?? activeColor,
                      enabled: enabled && !_pickingImage,
                      onToolSelected: _selectTool,
                      onColorSelected: (color) {
                        ref.read(annotationColorProvider.notifier).state =
                            color;
                        if (selected != null) {
                          _canvasKey.currentState?.updateSelectedColor(color);
                        }
                      },
                    ),
                    const Divider(height: 1),
                    if (!expanded)
                      _CompactAnnotationProperties(
                        enabled: enabled,
                        child: properties,
                      ),
                    Expanded(
                      child: expanded
                          ? Row(
                              children: [
                                Expanded(child: canvas),
                                const VerticalDivider(width: 1),
                                SizedBox(width: 280, child: properties),
                              ],
                            )
                          : canvas,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _AnnotationToolbar extends StatelessWidget {
  final AnnotationTool activeTool;
  final Color activeColor;
  final bool enabled;
  final ValueChanged<AnnotationTool> onToolSelected;
  final ValueChanged<Color> onColorSelected;

  static const _annotationColors = [
    (Colors.red, 'red'),
    (Colors.blue, 'blue'),
    (Colors.green, 'green'),
    (Colors.orange, 'orange'),
    (Colors.black, 'black'),
  ];

  const _AnnotationToolbar({
    required this.activeTool,
    required this.activeColor,
    required this.enabled,
    required this.onToolSelected,
    required this.onColorSelected,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            for (final tool in AnnotationTool.values)
              _ToolButton(
                tool: tool,
                selected: tool == activeTool,
                enabled: enabled,
                onPressed: () => onToolSelected(tool),
              ),
            const SizedBox(width: 8),
            const SizedBox(height: 44, child: VerticalDivider()),
            const SizedBox(width: 8),
            for (final option in _annotationColors)
              _ColorButton(
                color: option.$1,
                label: _annotationColorLabel(strings, option.$2),
                semanticsLabel: strings.annotationColorButton(
                  _annotationColorLabel(strings, option.$2),
                ),
                selected: activeColor == option.$1,
                enabled: enabled,
                onPressed: () => onColorSelected(option.$1),
              ),
          ],
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  final AnnotationTool tool;
  final bool selected;
  final bool enabled;
  final VoidCallback onPressed;

  const _ToolButton({
    required this.tool,
    required this.selected,
    required this.enabled,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final label = _toolLabel(tool, strings);
    final foreground = !enabled
        ? Theme.of(context).disabledColor
        : selected
        ? colors.onPrimaryContainer
        : colors.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: enabled ? label : strings.annotationToolDisabled(label),
        child: Semantics(
          button: true,
          selected: selected,
          enabled: enabled,
          label: label,
          child: InkWell(
            key: Key('annotation-tool:${tool.name}'),
            onTap: enabled ? onPressed : null,
            borderRadius: BorderRadius.circular(StitcherTokens.radiusControl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: selected
                      ? colors.primaryContainer
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(
                    StitcherTokens.radiusControl,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(_toolIcon(tool), size: 20, color: foreground),
                      const SizedBox(height: 2),
                      Text(
                        label,
                        style: Theme.of(
                          context,
                        ).textTheme.labelSmall?.copyWith(color: foreground),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ColorButton extends StatelessWidget {
  final Color color;
  final String label;
  final String semanticsLabel;
  final bool selected;
  final bool enabled;
  final VoidCallback onPressed;

  const _ColorButton({
    required this.color,
    required this.label,
    required this.semanticsLabel,
    required this.selected,
    required this.enabled,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: semanticsLabel,
      child: Tooltip(
        message: label,
        child: InkWell(
          onTap: enabled ? onPressed : null,
          customBorder: const CircleBorder(),
          child: SizedBox.square(
            dimension: 48,
            child: Center(
              child: Container(
                width: selected ? 30 : 24,
                height: selected ? 30 : 24,
                padding: selected ? const EdgeInsets.all(2) : EdgeInsets.zero,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? colors.primary : colors.outline,
                    width: selected ? 2.5 : 1.5,
                  ),
                  color: selected ? colors.surface : null,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: enabled ? color : color.withAlpha(90),
                    shape: BoxShape.circle,
                    border: selected
                        ? Border.all(color: colors.outline, width: 1)
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AnnotationCanvas extends StatefulWidget {
  final StitchEngineGateway engine;
  final ProjectSummary? project;
  final int memoryBudgetMiB;
  final AnnotationTool activeTool;
  final Color activeColor;
  final double strokeWidth;
  final Color? fillColor;
  final double fontSize;
  final double opacity;
  final double blurRadius;
  final double pixelateBlockSize;
  final String annotationText;
  final String? imageAssetPath;
  final ImageProvider<Object>? previewImageProvider;
  final ValueChanged<_EditorAnnotation?> onSelectionChanged;

  const _AnnotationCanvas({
    super.key,
    required this.engine,
    required this.project,
    required this.memoryBudgetMiB,
    required this.activeTool,
    required this.activeColor,
    required this.strokeWidth,
    required this.fillColor,
    required this.fontSize,
    required this.opacity,
    required this.blurRadius,
    required this.pixelateBlockSize,
    required this.annotationText,
    required this.imageAssetPath,
    required this.previewImageProvider,
    required this.onSelectionChanged,
  });

  @override
  State<_AnnotationCanvas> createState() => _AnnotationCanvasState();
}

enum _CanvasInteraction { none, drawing, dragging, resizing, panning }

class _AnnotationCanvasState extends State<_AnnotationCanvas> {
  final TransformationController _transformController =
      TransformationController();
  ProjectDescriptor? _descriptor;
  String? _previewPath;
  String? _error;
  String? _previewError;
  List<_EditorAnnotation> _annotations = [];
  List<List<_EditorAnnotation>> _undoStack = [];
  List<List<_EditorAnnotation>> _redoStack = [];
  int _loadGeneration = 0;
  int _previewGeneration = 0;
  _CanvasInteraction _interaction = _CanvasInteraction.none;
  _EditorAnnotation? _draft;
  String? _selectedId;
  Offset? _gestureStart;
  Offset? _panLastGlobal;
  List<_EditorAnnotation>? _gestureBefore;
  _EditorAnnotation? _gestureOriginal;
  double _displayScale = 1;
  double _zoomScale = 1;
  Size _viewportSize = Size.zero;

  bool get _ready =>
      widget.project != null &&
      widget.engine.availability == EngineAvailability.ready &&
      _descriptor != null;

  double get _effectiveScreenScale =>
      math.max(0.01, _displayScale * _zoomScale);

  @override
  void initState() {
    super.initState();
    _transformController.addListener(_handleTransform);
    _loadProject();
  }

  @override
  void didUpdateWidget(covariant _AnnotationCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project?.id != widget.project?.id ||
        !identical(oldWidget.engine, widget.engine)) {
      _transformController.value = Matrix4.identity();
      _zoomScale = 1;
      _loadProject();
    } else if (oldWidget.memoryBudgetMiB != widget.memoryBudgetMiB &&
        _descriptor != null &&
        widget.project != null &&
        widget.engine.availability == EngineAvailability.ready) {
      unawaited(_loadPreview(widget.project!.id, _loadGeneration));
    }
  }

  @override
  void dispose() {
    _transformController.removeListener(_handleTransform);
    _transformController.dispose();
    super.dispose();
  }

  void _handleTransform() {
    final next = _transformController.value.getMaxScaleOnAxis();
    if (!next.isFinite || (next - _zoomScale).abs() < 0.001 || !mounted) return;
    setState(() => _zoomScale = next.clamp(0.5, 4.0).toDouble());
  }

  void _zoomBy(double factor, {Offset? focalPoint}) {
    final current = _transformController.value.getMaxScaleOnAxis();
    if (!current.isFinite || current <= 0) return;
    final next = (current * factor).clamp(0.5, 4.0).toDouble();
    if ((next - current).abs() < 0.001) return;
    final scaleFactor = next / current;
    final focal =
        focalPoint ?? Offset(_viewportSize.width / 2, _viewportSize.height / 2);
    final nextMatrix = _transformController.value.clone();
    final zoomAroundFocal = Matrix4.identity()
      ..translateByDouble(focal.dx, focal.dy, 0, 1)
      ..scaleByDouble(scaleFactor, scaleFactor, 1, 1)
      ..translateByDouble(-focal.dx, -focal.dy, 0, 1);
    _transformController.value = zoomAroundFocal * nextMatrix;
  }

  void _resetZoom() {
    _transformController.value = Matrix4.identity();
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !event.scrollDelta.dy.isFinite) return;
    final factor = event.scrollDelta.dy < 0 ? 1.15 : 1 / 1.15;
    _zoomBy(factor, focalPoint: event.localPosition);
  }

  Future<void> _loadProject() async {
    final generation = ++_loadGeneration;
    final project = widget.project;
    if (project == null ||
        widget.engine.availability != EngineAvailability.ready) {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _descriptor = null;
          _previewPath = null;
          _error = null;
          _previewError = null;
        });
      }
      return;
    }
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _descriptor = null;
      _previewPath = null;
      _error = null;
      _previewError = null;
      _annotations = [];
      _undoStack = [];
      _redoStack = [];
      _selectedId = null;
    });
    try {
      final descriptor = await widget.engine.loadProject(project.id);
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _descriptor = descriptor);

      if (descriptor.annotations != null) {
        final annotations = _decodeAnnotations(descriptor.annotations!);
        if (mounted && generation == _loadGeneration) {
          setState(() => _annotations = annotations);
        }
      }
      await _loadPreview(project.id, generation);
    } on StitchEngineException catch (_) {
      if (mounted && generation == _loadGeneration) {
        setState(
          () =>
              _error = AppLocalizations.of(context).annotationCanvasUnavailable,
        );
      }
    } on EngineUnavailableException catch (_) {
      if (mounted && generation == _loadGeneration) {
        setState(
          () => _error = AppLocalizations.of(context).composerEngineUnavailable,
        );
      }
    } catch (_) {
      if (mounted && generation == _loadGeneration) {
        setState(
          () =>
              _error = AppLocalizations.of(context).annotationPreviewLoadError,
        );
      }
    }
  }

  Future<void> _loadPreview(String projectId, int loadGeneration) async {
    final previewGeneration = ++_previewGeneration;
    try {
      final preview = await widget.engine.requestPreviewPath(
        projectId,
        maxDimension: 4096,
        includeAnnotations: false,
        memoryBudgetMiB: widget.memoryBudgetMiB,
      );
      if (mounted &&
          loadGeneration == _loadGeneration &&
          previewGeneration == _previewGeneration) {
        setState(() {
          _previewPath = preview;
          _previewError = null;
        });
      }
    } on StitchEngineException catch (_) {
      if (mounted &&
          loadGeneration == _loadGeneration &&
          previewGeneration == _previewGeneration) {
        setState(
          () => _previewError = AppLocalizations.of(
            context,
          ).annotationPreviewLoadFailed,
        );
      }
    } on EngineUnavailableException catch (_) {
      if (mounted &&
          loadGeneration == _loadGeneration &&
          previewGeneration == _previewGeneration) {
        setState(
          () => _previewError = AppLocalizations.of(
            context,
          ).composerEngineUnavailable,
        );
      }
    } catch (_) {
      if (mounted &&
          loadGeneration == _loadGeneration &&
          previewGeneration == _previewGeneration) {
        setState(
          () => _previewError = AppLocalizations.of(
            context,
          ).annotationPreviewLoadFailed,
        );
      }
    }
  }

  String annotationsJson() =>
      jsonEncode([for (final annotation in _annotations) annotation.toJson()]);

  Set<String> imageAssetPaths() => {
    for (final annotation in _annotations)
      if (_imagePathFromAnnotationText(annotation.text) case final String path)
        path,
  };

  void clearSelection() {
    if (_selectedId == null) return;
    setState(() => _selectedId = null);
    widget.onSelectionChanged(null);
  }

  void updateSelectedText(String value) =>
      _editSelected((annotation) => annotation.text = value);

  void updateSelectedColor(Color value) =>
      _editSelected((annotation) => annotation.color = value);

  void updateSelectedStrokeWidth(double value) =>
      _editSelected((annotation) => annotation.strokeWidth = value);

  void updateSelectedOpacity(double value) =>
      _editSelected((annotation) => annotation.opacity = value);

  void updateSelectedFontSize(double value) =>
      _editSelected((annotation) => annotation.fontSize = value);

  void updateSelectedBlurRadius(double value) =>
      _editSelected((annotation) => annotation.blurRadius = value);

  void updateSelectedPixelateBlockSize(double value) =>
      _editSelected((annotation) => annotation.pixelateBlockSize = value);

  void updateSelectedFillColor(Color? value) =>
      _editSelected((annotation) => annotation.fillColor = value);

  void removeSelected() {
    final selectedId = _selectedId;
    if (selectedId == null) return;
    final selected = _findById(selectedId);
    if (selected == null) return;
    final before = _cloneList(_annotations);
    setState(() {
      _annotations = _annotations.where((a) => a.id != selectedId).toList();
      _undoStack = [..._undoStack, before];
      _redoStack = [];
      _selectedId = null;
    });
    widget.onSelectionChanged(null);
  }

  void _editSelected(void Function(_EditorAnnotation annotation) edit) {
    final selectedId = _selectedId;
    if (selectedId == null) return;
    final selected = _findById(selectedId);
    if (selected == null) return;
    final before = _cloneList(_annotations);
    edit(selected);
    if (_snapshotJson(before) == _snapshotJson(_annotations)) return;
    setState(() {
      _undoStack = [..._undoStack, before];
      _redoStack = [];
    });
    widget.onSelectionChanged(selected.copy());
  }

  void undo() {
    if (_undoStack.isEmpty) return;
    setState(() {
      _redoStack = [..._redoStack, _cloneList(_annotations)];
      _annotations = _undoStack.removeLast();
      _selectedId = null;
    });
    widget.onSelectionChanged(null);
  }

  void redo() {
    if (_redoStack.isEmpty) return;
    setState(() {
      _undoStack = [..._undoStack, _cloneList(_annotations)];
      _annotations = _redoStack.removeLast();
      _selectedId = null;
    });
    widget.onSelectionChanged(null);
  }

  void _onPanStart(Offset local, Offset global, Size displaySize) {
    if (!_ready) return;
    final point = _toDocument(local, displaySize);
    _gestureStart = point;
    _panLastGlobal = global;
    _gestureBefore = _cloneList(_annotations);
    if (widget.activeTool == AnnotationTool.none) {
      final selected = _selectedId == null ? null : _findById(_selectedId!);
      if (selected != null && _near(selected.geometry.bottomRight, point)) {
        _interaction = _CanvasInteraction.resizing;
        _gestureOriginal = selected.copy();
        widget.onSelectionChanged(selected.copy());
        return;
      }
      final hit = _hitTest(point);
      _selectedId = hit?.id;
      if (hit != null) {
        _interaction = _CanvasInteraction.dragging;
        _gestureOriginal = hit.copy();
      } else if (_zoomScale > 1.001) {
        _interaction = _CanvasInteraction.panning;
      } else {
        _interaction = _CanvasInteraction.none;
      }
      setState(() {});
      widget.onSelectionChanged(hit?.copy());
      return;
    }
    if (widget.activeTool == AnnotationTool.imageOverlay &&
        widget.imageAssetPath == null) {
      return;
    }
    _interaction = _CanvasInteraction.drawing;
    final fillColor = switch (widget.activeTool) {
      AnnotationTool.highlight ||
      AnnotationTool.solidRedaction => widget.fillColor ?? widget.activeColor,
      AnnotationTool.rectangle || AnnotationTool.ellipse => widget.fillColor,
      _ => null,
    };
    _draft = _EditorAnnotation(
      id: _newUuidV4(),
      tool: widget.activeTool,
      geometry: Rect.fromPoints(point, point),
      points: widget.activeTool == AnnotationTool.freehand ? [point] : null,
      color: widget.activeColor,
      strokeWidth: widget.strokeWidth,
      fillColor: fillColor,
      fontSize: widget.fontSize,
      opacity: widget.opacity,
      blurRadius: widget.blurRadius,
      pixelateBlockSize: widget.pixelateBlockSize,
      text: switch (widget.activeTool) {
        AnnotationTool.text ||
        AnnotationTool.watermark => widget.annotationText,
        AnnotationTool.imageOverlay => 'image:${widget.imageAssetPath}',
        _ => '',
      },
      zOrder: _annotations.length,
    );
    setState(() {});
  }

  void _onPanUpdate(Offset local, Offset global, Size displaySize) {
    if (!_ready || _gestureStart == null) return;
    if (_interaction == _CanvasInteraction.panning) {
      final previous = _panLastGlobal;
      _panLastGlobal = global;
      if (previous == null) return;
      final delta = global - previous;
      final next = _transformController.value.clone();
      final translate = Matrix4.identity()
        ..translateByDouble(delta.dx, delta.dy, 0, 1);
      _transformController.value = translate * next;
      return;
    }
    final point = _toDocument(local, displaySize);
    if (_interaction == _CanvasInteraction.drawing) {
      final draft = _draft;
      if (draft == null) return;
      draft.geometry = Rect.fromPoints(_gestureStart!, point);
      if (draft.tool == AnnotationTool.line ||
          draft.tool == AnnotationTool.arrow) {
        draft.points = [_gestureStart!, point];
      } else if (draft.tool == AnnotationTool.freehand) {
        final points = draft.points ??= <Offset>[];
        if (points.isEmpty || (points.last - point).distance >= 2) {
          points.add(point);
          draft.geometry = _boundsForPoints(points);
        }
      }
      setState(() {});
      return;
    }
    final original = _gestureOriginal;
    if (original == null) return;
    final selected = _findById(original.id);
    if (selected == null) return;
    if (_interaction == _CanvasInteraction.resizing) {
      selected.geometry = Rect.fromLTRB(
        original.geometry.left,
        original.geometry.top,
        math.max(original.geometry.left + 2, point.dx).toDouble(),
        math.max(original.geometry.top + 2, point.dy).toDouble(),
      );
    } else if (_interaction == _CanvasInteraction.dragging) {
      final delta = point - _gestureStart!;
      selected.geometry = original.geometry.shift(delta);
      if (selected.points != null && original.points != null) {
        selected.points = [for (final item in original.points!) item + delta];
      }
    }
    setState(() {});
  }

  void _onPanEnd() {
    if (_interaction == _CanvasInteraction.drawing && _draft != null) {
      final draft = _draft!;
      final minimum = draft.tool == AnnotationTool.freehand
          ? (draft.points?.length ?? 0) >= 2
          : draft.geometry.width >= 3 || draft.geometry.height >= 3;
      if (minimum) {
        if (draft.geometry.width < 3 || draft.geometry.height < 3) {
          draft.geometry = _minimumRect(draft.geometry);
        }
        _annotations = [..._annotations, draft];
        _selectedId = draft.id;
      }
    }
    if (_gestureBefore != null &&
        _snapshotJson(_gestureBefore!) != _snapshotJson(_annotations)) {
      _undoStack = [..._undoStack, _gestureBefore!];
      _redoStack = [];
    }
    _interaction = _CanvasInteraction.none;
    _draft = null;
    _gestureStart = null;
    _panLastGlobal = null;
    _gestureBefore = null;
    _gestureOriginal = null;
    setState(() {});
    final selected = _selectedId == null ? null : _findById(_selectedId!);
    widget.onSelectionChanged(selected?.copy());
  }

  Offset _toDocument(Offset local, Size displaySize) {
    final descriptor = _descriptor!;
    final crop = descriptor.crop;
    final cropX = crop?.x.toDouble() ?? 0;
    final cropY = crop?.y.toDouble() ?? 0;
    final x =
        (local.dx / displaySize.width * descriptor.canvasWidth)
            .clamp(0, descriptor.canvasWidth.toDouble())
            .toDouble() +
        cropX;
    final y =
        (local.dy / displaySize.height * descriptor.canvasHeight)
            .clamp(0, descriptor.canvasHeight.toDouble())
            .toDouble() +
        cropY;
    return Offset(x, y);
  }

  _EditorAnnotation? _findById(String id) {
    for (final annotation in _annotations) {
      if (annotation.id == id) return annotation;
    }
    return null;
  }

  _EditorAnnotation? _hitTest(Offset point) {
    final hitPadding = math.max(14.0, 24.0 / _effectiveScreenScale);
    for (final annotation in _annotations.reversed) {
      if (annotation.geometry.inflate(hitPadding).contains(point)) {
        return annotation;
      }
    }
    return null;
  }

  bool _near(Offset left, Offset right) {
    final handleRadius = math.max(18.0, 24.0 / _effectiveScreenScale);
    return (left - right).distance <= handleRadius;
  }

  List<_EditorAnnotation> _cloneList(List<_EditorAnnotation> source) => [
    for (final annotation in source) annotation.copy(),
  ];

  String _snapshotJson(List<_EditorAnnotation> source) =>
      jsonEncode([for (final annotation in source) annotation.toJson()]);

  List<_EditorAnnotation> _decodeAnnotations(List<Map<String, dynamic>> raw) {
    return [
      for (final value in raw)
        if (_EditorAnnotation.fromJson(value)
            case final _EditorAnnotation annotation)
          annotation,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final semantic = StitcherSemanticColors.of(context);
    final textDirection = Directionality.of(context);
    if (!_ready) {
      return ColoredBox(
        color: semantic.canvasMat,
        child: Center(
          child: _error == null
              ? StatusBanner(
                  title: widget.project == null
                      ? strings.annotationCanvasCreateFirst
                      : strings.annotationCanvasUnavailable,
                  message: widget.project == null
                      ? strings.annotationCanvasCreateFirstHint
                      : EngineStatusLabel.localized(
                          widget.engine.availability,
                          () => strings.composerEngineReady,
                          () => strings.composerEngineUnavailable,
                        ),
                  icon: Icons.edit_off_outlined,
                  liveRegion: false,
                )
              : StatusBanner(
                  title: strings.annotationCanvasUnavailable,
                  message: _error!,
                  icon: Icons.error_outline,
                  isError: true,
                ),
        ),
      );
    }
    final descriptor = _descriptor!;
    final cropOffset = descriptor.crop == null
        ? Offset.zero
        : Offset(descriptor.crop!.x.toDouble(), descriptor.crop!.y.toDouble());
    return ColoredBox(
      color: semantic.canvasMat,
      child: LayoutBuilder(
        builder: (context, constraints) {
          _viewportSize = constraints.biggest;
          final renderAnnotations = <_EditorAnnotation>[
            ..._annotations,
            if (_draft case final _EditorAnnotation draft) draft,
          ]..sort((left, right) => left.zOrder.compareTo(right.zOrder));
          final available = Size(
            math.max(1, constraints.maxWidth - 48).toDouble(),
            math.max(1, constraints.maxHeight - 48).toDouble(),
          );
          final double scale = math
              .min(
                available.width / descriptor.canvasWidth.toDouble().max(1),
                available.height / descriptor.canvasHeight.toDouble().max(1),
              )
              .toDouble();
          _displayScale = scale;
          final displaySize = Size(
            (descriptor.canvasWidth * scale).toDouble(),
            (descriptor.canvasHeight * scale).toDouble(),
          );
          final zoomed = (_zoomScale - 1.0).abs() > 0.01;
          final canvasChild = Center(
            child: GestureDetector(
              key: const Key('annotation-canvas'),
              behavior: HitTestBehavior.opaque,
              onPanStart: (details) => _onPanStart(
                details.localPosition,
                details.globalPosition,
                displaySize,
              ),
              onPanUpdate: (details) => _onPanUpdate(
                details.localPosition,
                details.globalPosition,
                displaySize,
              ),
              onPanEnd: (_) => _onPanEnd(),
              child: SizedBox(
                width: displaySize.width,
                height: displaySize.height,
                child: RepaintBoundary(
                  key: const Key('annotation-canvas-render'),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_previewPath case final String previewPath)
                        Stack(
                          fit: StackFit.expand,
                          children: [
                            // Keep the bounded editor surface opaque
                            // behind a decoded preview image.
                            const ColoredBox(color: Colors.white),
                            Image(
                              image:
                                  widget.previewImageProvider ??
                                  FileImage(File(previewPath)),
                              fit: BoxFit.fill,
                              errorBuilder: (context, error, stackTrace) =>
                                  ColoredBox(
                                    color: colors.surfaceContainerLow,
                                    child: Center(
                                      child: Text(
                                        strings.annotationPreviewUnavailable,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: colors.onSurface,
                                        ),
                                      ),
                                    ),
                                  ),
                            ),
                          ],
                        )
                      else
                        ColoredBox(
                          color: colors.surfaceContainerLow,
                          child: Center(
                            child: _previewError == null
                                ? const CircularProgressIndicator()
                                : Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Text(
                                      _previewError!,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: colors.onSurface),
                                    ),
                                  ),
                          ),
                        ),
                      for (final annotation in renderAnnotations) ...[
                        if (annotation.tool == AnnotationTool.imageOverlay ||
                            annotation.tool == AnnotationTool.blur ||
                            annotation.tool == AnnotationTool.pixelate)
                          _buildAnnotationVisual(
                            context,
                            annotation,
                            scale,
                            cropOffset,
                            descriptor,
                            _previewPath,
                            strings,
                          ),
                        // Keep the vector body, effect outline, image
                        // border, and selection handle at the
                        // annotation's z-order. A single final
                        // CustomPaint would force every vector above
                        // later image/effect annotations.
                        CustomPaint(
                          painter: _AnnotationPainter(
                            annotations: [annotation],
                            selectedId: _selectedId,
                            viewportWidth: descriptor.canvasWidth.toDouble(),
                            viewportHeight: descriptor.canvasHeight.toDouble(),
                            documentWidth: descriptor.documentWidth.toDouble(),
                            documentHeight: descriptor.documentHeight
                                .toDouble(),
                            cropOffset: cropOffset,
                            textDirection: textDirection,
                            zoomScale: _zoomScale,
                            selectionOuterStroke: semantic.overlayOuterStroke,
                            selectionInnerStroke: colors.primary,
                            selectionHandleFill: colors.surface,
                          ),
                        ),
                      ],
                      if (_interaction == _CanvasInteraction.none &&
                          _selectedId != null)
                        const IgnorePointer(child: SizedBox.shrink()),
                    ],
                  ),
                ),
              ),
            ),
          );
          return Stack(
            children: [
              Positioned.fill(
                child: Listener(
                  onPointerSignal: _handlePointerSignal,
                  child: widget.activeTool == AnnotationTool.none
                      ? InteractiveViewer(
                          transformationController: _transformController,
                          panEnabled: false,
                          scaleEnabled: true,
                          minScale: 0.5,
                          maxScale: 4.0,
                          boundaryMargin: const EdgeInsets.all(240),
                          child: canvasChild,
                        )
                      : ClipRect(
                          child: Transform(
                            transform: _transformController.value,
                            child: canvasChild,
                          ),
                        ),
                ),
              ),
              if (zoomed)
                PositionedDirectional(
                  end: 12,
                  bottom: 12,
                  child: Tooltip(
                    message: strings.annotationZoomResetTooltip,
                    child: Material(
                      color: colors.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          StitcherTokens.radiusPanel,
                        ),
                        side: BorderSide(color: colors.outline),
                      ),
                      child: TextButton.icon(
                        key: const Key('annotation-zoom-reset'),
                        onPressed: _resetZoom,
                        icon: const Icon(Icons.center_focus_strong, size: 18),
                        label: Text(
                          strings.composerZoom((_zoomScale * 100).round()),
                          style: StitcherTypography.tabular(
                            Theme.of(context).textTheme.labelMedium,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildImageOverlay(
    BuildContext context,
    _EditorAnnotation annotation,
    double scale,
    Offset cropOffset,
    ProjectDescriptor descriptor,
    AppLocalizations strings,
  ) {
    final relativePath = _imagePathFromAnnotationText(annotation.text);
    if (relativePath == null || !_isManagedAnnotationAssetPath(relativePath)) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    final rect = annotation.geometry;
    final width = math.max(1, (rect.width * scale).round()).toInt();
    final height = math.max(1, (rect.height * scale).round()).toInt();
    final image = Image.file(
      File(p.join(descriptor.projectPath, relativePath)),
      fit: BoxFit.fill,
      cacheWidth: width.clamp(1, 4096).toInt(),
      cacheHeight: height.clamp(1, 4096).toInt(),
      errorBuilder: (context, error, stackTrace) => ColoredBox(
        color: colors.surfaceContainerLow,
        child: Center(
          child: Text(
            strings.annotationPreviewUnavailable,
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.onSurface),
          ),
        ),
      ),
    );
    return Positioned(
      left: (rect.left - cropOffset.dx) * scale,
      top: (rect.top - cropOffset.dy) * scale,
      width: width.toDouble(),
      height: height.toDouble(),
      child: IgnorePointer(
        child: Transform.rotate(
          angle: annotation.rotation * math.pi / 180,
          child: Opacity(
            opacity: annotation.opacity.clamp(0, 1).toDouble(),
            child: image,
          ),
        ),
      ),
    );
  }

  Widget _buildAnnotationVisual(
    BuildContext context,
    _EditorAnnotation annotation,
    double scale,
    Offset cropOffset,
    ProjectDescriptor descriptor,
    String? previewPath,
    AppLocalizations strings,
  ) {
    if (annotation.tool == AnnotationTool.imageOverlay) {
      return _buildImageOverlay(
        context,
        annotation,
        scale,
        cropOffset,
        descriptor,
        strings,
      );
    }
    if (previewPath == null) return const SizedBox.shrink();

    final effectRadius = annotation.tool == AnnotationTool.blur
        ? annotation.blurRadius
        : annotation.pixelateBlockSize;
    final halo = math.max(1.0, effectRadius) * scale;
    final rect = Rect.fromLTRB(
      (annotation.geometry.left - cropOffset.dx) * scale - halo,
      (annotation.geometry.top - cropOffset.dy) * scale - halo,
      (annotation.geometry.right - cropOffset.dx) * scale + halo,
      (annotation.geometry.bottom - cropOffset.dy) * scale + halo,
    );
    final clipper = _AnnotationRectClipper(rect);

    if (annotation.tool == AnnotationTool.blur) {
      // BackdropFilter keeps the annotation-free Rust preview as the source
      // image and applies a bounded live effect over the requested region.
      // It is intentionally clipped to the halo so the editor has the same
      // edge behavior as Rust's halo-aware export without duplicating pixels.
      return Positioned.fill(
        child: ClipRect(
          clipper: clipper,
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(
              sigmaX: math.max(0.1, annotation.blurRadius * 0.5),
              sigmaY: math.max(0.1, annotation.blurRadius * 0.5),
            ),
            child: const SizedBox.expand(),
          ),
        ),
      );
    }

    // A deliberately low-resolution copy of the bounded preview produces a
    // real block effect while keeping Flutter memory proportional to the
    // document dimensions divided by the configured block size.
    final cacheWidth = math.max(
      1,
      (descriptor.documentWidth / math.max(1.0, effectRadius)).ceil(),
    );
    final cacheHeight = math.max(
      1,
      (descriptor.documentHeight / math.max(1.0, effectRadius)).ceil(),
    );
    return Positioned.fill(
      child: ClipRect(
        clipper: clipper,
        child: Image.file(
          File(previewPath),
          fit: BoxFit.fill,
          filterQuality: FilterQuality.none,
          cacheWidth: cacheWidth,
          cacheHeight: cacheHeight,
          errorBuilder: (context, error, stackTrace) => const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _AnnotationProperties extends StatelessWidget {
  final AnnotationTool activeTool;
  final bool enabled;
  final bool isSelection;
  final String? selectionId;
  final double strokeWidth;
  final double opacity;
  final double fontSize;
  final double blurRadius;
  final double pixelateBlockSize;
  final bool fillEnabled;
  final Color fillColor;
  final String text;
  final String? imageAssetPath;
  final bool pickingImage;
  final ValueChanged<double> onStrokeWidthChanged;
  final ValueChanged<double> onOpacityChanged;
  final ValueChanged<double> onFontSizeChanged;
  final ValueChanged<double> onBlurRadiusChanged;
  final ValueChanged<double> onPixelateBlockSizeChanged;
  final ValueChanged<bool> onFillEnabledChanged;
  final ValueChanged<Color> onFillColorChanged;
  final ValueChanged<String> onTextChanged;
  final Future<void> Function() onChooseImage;
  final VoidCallback? onDelete;

  static const _fillColors = [
    (Colors.red, 'red'),
    (Colors.blue, 'blue'),
    (Colors.green, 'green'),
    (Colors.orange, 'orange'),
    (Colors.black, 'black'),
    (Colors.white, 'white'),
  ];

  const _AnnotationProperties({
    required this.activeTool,
    required this.enabled,
    required this.isSelection,
    required this.selectionId,
    required this.strokeWidth,
    required this.opacity,
    required this.fontSize,
    required this.blurRadius,
    required this.pixelateBlockSize,
    required this.fillEnabled,
    required this.fillColor,
    required this.text,
    required this.imageAssetPath,
    required this.pickingImage,
    required this.onStrokeWidthChanged,
    required this.onOpacityChanged,
    required this.onFontSizeChanged,
    required this.onBlurRadiusChanged,
    required this.onPixelateBlockSizeChanged,
    required this.onFillEnabledChanged,
    required this.onFillColorChanged,
    required this.onTextChanged,
    required this.onChooseImage,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final toolLabel = _toolLabel(activeTool, strings);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  strings.annotationPropertiesTitle,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
            if (isSelection && onDelete != null)
              IconButton(
                key: const Key('annotation-delete'),
                tooltip: strings.annotationDelete,
                onPressed: enabled ? onDelete : null,
                icon: const Icon(Icons.delete_outline),
                color: Theme.of(context).colorScheme.error,
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          isSelection
              ? strings.annotationPropertiesSelected(toolLabel)
              : strings.annotationPropertiesTool(toolLabel),
        ),
        if (_supportsText(activeTool)) ...[
          const SizedBox(height: 16),
          TextFormField(
            key: ValueKey(
              'annotation-text-${selectionId ?? 'default-${activeTool.name}'}',
            ),
            initialValue: text,
            enabled: enabled,
            maxLength: 512,
            minLines: 1,
            maxLines: activeTool == AnnotationTool.watermark ? 2 : 4,
            decoration: InputDecoration(
              labelText: activeTool == AnnotationTool.watermark
                  ? strings.annotationWatermarkTextLabel
                  : strings.annotationTextContentLabel,
              hintText: strings.annotationTextHint,
            ),
            onChanged: onTextChanged,
          ),
          Text(strings.annotationFontSizeLabel(fontSize.round())),
          Slider(
            key: const Key('annotation-font-size'),
            value: fontSize.clamp(8, 144).toDouble(),
            min: 8,
            max: 144,
            divisions: 136,
            label: strings.commonPixelsSemantics(fontSize.round()),
            onChanged: enabled ? onFontSizeChanged : null,
          ),
        ],
        if (activeTool == AnnotationTool.blur) ...[
          const SizedBox(height: 16),
          Text(strings.annotationBlurRadiusLabel(blurRadius.round())),
          Slider(
            key: const Key('annotation-blur-radius'),
            value: blurRadius.clamp(1, 32).toDouble(),
            min: 1,
            max: 32,
            divisions: 31,
            label: strings.commonPixelsSemantics(blurRadius.round()),
            onChanged: enabled ? onBlurRadiusChanged : null,
          ),
        ],
        if (activeTool == AnnotationTool.pixelate) ...[
          const SizedBox(height: 16),
          Text(strings.annotationBlockSizeLabel(pixelateBlockSize.round())),
          Slider(
            key: const Key('annotation-block-size'),
            value: pixelateBlockSize.clamp(2, 64).toDouble(),
            min: 2,
            max: 64,
            divisions: 62,
            label: strings.commonPixelsSemantics(pixelateBlockSize.round()),
            onChanged: enabled ? onPixelateBlockSizeChanged : null,
          ),
        ],
        if (activeTool == AnnotationTool.imageOverlay) ...[
          const SizedBox(height: 16),
          Text(
            imageAssetPath == null
                ? strings.annotationNoOverlayImage
                : strings.annotationProjectAsset(imageAssetPath!),
            key: const Key('annotation-image-asset-path'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('annotation-image-picker'),
            onPressed: enabled && !pickingImage ? onChooseImage : null,
            icon: pickingImage
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add_photo_alternate_outlined),
            label: Text(
              imageAssetPath == null
                  ? strings.annotationChooseImage
                  : strings.annotationReplaceImage,
            ),
          ),
        ],
        if (_supportsFill(activeTool)) ...[
          const SizedBox(height: 8),
          SwitchListTile(
            key: const Key('annotation-fill-enabled'),
            contentPadding: EdgeInsets.zero,
            title: Text(strings.annotationFillShape),
            subtitle: Text(strings.annotationFillShapeDescription),
            value: fillEnabled,
            onChanged: enabled ? onFillEnabledChanged : null,
          ),
          Wrap(
            spacing: 4,
            children: [
              for (final option in _fillColors)
                _ColorButton(
                  color: option.$1,
                  label: _annotationColorLabel(strings, option.$2),
                  semanticsLabel: strings.annotationFillColorLabel(
                    _annotationColorLabel(strings, option.$2),
                  ),
                  selected: fillEnabled && fillColor == option.$1,
                  enabled: enabled,
                  onPressed: () => onFillColorChanged(option.$1),
                ),
            ],
          ),
        ],
        if (_supportsStroke(activeTool)) ...[
          const SizedBox(height: 8),
          Text(strings.annotationStrokeWidthLabel(strokeWidth.round())),
          Slider(
            key: const Key('annotation-stroke-width'),
            value: strokeWidth.clamp(1, 64).toDouble(),
            min: 1,
            max: 64,
            divisions: 63,
            label: strings.commonPixelsSemantics(strokeWidth.round()),
            onChanged: enabled ? onStrokeWidthChanged : null,
          ),
        ],
        const SizedBox(height: 8),
        Text(strings.annotationOpacityLabel((opacity * 100).round())),
        Slider(
          key: const Key('annotation-opacity'),
          // Redaction is always fully opaque so protected content can never
          // be revealed by lowering a shared opacity control.
          value: opacity.clamp(0.05, 1).toDouble(),
          min: 0.05,
          max: 1,
          divisions: 19,
          label: strings.commonPercentSemantics((opacity * 100).round()),
          onChanged: enabled && activeTool != AnnotationTool.solidRedaction
              ? onOpacityChanged
              : null,
        ),
        Text(
          enabled
              ? strings.annotationDragCreateHint
              : strings.annotationLoadProjectHint,
        ),
        const SizedBox(height: 8),
        Text(strings.annotationGeometryHelp),
      ],
    );
  }
}

class _CompactAnnotationProperties extends StatelessWidget {
  final bool enabled;
  final Widget child;

  const _CompactAnnotationProperties({
    required this.enabled,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: ExpansionTile(
        key: const Key('annotation-properties-toggle'),
        enabled: enabled,
        leading: const Icon(Icons.tune),
        title: Text(strings.annotationPropertiesToggle),
        children: [SizedBox(height: 320, child: child)],
      ),
    );
  }
}

class _AnnotationPainter extends CustomPainter {
  final List<_EditorAnnotation> annotations;
  final String? selectedId;
  final double viewportWidth;
  final double viewportHeight;
  final double documentWidth;
  final double documentHeight;

  /// Document-space origin of the cropped viewport; annotations are stored
  /// in document coordinates and are translated by this offset before
  /// painting onto the crop-local canvas.
  final Offset cropOffset;
  final TextDirection textDirection;
  final double zoomScale;
  final Color selectionOuterStroke;
  final Color selectionInnerStroke;
  final Color selectionHandleFill;

  _AnnotationPainter({
    required this.annotations,
    required this.selectedId,
    required this.viewportWidth,
    required this.viewportHeight,
    required this.documentWidth,
    required this.documentHeight,
    required this.cropOffset,
    required this.textDirection,
    required this.zoomScale,
    required this.selectionOuterStroke,
    required this.selectionInnerStroke,
    required this.selectionHandleFill,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // The viewport is crop-local, so its display scale is derived from the
    // visible canvas dimensions. Annotation coordinates remain in document
    // pixels and are translated by the crop origin before painting.
    final sx = size.width / viewportWidth.max(1);
    final sy = size.height / viewportHeight.max(1);
    canvas.save();
    canvas
      ..translate(-cropOffset.dx * sx, -cropOffset.dy * sy)
      ..scale(sx, sy)
      // Keep malformed/out-of-document annotation geometry from escaping the
      // authoritative document bounds even though the viewport clip is
      // crop-local.
      ..clipRect(Rect.fromLTWH(0, 0, documentWidth, documentHeight));
    for (final annotation in annotations) {
      _paintAnnotation(canvas, annotation, sx);
    }
    canvas.restore();
  }

  void _paintAnnotation(
    Canvas canvas,
    _EditorAnnotation annotation,
    double displayScale,
  ) {
    canvas.save();
    final rotation = annotation.rotation * math.pi / 180;
    if (rotation != 0) {
      final center = annotation.geometry.center;
      canvas.translate(center.dx, center.dy);
      canvas.rotate(rotation);
      canvas.translate(-center.dx, -center.dy);
    }
    _paintAnnotationBody(canvas, annotation, displayScale);
    if (annotation.id == selectedId) {
      _paintSelection(canvas, annotation, displayScale * zoomScale);
    }
    canvas.restore();
  }

  void _paintAnnotationBody(
    Canvas canvas,
    _EditorAnnotation annotation,
    double displayScale,
  ) {
    final annotationOpacity = annotation.opacity.clamp(0, 1).toDouble();
    final color = annotation.color.withAlpha((annotationOpacity * 255).round());
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = annotation.strokeWidth
      ..strokeCap = StrokeCap.round;
    final fillColor = annotation.fillColor ?? annotation.color;
    final fillOpacity =
        annotation.tool == AnnotationTool.highlight &&
            annotation.fillColor == null
        ? 0.35
        : 1.0;
    final fill = Paint()
      ..color = fillColor.withAlpha(
        (annotationOpacity * fillOpacity * fillColor.a * 255).round(),
      )
      ..style = PaintingStyle.fill;
    final rect = annotation.geometry;
    switch (annotation.tool) {
      case AnnotationTool.rectangle:
      case AnnotationTool.ellipse:
        if (annotation.tool == AnnotationTool.rectangle) {
          if (annotation.fillColor != null) canvas.drawRect(rect, fill);
          canvas.drawRect(rect, stroke);
        } else {
          if (annotation.fillColor != null) canvas.drawOval(rect, fill);
          canvas.drawOval(rect, stroke);
        }
      case AnnotationTool.line:
      case AnnotationTool.arrow:
      case AnnotationTool.freehand:
        final points = annotation.points ?? [];
        if (points.length < 2) break;
        final path = Path()..moveTo(points.first.dx, points.first.dy);
        for (final point in points.skip(1)) {
          path.lineTo(point.dx, point.dy);
        }
        canvas.drawPath(path, stroke);
        if (annotation.tool == AnnotationTool.arrow) {
          _paintArrowHead(canvas, points, stroke, displayScale);
        }
      case AnnotationTool.text:
        _paintText(canvas, annotation, color);
      case AnnotationTool.highlight:
        canvas.drawRect(rect, fill);
      case AnnotationTool.blur:
        _paintEffectOutline(canvas, rect);
      case AnnotationTool.pixelate:
        _paintEffectOutline(canvas, rect);
      case AnnotationTool.generativeRemoval:
        _paintEffectOutline(canvas, rect);
        final marker = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5;
        for (var x = rect.left; x < rect.right; x += 8) {
          canvas.drawLine(Offset(x, rect.top), Offset(x + 6, rect.top), marker);
          canvas.drawLine(
            Offset(x, rect.bottom),
            Offset(x + 6, rect.bottom),
            marker,
          );
        }
      case AnnotationTool.solidRedaction:
        canvas.drawRect(
          rect,
          Paint()
            // Rust deliberately ignores the opacity slider and falls back to
            // opaque black when no fill color was persisted.
            ..color = (annotation.fillColor ?? Colors.black).withAlpha(255)
            ..style = PaintingStyle.fill,
        );
      case AnnotationTool.imageOverlay:
        canvas.drawRect(rect, stroke);
      case AnnotationTool.watermark:
        _paintWatermark(canvas, annotation, color);
      case AnnotationTool.none:
        break;
    }
  }

  void _paintText(Canvas canvas, _EditorAnnotation annotation, Color color) {
    if (annotation.text.isEmpty) return;
    final painter = TextPainter(
      text: TextSpan(
        text: annotation.text,
        style: TextStyle(
          color: color,
          fontSize: annotation.fontSize,
          fontFamily: 'NotoSans',
          fontFamilyFallback: const ['NotoSansCJK'],
        ),
      ),
      textDirection: textDirection,
    )..layout(maxWidth: annotation.geometry.width.max(1));
    painter.paint(canvas, annotation.geometry.topLeft);
  }

  void _paintWatermark(
    Canvas canvas,
    _EditorAnnotation annotation,
    Color color,
  ) {
    if (annotation.text.isEmpty) return;
    final opacityColor = color.withAlpha(
      (annotation.opacity.clamp(0, 1) * 0.65 * 255).round(),
    );
    final fontSize = math.max(annotation.fontSize, 1.0);
    final painter = TextPainter(
      text: TextSpan(
        text: annotation.text,
        style: TextStyle(
          color: opacityColor,
          fontSize: fontSize,
          fontFamily: 'NotoSans',
          fontFamilyFallback: const ['NotoSansCJK'],
        ),
      ),
      textDirection: textDirection,
    )..layout(maxWidth: math.max(annotation.geometry.width, 1.0));
    final charFactor = _hasWideScript(annotation.text) ? 1.05 : 0.7;
    final horizontalStep =
        (fontSize *
                (math.max(annotation.text.characters.length, 1) * charFactor +
                    2.0))
            .clamp(1, double.infinity)
            .toDouble();
    final verticalStep = (fontSize * 3.0).clamp(1, double.infinity).toDouble();
    final rect = annotation.geometry;
    var row = 0;
    var y = rect.top;
    while (y < rect.bottom) {
      final x = rect.left - (row.isEven ? 0.0 : horizontalStep / 2.0);
      var tileX = x;
      while (tileX < rect.right) {
        painter.paint(canvas, Offset(tileX, y));
        tileX += horizontalStep;
      }
      y += verticalStep;
      row += 1;
    }
  }

  void _paintArrowHead(
    Canvas canvas,
    List<Offset> points,
    Paint paint,
    double displayScale,
  ) {
    final end = points.last;
    final previous = points[points.length - 2];
    final angle = math.atan2(end.dy - previous.dy, end.dx - previous.dx);
    final size =
        (paint.strokeWidth * displayScale * 4).clamp(6.0, 48.0) / displayScale;
    final left = Offset(
      end.dx - size * math.cos(angle - 0.55),
      end.dy - size * math.sin(angle - 0.55),
    );
    final right = Offset(
      end.dx - size * math.cos(angle + 0.55),
      end.dy - size * math.sin(angle + 0.55),
    );
    final path = Path()
      ..moveTo(end.dx, end.dy)
      ..lineTo(left.dx, left.dy)
      ..lineTo(right.dx, right.dy)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..color = paint.color
        ..style = PaintingStyle.fill,
    );
  }

  void _paintSelection(
    Canvas canvas,
    _EditorAnnotation annotation,
    double screenScale,
  ) {
    final safeScale = math.max(0.01, screenScale);
    final inflate = 4.0 / safeScale;
    final strokeWidth = 2.0 / safeScale;
    final haloWidth = 4.0 / safeScale;
    final handleRadius = 7.0 / safeScale;
    final selectionRect = annotation.geometry.inflate(inflate);
    final outerBorder = Paint()
      ..color = selectionOuterStroke
      ..style = PaintingStyle.stroke
      ..strokeWidth = haloWidth;
    final innerBorder = Paint()
      ..color = selectionInnerStroke
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas
      ..drawRect(selectionRect, outerBorder)
      ..drawRect(selectionRect, innerBorder);
    final handleFill = Paint()
      ..color = selectionHandleFill
      ..style = PaintingStyle.fill;
    canvas
      ..drawCircle(annotation.geometry.bottomRight, handleRadius, outerBorder)
      ..drawCircle(annotation.geometry.bottomRight, handleRadius, handleFill)
      ..drawCircle(annotation.geometry.bottomRight, handleRadius, innerBorder);
  }

  void _paintEffectOutline(Canvas canvas, Rect rect) {
    final border = Paint()
      ..color = Colors.blueAccent.withValues(alpha: 0.7)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final dashed = Path()..addRect(rect);
    canvas.drawPath(_dashPath(dashed, 6, 4), border);
  }

  Path _dashPath(Path source, double dash, double gap) {
    final result = Path();
    for (final metric in source.computeMetrics()) {
      var distance = 0.0;
      var draw = true;
      while (distance < metric.length) {
        final length = draw ? dash : gap;
        final end = (distance + length).clamp(0.0, metric.length).toDouble();
        if (draw) {
          result.addPath(metric.extractPath(distance, end), Offset.zero);
        }
        distance = end;
        draw = !draw;
      }
    }
    return result;
  }

  @override
  bool shouldRepaint(covariant _AnnotationPainter oldDelegate) => true;
}

class _AnnotationRectClipper extends CustomClipper<Rect> {
  final Rect rect;

  const _AnnotationRectClipper(this.rect);

  @override
  Rect getClip(Size size) => rect.intersect(Offset.zero & size);

  @override
  bool shouldReclip(covariant _AnnotationRectClipper oldClipper) =>
      oldClipper.rect != rect;
}

class _EditorAnnotation {
  String id;
  AnnotationTool tool;
  Rect geometry;
  List<Offset>? points;
  Color color;
  Color? fillColor;
  double strokeWidth;
  double fontSize;
  double _opacity;
  double blurRadius;
  double pixelateBlockSize;
  String text;
  int zOrder;
  bool visible;
  double rotation;

  _EditorAnnotation({
    required this.id,
    required this.tool,
    required this.geometry,
    required this.points,
    required this.color,
    required this.fillColor,
    required this.strokeWidth,
    required this.fontSize,
    required this.blurRadius,
    required this.pixelateBlockSize,
    required this.text,
    required this.zOrder,
    double opacity = 1,
    this.visible = true,
    this.rotation = 0,
  }) : _opacity = opacity {
    if (tool == AnnotationTool.solidRedaction) _opacity = 1;
  }

  double get opacity => _opacity;

  set opacity(double value) {
    _opacity = tool == AnnotationTool.solidRedaction ? 1 : value;
  }

  double get regionParameter => switch (tool) {
    AnnotationTool.blur => blurRadius,
    AnnotationTool.pixelate => pixelateBlockSize,
    _ => 0,
  };

  _EditorAnnotation copy({String? text}) => _EditorAnnotation(
    id: id,
    tool: tool,
    geometry: geometry,
    points: points == null ? null : [...points!],
    color: color,
    fillColor: fillColor,
    strokeWidth: strokeWidth,
    fontSize: fontSize,
    opacity: opacity,
    blurRadius: blurRadius,
    pixelateBlockSize: pixelateBlockSize,
    text: text ?? this.text,
    zOrder: zOrder,
    visible: visible,
    rotation: rotation,
  );

  static _EditorAnnotation? fromJson(Map<dynamic, dynamic> raw) {
    final id = raw['id'];
    final type = raw['annotationType'];
    final geometry = raw['geometry'];
    final style = raw['style'];
    if (id is! String || type is! String || geometry is! Map || style is! Map) {
      return null;
    }
    final x = _number(geometry['x']);
    final y = _number(geometry['y']);
    final width = _number(geometry['width']);
    final height = _number(geometry['height']);
    if (x == null || y == null || width == null || height == null) return null;
    final points = <Offset>[];
    if (geometry['points'] is List) {
      for (final value in geometry['points'] as List) {
        if (value is List && value.length >= 2) {
          final pointX = _number(value[0]);
          final pointY = _number(value[1]);
          if (pointX != null && pointY != null) {
            points.add(Offset(pointX, pointY));
          }
        }
      }
    }
    final tool = _toolFromAnnotationType(type);
    return _EditorAnnotation(
      id: id,
      tool: tool,
      geometry: Rect.fromLTWH(x, y, width.max(1), height.max(1)),
      points: points.isEmpty ? null : points,
      color: _parseHexColor(style['color']),
      fillColor: style['fillColor'] is String
          ? _parseHexColor(style['fillColor'])
          : null,
      strokeWidth: _number(style['strokeWidth'])?.clamp(1, 64).toDouble() ?? 4,
      fontSize: _number(style['fontSize'])?.clamp(1, 4096).toDouble() ?? 24,
      opacity: _number(style['opacity'])?.clamp(0, 1).toDouble() ?? 1,
      blurRadius: _number(style['blurRadius'])?.clamp(1, 64).toDouble() ?? 4,
      pixelateBlockSize:
          _number(style['pixelateBlockSize'])?.clamp(2, 128).toDouble() ?? 8,
      text: raw['text'] is String ? raw['text'] as String : '',
      zOrder: raw['zOrder'] is num ? (raw['zOrder'] as num).toInt() : 0,
      visible: raw['visible'] is bool ? raw['visible'] as bool : true,
      rotation: _number(geometry['rotation']) ?? 0,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'annotationType': _annotationType(tool),
    'geometry': {
      'x': geometry.left,
      'y': geometry.top,
      'width': geometry.width,
      'height': geometry.height,
      'points': points == null
          ? null
          : [
              for (final point in points!) [point.dx, point.dy],
            ],
      'rotation': rotation,
    },
    'style': {
      'color': _colorHex(color),
      'strokeWidth': strokeWidth,
      'fillColor': fillColor == null ? null : _colorHex(fillColor!),
      'fontSize':
          tool == AnnotationTool.text || tool == AnnotationTool.watermark
          ? fontSize
          : null,
      // Rust's authoritative AnnotationStyle schema requires both effect
      // scalars for every annotation. They are ignored by unrelated tools,
      // but must remain numeric so the strict bridge decoder can deserialize
      // the complete style object.
      'blurRadius': blurRadius,
      'pixelateBlockSize': pixelateBlockSize,
      'opacity': opacity,
    },
    'text': text.isEmpty ? null : text,
    'zOrder': zOrder,
    'visible': visible,
  };
}

double? _number(Object? value) => value is num ? value.toDouble() : null;

Color _parseHexColor(Object? value) {
  if (value is! String) return Colors.red;
  final source = value.replaceFirst('#', '');
  try {
    final normalized = source.length == 6 ? source : 'ff0000';
    return Color(0xff000000 | int.parse(normalized, radix: 16));
  } catch (_) {
    return Colors.red;
  }
}

AnnotationTool _toolFromAnnotationType(String value) => switch (value) {
  'text' => AnnotationTool.text,
  'line' => AnnotationTool.line,
  'arrow' => AnnotationTool.arrow,
  'rectangle' => AnnotationTool.rectangle,
  'ellipse' => AnnotationTool.ellipse,
  'freehandPath' => AnnotationTool.freehand,
  'highlight' => AnnotationTool.highlight,
  'blurRegion' => AnnotationTool.blur,
  'pixelateRegion' => AnnotationTool.pixelate,
  'solidRedaction' => AnnotationTool.solidRedaction,
  'imageOverlay' => AnnotationTool.imageOverlay,
  'watermark' => AnnotationTool.watermark,
  'generativeRemoval' => AnnotationTool.generativeRemoval,
  _ => AnnotationTool.rectangle,
};

String? _imagePathFromAnnotationText(String value) {
  if (!value.startsWith('image:')) return null;
  final path = value.substring('image:'.length);
  return path.isEmpty ? null : path;
}

bool _isManagedAnnotationAssetPath(String path) {
  if (p.isAbsolute(path) || path.contains('..')) return false;
  final normalized = p.normalize(path);
  if (normalized != path || !normalized.startsWith('annotations/assets/')) {
    return false;
  }
  final extension = p.extension(normalized).toLowerCase();
  return extension == '.png' || extension == '.jpg' || extension == '.jpeg';
}

bool _supportsText(AnnotationTool tool) =>
    tool == AnnotationTool.text || tool == AnnotationTool.watermark;

bool _supportsFill(AnnotationTool tool) =>
    tool == AnnotationTool.rectangle || tool == AnnotationTool.ellipse;

bool _supportsStroke(AnnotationTool tool) => switch (tool) {
  AnnotationTool.line ||
  AnnotationTool.arrow ||
  AnnotationTool.rectangle ||
  AnnotationTool.ellipse ||
  AnnotationTool.freehand => true,
  _ => false,
};

String _annotationColorLabel(AppLocalizations strings, String color) =>
    switch (color) {
      'red' => strings.annotationColorRed,
      'blue' => strings.annotationColorBlue,
      'green' => strings.annotationColorGreen,
      'orange' => strings.annotationColorOrange,
      'black' => strings.annotationColorBlack,
      'white' => strings.annotationColorWhite,
      _ => color,
    };

Rect _boundsForPoints(List<Offset> points) {
  var left = points.first.dx;
  var right = left;
  var top = points.first.dy;
  var bottom = top;
  for (final point in points.skip(1)) {
    left = math.min(left, point.dx).toDouble();
    right = math.max(right, point.dx).toDouble();
    top = math.min(top, point.dy).toDouble();
    bottom = math.max(bottom, point.dy).toDouble();
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

Rect _minimumRect(Rect value) {
  final width = value.width.max(120);
  final height = value.height.max(60);
  return Rect.fromLTWH(value.left, value.top, width, height);
}

String _newUuidV4() {
  final random = math.Random();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((value) => value.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String _colorHex(Color color) {
  final argb = color.toARGB32();
  final red = (argb >> 16) & 0xff;
  final green = (argb >> 8) & 0xff;
  final blue = argb & 0xff;
  return '#${red.toRadixString(16).padLeft(2, '0')}'
      '${green.toRadixString(16).padLeft(2, '0')}'
      '${blue.toRadixString(16).padLeft(2, '0')}';
}

String? _annotationType(AnnotationTool tool) => switch (tool) {
  AnnotationTool.text => 'text',
  AnnotationTool.line => 'line',
  AnnotationTool.arrow => 'arrow',
  AnnotationTool.rectangle => 'rectangle',
  AnnotationTool.ellipse => 'ellipse',
  AnnotationTool.freehand => 'freehandPath',
  AnnotationTool.highlight => 'highlight',
  AnnotationTool.blur => 'blurRegion',
  AnnotationTool.pixelate => 'pixelateRegion',
  AnnotationTool.solidRedaction => 'solidRedaction',
  AnnotationTool.imageOverlay => 'imageOverlay',
  AnnotationTool.watermark => 'watermark',
  AnnotationTool.generativeRemoval => 'generativeRemoval',
  AnnotationTool.none => null,
};

String _toolLabel(AnnotationTool tool, AppLocalizations strings) =>
    switch (tool) {
      AnnotationTool.none => strings.annotationToolSelect,
      AnnotationTool.text => strings.annotationToolText,
      AnnotationTool.line => strings.annotationToolLine,
      AnnotationTool.arrow => strings.annotationToolArrow,
      AnnotationTool.rectangle => strings.annotationToolRectangle,
      AnnotationTool.ellipse => strings.annotationToolEllipse,
      AnnotationTool.freehand => strings.annotationToolFreehand,
      AnnotationTool.highlight => strings.annotationToolHighlight,
      AnnotationTool.blur => strings.annotationToolBlur,
      AnnotationTool.pixelate => strings.annotationToolPixelate,
      AnnotationTool.solidRedaction => strings.annotationToolRedact,
      AnnotationTool.imageOverlay => strings.annotationToolImageOverlay,
      AnnotationTool.watermark => strings.annotationToolWatermark,
      AnnotationTool.generativeRemoval =>
        strings.annotationToolGenerativeRemoval,
    };

IconData _toolIcon(AnnotationTool tool) => switch (tool) {
  AnnotationTool.none => Icons.near_me_outlined,
  AnnotationTool.text => Icons.text_fields,
  AnnotationTool.line => Icons.horizontal_rule,
  AnnotationTool.arrow => Icons.arrow_right_alt,
  AnnotationTool.rectangle => Icons.crop_square,
  AnnotationTool.ellipse => Icons.circle_outlined,
  AnnotationTool.freehand => Icons.gesture,
  AnnotationTool.highlight => Icons.highlight,
  AnnotationTool.blur => Icons.blur_on,
  AnnotationTool.pixelate => Icons.grid_view,
  AnnotationTool.solidRedaction => Icons.block,
  AnnotationTool.imageOverlay => Icons.add_photo_alternate_outlined,
  AnnotationTool.watermark => Icons.branding_watermark_outlined,
  AnnotationTool.generativeRemoval => Icons.auto_fix_high_outlined,
};

bool _hasWideScript(String text) {
  for (final rune in text.runes) {
    if (rune >= 0x2E80) return true;
  }
  return false;
}

class _AnnotationUndoIntent extends Intent {
  const _AnnotationUndoIntent();
}

class _AnnotationRedoIntent extends Intent {
  const _AnnotationRedoIntent();
}

class _AnnotationSaveIntent extends Intent {
  const _AnnotationSaveIntent();
}

class _AnnotationDeleteIntent extends Intent {
  const _AnnotationDeleteIntent();
}

class _AnnotationEscapeIntent extends Intent {
  const _AnnotationEscapeIntent();
}

extension on double {
  double max(double other) => this > other ? this : other;
}

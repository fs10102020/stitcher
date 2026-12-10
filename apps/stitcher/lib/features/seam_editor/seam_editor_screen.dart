import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_widgets/stitcher_widgets.dart';

import '../../application/providers.dart';
import '../../design/tokens.dart';
import '../../design/widgets/app_scaffold.dart';

/// Editor for the joins in an analyzed project. The editor only sends paths,
/// IDs, and small seam metadata through the gateway; the rendered crop remains
/// owned by Rust and is addressed by a temporary preview path.
class SeamEditorScreen extends ConsumerStatefulWidget {
  final ProjectSummary? project;
  final ProjectDescriptor? descriptor;

  const SeamEditorScreen({super.key, this.project, this.descriptor});

  @override
  ConsumerState<SeamEditorScreen> createState() => _SeamEditorScreenState();
}

class _SeamEditorScreenState extends ConsumerState<SeamEditorScreen> {
  final ScrollController _controlsScrollController = ScrollController();
  ProjectDescriptor? _descriptor;
  String? _selectedJoinId;
  SeamPreviewDescriptor? _preview;
  String? _error;
  String? _notice;
  bool _busy = false;
  bool _painting = false;
  bool _editingSeam = false;
  bool _strokeActive = false;
  final List<Offset> _stroke = [];
  List<(double, double)> _seamPath = const [];
  List<MaskRegion> _floatingMasks = const [];
  final Map<String, List<MaskRegion>> _undoMasksByJoin = {};
  int _manualOffsetX = 0;
  int _manualOffsetY = 0;
  bool _enabled = false;
  bool _manualOverride = false;
  FloatingControlMode _floatingMode = FloatingControlMode.removeRepeated;
  MaskType _paintMaskType = MaskType.keep;
  int _previewGeneration = 0;

  @override
  void dispose() {
    _previewGeneration += 1;
    _controlsScrollController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    final descriptor = widget.descriptor;
    if (descriptor != null) {
      _adoptDescriptor(descriptor, requestPreview: false);
      Future.microtask(_requestPreview);
    } else if (widget.project != null) {
      Future.microtask(_loadDescriptor);
    }
  }

  StitchEngineGateway get _engine => ref.read(stitchEngineProvider);

  JoinDescriptor? get _selectedJoin {
    final descriptor = _descriptor;
    final id = _selectedJoinId;
    if (descriptor == null || id == null) return null;
    for (final join in descriptor.joins) {
      if (join.joinId == id) return join;
    }
    return null;
  }

  Future<void> _loadDescriptor() async {
    final project = widget.project;
    if (project == null) return;
    try {
      final descriptor = await _engine.loadProject(project.id);
      if (!mounted) return;
      _adoptDescriptor(descriptor);
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() => _error = _localizedSeamError(error, context));
    } on EngineUnavailableException catch (error) {
      if (!mounted) return;
      setState(() => _error = _localizedSeamError(error, context));
    }
  }

  void _adoptDescriptor(
    ProjectDescriptor descriptor, {
    String? preferredJoinId,
    bool requestPreview = true,
  }) {
    final preferred = preferredJoinId ?? _selectedJoinId;
    final join = descriptor.joins.cast<JoinDescriptor?>().firstWhere(
      (candidate) => candidate?.joinId == preferred,
      orElse: () => descriptor.joins.isEmpty ? null : descriptor.joins.first,
    );
    setState(() {
      _descriptor = descriptor;
      _selectedJoinId = join?.joinId;
      _floatingMode = descriptor.floatingControlMode;
      _syncJoinState(join);
      _error = null;
    });
    if (requestPreview && join != null) {
      Future.microtask(_requestPreview);
    }
  }

  void _syncJoinState(JoinDescriptor? join) {
    _manualOffsetX = join?.manualOffsetX ?? 0;
    _manualOffsetY = join?.manualOffsetY ?? 0;
    _enabled = join?.enabled ?? false;
    _manualOverride =
        join?.manualOverride ??
        (join != null && join.enabled && join.isRejected);
    _floatingMasks = List<MaskRegion>.unmodifiable(
      join?.floatingMasks ?? const [],
    );
  }

  void _selectJoin(String? joinId) {
    final descriptor = _descriptor;
    if (descriptor == null || joinId == null) return;
    final join = descriptor.joins.firstWhere(
      (candidate) => candidate.joinId == joinId,
    );
    setState(() {
      _selectedJoinId = joinId;
      _syncJoinState(join);
      _preview = null;
      _seamPath = const [];
      _painting = false;
      _editingSeam = false;
      _strokeActive = false;
      _stroke.clear();
      _error = null;
    });
    unawaited(_requestPreview());
  }

  Future<void> _requestPreview() async {
    final project = widget.project;
    final join = _selectedJoin;
    if (project == null || join == null) return;
    final requestedJoinId = join.joinId;
    final requestedGeneration = ++_previewGeneration;
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final preview = await _engine.requestSelectedSeamPreview(
        project.id,
        join.joinId,
      );
      if (!mounted ||
          requestedGeneration != _previewGeneration ||
          _selectedJoinId != requestedJoinId) {
        return;
      }
      setState(() {
        _preview = preview;
        _seamPath = List<(double, double)>.unmodifiable(preview.seamPath);
        _floatingMasks = List<MaskRegion>.unmodifiable(preview.floatingMasks);
        _busy = false;
        _notice = AppLocalizations.of(context).seamEditorNoticePreviewUpdated;
      });
    } on StitchEngineException catch (error) {
      if (!mounted || requestedGeneration != _previewGeneration) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    } on EngineUnavailableException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    }
  }

  Future<void> _saveSeam({
    int? offsetX,
    int? offsetY,
    bool? enabled,
    List<(double, double)>? seamPath,
    List<MaskRegion>? masks,
    bool? manualOverride,
  }) async {
    final project = widget.project;
    final join = _selectedJoin;
    if (project == null || join == null || _busy) return;
    final nextX = offsetX ?? _manualOffsetX;
    final nextY = offsetY ?? _manualOffsetY;
    final nextEnabled = enabled ?? _enabled;
    final nextOverride = manualOverride ?? _manualOverride;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final updatedDescriptor = await _engine.updateSeam(
        project.id,
        join.joinId,
        SeamAdjustment(
          offsetX: nextX,
          offsetY: nextY,
          enabled: nextEnabled,
          seamPath: seamPath,
          floatingMasks: masks,
          manualOverride: nextOverride,
        ),
      );
      if (!mounted) return;
      _adoptDescriptor(
        updatedDescriptor,
        preferredJoinId: join.joinId,
        requestPreview: false,
      );
      if (seamPath != null || masks != null) {
        setState(() {
          if (seamPath != null) {
            _seamPath = List<(double, double)>.unmodifiable(seamPath);
          }
          if (masks != null) {
            _floatingMasks = List<MaskRegion>.unmodifiable(masks);
          }
        });
      }
      setState(() {
        _busy = false;
        _notice = _enabled
            ? AppLocalizations.of(context).seamEditorNoticeJoinAccepted
            : AppLocalizations.of(context).seamEditorNoticeJoinRejected;
      });
      await _requestPreview();
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    } on EngineUnavailableException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    }
  }

  Future<void> _nudge(int dx, int dy, [int amount = 1]) {
    return _saveSeam(
      offsetX: _manualOffsetX + dx * amount,
      offsetY: _manualOffsetY + dy * amount,
    );
  }

  Future<void> _setFloatingMode(FloatingControlMode? mode) async {
    final project = widget.project;
    if (project == null || mode == null || _busy) return;
    final previousMode = _floatingMode;
    setState(() {
      _floatingMode = mode;
      _busy = true;
      _error = null;
    });
    try {
      final descriptor = await _engine.setFloatingControlMode(project.id, mode);
      if (!mounted) return;
      _adoptDescriptor(descriptor, requestPreview: false);
      setState(() {
        _busy = false;
        _notice = AppLocalizations.of(
          context,
        ).seamEditorNoticeFloatingModeSaved;
      });
      await _requestPreview();
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() {
        _floatingMode = previousMode;
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    } on EngineUnavailableException catch (error) {
      if (!mounted) return;
      setState(() {
        _floatingMode = previousMode;
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    }
  }

  Future<void> _reanalyze() async {
    final project = widget.project;
    final join = _selectedJoin;
    if (project == null || join == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final descriptor = await _engine.reanalyzeJoin(project.id, join.joinId);
      if (!mounted) return;
      _adoptDescriptor(
        descriptor,
        preferredJoinId: join.joinId,
        requestPreview: false,
      );
      setState(() {
        _busy = false;
        _notice = AppLocalizations.of(context).seamEditorNoticeAlignmentRerun;
      });
      await _requestPreview();
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    } on EngineUnavailableException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    }
  }

  Future<void> _resetSeamToAutomatic() async {
    final project = widget.project;
    final join = _selectedJoin;
    if (project == null || join == null || _busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(AppLocalizations.of(context).seamEditorResetSeamTitle),
        content: Text(AppLocalizations.of(context).seamEditorResetSeamMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppLocalizations.of(context).commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(AppLocalizations.of(context).commonReset),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final descriptor = await _engine.resetSeamToAutomatic(
        project.id,
        join.joinId,
      );
      if (!mounted) return;
      _adoptDescriptor(
        descriptor,
        preferredJoinId: join.joinId,
        requestPreview: false,
      );
      setState(() {
        _busy = false;
        _notice = AppLocalizations.of(context).seamEditorNoticeSeamReset;
      });
      await _requestPreview();
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    } on EngineUnavailableException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    }
  }

  Future<void> _deleteMaskAt(int index) async {
    final project = widget.project;
    final join = _selectedJoin;
    if (project == null || join == null || _busy) return;
    if (index < 0 || index >= _floatingMasks.length) return;
    _undoMasksByJoin[join.joinId] = [..._floatingMasks];
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final descriptor = await _engine.deleteMasksAt(project.id, join.joinId, [
        index,
      ]);
      if (!mounted) return;
      _adoptDescriptor(
        descriptor,
        preferredJoinId: join.joinId,
        requestPreview: false,
      );
      setState(() {
        _busy = false;
        _notice = AppLocalizations.of(context).seamEditorNoticeMaskDeleted;
      });
      await _requestPreview();
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    } on EngineUnavailableException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    }
  }

  Future<void> _clearAllMasks() async {
    final project = widget.project;
    final join = _selectedJoin;
    if (project == null || join == null || _busy) return;
    if (_floatingMasks.isEmpty) return;
    _undoMasksByJoin[join.joinId] = [..._floatingMasks];
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final descriptor = await _engine.clearMasks(project.id, join.joinId);
      if (!mounted) return;
      _adoptDescriptor(
        descriptor,
        preferredJoinId: join.joinId,
        requestPreview: false,
      );
      setState(() {
        _busy = false;
        _notice = AppLocalizations.of(context).seamEditorNoticeAllMasksCleared;
      });
      await _requestPreview();
    } on StitchEngineException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    } on EngineUnavailableException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _localizedSeamError(error, context);
      });
    }
  }

  Future<void> _undoMasksOperation() async {
    final join = _selectedJoin;
    if (join == null || _busy) return;
    final restored = _undoMasksByJoin.remove(join.joinId);
    if (restored == null) return;
    await _saveSeam(masks: restored);
  }

  Future<void> _acceptSelectedJoin() async {
    final join = _selectedJoin;
    if (join == null || _busy) return;
    var confirmedOverride = _manualOverride;
    if (join.isRejected && !confirmedOverride) {
      confirmedOverride =
          await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(
                AppLocalizations.of(context).seamEditorEnableRejectedTitle,
              ),
              content: Text(
                AppLocalizations.of(context).seamEditorEnableRejectedMessage,
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(AppLocalizations.of(context).commonCancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(
                    AppLocalizations.of(context).seamEditorEnableRejectedButton,
                  ),
                ),
              ],
            ),
          ) ??
          false;
      if (!confirmedOverride || !mounted) return;
    }
    await _saveSeam(enabled: true, manualOverride: confirmedOverride);
  }

  void _startStroke(Offset localPosition, Size size) {
    if (!_painting && !_editingSeam) return;
    setState(() {
      _strokeActive = true;
      _stroke
        ..clear()
        ..add(_sourcePoint(localPosition, size));
    });
  }

  void _updateStroke(Offset localPosition, Size size) {
    if ((!_painting && !_editingSeam) || !_strokeActive) return;
    setState(() => _stroke.add(_sourcePoint(localPosition, size)));
  }

  Future<void> _finishStroke() async {
    if (!_strokeActive || _stroke.isEmpty) return;
    final preview = _preview;
    if (preview == null || _selectedJoin == null) return;
    if (_editingSeam) {
      final path = _edgeSpanningSeamPath(preview);
      setState(() {
        _strokeActive = false;
        _stroke.clear();
      });
      if (path == null) {
        setState(() {
          _error = AppLocalizations.of(context).seamEditorErrorMissingEdges;
        });
        return;
      }
      await _saveSeam(seamPath: path);
      return;
    }
    final minX = _stroke
        .map((point) => point.dx)
        .reduce((a, b) => a < b ? a : b)
        .floor();
    final minY = _stroke
        .map((point) => point.dy)
        .reduce((a, b) => a < b ? a : b)
        .floor();
    final maxX = _stroke
        .map((point) => point.dx)
        .reduce((a, b) => a > b ? a : b)
        .ceil();
    final maxY = _stroke
        .map((point) => point.dy)
        .reduce((a, b) => a > b ? a : b)
        .ceil();
    final viewport = preview.viewport;
    final viewportRight = viewport.x + viewport.width;
    final viewportBottom = viewport.y + viewport.height;
    final x = minX.clamp(viewport.x, viewportRight - 1).toInt();
    final y = minY.clamp(viewport.y, viewportBottom - 1).toInt();
    final right = maxX.clamp(x + 1, viewportRight).toInt();
    final bottom = maxY.clamp(y + 1, viewportBottom).toInt();
    final region = MaskRegion(
      x: x,
      y: y,
      width: math.max(1, right - x).toInt(),
      height: math.max(1, bottom - y).toInt(),
      maskType: _paintMaskType,
    );
    setState(() {
      _strokeActive = false;
      _stroke.clear();
    });
    if (_selectedJoin != null) {
      _undoMasksByJoin[_selectedJoin!.joinId] = [..._floatingMasks];
    }
    await _saveSeam(masks: [..._floatingMasks, region]);
  }

  void _cancelStroke() {
    if (!_strokeActive) return;
    setState(() {
      _strokeActive = false;
      _stroke.clear();
    });
  }

  Offset _sourcePoint(Offset local, Size size) {
    final preview = _preview;
    if (preview == null || size.width <= 0 || size.height <= 0) return local;
    final viewport = preview.viewport;
    final width = math.max(1, viewport.width - 1).toDouble();
    final height = math.max(1, viewport.height - 1).toDouble();
    return Offset(
      viewport.x + (local.dx / size.width).clamp(0.0, 1.0).toDouble() * width,
      viewport.y + (local.dy / size.height).clamp(0.0, 1.0).toDouble() * height,
    );
  }

  List<(double, double)>? _edgeSpanningSeamPath(SeamPreviewDescriptor preview) {
    final overlap = preview.overlap;
    if (!_previewCoversSeamEdges(preview)) return null;
    final left = overlap.x.toDouble();
    final right = (overlap.x + overlap.width - 1).toDouble();
    final top = overlap.y.toDouble();
    final bottom = (overlap.y + overlap.height - 1).toDouble();
    final points = [
      for (final point in _stroke)
        Offset(
          point.dx.clamp(left, right).toDouble(),
          point.dy.clamp(top, bottom).toDouble(),
        ),
    ]..sort((leftPoint, rightPoint) => leftPoint.dx.compareTo(rightPoint.dx));
    if (points.isEmpty) return null;

    final reduced = <Offset>[];
    for (final point in points) {
      if (point.dx <= left || point.dx >= right) continue;
      if (reduced.isEmpty || point.dx - reduced.last.dx >= 0.5) {
        reduced.add(point);
      } else {
        reduced[reduced.length - 1] = point;
      }
    }
    if (reduced.length > 126) {
      final stride = reduced.length / 126;
      final sampled = <Offset>[];
      for (var index = 0; index < 126; index++) {
        sampled.add(reduced[(index * stride).floor()]);
      }
      reduced
        ..clear()
        ..addAll(sampled);
    }
    final firstY = points.first.dy;
    final lastY = points.last.dy;
    return [
      (left, firstY),
      for (final point in reduced) (point.dx, point.dy),
      (right, lastY),
    ];
  }

  bool _previewCoversSeamEdges(SeamPreviewDescriptor preview) {
    final viewport = preview.viewport;
    final overlap = preview.overlap;
    if (overlap.width < 2 || overlap.height == 0) return false;
    final viewportRight = viewport.x + viewport.width - 1;
    final overlapRight = overlap.x + overlap.width - 1;
    return viewport.x <= overlap.x && viewportRight >= overlapRight;
  }

  bool _isInteractiveControlFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    bool isInteractiveWidget(Widget widget) =>
        widget is EditableText ||
        widget is DropdownButton ||
        widget is ButtonStyleButton ||
        widget is Slider ||
        widget is Switch ||
        widget is Radio ||
        widget is PopupMenuButton;
    if (isInteractiveWidget(ctx.widget)) return true;
    var focused = false;
    ctx.visitAncestorElements((element) {
      if (isInteractiveWidget(element.widget)) {
        focused = true;
        return false;
      }
      return true;
    });
    return focused;
  }

  Widget _buildPreview(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final descriptor = _descriptor;
    final preview = _preview;
    final unavailable =
        _engine.availability != EngineAvailability.ready ||
        widget.project == null;
    final semantic = StitcherSemanticColors.of(context);
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: semantic.canvasMat,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: descriptor == null || descriptor.joins.isEmpty
            ? Center(
                child: StatusBanner(
                  title: unavailable
                      ? strings.seamEditorUnavailable
                      : strings.seamEditorNoJoins,
                  message:
                      _error ??
                      EngineStatusLabel.localized(
                        _engine.availability,
                        () => strings.composerEngineReady,
                        () => strings.composerEngineUnavailable,
                      ),
                  icon: Icons.content_cut_outlined,
                  isError: unavailable,
                  liveRegion: unavailable,
                ),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  if (preview == null) {
                    return Center(
                      child: _error == null
                          ? const CircularProgressIndicator()
                          : StatusBanner(
                              title: strings.seamEditorOperationFailed,
                              message: _error!,
                              isError: true,
                              icon: Icons.warning_amber_outlined,
                            ),
                    );
                  }
                  final imageWidth = math.max(1, preview.width).toDouble();
                  final imageHeight = math.max(1, preview.height).toDouble();
                  final maxWidth = math
                      .min(constraints.maxWidth, 760.0)
                      .toDouble();
                  final maxHeight = math
                      .max(1.0, constraints.maxHeight)
                      .toDouble();
                  final imageRatio = imageWidth / imageHeight;
                  final boundedByWidth = maxWidth / maxHeight <= imageRatio;
                  final size = boundedByWidth
                      ? Size(maxWidth, maxWidth / imageRatio)
                      : Size(maxHeight * imageRatio, maxHeight);
                  final editing = _painting || _editingSeam;
                  return Stack(
                    children: [
                      Center(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(
                            StitcherTokens.radiusPanel,
                          ),
                          child: SizedBox(
                            key: const Key('seam-preview-canvas'),
                            width: size.width,
                            height: size.height,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onPanStart: editing
                                  ? (details) => _startStroke(
                                      details.localPosition,
                                      size,
                                    )
                                  : null,
                              onPanUpdate: editing
                                  ? (details) => _updateStroke(
                                      details.localPosition,
                                      size,
                                    )
                                  : null,
                              onPanEnd: editing ? (_) => _finishStroke() : null,
                              onPanCancel: editing ? _cancelStroke : null,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Image.file(
                                    File(
                                      preview.cachePath.isEmpty
                                          ? preview.path
                                          : preview.cachePath,
                                    ),
                                    key: ValueKey(preview.cacheIdentity),
                                    fit: BoxFit.fill,
                                    gaplessPlayback: false,
                                    errorBuilder: (context, error, stack) =>
                                        ColoredBox(
                                          color: colors.surfaceContainerLow,
                                          child: Center(
                                            child: Text(
                                              strings
                                                  .seamEditorPreviewFileUnavailable,
                                              style: TextStyle(
                                                color: colors.onSurface,
                                              ),
                                            ),
                                          ),
                                        ),
                                  ),
                                  IgnorePointer(
                                    child: CustomPaint(
                                      key: const Key('seam-path-overlay'),
                                      painter: _SeamOverlayPainter(
                                        preview: preview,
                                        seamPath: _seamPath,
                                        masks: _floatingMasks,
                                        draft: _strokeActive
                                            ? [
                                                for (final point in _stroke)
                                                  (point.dx, point.dy),
                                              ]
                                            : const [],
                                        seamColor: colors.primary,
                                        overlapColor: colors.tertiary,
                                        keepColor: semantic.accepted,
                                        ignoreColor: semantic.rejected,
                                        floatingColor: semantic.review,
                                        outerHaloColor:
                                            semantic.overlayOuterStroke,
                                        innerDraftColor:
                                            semantic.overlayInnerStroke,
                                      ),
                                    ),
                                  ),
                                  if (editing)
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        border: Border.all(
                                          color: colors.primary,
                                          width: 2,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (_error != null)
                        Align(
                          alignment: Alignment.topCenter,
                          child: StatusBanner(
                            title: strings.seamEditorOperationFailed,
                            message: _error!,
                            isError: true,
                            icon: Icons.warning_amber_outlined,
                          ),
                        )
                      else if (_notice != null)
                        Align(
                          alignment: Alignment.topCenter,
                          child: Semantics(
                            container: true,
                            liveRegion: true,
                            child: Material(
                              color: colors.surfaceContainerHigh,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  StitcherTokens.radiusControl,
                                ),
                                side: BorderSide(color: colors.outline),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ExcludeSemantics(
                                      child: Icon(
                                        Icons.info_outline,
                                        color: colors.primary,
                                        size: 18,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(_notice!),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
      ),
    );
  }

  Widget _buildControls(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final descriptor = _descriptor;
    final join = _selectedJoin;
    final unavailable =
        _engine.availability != EngineAvailability.ready ||
        widget.project == null;
    final canEdit = !unavailable && join != null && !_busy;
    return ListView(
      key: const Key('seam-controls-scroll'),
      controller: _controlsScrollController,
      padding: const EdgeInsets.all(16),
      children: [
        SectionHeading(
          title: strings.seamEditorJoinControls,
          padding: const EdgeInsets.only(bottom: 8),
        ),
        if (descriptor != null && descriptor.joins.isNotEmpty)
          DropdownButtonFormField<String>(
            key: const Key('seam-join-selector'),
            initialValue: _selectedJoinId,
            isExpanded: true,
            onChanged: canEdit ? _selectJoin : null,
            decoration: InputDecoration(
              labelText: strings.seamEditorJoinDropdownLabel,
            ),
            items: [
              for (var index = 0; index < descriptor.joins.length; index++)
                DropdownMenuItem(
                  value: descriptor.joins[index].joinId,
                  child: Text(
                    strings.seamEditorJoinDropdownItem(
                      index + 1,
                      _joinStatusLabel(descriptor.joins[index].status, strings),
                    ),
                    key: Key(
                      'seam-join-option:${descriptor.joins[index].joinId}',
                    ),
                  ),
                ),
            ],
          )
        else
          Text(
            unavailable
                ? EngineStatusLabel.localized(
                    _engine.availability,
                    () => strings.composerEngineReady,
                    () => strings.composerEngineUnavailable,
                  )
                : strings.seamEditorAnalyzeToCreateJoins,
          ),
        const SizedBox(height: 12),
        if (join != null) ...[
          Text(
            _enabled
                ? strings.seamEditorConfidenceEnabled(
                    (join.confidence * 100).toStringAsFixed(1),
                  )
                : strings.seamEditorConfidenceDisabled(
                    (join.confidence * 100).toStringAsFixed(1),
                  ),
            style: StitcherTypography.tabular(
              Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          if (_preview != null) ...[
            const SizedBox(height: 4),
            Text(
              strings.seamEditorPairCropLabel(
                _preview!.width,
                _preview!.height,
                _preview!.viewport.x,
                _preview!.viewport.y,
              ),
              key: const Key('seam-pair-crop-label'),
              style: StitcherTypography.tabular(
                Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                key: const Key('accept-join'),
                onPressed: canEdit ? _acceptSelectedJoin : null,
                icon: const Icon(Icons.check),
                label: Text(strings.commonAccept),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: canEdit
                    ? () => _saveSeam(enabled: false, manualOverride: false)
                    : null,
                icon: const Icon(Icons.close),
                label: Text(strings.commonReject),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: canEdit ? _reanalyze : null,
          icon: const Icon(Icons.sync),
          label: Text(strings.seamEditorReRunAlignment),
        ),
        const Divider(height: 32),
        SectionHeading(
          title: strings.seamEditorSeamPath,
          padding: const EdgeInsets.only(bottom: 8),
        ),
        Text(
          _preview == null
              ? strings.seamEditorSeamLoading
              : _previewCoversSeamEdges(_preview!)
              ? strings.seamEditorSeamDrawGuide
              : strings.seamEditorSeamPathDisabled,
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('edit-seam-path'),
          onPressed:
              canEdit && _preview != null && _previewCoversSeamEdges(_preview!)
              ? () {
                  _cancelStroke();
                  setState(() {
                    _editingSeam = !_editingSeam;
                    _painting = false;
                  });
                }
              : null,
          icon: Icon(_editingSeam ? Icons.stop_circle_outlined : Icons.gesture),
          label: Text(
            _editingSeam
                ? strings.seamEditorStopEditingSeam
                : strings.seamEditorEditSeamPath,
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('reset-seam-automatic'),
          onPressed:
              canEdit &&
                  (_manualOffsetX != 0 ||
                      _manualOffsetY != 0 ||
                      _manualOverride ||
                      _selectedJoin?.seamOrigin == 'manual')
              ? _resetSeamToAutomatic
              : null,
          icon: const Icon(Icons.restart_alt),
          label: Text(strings.seamEditorResetToAutomatic),
        ),
        const Divider(height: 32),
        SectionHeading(
          title: strings.seamEditorPixelNudge,
          padding: const EdgeInsets.only(bottom: 8),
        ),
        Text(
          strings.seamEditorOffsetLabel(
            '${_manualOffsetX >= 0 ? '+' : ''}$_manualOffsetX',
            '${_manualOffsetY >= 0 ? '+' : ''}$_manualOffsetY',
          ),
          key: const Key('seam-offset-label'),
          style: StitcherTypography.tabular(
            Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          strings.seamEditorNudgeHint,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        _NudgePad(
          key: const Key('seam-nudge-pad'),
          onNudge: canEdit ? _nudge : null,
        ),
        const Divider(height: 32),
        SectionHeading(
          title: strings.seamEditorFloatingControls,
          padding: const EdgeInsets.only(bottom: 8),
        ),
        DropdownButtonFormField<FloatingControlMode>(
          initialValue: _floatingMode,
          isExpanded: true,
          onChanged: canEdit ? _setFloatingMode : null,
          decoration: InputDecoration(
            labelText: strings.seamEditorReconstructionMode,
          ),
          items: [
            DropdownMenuItem(
              value: FloatingControlMode.removeRepeated,
              child: Text(strings.seamEditorReconstructionRemoveRepeated),
            ),
            DropdownMenuItem(
              value: FloatingControlMode.keepOneRepresentative,
              child: Text(strings.seamEditorReconstructionKeepOne),
            ),
            DropdownMenuItem(
              value: FloatingControlMode.preserveEverything,
              child: Text(strings.seamEditorReconstructionPreserve),
            ),
            DropdownMenuItem(
              value: FloatingControlMode.manual,
              child: Text(strings.seamEditorReconstructionManual),
            ),
          ],
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<MaskType>(
          initialValue: _paintMaskType,
          isExpanded: true,
          onChanged: canEdit
              ? (value) => setState(() => _paintMaskType = value!)
              : null,
          decoration: InputDecoration(
            labelText: strings.seamEditorPaintMaskType,
          ),
          items: [
            DropdownMenuItem(
              value: MaskType.keep,
              child: Text(strings.seamEditorMaskTypeKeep),
            ),
            DropdownMenuItem(
              value: MaskType.ignore,
              child: Text(strings.seamEditorMaskTypeIgnore),
            ),
            DropdownMenuItem(
              value: MaskType.floatingControl,
              child: Text(strings.seamEditorMaskTypeFloating),
            ),
          ],
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: canEdit
              ? () {
                  _cancelStroke();
                  setState(() {
                    _painting = !_painting;
                    _editingSeam = false;
                  });
                }
              : null,
          icon: Icon(
            _painting ? Icons.stop_circle_outlined : Icons.brush_outlined,
          ),
          label: Text(
            _painting
                ? strings.seamEditorStopPainting
                : strings.seamEditorPaintMaskButton,
          ),
        ),
        if (_floatingMasks.isNotEmpty) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Text(
                strings.seamEditorMasksLabel(_floatingMasks.length),
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const Spacer(),
              if (_undoMasksByJoin[_selectedJoin?.joinId] != null)
                Tooltip(
                  message: strings.seamEditorUndoMaskTooltip,
                  child: TextButton.icon(
                    onPressed: canEdit ? _undoMasksOperation : null,
                    icon: const Icon(Icons.undo, size: 18),
                    label: Text(strings.commonUndo),
                  ),
                ),
              TextButton(
                onPressed: canEdit ? _clearAllMasks : null,
                child: Text(strings.seamEditorClearAll),
              ),
            ],
          ),
          SizedBox(
            height: (_floatingMasks.length * 56.0)
                .clamp(56.0, 224.0)
                .toDouble(),
            child: ListView.builder(
              itemCount: _floatingMasks.length,
              itemBuilder: (context, index) {
                final mask = _floatingMasks[index];
                final typeLabel = switch (mask.maskType) {
                  MaskType.keep => strings.seamEditorMaskTypeKeep,
                  MaskType.ignore => strings.seamEditorMaskTypeIgnore,
                  MaskType.floatingControl =>
                    strings.seamEditorMaskListFloating,
                };
                return ListTile(
                  minTileHeight: 52,
                  leading: ExcludeSemantics(
                    child: Icon(switch (mask.maskType) {
                      MaskType.keep => Icons.visibility_outlined,
                      MaskType.ignore => Icons.visibility_off_outlined,
                      MaskType.floatingControl => Icons.adjust_outlined,
                    }, size: 20),
                  ),
                  title: Text(
                    strings.seamEditorMaskPosition(
                      typeLabel,
                      mask.x,
                      mask.y,
                      mask.width,
                      mask.height,
                    ),
                    style: StitcherTypography.tabular(
                      Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: canEdit ? () => _deleteMaskAt(index) : null,
                    tooltip: strings.seamEditorDeleteMask,
                  ),
                );
              },
            ),
          ),
        ],
        if (_busy)
          const Padding(
            padding: EdgeInsets.only(top: 16),
            child: LinearProgressIndicator(),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowUp): _NudgeIntent(0, -1),
        SingleActivator(LogicalKeyboardKey.arrowDown): _NudgeIntent(0, 1),
        SingleActivator(LogicalKeyboardKey.arrowLeft): _NudgeIntent(-1, 0),
        SingleActivator(LogicalKeyboardKey.arrowRight): _NudgeIntent(1, 0),
        SingleActivator(LogicalKeyboardKey.arrowUp, shift: true): _NudgeIntent(
          0,
          -10,
        ),
        SingleActivator(LogicalKeyboardKey.arrowDown, shift: true):
            _NudgeIntent(0, 10),
        SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true):
            _NudgeIntent(-10, 0),
        SingleActivator(LogicalKeyboardKey.arrowRight, shift: true):
            _NudgeIntent(10, 0),
        SingleActivator(LogicalKeyboardKey.keyZ, control: true):
            _UndoMasksIntent(),
      },
      child: Actions(
        actions: {
          _NudgeIntent: CallbackAction<_NudgeIntent>(
            onInvoke: (intent) {
              if (_isInteractiveControlFocused()) return null;
              unawaited(
                _nudge(
                  intent.dx.sign,
                  intent.dy.sign,
                  math.max(intent.dx.abs(), intent.dy.abs()).toInt(),
                ),
              );
              return null;
            },
          ),
          _UndoMasksIntent: CallbackAction<_UndoMasksIntent>(
            onInvoke: (_) {
              unawaited(_undoMasksOperation());
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: AppScaffold(
            title: AppLocalizations.of(context).seamEditorTitle,
            body: LayoutBuilder(
              builder: (context, constraints) {
                final expanded =
                    constraints.maxWidth >= StitcherBreakpoints.expanded;
                final preview = _buildPreview(context);
                final controls = _buildControls(context);
                if (expanded) {
                  return Row(
                    children: [
                      Expanded(flex: 3, child: preview),
                      const VerticalDivider(width: 1),
                      SizedBox(width: 340, child: controls),
                    ],
                  );
                }
                return Column(
                  children: [
                    Expanded(child: preview),
                    const Divider(height: 1),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 440),
                      child: controls,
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

class _SeamOverlayPainter extends CustomPainter {
  final SeamPreviewDescriptor preview;
  final List<(double, double)> seamPath;
  final List<MaskRegion> masks;
  final List<(double, double)> draft;
  final Color seamColor;
  final Color overlapColor;
  final Color keepColor;
  final Color ignoreColor;
  final Color floatingColor;
  final Color outerHaloColor;
  final Color innerDraftColor;

  const _SeamOverlayPainter({
    required this.preview,
    required this.seamPath,
    required this.masks,
    required this.draft,
    required this.seamColor,
    required this.overlapColor,
    required this.keepColor,
    required this.ignoreColor,
    required this.floatingColor,
    required this.outerHaloColor,
    required this.innerDraftColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final viewport = preview.viewport;
    if (viewport.width == 0 || viewport.height == 0) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final scaleX = size.width / viewport.width;
    final scaleY = size.height / viewport.height;
    final overlap = preview.overlap;
    final overlapRect = Rect.fromLTWH(
      (overlap.x - viewport.x) * scaleX,
      (overlap.y - viewport.y) * scaleY,
      overlap.width * scaleX,
      overlap.height * scaleY,
    );
    canvas.drawRect(
      overlapRect,
      Paint()
        ..color = outerHaloColor.withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5,
    );
    canvas.drawRect(
      overlapRect,
      Paint()
        ..color = overlapColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    for (final mask in masks) {
      final color = switch (mask.maskType) {
        MaskType.keep => keepColor,
        MaskType.ignore => ignoreColor,
        MaskType.floatingControl => floatingColor,
      };
      final rect = Rect.fromLTWH(
        (mask.x - viewport.x) * scaleX,
        (mask.y - viewport.y) * scaleY,
        mask.width * scaleX,
        mask.height * scaleY,
      );
      canvas.drawRect(rect, Paint()..color = color.withValues(alpha: 0.22));
      canvas.drawRect(
        rect,
        Paint()
          ..color = outerHaloColor.withValues(alpha: 0.7)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.5,
      );
      canvas.drawRect(
        rect,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.75,
      );
    }

    _drawDualPolyline(canvas, size, seamPath, seamColor, 3);
    if (draft.isNotEmpty) {
      _drawDualPolyline(canvas, size, draft, innerDraftColor, 2.5);
    }
    canvas.restore();
  }

  void _drawDualPolyline(
    Canvas canvas,
    Size size,
    List<(double, double)> points,
    Color color,
    double strokeWidth,
  ) {
    if (points.isEmpty) return;
    final viewport = preview.viewport;
    final denominatorX = math.max(1, viewport.width - 1).toDouble();
    final denominatorY = math.max(1, viewport.height - 1).toDouble();
    Offset mapPoint((double, double) point) => Offset(
      (point.$1 - viewport.x) / denominatorX * size.width,
      (point.$2 - viewport.y) / denominatorY * size.height,
    );

    final path = Path()
      ..moveTo(mapPoint(points.first).dx, mapPoint(points.first).dy);
    for (final point in points.skip(1)) {
      final mapped = mapPoint(point);
      path.lineTo(mapped.dx, mapped.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = outerHaloColor.withValues(alpha: 0.8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth + 2.5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SeamOverlayPainter oldDelegate) {
    return oldDelegate.preview.cacheIdentity != preview.cacheIdentity ||
        oldDelegate.seamPath != seamPath ||
        oldDelegate.masks != masks ||
        oldDelegate.draft != draft ||
        oldDelegate.seamColor != seamColor ||
        oldDelegate.overlapColor != overlapColor ||
        oldDelegate.keepColor != keepColor ||
        oldDelegate.ignoreColor != ignoreColor ||
        oldDelegate.floatingColor != floatingColor;
  }
}

class _NudgeIntent extends Intent {
  final int dx;
  final int dy;

  const _NudgeIntent(this.dx, this.dy);
}

class _UndoMasksIntent extends Intent {
  const _UndoMasksIntent();
}

class _NudgePad extends StatelessWidget {
  final Future<void> Function(int dx, int dy, [int amount])? onNudge;

  const _NudgePad({super.key, required this.onNudge});

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    Widget button(IconData icon, String label, int dx, int dy, int amount) {
      return IconButton.filledTonal(
        key: Key('seam-nudge:$dx:$dy:$amount'),
        tooltip: strings.seamEditorNudgeBy(label, amount),
        onPressed: onNudge == null ? null : () => onNudge!(dx, dy, amount),
        icon: Icon(icon),
      );
    }

    // Physical pixel nudging must preserve physical Left (-X) / Right (+X)
    // orientation even inside RTL locales.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              button(
                Icons.keyboard_double_arrow_up,
                strings.seamEditorNudgeUp,
                0,
                -1,
                10,
              ),
              const SizedBox(width: 8),
              button(
                Icons.keyboard_arrow_up,
                strings.seamEditorNudgeUp,
                0,
                -1,
                1,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              button(
                Icons.keyboard_double_arrow_left,
                strings.seamEditorNudgeLeft,
                -1,
                0,
                10,
              ),
              const SizedBox(width: 6),
              button(
                Icons.keyboard_arrow_left,
                strings.seamEditorNudgeLeft,
                -1,
                0,
                1,
              ),
              const SizedBox(width: 20),
              button(
                Icons.keyboard_arrow_right,
                strings.seamEditorNudgeRight,
                1,
                0,
                1,
              ),
              const SizedBox(width: 6),
              button(
                Icons.keyboard_double_arrow_right,
                strings.seamEditorNudgeRight,
                1,
                0,
                10,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              button(
                Icons.keyboard_arrow_down,
                strings.seamEditorNudgeDown,
                0,
                1,
                1,
              ),
              const SizedBox(width: 8),
              button(
                Icons.keyboard_double_arrow_down,
                strings.seamEditorNudgeDown,
                0,
                1,
                10,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _joinStatusLabel(
  JoinStatus status,
  AppLocalizations strings,
) => switch (status) {
  JoinStatus.accepted => strings.seamEditorJoinStatusAccepted,
  JoinStatus.reviewRecommended => strings.seamEditorJoinStatusReview,
  JoinStatus.rejectedInsufficientOverlap =>
    strings.seamEditorJoinStatusRejectedOverlap,
  JoinStatus.rejectedAmbiguous => strings.seamEditorJoinStatusRejectedAmbiguous,
  JoinStatus.rejectedUnrelated => strings.seamEditorJoinStatusRejectedUnrelated,
  JoinStatus.rejectedUnsupportedGeometry =>
    strings.seamEditorJoinStatusRejectedGeometry,
};

String _localizedSeamError(Object error, BuildContext context) {
  final strings = AppLocalizations.of(context);
  return switch (error) {
    StitchEngineException(code: 'seamNotFound') => strings.seamEditorNoJoins,
    EngineUnavailableException() => strings.composerEngineUnavailable,
    _ => strings.seamEditorOperationFailed,
  };
}

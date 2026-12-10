import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/seam_editor/seam_editor_screen.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_domain/stitcher_domain.dart';

void main() {
  testWidgets('selecting a later join requests its pair-local preview', (
    tester,
  ) async {
    final descriptor = _descriptor();
    final gateway = _SeamGateway(descriptor);
    await _setExpandedSurface(tester);
    await _pumpEditor(tester, gateway, descriptor);

    expect(gateway.previewRequests, ['join-a']);
    await tester.tap(find.textContaining('Join 1 ('));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Join 2 (Accepted)').last);
    await tester.pumpAndSettle();

    expect(gateway.previewRequests, ['join-a', 'join-b']);
    expect(find.text('Pair crop 200×80, origin (100, 220)'), findsOneWidget);
  });

  testWidgets('drawn seam maps to source-local coordinates and spans edges', (
    tester,
  ) async {
    final descriptor = _descriptor(singleJoin: true);
    final gateway = _SeamGateway(descriptor);
    await _setExpandedSurface(tester);
    await _pumpEditor(tester, gateway, descriptor);
    await tester.ensureVisible(find.byKey(const Key('edit-seam-path')));
    await tester.tap(find.byKey(const Key('edit-seam-path')));
    await tester.pump();

    final rect = tester.getRect(find.byKey(const Key('seam-preview-canvas')));
    final gesture = await tester.startGesture(
      Offset(rect.left + 8, rect.top + rect.height * 0.25),
    );
    await gesture.moveTo(
      Offset(rect.left + rect.width * 0.45, rect.top + rect.height * 0.65),
    );
    await gesture.moveTo(Offset(rect.right - 8, rect.top + rect.height * 0.4));
    await gesture.up();
    await tester.pumpAndSettle();

    final path = gateway.adjustments.single.seamPath!;
    expect(path.first.$1, 100);
    expect(path.last.$1, 199);
    expect(
      path.map((point) => point.$1),
      orderedEquals([...path.map((p) => p.$1)]..sort()),
    );
    expect(path.every((point) => point.$2 >= 200 && point.$2 <= 279), isTrue);
  });

  testWidgets('rejected join requires confirmation before manual override', (
    tester,
  ) async {
    final descriptor = _descriptor(singleJoin: true, rejected: true);
    final gateway = _SeamGateway(descriptor);
    await _setExpandedSurface(tester);
    await _pumpEditor(tester, gateway, descriptor);

    await tester.tap(find.byKey(const Key('accept-join')));
    await tester.pumpAndSettle();
    expect(find.text('Enable rejected join?'), findsOneWidget);
    expect(gateway.adjustments, isEmpty);

    await tester.tap(find.text('Enable rejected join'));
    await tester.pumpAndSettle();

    expect(gateway.adjustments, hasLength(1));
    expect(gateway.adjustments.single.enabled, isTrue);
    expect(gateway.adjustments.single.manualOverride, isTrue);
  });

  testWidgets('arrow and Shift+arrow keyboard shortcuts nudge by 1 and 10 px', (
    tester,
  ) async {
    final descriptor = _descriptor(singleJoin: true);
    final gateway = _SeamGateway(descriptor);
    await _setExpandedSurface(tester);
    await _pumpEditor(tester, gateway, descriptor);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(gateway.adjustments.last.offsetX, 1);
    expect(gateway.adjustments.last.offsetY, 0);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(gateway.adjustments.last.offsetX, 1);
    expect(gateway.adjustments.last.offsetY, 10);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(gateway.adjustments.last.offsetX, -9);
    expect(gateway.adjustments.last.offsetY, 10);

    final controls = find.descendant(
      of: find.byKey(const Key('seam-controls-scroll')),
      matching: find.byType(Scrollable),
    );
    final offsetLabel = find.byKey(const Key('seam-offset-label'));
    await tester.scrollUntilVisible(offsetLabel, 120, scrollable: controls);
    expect(tester.widget<Text>(offsetLabel).data, 'Offset: -9, +10 px');
  });

  testWidgets('Ctrl+Z restores a deleted mask on the selected join', (
    tester,
  ) async {
    const initialMask = MaskRegion(
      x: 110,
      y: 210,
      width: 24,
      height: 18,
      maskType: MaskType.keep,
    );
    final descriptor = _descriptor(
      singleJoin: true,
      initialMasks: const [initialMask],
    );
    final gateway = _SeamGateway(descriptor);
    await _setExpandedSurface(tester);
    await _pumpEditor(tester, gateway, descriptor);

    final controls = find.descendant(
      of: find.byKey(const Key('seam-controls-scroll')),
      matching: find.byType(Scrollable),
    );
    final deleteMask = find.byTooltip('Delete this mask');
    await tester.scrollUntilVisible(deleteMask, 160, scrollable: controls);
    await tester.ensureVisible(deleteMask);
    await tester.tap(deleteMask);
    await tester.pumpAndSettle();

    expect(gateway.deletedMasks, [
      ['join-a', 0],
    ]);
    expect(find.byTooltip('Delete this mask'), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(gateway.adjustments, hasLength(1));
    expect(gateway.adjustments.single.floatingMasks, hasLength(1));
    expect(gateway.adjustments.single.floatingMasks!.single.x, 110);
    expect(gateway.adjustments.single.floatingMasks!.single.y, 210);
    expect(
      gateway.adjustments.single.floatingMasks!.single.maskType,
      MaskType.keep,
    );
  });
}

Future<void> _setExpandedSurface(WidgetTester tester) async {
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.binding.setSurfaceSize(const Size(1200, 800));
}

Future<void> _pumpEditor(
  WidgetTester tester,
  _SeamGateway gateway,
  ProjectDescriptor descriptor,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [stitchEngineProvider.overrideWithValue(gateway)],
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: SeamEditorScreen(project: _project, descriptor: descriptor),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final _project = ProjectSummary(
  id: 'project-id',
  displayName: 'Seam test',
  projectPath: '/projects/project-id',
  lastOpenedAtUtc: DateTime.utc(2026, 7, 27),
  sourceCount: 3,
);

ProjectDescriptor _descriptor({
  bool singleJoin = false,
  bool rejected = false,
  List<MaskRegion> initialMasks = const [],
}) {
  return ProjectDescriptor(
    projectId: _project.id,
    projectPath: _project.projectPath,
    sourceCount: singleJoin ? 2 : 3,
    stitchCount: singleJoin ? 1 : 2,
    annotationCount: 0,
    documentWidth: 500,
    canvasWidth: 500,
    documentHeight: 900,
    canvasHeight: 900,
    schemaVersion: '5',
    engineVersion: 'test',
    compositionMode: CompositionMode.smartVertical,
    floatingControlMode: FloatingControlMode.removeRepeated,
    joins: [
      JoinDescriptor(
        joinId: 'join-a',
        aboveSourceId: 'source-a',
        belowSourceId: 'source-b',
        status: rejected ? JoinStatus.rejectedAmbiguous : JoinStatus.accepted,
        enabled: !rejected,
        confidence: rejected ? 0.3 : 0.94,
        offsetX: 0,
        offsetY: 100,
        manualOffsetX: 0,
        manualOffsetY: 0,
        floatingMasks: initialMasks,
      ),
      if (!singleJoin)
        const JoinDescriptor(
          joinId: 'join-b',
          aboveSourceId: 'source-b',
          belowSourceId: 'source-c',
          status: JoinStatus.accepted,
          enabled: true,
          confidence: 0.91,
          offsetX: 4,
          offsetY: 300,
          manualOffsetX: 0,
          manualOffsetY: 0,
          floatingMasks: [],
        ),
    ],
  );
}

class _SeamGateway extends UnavailableStitchEngineGateway {
  ProjectDescriptor _current;

  _SeamGateway(this._current) : super('test');

  final List<String> previewRequests = [];
  final List<SeamAdjustment> adjustments = [];
  final List<List<Object>> deletedMasks = [];

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  String get availabilityMessage => 'Ready';

  @override
  Future<ProjectDescriptor> loadProject(String projectId) async => _current;

  @override
  Future<SeamPreviewDescriptor> requestSelectedSeamPreview(
    String projectId,
    String seamId,
  ) async {
    previewRequests.add(seamId);
    final join = _current.joins.firstWhere(
      (candidate) => candidate.joinId == seamId,
    );
    final later = seamId == 'join-b';
    const x = 100;
    final y = later ? 220 : 200;
    final width = later ? 200 : 100;
    const height = 80;
    return SeamPreviewDescriptor(
      path: '/missing-$seamId.png',
      cacheIdentity: '$seamId:${previewRequests.length}',
      cachePath: '/missing-$seamId-${previewRequests.length}.png',
      width: width,
      height: height,
      viewport: PreviewViewport(x: x, y: y, width: width, height: height),
      overlap: PreviewViewport(x: x, y: y, width: width, height: height),
      seamPath: [
        (x.toDouble(), (y + 30).toDouble()),
        ((x + width - 1).toDouble(), (y + 30).toDouble()),
      ],
      floatingMasks: join.floatingMasks,
    );
  }

  @override
  Future<ProjectDescriptor> updateSeam(
    String projectId,
    String seamId,
    SeamAdjustment adjustment,
  ) async {
    adjustments.add(adjustment);
    _current = _current.copyWith(
      joins: [
        for (final join in _current.joins)
          if (join.joinId == seamId)
            join.copyWith(
              enabled: adjustment.enabled,
              manualOffsetX: adjustment.offsetX,
              manualOffsetY: adjustment.offsetY,
              floatingMasks: adjustment.floatingMasks ?? join.floatingMasks,
              seamOrigin: 'manual',
              manualOverride: adjustment.manualOverride,
            )
          else
            join,
      ],
    );
    return _current;
  }

  @override
  Future<ProjectDescriptor> deleteMasksAt(
    String projectId,
    String seamId,
    List<int> maskIndices,
  ) async {
    for (final index in maskIndices) {
      deletedMasks.add([seamId, index]);
    }
    final remove = maskIndices.toSet();
    _current = _current.copyWith(
      joins: [
        for (final join in _current.joins)
          if (join.joinId == seamId)
            join.copyWith(
              floatingMasks: [
                for (var i = 0; i < join.floatingMasks.length; i++)
                  if (!remove.contains(i)) join.floatingMasks[i],
              ],
            )
          else
            join,
      ],
    );
    return _current;
  }
}

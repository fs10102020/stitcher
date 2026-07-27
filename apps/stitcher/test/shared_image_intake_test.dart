import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/app.dart';
import 'package:stitcher/application/home_shell.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/application/shared_image_intake.dart';
import 'package:stitcher/features/manual_import/manual_import_screen.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test('startup drain retains a batch until HomeShell mounts', () async {
    final importer = _FakeImportService([
      [_asset('cold-start.png')],
    ]);
    final events = _FakePlatformEvents();
    final controller = SharedImageIntakeController(_services(importer, events));
    addTearDown(controller.dispose);
    addTearDown(events.dispose);

    await _until(() => controller.state.pendingBatches.length == 1);

    expect(importer.receiveCalls, 1);
    expect(controller.state.pendingBatches, hasLength(1));
    expect(
      controller.state.pendingBatches.single.assets.single.displayName,
      'cold-start.png',
    );
  });

  test('overlapping events cause a later serialized drain', () async {
    final first = Completer<List<PlatformAsset>>();
    final second = Completer<List<PlatformAsset>>();
    final importer = _FakeImportService([], [first.future, second.future]);
    final events = _FakePlatformEvents();
    final controller = SharedImageIntakeController(_services(importer, events));
    addTearDown(controller.dispose);
    addTearDown(events.dispose);

    await _until(() => importer.receiveCalls == 1);
    events.add(const PlatformEvent(type: 'sharedImagesAvailable'));
    first.complete([_asset('first.png')]);
    await _until(() => importer.receiveCalls == 2);
    second.complete([_asset('second.png')]);
    await _until(() => controller.state.pendingBatches.length == 2);

    expect(importer.maxConcurrentReceives, 1);
    expect(
      controller.state.pendingBatches
          .expand((batch) => batch.assets)
          .map((asset) => asset.displayName),
      ['first.png', 'second.png'],
    );
  });

  test(
    'peeked native assets are not enqueued twice before acknowledgement',
    () async {
      final shared = _asset('same-share.png');
      final importer = _FakeImportService([
        [shared],
        [shared],
      ]);
      final events = _FakePlatformEvents();
      final controller = SharedImageIntakeController(
        _services(importer, events),
      );
      addTearDown(controller.dispose);
      addTearDown(events.dispose);

      await _until(() => controller.state.pendingBatches.length == 1);
      events.add(const PlatformEvent(type: 'sharedImagesAvailable'));
      await _until(() => importer.receiveCalls == 2);

      expect(controller.state.pendingBatches, hasLength(1));
      expect(
        controller.state.pendingBatches.single.assets.single.localPath,
        shared.localPath,
      );
    },
  );

  test(
    'completed presentation permits a later identical share event',
    () async {
      final shared = _asset('repeatable-share.png');
      final importer = _FakeImportService([
        [shared],
        [shared],
        [shared],
      ]);
      final events = _FakePlatformEvents();
      final controller = SharedImageIntakeController(
        _services(importer, events),
      );
      addTearDown(controller.dispose);
      addTearDown(events.dispose);

      await _until(() => controller.state.pendingBatches.length == 1);
      final presented = controller.takeNextBatch()!;

      // Native peeks while the route is open must not create a duplicate batch.
      events.add(const PlatformEvent(type: 'sharedImagesAvailable'));
      await _until(() => importer.receiveCalls == 2);
      expect(controller.state.pendingBatches, isEmpty);

      controller.completeBatch(presented);
      events.add(const PlatformEvent(type: 'sharedImagesAvailable'));
      await _until(() => controller.state.pendingBatches.length == 1);

      expect(importer.receiveCalls, 3);
      expect(
        controller.state.pendingBatches.single.assets.single.localPath,
        shared.localPath,
      );
    },
  );

  testWidgets('onboarding does not discard a cold-start shared batch', (
    tester,
  ) async {
    final importer = _FakeImportService([
      [_asset('onboarding.png')],
    ]);
    final events = _FakePlatformEvents();
    addTearDown(events.dispose);
    final repository = AppIndexRepository.disabled();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appIndexRepositoryProvider.overrideWithValue(repository),
          platformServicesProvider.overrideWithValue(
            _services(importer, events),
          ),
        ],
        child: const StitcherApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Stitch Screenshots'), findsOneWidget);
    expect(find.byType(HomeShell), findsNothing);
    expect(importer.receiveCalls, 1);

    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    // HomeShell remains the base route while the retained cold-start batch is
    // presented immediately on the importer route above it.
    expect(find.byType(HomeShell, skipOffstage: false), findsOneWidget);
    expect(find.byType(ManualImportScreen), findsOneWidget);
  });
}

PlatformServiceBundle _services(
  _FakeImportService importer,
  _FakePlatformEvents events,
) {
  return PlatformServiceBundle(
    platform: StitchPlatform.android,
    platformLabel: 'Test Android',
    capabilities: const {PlatformCapability.canReceiveSharedImages},
    importService: importer,
    platformEventService: events,
  );
}

PlatformAsset _asset(String name) => PlatformAsset(
  id: name,
  displayName: name,
  localPath: '/tmp/$name',
  originalReference: '/tmp/$name',
  sourcePlatform: StitchPlatform.android,
);

Future<void> _until(bool Function() condition) async {
  for (var attempt = 0; attempt < 100 && !condition(); attempt++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue);
}

class _FakeImportService implements ImportService {
  final List<List<PlatformAsset>> _results;
  final List<Future<List<PlatformAsset>>> _pending;
  int receiveCalls = 0;
  int _activeReceives = 0;
  int maxConcurrentReceives = 0;

  _FakeImportService(this._results, [this._pending = const []]);

  @override
  Future<List<PlatformAsset>> receiveSharedImages() async {
    receiveCalls += 1;
    _activeReceives += 1;
    maxConcurrentReceives = maxConcurrentReceives < _activeReceives
        ? _activeReceives
        : maxConcurrentReceives;
    try {
      if (receiveCalls <= _pending.length) {
        return await _pending[receiveCalls - 1];
      }
      final index = receiveCalls - _pending.length - 1;
      return index < _results.length ? _results[index] : const [];
    } finally {
      _activeReceives -= 1;
    }
  }

  @override
  Future<List<PlatformAsset>> pickImages({bool allowMultiple = true}) async =>
      const [];
}

class _FakePlatformEvents implements PlatformEventService {
  final StreamController<PlatformEvent> _controller =
      StreamController<PlatformEvent>.broadcast();

  @override
  Stream<PlatformEvent> get events => _controller.stream;

  void add(PlatformEvent event) => _controller.add(event);

  Future<void> dispose() => _controller.close();
}

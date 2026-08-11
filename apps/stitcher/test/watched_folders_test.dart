import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/app.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/automatic_discovery/discovery_screen.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  testWidgets('app root restores saved folder watching before Settings opens', (
    tester,
  ) async {
    final repository = _TestRepository(const ['/saved/screenshots']);
    final watcher = _TestFolderWatchService();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          platformServicesProvider.overrideWithValue(
            _services(watcher: watcher),
          ),
          appIndexRepositoryProvider.overrideWithValue(repository),
        ],
        child: const StitcherApp(),
      ),
    );
    for (var attempt = 0; attempt < 10 && watcher.started.isEmpty; attempt++) {
      await tester.pump();
    }

    expect(watcher.started, const [
      <String>['/saved/screenshots'],
    ]);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('folder changes revise state and refresh active discovery', () async {
    final repository = _TestRepository(const ['/custom']);
    final watcher = _TestFolderWatchService();
    final discovery = _TestMediaDiscoveryService();
    final container = ProviderContainer(
      overrides: [
        platformServicesProvider.overrideWithValue(
          _services(watcher: watcher, discovery: discovery),
        ),
        appIndexRepositoryProvider.overrideWithValue(repository),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(
      recentScreenshotsProvider,
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(subscription.close);

    await container.read(recentScreenshotsProvider.future);
    final initialRevision = container.read(watchedFoldersProvider).revision;
    expect(discovery.additionalFolders.single, const ['/custom']);

    watcher.emit(const FolderChange(path: '/custom/new.png'));
    await _waitFor(
      () => container.read(watchedFoldersProvider).revision > initialRevision,
    );
    await _waitFor(() => discovery.callCount >= 2);

    expect(discovery.additionalFolders.last, const ['/custom']);
  });

  test('persistence failure rolls the native watcher back', () async {
    final repository = _TestRepository(const ['/durable']);
    final watcher = _TestFolderWatchService();
    final container = ProviderContainer(
      overrides: [
        platformServicesProvider.overrideWithValue(_services(watcher: watcher)),
        appIndexRepositoryProvider.overrideWithValue(repository),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(watchedFoldersProvider.notifier);
    await controller.ready;
    repository.failNextReplace = true;

    await controller.replaceWatchedFolders(const ['/not-saved']);

    expect(watcher.started, const [
      <String>['/durable'],
      <String>['/not-saved'],
      <String>['/durable'],
    ]);
    expect(container.read(watchedFoldersProvider).watchedFolders, const [
      '/durable',
    ]);
    expect(container.read(watchedFoldersProvider).changingFolders, isFalse);
    expect(container.read(watchedFoldersProvider).errorMessage, isNotNull);
    expect(repository.folders, const ['/durable']);
  });

  test('overlapping folder mutations are applied in call order', () async {
    final repository = _TestRepository(const ['/durable']);
    final watcher = _TestFolderWatchService()..selected = const ['/new'];
    final container = ProviderContainer(
      overrides: [
        platformServicesProvider.overrideWithValue(_services(watcher: watcher)),
        appIndexRepositoryProvider.overrideWithValue(repository),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(watchedFoldersProvider.notifier);
    await controller.ready;

    final add = controller.addWatchedFolder();
    final remove = controller.removeWatchedFolder('/durable');
    await Future.wait([add, remove]);

    expect(watcher.started, const [
      <String>['/durable'],
      <String>['/durable', '/new'],
      <String>['/new'],
    ]);
    expect(container.read(watchedFoldersProvider).watchedFolders, const [
      '/new',
    ]);
    expect(repository.folders, const ['/new']);
  });
}

PlatformServiceBundle _services({
  required _TestFolderWatchService watcher,
  _TestMediaDiscoveryService? discovery,
}) {
  return PlatformServiceBundle(
    platform: StitchPlatform.linux,
    platformLabel: 'Test Linux',
    capabilities: {
      PlatformCapability.canWatchFolders,
      if (discovery != null) PlatformCapability.canDiscoverScreenshots,
    },
    folderWatchService: watcher,
    mediaDiscoveryService: discovery,
  );
}

class _TestRepository extends AppIndexRepository {
  List<String> folders;
  bool failNextReplace = false;

  _TestRepository(List<String> folders)
    : folders = List<String>.of(folders),
      super.disabled();

  @override
  Future<List<String>> listWatchedFolders() async => List.unmodifiable(folders);

  @override
  Future<void> replaceWatchedFolders(
    Iterable<String> paths, {
    required String platform,
  }) async {
    if (failNextReplace) {
      failNextReplace = false;
      throw StateError('simulated Drift failure');
    }
    folders = paths.toList(growable: false);
  }
}

class _TestFolderWatchService implements FolderWatchService {
  final StreamController<FolderChange> _changes =
      StreamController<FolderChange>.broadcast();
  final List<List<String>> started = [];
  List<String> selected = const [];

  @override
  Stream<FolderChange> get changes => _changes.stream;

  void emit(FolderChange change) => _changes.add(change);

  @override
  Future<List<String>> chooseFolders() async => selected;

  @override
  Future<void> startWatching(List<String> folders) async {
    started.add(List.unmodifiable(folders));
  }

  @override
  Future<void> stopWatching() async {}
}

class _TestMediaDiscoveryService implements MediaDiscoveryService {
  int callCount = 0;
  final List<List<String>> additionalFolders = [];

  @override
  Future<ScreenshotDiscoveryResult> discoverRecentScreenshots({
    int limit = 20,
    List<String> additionalFolders = const [],
  }) async {
    callCount += 1;
    this.additionalFolders.add(List.unmodifiable(additionalFolders));
    return const ScreenshotDiscoveryResult(assets: []);
  }
}

Future<void> _waitFor(bool Function() condition) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('Condition was not reached before the test timeout.');
}

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_desktop/stitcher_desktop.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test('desktop folder watching is unavailable until Rust is bound', () async {
    final service = DesktopFolderWatchService();

    await expectLater(
      service.startWatching(const ['/screenshots']),
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          'folder_watch_engine_unavailable',
        ),
      ),
    );
  });

  test('desktop folder changes are polled from the Rust backend', () async {
    final backend = _FakeBackend();
    final service = DesktopFolderWatchService()..bindBackend(backend);
    final nextChange = service.changes.first;

    await service.startWatching(const ['/screenshots', '/screenshots']);
    final change = await nextChange.timeout(const Duration(seconds: 2));
    await service.stopWatching();

    expect(backend.startedPaths, const ['/screenshots']);
    expect(backend.stoppedWatchIds, const ['watch-1']);
    expect(change.path, '/screenshots/removed.png');
    expect(change.wasRemoved, isTrue);
  });

  test('an empty folder list stops without starting a Rust watch', () async {
    final backend = _FakeBackend();
    final service = DesktopFolderWatchService()..bindBackend(backend);

    await service.startWatching(const ['/screenshots']);
    await service.startWatching(const []);

    expect(backend.startCount, 1);
    expect(backend.stoppedWatchIds, const ['watch-1']);
  });

  test('a failed replacement leaves the existing watch running', () async {
    final backend = _FakeBackend();
    final service = DesktopFolderWatchService()..bindBackend(backend);
    final nextChange = service.changes.first;

    await service.startWatching(const ['/screenshots']);
    backend.failNextStart = true;

    await expectLater(
      service.startWatching(const ['/new-screenshots']),
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          'folder_watch_start_failed',
        ),
      ),
    );

    expect(backend.stoppedWatchIds, isEmpty);
    final change = await nextChange.timeout(const Duration(seconds: 2));
    expect(change.path, '/screenshots/removed.png');

    await service.stopWatching();
    expect(backend.stoppedWatchIds, const ['watch-1']);
  });

  test('a failed stop retains the active ID for a later retry', () async {
    final backend = _FakeBackend();
    final service = DesktopFolderWatchService()..bindBackend(backend);

    await service.startWatching(const ['/screenshots']);
    backend.failStopOnce.add('watch-1');

    await expectLater(
      service.stopWatching(),
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          'folder_watch_stop_failed',
        ),
      ),
    );
    await service.stopWatching();

    expect(backend.stopAttempts, const ['watch-1', 'watch-1']);
    expect(backend.stoppedWatchIds, const ['watch-1']);
  });

  test(
    'an unsafe replacement rolls back and later cleans leaked IDs',
    () async {
      final backend = _FakeBackend();
      final service = DesktopFolderWatchService()..bindBackend(backend);

      await service.startWatching(const ['/screenshots']);
      backend.failStopOnce.addAll(const ['watch-1', 'watch-2']);

      await expectLater(
        service.startWatching(const ['/replacement']),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'folder_watch_replace_failed',
          ),
        ),
      );
      await service.stopWatching();

      expect(backend.stopAttempts, const [
        'watch-1',
        'watch-2',
        'watch-1',
        'watch-2',
      ]);
      expect(backend.stoppedWatchIds, const ['watch-1', 'watch-2']);
    },
  );

  test(
    'preserves watchInotifyLimit error code from both structured and string errors',
    () async {
      final backend = _FakeBackend()
        ..nextStartError = const _CodedWatchError('watchInotifyLimit');
      final service = DesktopFolderWatchService()..bindBackend(backend);

      await expectLater(
        service.startWatching(const ['/screenshots']),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'watchInotifyLimit',
          ),
        ),
      );

      backend.nextStartError = StateError(
        'bridge failed with watchInotifyLimit',
      );
      await expectLater(
        service.startWatching(const ['/screenshots']),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'watchInotifyLimit',
          ),
        ),
      );
    },
  );

  test(
    'watchNotFound during poll stops polling loop and emits watchNotFound',
    () async {
      final backend = _FakeBackend()
        ..pollError = const _CodedWatchError('watchNotFound');
      final service = DesktopFolderWatchService()..bindBackend(backend);
      final errorCompleter = Completer<Object>();
      final sub = service.changes.listen(
        (_) {},
        onError: (Object error) {
          if (!errorCompleter.isCompleted) errorCompleter.complete(error);
        },
      );
      addTearDown(sub.cancel);

      await service.startWatching(const ['/screenshots']);
      final error = await errorCompleter.future.timeout(
        const Duration(seconds: 2),
      );
      expect(
        error,
        isA<PlatformServiceException>().having(
          (e) => e.code,
          'code',
          'watchNotFound',
        ),
      );
      final pollsAfterStop = backend.pollCount;
      // Verify the 250ms poll loop was cancelled instead of spinning forever.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(backend.pollCount, pollsAfterStop);
      await service.dispose();
    },
  );

  test(
    'dispose stops active watch and closes changes stream idempotently',
    () async {
      final backend = _FakeBackend();
      final service = DesktopFolderWatchService()..bindBackend(backend);
      final done = Completer<void>();
      service.changes.listen(null, onDone: done.complete);

      await service.startWatching(const ['/screenshots']);
      await service.dispose();
      await service.dispose();
      await done.future.timeout(const Duration(seconds: 2));

      expect(backend.stoppedWatchIds, const ['watch-1']);
    },
  );
}

class _CodedWatchError implements Exception {
  final String code;

  const _CodedWatchError(this.code);

  @override
  String toString() => 'CodedWatchError($code)';
}

class _FakeBackend implements DesktopFolderWatchBackend {
  int startCount = 0;
  int pollCount = 0;
  bool failNextStart = false;
  Object? nextStartError;
  Object? pollError;
  List<String>? startedPaths;
  final List<String> stoppedWatchIds = [];
  final List<String> stopAttempts = [];
  final Set<String> failStopOnce = {};
  bool _emitted = false;

  @override
  Future<String> start(List<String> paths) async {
    startCount++;
    final injected = nextStartError;
    if (injected != null) {
      nextStartError = null;
      throw injected;
    }
    if (failNextStart) {
      failNextStart = false;
      throw StateError('replacement failed');
    }
    startedPaths = paths;
    return 'watch-$startCount';
  }

  @override
  Future<List<DesktopFolderWatchEvent>> poll(String watchId) async {
    pollCount++;
    final injected = pollError;
    if (injected != null) {
      throw injected;
    }
    if (_emitted) return const [];
    _emitted = true;
    return const [
      DesktopFolderWatchEvent(
        paths: ['/screenshots/removed.png'],
        kind: 'remove',
      ),
    ];
  }

  @override
  Future<void> stop(String watchId) async {
    stopAttempts.add(watchId);
    if (failStopOnce.remove(watchId)) {
      throw StateError('stop failed for $watchId');
    }
    stoppedWatchIds.add(watchId);
  }
}

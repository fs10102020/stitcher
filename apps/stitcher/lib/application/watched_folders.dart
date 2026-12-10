import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

import 'persistence/app_index_repository.dart';
import 'project_index_bootstrap.dart';

class WatchedFoldersState {
  final List<String> watchedFolders;
  final bool loaded;
  final bool changingFolders;
  final int revision;
  final String? errorMessage;
  final String? errorCode;

  const WatchedFoldersState({
    this.watchedFolders = const [],
    this.loaded = false,
    this.changingFolders = false,
    this.revision = 0,
    this.errorMessage,
    this.errorCode,
  });

  WatchedFoldersState copyWith({
    List<String>? watchedFolders,
    bool? loaded,
    bool? changingFolders,
    int? revision,
    String? errorMessage,
    String? errorCode,
    bool clearError = false,
  }) {
    return WatchedFoldersState(
      watchedFolders: watchedFolders ?? this.watchedFolders,
      loaded: loaded ?? this.loaded,
      changingFolders: changingFolders ?? this.changingFolders,
      revision: revision ?? this.revision,
      errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
      errorCode: clearError ? null : errorCode ?? this.errorCode,
    );
  }
}

/// Owns watched-folder lifecycle independently of the Settings route.
///
/// Mutations run in order so an overlapping add/remove cannot persist a list
/// that differs from the active native watcher. The watcher is switched first;
/// if persistence then fails, it is switched back to the last durable list.
class WatchedFoldersController extends StateNotifier<WatchedFoldersState> {
  final PlatformServiceBundle _services;
  final AppIndexRepository _repository;
  final Future<void> _bootstrapReady;
  StreamSubscription<FolderChange>? _changesSubscription;
  Future<void> _mutationTail = Future<void>.value();
  int _pendingMutations = 0;
  int _bootstrapGeneration = 1;

  late final Future<void> ready;

  WatchedFoldersController(
    this._services,
    this._repository, {
    Future<void>? bootstrapReady,
  }) : _bootstrapReady = bootstrapReady ?? Future<void>.value(),
       super(const WatchedFoldersState()) {
    _changesSubscription = _services.folderWatchService?.changes.listen(
      _onFolderChange,
      onError: _onFolderWatchError,
    );
    ready = _restore(waitForBootstrap: true);
    _mutationTail = ready;
  }

  void applyBootstrap(ProjectIndexBootstrapState bootstrap) {
    if (bootstrap.phase == ProjectIndexBootstrapPhase.failed) {
      if (!state.loaded && mounted) {
        state = state.copyWith(loaded: true);
      }
      return;
    }
    if (bootstrap.phase != ProjectIndexBootstrapPhase.ready ||
        bootstrap.generation <= _bootstrapGeneration) {
      return;
    }
    _bootstrapGeneration = bootstrap.generation;
    _mutationTail = _mutationTail.then(
      (_) => _restore(waitForBootstrap: false),
    );
  }

  Future<void> _restore({required bool waitForBootstrap}) async {
    late final List<String> folders;
    try {
      if (waitForBootstrap) {
        await _bootstrapReady;
      }
      folders = _normalized(await _repository.listWatchedFolders());
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(
        loaded: true,
        errorMessage: 'Saved watched folders could not be restored.',
        errorCode: 'watched_folders_restore_failed',
      );
      return;
    }

    String? restoreError;
    String? restoreErrorCode;
    try {
      await _services.folderWatchService?.startWatching(folders);
    } on PlatformServiceException catch (error) {
      // Discovery can still scan the durable folders even if live watching is
      // temporarily unavailable, so retain the restored list in state.
      restoreError = 'Saved watched folders could not be restored.';
      restoreErrorCode = error.code;
    } catch (_) {
      restoreError = 'Saved watched folders could not be restored.';
      restoreErrorCode = 'watched_folders_restore_failed';
    }
    if (!mounted) return;
    state = state.copyWith(
      watchedFolders: folders,
      loaded: true,
      revision: state.revision + 1,
      errorMessage: restoreError,
      errorCode: restoreErrorCode,
      clearError: restoreError == null,
    );
  }

  Future<void> addWatchedFolder() {
    final watcher = _services.folderWatchService;
    if (watcher == null) return Future<void>.value();
    return _enqueueMutation(() async {
      final selected = await watcher.chooseFolders();
      if (selected.isEmpty) return;
      await _replaceNow([...state.watchedFolders, ...selected]);
    }, fallbackError: 'The selected folder could not be watched.');
  }

  Future<void> removeWatchedFolder(String folder) {
    return _enqueueMutation(
      () => _replaceNow([
        for (final candidate in state.watchedFolders)
          if (candidate != folder) candidate,
      ]),
      fallbackError: 'The watched-folder list could not be updated.',
    );
  }

  /// Replaces the complete list. Public primarily so non-Settings product
  /// surfaces can use the same transactional lifecycle in the future.
  Future<void> replaceWatchedFolders(Iterable<String> folders) {
    return _enqueueMutation(
      () => _replaceNow(folders),
      fallbackError: 'The watched-folder list could not be updated.',
    );
  }

  Future<void> _replaceNow(Iterable<String> requestedFolders) async {
    final next = _normalized(requestedFolders);
    final previous = state.watchedFolders;
    if (_samePaths(previous, next)) return;

    final watcher = _services.folderWatchService;
    if (watcher != null) {
      await watcher.startWatching(next);
    }

    try {
      await _repository.replaceWatchedFolders(
        next,
        platform: _services.platform.name,
      );
    } catch (_) {
      Object? rollbackError;
      if (watcher != null) {
        try {
          await watcher.startWatching(previous);
        } catch (error) {
          rollbackError = error;
        }
      }
      if (!mounted) return;
      state = state.copyWith(
        errorMessage: rollbackError == null
            ? 'The watched-folder list could not be updated.'
            : 'The watched-folder list could not be saved and the watcher '
                  'could not be restored.',
        errorCode: rollbackError == null
            ? 'watched_folder_save_failed'
            : 'watched_folder_rollback_failed',
      );
      return;
    }

    if (!mounted) return;
    state = state.copyWith(
      watchedFolders: next,
      loaded: true,
      revision: state.revision + 1,
      clearError: true,
    );
  }

  Future<void> _enqueueMutation(
    Future<void> Function() operation, {
    required String fallbackError,
  }) {
    final completion = Completer<void>();
    _pendingMutations += 1;
    if (mounted) {
      state = state.copyWith(changingFolders: true, clearError: true);
    }

    _mutationTail = _mutationTail.then((_) async {
      try {
        await operation();
      } on PlatformServiceException catch (error) {
        if (mounted) {
          state = state.copyWith(
            errorMessage: error.message,
            errorCode: error.code,
          );
        }
      } catch (_) {
        if (mounted) {
          state = state.copyWith(
            errorMessage: fallbackError,
            errorCode: 'watched_folder_operation_failed',
          );
        }
      } finally {
        _pendingMutations -= 1;
        if (mounted) {
          state = state.copyWith(changingFolders: _pendingMutations > 0);
        }
        completion.complete();
      }
    });
    return completion.future;
  }

  void _onFolderChange(FolderChange _) {
    if (!mounted) return;
    state = state.copyWith(revision: state.revision + 1);
  }

  void _onFolderWatchError(Object error, StackTrace stackTrace) {
    if (!mounted) return;
    state = state.copyWith(
      revision: state.revision + 1,
      errorMessage: error is PlatformServiceException
          ? error.message
          : 'A watched folder became unavailable.',
      errorCode: error is PlatformServiceException
          ? error.code
          : 'folder_watch_failed',
    );
  }

  @override
  void dispose() {
    unawaited(_changesSubscription?.cancel());
    final watcher = _services.folderWatchService;
    if (watcher != null) {
      unawaited(
        _mutationTail
            .then((_) => watcher.stopWatching())
            .catchError((Object _) {}),
      );
    }
    super.dispose();
  }
}

List<String> _normalized(Iterable<String> folders) {
  final result = folders.where((folder) => folder.isNotEmpty).toSet().toList()
    ..sort();
  return List.unmodifiable(result);
}

bool _samePaths(List<String> left, List<String> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

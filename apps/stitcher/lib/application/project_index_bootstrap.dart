import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/platform_storage_helpers.dart'
    show normalizeManagedProjectPath;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

import 'persistence/app_index_repository.dart';

enum ProjectIndexBootstrapPhase { loading, rebuilding, ready, failed }

class ProjectIndexBootstrapState {
  final ProjectIndexBootstrapPhase phase;
  final List<ProjectSummary> projects;
  final String? errorMessage;
  final int generation;
  final int rebuiltProjectCount;

  const ProjectIndexBootstrapState({
    this.phase = ProjectIndexBootstrapPhase.loading,
    this.projects = const [],
    this.errorMessage,
    this.generation = 0,
    this.rebuiltProjectCount = 0,
  });

  bool get isRunning =>
      phase == ProjectIndexBootstrapPhase.loading ||
      phase == ProjectIndexBootstrapPhase.rebuilding;
}

/// Coordinates the disposable Drift index with portable project folders.
///
/// Settings, watched folders, and the project list all await [ready], which
/// prevents an asynchronous SQLite open failure from racing three independent
/// restore paths. A damaged index is quarantined and recreated; project
/// summaries are then reconstructed through the Rust gateway without Dart
/// parsing or mutating `project.json`.
class ProjectIndexBootstrapController
    extends StateNotifier<ProjectIndexBootstrapState> {
  static const _onboardingCompletedKey = 'onboardingCompleted';

  final AppIndexRepository _repository;
  final ProjectStorageService? _projectStorage;
  final StitchEngineGateway _engine;

  late Future<void> ready;

  ProjectIndexBootstrapController(
    this._repository,
    this._projectStorage,
    this._engine,
  ) : super(const ProjectIndexBootstrapState()) {
    ready = _restore();
  }

  Future<void> retry() {
    if (state.isRunning) return ready;
    ready = _restore();
    return ready;
  }

  Future<void> _restore() async {
    final generation = state.generation + 1;
    state = ProjectIndexBootstrapState(
      phase: ProjectIndexBootstrapPhase.loading,
      projects: state.projects,
      generation: generation,
    );

    var rebuiltIndex = false;
    List<IndexedProjectSummary> indexed;
    try {
      await _repository.ensureReady();
      indexed = await _repository.listRecentProjects();
    } catch (_) {
      if (!mounted || state.generation != generation) return;
      state = ProjectIndexBootstrapState(
        phase: ProjectIndexBootstrapPhase.rebuilding,
        projects: state.projects,
        generation: generation,
      );
      try {
        await _repository.quarantineAndReopen();
        indexed = const [];
        rebuiltIndex = true;
      } catch (_) {
        _fail(generation);
        return;
      }
    }

    if (!rebuiltIndex && mounted && state.generation == generation) {
      state = ProjectIndexBootstrapState(
        phase: state.phase,
        projects: _sorted(indexed.map((entry) => entry.project)),
        generation: generation,
      );
    }

    try {
      final result = await _reconcileProjects(
        indexed,
        validateEveryCandidate: rebuiltIndex,
      );
      if (rebuiltIndex && result.projects.isNotEmpty) {
        // A managed project can only be created after onboarding. The setting
        // is auxiliary and may have been lost with the corrupt index; restoring
        // it keeps a returning user from being stranded behind first-run UI.
        await _repository.writeSetting(_onboardingCompletedKey, true);
      }
      if (!mounted || state.generation != generation) return;
      state = ProjectIndexBootstrapState(
        phase: ProjectIndexBootstrapPhase.ready,
        projects: result.projects,
        generation: generation,
        rebuiltProjectCount: rebuiltIndex ? result.validatedCount : 0,
      );
    } catch (_) {
      _fail(generation);
    }
  }

  Future<_ProjectReconciliation> _reconcileProjects(
    List<IndexedProjectSummary> indexed, {
    required bool validateEveryCandidate,
  }) async {
    final indexedById = <String, IndexedProjectSummary>{
      for (final entry in indexed) entry.project.id: entry,
    };
    final projectsById = <String, ProjectSummary>{
      for (final entry in indexed) entry.project.id: entry.project,
    };

    final storage = _projectStorage;
    if (storage == null) {
      return _ProjectReconciliation(
        projects: _sorted(projectsById.values),
        validatedCount: 0,
      );
    }

    final managed = await storage.listManagedProjectDirectories();
    var validatedCount = 0;
    for (final directory in managed) {
      final indexedProject = projectsById[directory.projectId];
      final indexedEntry = indexedById[directory.projectId];
      final indexPathMatches =
          indexedProject != null &&
          normalizeManagedProjectPath(indexedProject.projectPath) ==
              normalizeManagedProjectPath(directory.path);
      if (!validateEveryCandidate &&
          indexedProject != null &&
          indexPathMatches &&
          indexedEntry?.processingState != ProjectProcessingState.failed &&
          indexedEntry?.processingState != ProjectProcessingState.analyzing) {
        continue;
      }

      final seed = ProjectSummary(
        id: directory.projectId,
        displayName:
            indexedProject?.displayName ??
            _recoveredProjectName(directory.projectId),
        projectPath: directory.path,
        thumbnailPath: indexedProject?.thumbnailPath,
        lastOpenedAtUtc:
            indexedProject?.lastOpenedAtUtc ?? directory.lastModifiedAtUtc,
        sourceCount: indexedProject?.sourceCount ?? 0,
      );

      ProjectDescriptor? descriptor;
      ProjectProcessingState processingState = ProjectProcessingState.ready;
      try {
        descriptor = await _engine.loadProject(directory.projectId);
      } catch (loadError) {
        if (_shouldRecover(loadError) && directory.hasRecoveryDocument) {
          try {
            descriptor = await _engine.recoverProject(directory.projectId);
          } catch (_) {
            processingState = ProjectProcessingState.failed;
          }
        } else {
          processingState = ProjectProcessingState.failed;
        }
      }

      final project = descriptor == null
          ? seed
          : ProjectSummary(
              id: directory.projectId,
              displayName: seed.displayName,
              projectPath: descriptor.projectPath,
              thumbnailPath: _firstThumbnail(descriptor) ?? seed.thumbnailPath,
              lastOpenedAtUtc: seed.lastOpenedAtUtc,
              sourceCount: descriptor.sourceCount,
            );
      projectsById[directory.projectId] = project;
      await _repository.upsertRecentProject(
        project,
        processingState: processingState,
      );
      if (descriptor != null) validatedCount += 1;
    }

    // Garbage-collect indexed projects that have no managed directory so the
    // disposable Drift index never routes Rust to an unmanaged path.
    for (final indexedId in projectsById.keys.toList()) {
      if (!managed.any((entry) => entry.projectId == indexedId)) {
        await _repository.removeRecentProject(indexedId);
        projectsById.remove(indexedId);
      }
    }

    return _ProjectReconciliation(
      projects: _sorted(projectsById.values),
      validatedCount: validatedCount,
    );
  }

  void _fail(int generation) {
    if (!mounted || state.generation != generation) return;
    state = ProjectIndexBootstrapState(
      phase: ProjectIndexBootstrapPhase.failed,
      projects: state.projects,
      errorMessage:
          'The recent-project index could not be restored. Portable project '
          'folders were not changed.',
      generation: generation,
    );
  }
}

class _ProjectReconciliation {
  final List<ProjectSummary> projects;
  final int validatedCount;

  const _ProjectReconciliation({
    required this.projects,
    required this.validatedCount,
  });
}

List<ProjectSummary> _sorted(Iterable<ProjectSummary> projects) {
  final sorted = projects.toList()
    ..sort(
      (left, right) => right.lastOpenedAtUtc.compareTo(left.lastOpenedAtUtc),
    );
  return List.unmodifiable(sorted);
}

String _recoveredProjectName(String projectId) {
  final compactId = projectId.length > 8
      ? projectId.substring(0, 8)
      : projectId;
  return 'Recovered project $compactId';
}

String? _firstThumbnail(ProjectDescriptor descriptor) {
  for (final source in descriptor.sources) {
    if (source.thumbnailPath.isNotEmpty) return source.thumbnailPath;
  }
  return null;
}

bool _shouldRecover(Object loadError) {
  return loadError is StitchEngineException &&
      loadError.recoverable &&
      (loadError.code == 'projectPrimaryMissing' ||
          loadError.code == 'projectPrimaryCorrupt');
}

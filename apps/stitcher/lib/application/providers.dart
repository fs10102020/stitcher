import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

import 'persistence/app_index_repository.dart';
import 'project_index_bootstrap.dart';
import 'shared_image_intake.dart';
import 'watched_folders.dart';

final platformServicesProvider = Provider<PlatformServiceBundle>((ref) {
  return PlatformServiceBundle.unsupported('Platform services not configured');
});

/// Shared-image intake stays alive across startup loading and onboarding so a
/// cold-start share is available when HomeShell is eventually mounted.
final sharedImageIntakeProvider =
    StateNotifierProvider<SharedImageIntakeController, SharedImageIntakeState>(
      (ref) => SharedImageIntakeController(ref.watch(platformServicesProvider)),
    );

/// Images supplied by an operating-system file-open invocation at startup.
final startupImportAssetsProvider = Provider<List<PlatformAsset>>(
  (ref) => const [],
);

final platformEventsProvider = StreamProvider<PlatformEvent>((ref) {
  final events = ref.watch(platformServicesProvider).platformEventService;
  return events?.events ?? const Stream<PlatformEvent>.empty();
});

final stitchEngineProvider = Provider<StitchEngineGateway>((ref) {
  return const UnavailableStitchEngineGateway();
});

/// A thumbnail is a short Rust call, not a cancellable operation. Auto-dispose
/// drops the result when discovery tiles leave the tree without retaining
/// source paths or cache state in the project model.
final discoveryThumbnailProvider = FutureProvider.autoDispose
    .family<String, String>((ref, sourcePath) {
      final engine = ref.watch(stitchEngineProvider);
      return engine.requestDiscoveryThumbnail(sourcePath);
    });

final appIndexRepositoryProvider = Provider<AppIndexRepository>((ref) {
  final storage = ref
      .watch(platformServicesProvider)
      .applicationIndexStorageService;
  if (storage == null) return AppIndexRepository.disabled();

  // Opening a drift_flutter executor is asynchronous. The repository owns the
  // delayed lifecycle so bootstrap can observe and recover failures instead of
  // silently falling back to a session-only index.
  final repository = AppIndexRepository.fromStorage(storage);
  ref.onDispose(() => unawaited(repository.close()));
  return repository;
});

final appIndexBootstrapProvider =
    StateNotifierProvider<
      ProjectIndexBootstrapController,
      ProjectIndexBootstrapState
    >((ref) {
      final services = ref.watch(platformServicesProvider);
      return ProjectIndexBootstrapController(
        ref.watch(appIndexRepositoryProvider),
        services.projectStorageService,
        ref.watch(stitchEngineProvider),
      );
    });

final watchedFoldersProvider =
    StateNotifierProvider<WatchedFoldersController, WatchedFoldersState>((ref) {
      return WatchedFoldersController(
        ref.watch(platformServicesProvider),
        ref.watch(appIndexRepositoryProvider),
        bootstrapReady: ref.watch(appIndexBootstrapProvider.notifier).ready,
      );
    });

final projectListProvider =
    StateNotifierProvider<ProjectListController, List<ProjectSummary>>((ref) {
      final controller = ProjectListController(
        ref.watch(appIndexRepositoryProvider),
      );
      ref.listen<ProjectIndexBootstrapState>(appIndexBootstrapProvider, (
        _,
        next,
      ) {
        controller.applyBootstrap(next);
      });
      controller.applyBootstrap(ref.read(appIndexBootstrapProvider));
      return controller;
    });

final currentProjectProvider = StateProvider<ProjectSummary?>((ref) => null);

final appSettingsProvider =
    StateNotifierProvider<AppSettingsController, AppSettingsState>((ref) {
      final services = ref.watch(platformServicesProvider);
      return AppSettingsController(
        ref.watch(appIndexRepositoryProvider),
        constrainedMemory: services.supports(
          PlatformCapability.hasConstrainedMemory,
        ),
        bootstrapReady: ref.watch(appIndexBootstrapProvider.notifier).ready,
      );
    });

final copySourcesIntoProjectProvider = Provider<bool>(
  (ref) => ref.watch(
    appSettingsProvider.select((settings) => settings.copySourcesIntoProject),
  ),
);

final automaticDiscoveryEnabledProvider = Provider<bool>(
  (ref) => ref.watch(
    appSettingsProvider.select(
      (settings) => settings.automaticDiscoveryEnabled,
    ),
  ),
);

final floatingUiRemovalEnabledProvider = Provider<bool>(
  (ref) => ref.watch(
    appSettingsProvider.select((settings) => settings.floatingUiRemovalEnabled),
  ),
);

final memoryBudgetMiBProvider = Provider<int>(
  (ref) => ref.watch(
    appSettingsProvider.select((settings) => settings.memoryBudgetMiB),
  ),
);

/// Shared operation state for analysis, import, and export flows.
///
/// Feature controllers retain only feature-specific data; progress and
/// cancellation stay in one Riverpod-owned state machine so a route change
/// cannot leave a second, stale progress model behind.
final processingOperationProvider =
    StateNotifierProvider<ProcessingOperationController, OperationStatus>(
      (ref) => ProcessingOperationController(),
    );

class ProcessingOperationController extends StateNotifier<OperationStatus> {
  ProcessingOperationController() : super(const OperationStatus());

  bool get isBusy => state.canCancel;

  void update(OperationStatus status) => state = status;

  void reset() => state = const OperationStatus();

  void resetIf(String? operationId) {
    if (state.operationId == null || operationId == state.operationId) {
      reset();
    }
  }

  Future<void> cancel(StitchEngineGateway engine) async {
    final operationId = state.operationId;
    if (operationId == null || !state.canCancel) return;
    await engine.cancelOperation(operationId);
  }
}

class ProjectListController extends StateNotifier<List<ProjectSummary>> {
  final AppIndexRepository _repository;
  final Set<String> _locallyChangedProjectIds = {};
  int _bootstrapGeneration = 0;

  ProjectListController(this._repository) : super(const []);

  void applyBootstrap(ProjectIndexBootstrapState bootstrap) {
    final canApply =
        bootstrap.phase == ProjectIndexBootstrapPhase.ready ||
        (bootstrap.phase == ProjectIndexBootstrapPhase.failed &&
            bootstrap.projects.isNotEmpty);
    if (!canApply || bootstrap.generation <= _bootstrapGeneration) {
      return;
    }
    _bootstrapGeneration = bootstrap.generation;
    final localProjects = {
      for (final project in state)
        if (_locallyChangedProjectIds.contains(project.id)) project.id: project,
    };
    final projects = <ProjectSummary>[
      ...localProjects.values,
      for (final project in bootstrap.projects)
        if (!_locallyChangedProjectIds.contains(project.id)) project,
    ];
    replaceAll(projects);
  }

  void replaceAll(Iterable<ProjectSummary> projects) {
    final sorted = projects.toList()
      ..sort(
        (left, right) => right.lastOpenedAtUtc.compareTo(left.lastOpenedAtUtc),
      );
    state = List.unmodifiable(sorted);
  }

  Future<void> addOrReplace(
    ProjectSummary project, {
    ProjectProcessingState processingState = ProjectProcessingState.idle,
  }) async {
    _locallyChangedProjectIds.add(project.id);
    replaceAll([
      project,
      ...state.where((candidate) => candidate.id != project.id),
    ]);
    await _repository.upsertRecentProject(
      project,
      processingState: processingState,
    );
  }

  Future<ProjectSummary> markOpened(ProjectSummary project) async {
    final opened = ProjectSummary(
      id: project.id,
      displayName: project.displayName,
      projectPath: project.projectPath,
      thumbnailPath: project.thumbnailPath,
      lastOpenedAtUtc: DateTime.now().toUtc(),
      sourceCount: project.sourceCount,
    );
    await addOrReplace(opened);
    return opened;
  }

  Future<void> remove(String projectId) async {
    _locallyChangedProjectIds.add(projectId);
    state = List.unmodifiable(
      state.where((project) => project.id != projectId),
    );
    await _repository.removeRecentProject(projectId);
  }
}

class AppSettingsState {
  final bool copySourcesIntoProject;
  final bool automaticDiscoveryEnabled;
  final bool floatingUiRemovalEnabled;
  final int memoryBudgetMiB;
  final bool onboardingCompleted;
  final bool loaded;
  final String? persistenceError;
  final String? persistenceErrorCode;

  const AppSettingsState({
    required this.copySourcesIntoProject,
    required this.automaticDiscoveryEnabled,
    required this.floatingUiRemovalEnabled,
    required this.memoryBudgetMiB,
    this.onboardingCompleted = false,
    this.loaded = false,
    this.persistenceError,
    this.persistenceErrorCode,
  });

  factory AppSettingsState.defaults({required bool constrainedMemory}) {
    return AppSettingsState(
      copySourcesIntoProject: true,
      automaticDiscoveryEnabled: true,
      floatingUiRemovalEnabled: true,
      memoryBudgetMiB: constrainedMemory ? 128 : 512,
      onboardingCompleted: false,
    );
  }

  AppSettingsState copyWith({
    bool? copySourcesIntoProject,
    bool? automaticDiscoveryEnabled,
    bool? floatingUiRemovalEnabled,
    int? memoryBudgetMiB,
    bool? onboardingCompleted,
    bool? loaded,
    String? persistenceError,
    String? persistenceErrorCode,
    bool clearPersistenceError = false,
  }) {
    return AppSettingsState(
      copySourcesIntoProject:
          copySourcesIntoProject ?? this.copySourcesIntoProject,
      automaticDiscoveryEnabled:
          automaticDiscoveryEnabled ?? this.automaticDiscoveryEnabled,
      floatingUiRemovalEnabled:
          floatingUiRemovalEnabled ?? this.floatingUiRemovalEnabled,
      memoryBudgetMiB: memoryBudgetMiB ?? this.memoryBudgetMiB,
      onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
      loaded: loaded ?? this.loaded,
      persistenceError: clearPersistenceError
          ? null
          : persistenceError ?? this.persistenceError,
      persistenceErrorCode: clearPersistenceError
          ? null
          : persistenceErrorCode ?? this.persistenceErrorCode,
    );
  }
}

class AppSettingsController extends StateNotifier<AppSettingsState> {
  static const copySourcesKey = 'copySourcesIntoProject';
  static const automaticDiscoveryKey = 'automaticDiscoveryEnabled';
  static const floatingUiRemovalKey = 'floatingUiRemovalEnabled';
  static const memoryBudgetKey = 'memoryBudgetMiB';
  static const onboardingCompletedKey = 'onboardingCompleted';

  final AppIndexRepository _repository;
  final Future<void> _bootstrapReady;
  int _localRevision = 0;

  AppSettingsController(
    this._repository, {
    required bool constrainedMemory,
    Future<void>? bootstrapReady,
  }) : _bootstrapReady = bootstrapReady ?? Future<void>.value(),
       super(AppSettingsState.defaults(constrainedMemory: constrainedMemory)) {
    unawaited(_restore());
  }

  Future<void> _restore() async {
    final revision = _localRevision;
    try {
      await _bootstrapReady;
      final values = await _repository.readSettings(const [
        copySourcesKey,
        automaticDiscoveryKey,
        floatingUiRemovalKey,
        memoryBudgetKey,
        onboardingCompletedKey,
      ]);
      if (!mounted || revision != _localRevision) return;
      final memory = values[memoryBudgetKey];
      state = state.copyWith(
        copySourcesIntoProject: values[copySourcesKey] is bool
            ? values[copySourcesKey] as bool
            : null,
        automaticDiscoveryEnabled: values[automaticDiscoveryKey] is bool
            ? values[automaticDiscoveryKey] as bool
            : null,
        floatingUiRemovalEnabled: values[floatingUiRemovalKey] is bool
            ? values[floatingUiRemovalKey] as bool
            : null,
        memoryBudgetMiB: memory is int && _validMemoryBudgets.contains(memory)
            ? memory
            : null,
        onboardingCompleted: values[onboardingCompletedKey] is bool
            ? values[onboardingCompletedKey] as bool
            : null,
        loaded: true,
        clearPersistenceError: true,
      );
    } catch (_) {
      if (!mounted || revision != _localRevision) return;
      state = state.copyWith(
        loaded: true,
        persistenceError: 'Saved settings could not be loaded.',
        persistenceErrorCode: 'settings_restore_failed',
      );
    }
  }

  void setCopySourcesIntoProject(bool value) {
    _localRevision += 1;
    state = state.copyWith(
      copySourcesIntoProject: value,
      clearPersistenceError: true,
    );
    unawaited(_write(copySourcesKey, value));
  }

  void setAutomaticDiscoveryEnabled(bool value) {
    _localRevision += 1;
    state = state.copyWith(
      automaticDiscoveryEnabled: value,
      clearPersistenceError: true,
    );
    unawaited(_write(automaticDiscoveryKey, value));
  }

  void setFloatingUiRemovalEnabled(bool value) {
    _localRevision += 1;
    state = state.copyWith(
      floatingUiRemovalEnabled: value,
      clearPersistenceError: true,
    );
    unawaited(_write(floatingUiRemovalKey, value));
  }

  void setMemoryBudgetMiB(int value) {
    if (!_validMemoryBudgets.contains(value)) return;
    _localRevision += 1;
    state = state.copyWith(memoryBudgetMiB: value, clearPersistenceError: true);
    unawaited(_write(memoryBudgetKey, value));
  }

  Future<void> completeOnboarding() async {
    if (state.onboardingCompleted) return;
    _localRevision += 1;
    state = state.copyWith(
      onboardingCompleted: true,
      clearPersistenceError: true,
    );
    await _write(onboardingCompletedKey, true);
  }

  Future<void> _write(String key, Object value) async {
    try {
      await _repository.writeSetting(key, value);
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(
        persistenceError: 'A settings change could not be saved.',
        persistenceErrorCode: 'settings_save_failed',
      );
    }
  }
}

const _validMemoryBudgets = {128, 256, 512, 1024};

class UnavailableStitchEngineGateway implements StitchEngineGateway {
  final String _availabilityMessage;

  const UnavailableStitchEngineGateway([this._availabilityMessage = _message]);

  static const _message =
      'The Rust bridge has not been generated for this Flutter shell. '
      'Selections remain local to this session and no project or export is created.';

  @override
  EngineAvailability get availability => EngineAvailability.unavailable;

  @override
  String get availabilityMessage => _availabilityMessage;

  @override
  Stream<OperationStatus> analyzeProject(
    String projectId, {
    AnalyzeOptions? options,
  }) {
    return Stream.error(EngineUnavailableException(_availabilityMessage));
  }

  @override
  Stream<GroupingOperationUpdate> groupAssets(List<ProjectSourceDraft> assets) {
    return Stream.error(EngineUnavailableException(_availabilityMessage));
  }

  @override
  Stream<VideoSelectionOperationUpdate> selectVideoKeyframes(
    List<VideoFrameDraft> frames,
  ) {
    return Stream.error(EngineUnavailableException(_availabilityMessage));
  }

  @override
  Future<void> cancelOperation(String operationId) {
    throw EngineUnavailableException(_availabilityMessage);
  }

  @override
  Future<ProjectSummary> createProject(ProjectCreationRequest request) {
    throw EngineUnavailableException(_availabilityMessage);
  }

  @override
  Future<void> deleteProject(String projectId) =>
      Future<void>.error(EngineUnavailableException(_availabilityMessage));

  @override
  Future<String> importAnnotationAsset(String projectId, String sourcePath) =>
      Future<String>.error(EngineUnavailableException(_availabilityMessage));

  @override
  Future<void> deleteAnnotationAsset(String projectId, String relativePath) =>
      Future<void>.error(EngineUnavailableException(_availabilityMessage));

  @override
  Future<ProjectDescriptor> addProjectSources(
    String projectId,
    List<ProjectSourceDraft> sources, {
    bool copySourcesIntoProject = true,
  }) => Future<ProjectDescriptor>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Stream<OperationStatus> exportProject(
    String projectId, {
    required String destination,
    required ExportFormat format,
    ExportOptions? options,
  }) {
    return Stream.error(EngineUnavailableException(_availabilityMessage));
  }

  @override
  Future<MockupExportReceipt> exportProjectMockup(
    String projectId, {
    required String mockupId,
    required String outputPath,
    MockupFitMode fitMode = MockupFitMode.coverTop,
    bool includeAnnotations = true,
    int? memoryBudgetMiB,
  }) => Future<MockupExportReceipt>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Future<String> requestPreviewPath(
    String projectId, {
    int maxDimension = 4096,
    bool includeAnnotations = true,
  }) {
    throw EngineUnavailableException(_availabilityMessage);
  }

  @override
  Future<String> requestDiscoveryThumbnail(
    String sourcePath, {
    int maxDimension = discoveryThumbnailMaxDimension,
  }) => Future<String>.error(EngineUnavailableException(_availabilityMessage));

  @override
  Future<ProjectDescriptor> loadProject(String projectId) =>
      Future<ProjectDescriptor>.error(
        EngineUnavailableException(_availabilityMessage),
      );

  @override
  Future<ProjectDescriptor> recoverProject(String projectId) =>
      Future<ProjectDescriptor>.error(
        EngineUnavailableException(_availabilityMessage),
      );

  @override
  Future<SeamPreviewDescriptor> requestSelectedSeamPreview(
    String projectId,
    String seamId,
  ) => Future<SeamPreviewDescriptor>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Future<ProjectDescriptor> updateCrop(String projectId, CropRect? crop) =>
      Future<ProjectDescriptor>.error(
        EngineUnavailableException(_availabilityMessage),
      );

  @override
  Future<ProjectDescriptor> reorderProjectSources(
    String projectId,
    List<String> orderedSourceIds,
  ) => Future<ProjectDescriptor>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Future<SeamUpdateResult> updateSeam(
    String projectId,
    String seamId,
    SeamAdjustment adjustment,
  ) => Future<SeamUpdateResult>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Future<ProjectDescriptor> reanalyzeJoin(
    String projectId,
    String joinId, {
    AnalyzeOptions? options,
  }) => Future<ProjectDescriptor>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Future<ProjectDescriptor> resetSeamToAutomatic(
    String projectId,
    String joinId,
  ) => Future<ProjectDescriptor>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Future<ProjectDescriptor> deleteMasksAt(
    String projectId,
    String seamId,
    List<int> maskIndices,
  ) => Future<ProjectDescriptor>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Future<ProjectDescriptor> clearMasks(String projectId, String seamId) =>
      Future<ProjectDescriptor>.error(
        EngineUnavailableException(_availabilityMessage),
      );

  @override
  Future<ProjectDescriptor> updateAnnotations(
    String projectId,
    String annotationsJson,
  ) => Future<ProjectDescriptor>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Future<void> setCompositionMode(String projectId, CompositionMode mode) =>
      Future<void>.error(EngineUnavailableException(_availabilityMessage));

  @override
  Future<void> setFloatingControlMode(
    String projectId,
    FloatingControlMode mode,
  ) => Future<void>.error(EngineUnavailableException(_availabilityMessage));

  @override
  Future<ProjectDescriptor> setExportSettings(
    String projectId,
    ExportFormat format,
    ExportOptions options,
  ) => Future<ProjectDescriptor>.error(
    EngineUnavailableException(_availabilityMessage),
  );

  @override
  Future<FolderWatchHandle> startFolderWatch(List<String> paths) =>
      Future<FolderWatchHandle>.error(
        EngineUnavailableException(_availabilityMessage),
      );

  @override
  Future<List<EngineFolderChange>> pollFolderWatch(String watchId) =>
      Future<List<EngineFolderChange>>.error(
        EngineUnavailableException(_availabilityMessage),
      );

  @override
  Future<void> stopFolderWatch(String watchId) =>
      Future<void>.error(EngineUnavailableException(_availabilityMessage));
}

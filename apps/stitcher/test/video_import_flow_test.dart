import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/manual_import/manual_import_screen.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test(
    'video import keeps the longest coherent run and cleans other frames',
    () async {
      final frames = List.generate(5, _frame);
      final temporary = _RecordingTemporaryAssets();
      var retained = 0;
      var released = 0;
      final controller = ManualImportController(
        null,
        videoImportService: _VideoImporter(frames),
        temporaryAssetService: temporary,
        operations: ProcessingOperationController(),
        retainOperation: () {
          retained += 1;
          return () => released += 1;
        },
      );
      addTearDown(controller.dispose);

      await controller.importVideo(
        const _VideoEngine(
          VideoKeyframeSelectionResult(
            inputFrameCount: 5,
            removedDuplicateCount: 0,
            selectedFrameIds: [
              'frame-0',
              'frame-1',
              'frame-2',
              'frame-4',
            ],
            segments: [
              VideoSelectionSegment(
                direction: VideoScrollDirection.forward,
                frameIds: ['frame-0', 'frame-1', 'frame-2'],
                startTimestampMs: 0,
                endTimestampMs: 500,
              ),
              VideoSelectionSegment(
                direction: VideoScrollDirection.reverse,
                frameIds: ['frame-2', 'frame-4'],
                startTimestampMs: 500,
                endTimestampMs: 1000,
              ),
            ],
            boundaries: [],
            pairEvidence: [],
          ),
        ),
      );

      expect(controller.state.selectedAssets.map((asset) => asset.id), [
        'frame-0',
        'frame-1',
        'frame-2',
      ]);
      expect(temporary.releasedPaths, ['/tmp/frame-3.png', '/tmp/frame-4.png']);
      expect(controller.state.infoMessage, contains('Detected 2 scroll runs'));
      expect(controller.state.videoPhase, VideoImportPhase.completed);
      expect(retained, 1);
      expect(released, 1);
    },
  );

  test('video selection failure releases every extracted frame', () async {
    final frames = List.generate(3, _frame);
    final temporary = _RecordingTemporaryAssets();
    final controller = ManualImportController(
      null,
      videoImportService: _VideoImporter(frames),
      temporaryAssetService: temporary,
      operations: ProcessingOperationController(),
    );
    addTearDown(controller.dispose);

    await controller.importVideo(const _FailingVideoEngine());

    expect(controller.state.selectedAssets, isEmpty);
    expect(temporary.releasedPaths, [
      '/tmp/frame-0.png',
      '/tmp/frame-1.png',
      '/tmp/frame-2.png',
    ]);
    expect(controller.state.errorMessage, 'No scrolling sequence found.');
    expect(controller.state.videoPhase, VideoImportPhase.idle);
  });

  test(
    'importVideoFile stages local capture directly when LocalVideoStagingService is available',
    () async {
      final frames = List.generate(3, _frame);
      final temporary = _RecordingTemporaryAssets();
      final stagingImporter = _LocalStagingVideoImporter(frames);
      final controller = ManualImportController(
        null,
        videoImportService: stagingImporter,
        temporaryAssetService: temporary,
        operations: ProcessingOperationController(),
      );
      addTearDown(controller.dispose);

      await controller.importVideoFile(
        const _VideoEngine(
          VideoKeyframeSelectionResult(
            inputFrameCount: 3,
            removedDuplicateCount: 1,
            selectedFrameIds: ['frame-0', 'frame-2'],
            segments: [
              VideoSelectionSegment(
                direction: VideoScrollDirection.forward,
                frameIds: ['frame-0', 'frame-2'],
                startTimestampMs: 0,
                endTimestampMs: 500,
              ),
            ],
            boundaries: [],
            pairEvidence: [],
          ),
        ),
        '/tmp/live-capture.mp4',
      );

      expect(stagingImporter.stagedPaths, ['/tmp/live-capture.mp4']);
      expect(controller.state.selectedAssets.map((a) => a.id), [
        'frame-0',
        'frame-2',
      ]);
      expect(temporary.releasedPaths, ['/tmp/frame-1.png']);
      expect(temporary.releasedPaths, isNot(contains('/tmp/live-capture.mp4')));
    },
  );

  test(
    'importVideoFile guides the user when direct local staging is unavailable',
    () async {
      final frames = List.generate(2, _frame);
      final controllerWithoutStaging = ManualImportController(
        null,
        videoImportService: _VideoImporter(frames),
        operations: ProcessingOperationController(),
      );
      addTearDown(controllerWithoutStaging.dispose);

      await controllerWithoutStaging.importVideoFile(
        const _VideoEngine(
          VideoKeyframeSelectionResult(
            inputFrameCount: 2,
            removedDuplicateCount: 0,
            selectedFrameIds: ['frame-0', 'frame-1'],
            segments: [],
            boundaries: [],
            pairEvidence: [],
          ),
        ),
        '/tmp/live-capture.mp4',
      );

      expect(
        controllerWithoutStaging.state.errorCode,
        'video_direct_staging_unsupported',
      );
      expect(controllerWithoutStaging.state.selectedAssets, isEmpty);
    },
  );
}

VideoFrameAsset _frame(int index) => VideoFrameAsset(
  timestampMs: index * 250,
  asset: PlatformAsset(
    id: 'frame-$index',
    displayName: 'Frame ${index + 1}',
    localPath: '/tmp/frame-$index.png',
    originalReference: '/tmp/recording.mp4',
    sourcePlatform: StitchPlatform.linux,
    mimeType: 'image/png',
    isTemporary: true,
  ),
);

class _VideoImporter implements VideoImportService {
  final List<VideoFrameAsset> frames;

  const _VideoImporter(this.frames);

  @override
  Future<VideoImportBatch?> pickVideo({
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async => VideoImportBatch(
    displayName: 'Scrolling page',
    originalReference: '/tmp/recording.mp4',
    durationMs: 1250,
    frames: frames,
  );
}

class _LocalStagingVideoImporter extends _VideoImporter
    implements LocalVideoStagingService {
  final List<String> stagedPaths = [];

  _LocalStagingVideoImporter(super.frames);

  @override
  Future<VideoImportBatch> stageVideoFile(
    String localPath, {
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async {
    stagedPaths.add(localPath);
    return VideoImportBatch(
      displayName: 'Live recording',
      originalReference: localPath,
      durationMs: 750,
      frames: frames,
    );
  }
}

class _RecordingTemporaryAssets implements TemporaryAssetService {
  final List<String> releasedPaths = [];

  @override
  Future<int> releaseTemporaryAssets(List<String> localPaths) async {
    releasedPaths.addAll(localPaths);
    return localPaths.length;
  }
}

class _VideoEngine extends UnavailableStitchEngineGateway {
  final VideoKeyframeSelectionResult result;

  const _VideoEngine(this.result);

  @override
  EngineAvailability get availability => EngineAvailability.ready;

  @override
  Stream<VideoSelectionOperationUpdate> selectVideoKeyframes(
    List<VideoFrameDraft> frames,
  ) async* {
    yield const VideoSelectionOperationUpdate(
      status: OperationStatus(
        operationId: 'video-operation',
        phase: OperationPhase.running,
        progress: 0.5,
        message: 'Selecting keyframes',
      ),
    );
    yield VideoSelectionOperationUpdate(
      status: const OperationStatus(
        operationId: 'video-operation',
        phase: OperationPhase.succeeded,
        progress: 1,
        message: 'Selected keyframes',
      ),
      result: result,
    );
  }
}

class _FailingVideoEngine extends UnavailableStitchEngineGateway {
  const _FailingVideoEngine();

  @override
  Stream<VideoSelectionOperationUpdate> selectVideoKeyframes(
    List<VideoFrameDraft> frames,
  ) async* {
    yield const VideoSelectionOperationUpdate(
      status: OperationStatus(
        phase: OperationPhase.failed,
        message: 'No scrolling sequence found.',
        failureCode: 'video_selection_failed',
      ),
    );
  }
}

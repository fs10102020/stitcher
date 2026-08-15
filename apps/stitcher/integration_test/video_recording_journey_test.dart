import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher/bridge/stitch_engine_gateway.dart';
import 'package:stitcher_desktop/stitcher_desktop.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeRustBridge);

  testWidgets(
    'real recordings stage, select scroll runs, and clean up through Rust',
    (tester) async {
      final ffmpeg = findDesktopMediaExecutable('ffmpeg');
      final ffprobe = findDesktopMediaExecutable('ffprobe');
      expect(
        ffmpeg,
        isNotNull,
        reason: 'FFmpeg must be installed for this journey',
      );
      expect(
        ffprobe,
        isNotNull,
        reason: 'FFprobe must be installed for this journey',
      );

      final manifest = _loadManifest();
      final platform = Platform.isWindows
          ? StitchPlatform.windows
          : StitchPlatform.linux;
      final root = await Directory.systemTemp.createTemp(
        'stitcher-video-rust-journey-',
      );
      final documents = Directory(p.join(root.path, 'documents'));
      final services = createDesktopPlatformServices(
        platform,
        documentsDirectory: () async => documents,
      );
      final engine = FrbStitchEngineGateway(services.projectStorageService!);
      try {
        for (final fixture in manifest['fixtures'] as List<dynamic>) {
          final contract = fixture as Map<String, dynamic>;
          final fixtureId = contract['id'] as String;
          final stagingRoot = Directory(p.join(root.path, fixtureId));
          final source = File(_fixturePath(contract['file'] as String));
          final importer = DesktopVideoImportService(
            platform: platform,
            ffmpegExecutable: ffmpeg,
            ffprobeExecutable: ffprobe,
            picker: () async => source.path,
            temporaryRoot: () async => stagingRoot,
          );
          final batch = await importer.pickVideo();
          expect(batch, isNotNull, reason: fixtureId);

          final updates = await engine.selectVideoKeyframes([
            for (final frame in batch!.frames)
              VideoFrameDraft(
                id: frame.asset.id,
                localPath: frame.asset.localPath,
                timestampMs: frame.timestampMs,
              ),
          ]).toList();
          final failures = updates.where(
            (update) => update.status.phase == OperationPhase.failed,
          );
          expect(failures, isEmpty, reason: '$fixtureId Rust selector failed');
          final result = updates
              .map((update) => update.result)
              .whereType<VideoKeyframeSelectionResult>()
              .single;
          final indexById = {
            for (final (index, frame) in batch.frames.indexed)
              frame.asset.id: index,
          };
          final selectedIndices = [
            for (final id in result.selectedFrameIds) indexById[id]!,
          ];
          final directions = result.segments
              .map((segment) => segment.direction)
              .toList();
          debugPrint(
            '$fixtureId selected=$selectedIndices segments=$directions '
            'boundaries=${result.boundaries.map((boundary) => boundary.kind.name).toList()}',
          );

          expect(
            result.inputFrameCount,
            batch.frames.length,
            reason: fixtureId,
          );
          expect(
            selectedIndices,
            contract['expectedSelectedFrameIndices'],
            reason: '$fixtureId selected keyframes must follow the manifest',
          );
          expect(
            [
              for (final segment in result.segments)
                {
                  'direction': segment.direction.name,
                  'frameIndices': [
                    for (final id in segment.frameIds) indexById[id]!,
                  ],
                },
            ],
            contract['expectedSegments'],
            reason: '$fixtureId segment boundaries must follow the manifest',
          );
          expect(
            result.segments.map((segment) => segment.direction),
            [VideoScrollDirection.forward, VideoScrollDirection.reverse],
            reason: '$fixtureId must preserve the direction change',
          );
          expect(
            [for (final boundary in result.boundaries) boundary.kind.name],
            contract['expectedBoundaryKinds'],
            reason:
                '$fixtureId pause and turn boundaries must follow the manifest',
          );

          final release = DesktopTemporaryAssetService(
            temporaryRoot: () async => stagingRoot,
          );
          await release.releaseTemporaryAssets([
            for (final frame in batch.frames) frame.asset.localPath,
          ]);
          expect(
            Directory(p.join(stagingRoot.path, 'video-import')).existsSync(),
            isFalse,
            reason: '$fixtureId staged frames must be cleaned after selection',
          );
        }
      } finally {
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

Map<String, dynamic> _loadManifest() =>
    jsonDecode(File(_fixturePath('manifest.json')).readAsStringSync())
        as Map<String, dynamic>;

String _fixturePath(String relativePath) {
  final candidates = [
    p.join(Directory.current.path, '../../fixtures/video', relativePath),
    p.join(Directory.current.path, 'fixtures/video', relativePath),
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return p.normalize(candidate);
  }
  throw StateError('Video fixture not found: $relativePath');
}

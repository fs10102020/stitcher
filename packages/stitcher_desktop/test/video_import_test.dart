import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/video_import.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

/// A fake running process that stages frame files on demand and only exits
/// when told to (mirroring a real long-running ffmpeg).
class _StagingProcess implements DesktopRunningProcess {
  _StagingProcess(
    this._outputDirectory,
    this.frameCount,
    this.frameBytes, {
    this.autoExit = true,
    this.frameDelay = Duration.zero,
  });

  final Directory _outputDirectory;
  final int frameCount;
  final int frameBytes;
  final bool autoExit;
  final Duration frameDelay;
  final Completer<int> _exit = Completer<int>();
  bool killed = false;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Future<String> get stderrText async => '';

  @override
  void kill() {
    killed = true;
    if (!_exit.isCompleted) _exit.complete(137);
  }

  /// Simulates extraction: writes [frameCount] frame files one by one.
  Future<void> stage() async {
    for (var index = 1; index <= frameCount; index++) {
      if (killed) break;
      if (frameDelay > Duration.zero) {
        await Future<void>.delayed(frameDelay);
      }
      if (killed) break;
      await File(
        p.join(
          _outputDirectory.path,
          'frame-${index.toString().padLeft(6, '0')}.png',
        ),
      ).writeAsBytes(List.filled(frameBytes, index));
    }
    if (autoExit && !_exit.isCompleted) _exit.complete(0);
  }
}

void main() {
  test(
    'reports an explicit error when no desktop video backend is available',
    () async {
      final service = DesktopVideoImportService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: null,
        ffprobeExecutable: null,
      );

      expect(service.isAvailable, isFalse);
      await expectLater(
        service.pickVideo(),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'desktop_video_backend_unavailable',
          ),
        ),
      );
    },
  );

  test('desktop video import extracts ordered temporary frame paths', () async {
    final root = await Directory.systemTemp.createTemp('stitcher-video-test-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final source = File(p.join(root.path, 'recording.mp4'));
    await source.writeAsBytes([0, 1, 2]);

    late _StagingProcess staging;
    final service = DesktopVideoImportService(
      platform: StitchPlatform.linux,
      ffmpegExecutable: 'fake-ffmpeg',
      ffprobeExecutable: 'fake-ffprobe',
      picker: () async => source.path,
      temporaryRoot: () async => Directory(p.join(root.path, 'temporary')),
      processRunner: (executable, arguments) async {
        if (executable == 'fake-ffprobe') {
          return ProcessResult(1, 0, '{"format":{"duration":"1.000"}}', '');
        }
        fail('extraction must use the process starter');
      },
      processStarter: (executable, arguments) async {
        expect(executable, 'fake-ffmpeg');
        staging = _StagingProcess(Directory(p.dirname(arguments.last)), 3, 16);
        unawaited(staging.stage());
        return staging;
      },
    );

    final batch = await service.pickVideo(maximumFrames: 10);

    expect(batch, isNotNull);
    expect(batch!.displayName, 'recording');
    expect(batch.durationMs, 1000);
    expect(batch.frames.map((frame) => frame.timestampMs), [0, 250, 500]);
    expect(
      batch.frames.every(
        (frame) =>
            frame.asset.isTemporary && frame.asset.mimeType == 'image/png',
      ),
      isTrue,
    );
  });

  test('desktop video import reports staging progress', () async {
    final root = await Directory.systemTemp.createTemp('stitcher-video-test-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final source = File(p.join(root.path, 'recording.mp4'));
    await source.writeAsBytes([0, 1, 2]);

    final progress = <VideoImportProgress>[];
    late _StagingProcess staging;
    final service = DesktopVideoImportService(
      platform: StitchPlatform.linux,
      ffmpegExecutable: 'fake-ffmpeg',
      ffprobeExecutable: 'fake-ffprobe',
      picker: () async => source.path,
      temporaryRoot: () async => Directory(p.join(root.path, 'temporary')),
      processRunner: (executable, arguments) async {
        return ProcessResult(1, 0, '{"format":{"duration":"1.000"}}', '');
      },
      processStarter: (executable, arguments) async {
        staging = _StagingProcess(Directory(p.dirname(arguments.last)), 3, 64);
        unawaited(staging.stage());
        return staging;
      },
    );

    await service.pickVideo(
      maximumFrames: 10,
      onProgress: (update) => progress.add(update),
    );

    expect(progress, isNotEmpty);
    expect(progress.last.extractedFrames, 3);
    // The extraction plan samples 1 second at 250 ms intervals.
    expect(progress.last.totalFrames, 5);
    expect(progress.last.stagedBytes, 3 * 64);
    expect(progress.every((update) => update.totalFrames == 5), isTrue);
    expect(
      progress.every(
        (update) =>
            update.extractedFrames >= 0 &&
            update.extractedFrames <= update.totalFrames &&
            update.stagedBytes >= 0 &&
            update.stagedBytes <= defaultVideoImportByteQuota,
      ),
      isTrue,
    );
    for (var index = 1; index < progress.length; index++) {
      expect(
        progress[index].extractedFrames,
        greaterThanOrEqualTo(progress[index - 1].extractedFrames),
      );
      expect(
        progress[index].stagedBytes,
        greaterThanOrEqualTo(progress[index - 1].stagedBytes),
      );
    }
  });

  test(
    'desktop video import rejects sub-2ms duration before launching ffmpeg',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'stitcher-video-dur1-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final source = File(p.join(root.path, 'tiny.mp4'));
      await source.writeAsBytes([0, 1, 2]);
      var started = false;

      final service = DesktopVideoImportService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: 'fake-ffmpeg',
        ffprobeExecutable: 'fake-ffprobe',
        picker: () async => source.path,
        temporaryRoot: () async => Directory(p.join(root.path, 'temporary')),
        processRunner: (_, __) async =>
            ProcessResult(1, 0, '{"format":{"duration":"0.001"}}', ''),
        processStarter: (_, __) async {
          started = true;
          throw StateError('must not launch ffmpeg for 1ms video');
        },
      );

      await expectLater(
        service.stageVideoFile(source.path),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'video_duration_invalid',
          ),
        ),
      );
      expect(started, isFalse);
    },
  );

  test(
    'desktop video import enforces probe timeout and cancellation during probe',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'stitcher-video-probe-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final source = File(p.join(root.path, 'slow.mp4'));
      await source.writeAsBytes([0, 1, 2]);

      final timeoutService = DesktopVideoImportService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: 'fake-ffmpeg',
        ffprobeExecutable: 'fake-ffprobe',
        probeTimeout: const Duration(milliseconds: 40),
        temporaryRoot: () async => Directory(p.join(root.path, 'temporary')),
        processRunner: (_, __) => Completer<ProcessResult>().future,
      );
      await expectLater(
        timeoutService.stageVideoFile(source.path),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'video_probe_timeout',
          ),
        ),
      );

      final token = VideoImportCancellationToken();
      final cancelService = DesktopVideoImportService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: 'fake-ffmpeg',
        ffprobeExecutable: 'fake-ffprobe',
        probeTimeout: const Duration(seconds: 5),
        temporaryRoot: () async => Directory(p.join(root.path, 'temporary')),
        processRunner: (_, __) => Completer<ProcessResult>().future,
      );
      final pending = cancelService.stageVideoFile(
        source.path,
        cancellationToken: token,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      token.cancel();
      await expectLater(
        pending,
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'video_import_cancelled',
          ),
        ),
      );
    },
  );

  test('desktop video import enforces the staging byte quota', () async {
    final root = await Directory.systemTemp.createTemp('stitcher-video-test-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final source = File(p.join(root.path, 'recording.mp4'));
    await source.writeAsBytes([0, 1, 2]);

    late _StagingProcess staging;
    final service = DesktopVideoImportService(
      platform: StitchPlatform.linux,
      ffmpegExecutable: 'fake-ffmpeg',
      ffprobeExecutable: 'fake-ffprobe',
      picker: () async => source.path,
      temporaryRoot: () async => Directory(p.join(root.path, 'temporary')),
      processRunner: (executable, arguments) async {
        return ProcessResult(1, 0, '{"format":{"duration":"1.000"}}', '');
      },
      processStarter: (executable, arguments) async {
        staging = _StagingProcess(
          Directory(p.dirname(arguments.last)),
          3,
          64,
          autoExit: false,
          frameDelay: Duration(milliseconds: 50),
        );
        unawaited(staging.stage());
        return staging;
      },
    );

    await expectLater(
      service.pickVideo(maximumFrames: 10, byteQuota: 100),
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          'video_staging_quota_exceeded',
        ),
      ),
    );
    expect(
      staging.killed,
      isTrue,
      reason: 'the extractor must be killed on quota',
    );
    final videoRoot = Directory(p.join(root.path, 'temporary', 'video-import'));
    expect(
      await videoRoot.exists() ? await videoRoot.list().isEmpty : true,
      isTrue,
      reason: 'partial staging must be deleted',
    );
  });

  test('desktop video import honours cooperative cancellation', () async {
    final root = await Directory.systemTemp.createTemp('stitcher-video-test-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final source = File(p.join(root.path, 'recording.mp4'));
    await source.writeAsBytes([0, 1, 2]);

    late _StagingProcess staging;
    final service = DesktopVideoImportService(
      platform: StitchPlatform.linux,
      ffmpegExecutable: 'fake-ffmpeg',
      ffprobeExecutable: 'fake-ffprobe',
      picker: () async => source.path,
      temporaryRoot: () async => Directory(p.join(root.path, 'temporary')),
      processRunner: (executable, arguments) async {
        return ProcessResult(1, 0, '{"format":{"duration":"1.000"}}', '');
      },
      processStarter: (executable, arguments) async {
        staging = _StagingProcess(
          Directory(p.dirname(arguments.last)),
          3,
          64,
          autoExit: false,
        );
        unawaited(staging.stage());
        return staging;
      },
    );

    final token = VideoImportCancellationToken();
    final extraction = service.pickVideo(
      maximumFrames: 10,
      cancellationToken: token,
    );
    // Give the monitor a poll cycle, then cancel.
    await Future<void>.delayed(const Duration(milliseconds: 400));
    token.cancel();

    await expectLater(
      extraction,
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          'video_import_cancelled',
        ),
      ),
    );
    expect(
      staging.killed,
      isTrue,
      reason: 'the extractor must be killed on cancel',
    );
  });

  test(
    'desktop video import removes partial output after decoder failure',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'stitcher-video-test-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final source = File(p.join(root.path, 'recording.mp4'));
      await source.writeAsBytes([0]);
      final temporary = Directory(p.join(root.path, 'temporary'));

      final service = DesktopVideoImportService(
        platform: StitchPlatform.windows,
        ffmpegExecutable: 'fake-ffmpeg',
        ffprobeExecutable: 'fake-ffprobe',
        picker: () async => source.path,
        temporaryRoot: () async => temporary,
        processRunner: (executable, arguments) async {
          if (executable == 'fake-ffprobe') {
            return ProcessResult(1, 0, '{"format":{"duration":"2.0"}}', '');
          }
          fail('extraction must use the process starter');
        },
        processStarter: (executable, arguments) async {
          final staging = _StagingProcess(
            Directory(p.dirname(arguments.last)),
            0,
            0,
          );
          await File(
            p.join(p.dirname(arguments.last), 'partial.png'),
          ).writeAsBytes([1]);
          staging.kill();
          return staging;
        },
      );

      await expectLater(
        service.pickVideo(),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'video_decode_failed',
          ),
        ),
      );
      final videoRoot = Directory(p.join(temporary.path, 'video-import'));
      expect(
        await videoRoot.exists() ? await videoRoot.list().isEmpty : true,
        isTrue,
      );
    },
  );

  test('hdr recordings pass through 16-bit color metadata', () async {
    final root = await Directory.systemTemp.createTemp('stitcher-video-test-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final source = File(p.join(root.path, 'hdr.mp4'));
    await source.writeAsBytes([0, 1, 2]);

    late _StagingProcess staging;
    late List<String> extractionArguments;
    final service = DesktopVideoImportService(
      platform: StitchPlatform.linux,
      ffmpegExecutable: 'fake-ffmpeg',
      ffprobeExecutable: 'fake-ffprobe',
      picker: () async => source.path,
      temporaryRoot: () async => Directory(p.join(root.path, 'temporary')),
      processRunner: (executable, arguments) async {
        return ProcessResult(
          1,
          0,
          '{"format":{"duration":"1.0"},"streams":[{"codec_type":"video",'
              '"color_transfer":"smpte2084"}]}',
          '',
        );
      },
      processStarter: (executable, arguments) async {
        extractionArguments = arguments;
        staging = _StagingProcess(Directory(p.dirname(arguments.last)), 2, 16);
        unawaited(staging.stage());
        return staging;
      },
    );

    final batch = await service.pickVideo(maximumFrames: 10);

    expect(batch, isNotNull);
    expect(
      extractionArguments.any((argument) => argument.contains('rgb48be')),
      isTrue,
    );
    expect(extractionArguments, contains('smpte2084'));
  });

  test(
    'stageVideoFile bypasses picker and extracts frames from a local recording',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'stitcher-video-stage-test-',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final source = File(p.join(root.path, 'live-capture.mp4'));
      await source.writeAsBytes([0, 1, 2]);
      var pickerCalled = false;

      late _StagingProcess staging;
      final service = DesktopVideoImportService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: 'fake-ffmpeg',
        ffprobeExecutable: 'fake-ffprobe',
        picker: () async {
          pickerCalled = true;
          return null;
        },
        temporaryRoot: () async => Directory(p.join(root.path, 'temporary')),
        processRunner: (_, __) async =>
            ProcessResult(1, 0, '{"format":{"duration":"0.500"}}', ''),
        processStarter: (_, arguments) async {
          staging = _StagingProcess(
            Directory(p.dirname(arguments.last)),
            2,
            16,
          );
          unawaited(staging.stage());
          return staging;
        },
      );

      final batch = await service.stageVideoFile(source.path, maximumFrames: 8);
      expect(pickerCalled, isFalse);
      expect(batch.displayName, 'live-capture');
      expect(batch.originalReference, p.normalize(p.absolute(source.path)));
      expect(batch.frames, hasLength(2));
      expect(batch.frames.every((frame) => frame.asset.isTemporary), isTrue);
    },
  );
}

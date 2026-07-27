import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/video_import.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test('desktop video import extracts ordered temporary frame paths', () async {
    final root = await Directory.systemTemp.createTemp('stitcher-video-test-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final source = File(p.join(root.path, 'recording.mp4'));
    await source.writeAsBytes([0, 1, 2]);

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
        final outputDirectory = Directory(p.dirname(arguments.last));
        for (var index = 1; index <= 3; index++) {
          await File(
            p.join(
              outputDirectory.path,
              'frame-${index.toString().padLeft(6, '0')}.png',
            ),
          ).writeAsBytes([index]);
        }
        return ProcessResult(2, 0, '', '');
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
          await File(
            p.join(p.dirname(arguments.last), 'partial.png'),
          ).writeAsBytes([1]);
          return ProcessResult(2, 1, '', 'decoder failed');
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
}

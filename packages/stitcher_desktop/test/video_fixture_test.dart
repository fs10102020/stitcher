import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/stitcher_desktop.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  final ffmpeg = findDesktopMediaExecutable('ffmpeg');
  final ffprobe = findDesktopMediaExecutable('ffprobe');
  final skipReason = ffmpeg == null || ffprobe == null
      ? 'real recording evidence requires ffmpeg and ffprobe'
      : null;

  test(
    'stages every committed SDR/PQ/HLG recording through the real desktop adapter',
    () async {
      final manifest = _loadManifest();
      final platform = Platform.isWindows
          ? StitchPlatform.windows
          : StitchPlatform.linux;

      for (final fixture in manifest['fixtures'] as List<dynamic>) {
        final contract = fixture as Map<String, dynamic>;
        final fixtureId = contract['id'] as String;
        final root = await Directory.systemTemp.createTemp(
          'stitcher-video-fixture-$fixtureId-',
        );
        try {
          final source = File(_fixturePath(contract['file'] as String));
          final service = DesktopVideoImportService(
            platform: platform,
            ffmpegExecutable: ffmpeg,
            ffprobeExecutable: ffprobe,
            picker: () async => source.path,
            temporaryRoot: () async => root,
          );

          final batch = await service.pickVideo(maximumFrames: 120);
          expect(batch, isNotNull, reason: fixtureId);
          expect(batch!.durationMs, contract['durationMs'], reason: fixtureId);
          expect(
            batch.frames.map((frame) => frame.timestampMs).toList(),
            contract['sampledTimestampsMs'],
            reason: '$fixtureId timestamps must follow the manifest',
          );
          expect(batch.frames, hasLength(17), reason: fixtureId);
          expect(
            batch.frames.every((frame) => frame.asset.isTemporary),
            isTrue,
            reason: '$fixtureId frames must be app-owned temporary assets',
          );
          expect(source.existsSync(), isTrue);

          final firstFrame = File(batch.frames.first.asset.localPath);
          expect(
            firstFrame.readAsBytesSync(),
            orderedEquals(
              File(
                _fixturePath(contract['probeFile'] as String),
              ).readAsBytesSync(),
            ),
            reason:
                '$fixtureId first staged frame must match the checked-in probe',
          );
          final png = _readPng(firstFrame);
          expect(png.width, contract['width'], reason: fixtureId);
          expect(png.height, contract['height'], reason: fixtureId);
          expect(png.bitDepth, contract['probeBitDepth'], reason: fixtureId);
          expect(png.cicp, contract['probeCicp'], reason: fixtureId);

          final release = DesktopTemporaryAssetService(
            temporaryRoot: () async => root,
          );
          expect(
            await release.releaseTemporaryAssets([
              for (final frame in batch.frames) frame.asset.localPath,
            ]),
            batch.frames.length,
            reason: '$fixtureId handoff cleanup must release every frame',
          );
          expect(
            Directory(p.join(root.path, 'video-import')).existsSync(),
            isFalse,
            reason: '$fixtureId cleanup must prune empty staging parents',
          );
          expect(source.existsSync(), isTrue);
        } finally {
          if (await root.exists()) await root.delete(recursive: true);
        }
      }
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'real recording quota failure kills staging and preserves the source',
    () async {
      final source = File(_fixturePath('sdr-scroll.mp4'));
      final root = await Directory.systemTemp.createTemp(
        'stitcher-video-fixture-quota-',
      );
      try {
        final service = DesktopVideoImportService(
          platform: Platform.isWindows
              ? StitchPlatform.windows
              : StitchPlatform.linux,
          ffmpegExecutable: ffmpeg,
          ffprobeExecutable: ffprobe,
          picker: () async => source.path,
          temporaryRoot: () async => root,
        );

        await expectLater(
          service.pickVideo(byteQuota: 1),
          throwsA(
            isA<PlatformServiceException>().having(
              (error) => error.code,
              'code',
              'video_staging_quota_exceeded',
            ),
          ),
        );
        expect(source.existsSync(), isTrue);
        expect(
          Directory(p.join(root.path, 'video-import')).existsSync(),
          isFalse,
        );
      } finally {
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'real recording cancellation removes staged frames and preserves source',
    () async {
      final source = File(_fixturePath('sdr-scroll.mp4'));
      final root = await Directory.systemTemp.createTemp(
        'stitcher-video-fixture-cancel-',
      );
      try {
        final token = VideoImportCancellationToken();
        final service = DesktopVideoImportService(
          platform: Platform.isWindows
              ? StitchPlatform.windows
              : StitchPlatform.linux,
          ffmpegExecutable: ffmpeg,
          ffprobeExecutable: ffprobe,
          picker: () async => source.path,
          temporaryRoot: () async => root,
        );

        await expectLater(
          service.pickVideo(
            cancellationToken: token,
            onProgress: (progress) {
              if (progress.extractedFrames > 0) token.cancel();
            },
          ),
          throwsA(
            isA<PlatformServiceException>().having(
              (error) => error.code,
              'code',
              'video_import_cancelled',
            ),
          ),
        );
        expect(source.existsSync(), isTrue);
        expect(
          Directory(p.join(root.path, 'video-import')).existsSync(),
          isFalse,
        );
      } finally {
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'real malformed recording reports probe failure without staging',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'stitcher-video-fixture-malformed-',
      );
      final source = File(p.join(root.path, 'not-a-recording.mp4'));
      await source.writeAsBytes(const [0, 1, 2, 3, 4, 5]);
      final stagingRoot = Directory(p.join(root.path, 'staging'));
      try {
        final service = DesktopVideoImportService(
          platform: Platform.isWindows
              ? StitchPlatform.windows
              : StitchPlatform.linux,
          ffmpegExecutable: ffmpeg,
          ffprobeExecutable: ffprobe,
          picker: () async => source.path,
          temporaryRoot: () async => stagingRoot,
        );

        await expectLater(
          service.pickVideo(),
          throwsA(
            isA<PlatformServiceException>().having(
              (error) => error.code,
              'code',
              'video_probe_failed',
            ),
          ),
        );
        expect(source.existsSync(), isTrue);
        expect(
          Directory(p.join(stagingRoot.path, 'video-import')).existsSync(),
          isFalse,
        );
      } finally {
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 2)),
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

class _PngHeader {
  final int width;
  final int height;
  final int bitDepth;
  final List<int>? cicp;

  const _PngHeader({
    required this.width,
    required this.height,
    required this.bitDepth,
    required this.cicp,
  });
}

_PngHeader _readPng(File file) {
  final bytes = file.readAsBytesSync();
  expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
  var offset = 8;
  var width = 0;
  var height = 0;
  var bitDepth = 0;
  List<int>? cicp;
  while (offset + 12 <= bytes.length) {
    final length = _u32(bytes, offset);
    final kind = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
    final start = offset + 8;
    final end = start + length;
    expect(end + 4 <= bytes.length, isTrue, reason: 'truncated PNG chunk');
    final payload = bytes.sublist(start, end);
    if (kind == 'IHDR') {
      width = _u32(payload, 0);
      height = _u32(payload, 4);
      bitDepth = payload[8];
    } else if (kind == 'cICP') {
      cicp = List<int>.from(payload);
    }
    offset = end + 4;
    if (kind == 'IEND') break;
  }
  return _PngHeader(
    width: width,
    height: height,
    bitDepth: bitDepth,
    cicp: cicp,
  );
}

int _u32(List<int> bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

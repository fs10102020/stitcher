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
          final expectedProbe = File(
            _fixturePath(contract['probeFile'] as String),
          );
          final png = _readPng(firstFrame);
          final probePng = _readPng(expectedProbe);
          expect(png.width, contract['width'], reason: fixtureId);
          expect(png.height, contract['height'], reason: fixtureId);
          expect(png.bitDepth, contract['probeBitDepth'], reason: fixtureId);
          expect(png.cicp, contract['probeCicp'], reason: fixtureId);
          expect(png.width, probePng.width, reason: fixtureId);
          expect(png.height, probePng.height, reason: fixtureId);
          expect(png.bitDepth, probePng.bitDepth, reason: fixtureId);
          expect(png.colorType, probePng.colorType, reason: fixtureId);
          // Compare decoded PNG samples rather than compressed container bytes
          // so zlib vs zlib-ng and FFmpeg swscale minor rounding differences
          // across host FFmpeg releases do not cause false failures while
          // still proving exact SDR pixels and close 16-bit HDR fidelity.
          final actualSamples = png.samples();
          final expectedSamples = probePng.samples();
          expect(actualSamples.length, expectedSamples.length, reason: fixtureId);
          if (png.bitDepth == 8) {
            expect(
              actualSamples,
              orderedEquals(expectedSamples),
              reason:
                  '$fixtureId first staged frame pixels must match the checked-in probe',
            );
          } else {
            var totalAbsDiff = 0;
            for (var i = 0; i < actualSamples.length; i++) {
              totalAbsDiff += (actualSamples[i] - expectedSamples[i]).abs();
            }
            final meanRelativeDiff =
                totalAbsDiff / (actualSamples.length * 65535.0);
            expect(
              meanRelativeDiff,
              lessThan(0.02),
              reason:
                  '$fixtureId 16-bit staged frame drifted too far from checked-in probe ($meanRelativeDiff)',
            );
          }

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
  final int colorType;
  final List<int>? cicp;
  final List<int> compressedIdat;

  const _PngHeader({
    required this.width,
    required this.height,
    required this.bitDepth,
    required this.colorType,
    required this.cicp,
    required this.compressedIdat,
  });

  List<int> samples() {
    final channels = switch (colorType) {
      0 => 1,
      2 => 3,
      4 => 2,
      6 => 4,
      _ => throw StateError('Unsupported PNG color type: $colorType'),
    };
    final bytesPerSample = bitDepth ~/ 8;
    final bpp = channels * bytesPerSample;
    final stride = width * bpp;
    final raw = zlib.decode(compressedIdat);
    final unfiltered = List<int>.filled(height * stride, 0);
    var src = 0;
    for (var y = 0; y < height; y++) {
      final filter = raw[src++];
      final rowStart = y * stride;
      for (var x = 0; x < stride; x++) {
        final byte = raw[src++];
        final a = x >= bpp ? unfiltered[rowStart + x - bpp] : 0;
        final b = y > 0 ? unfiltered[rowStart - stride + x] : 0;
        final c = (y > 0 && x >= bpp)
            ? unfiltered[rowStart - stride + x - bpp]
            : 0;
        final predictor = switch (filter) {
          0 => 0,
          1 => a,
          2 => b,
          3 => (a + b) >> 1,
          4 => _paeth(a, b, c),
          _ => throw StateError('Unsupported PNG filter: $filter'),
        };
        unfiltered[rowStart + x] = (byte + predictor) & 0xff;
      }
    }
    if (bitDepth == 8) return unfiltered;
    final values = List<int>.filled(unfiltered.length ~/ 2, 0);
    for (var i = 0; i < values.length; i++) {
      values[i] = (unfiltered[i * 2] << 8) | unfiltered[i * 2 + 1];
    }
    return values;
  }

  static int _paeth(int a, int b, int c) {
    final p = a + b - c;
    final pa = (p - a).abs();
    final pb = (p - b).abs();
    final pc = (p - c).abs();
    if (pa <= pb && pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
  }
}

_PngHeader _readPng(File file) {
  final bytes = file.readAsBytesSync();
  expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
  var offset = 8;
  var width = 0;
  var height = 0;
  var bitDepth = 0;
  var colorType = 0;
  List<int>? cicp;
  final idat = <int>[];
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
      colorType = payload[9];
    } else if (kind == 'cICP') {
      cicp = List<int>.from(payload);
    } else if (kind == 'IDAT') {
      idat.addAll(payload);
    }
    offset = end + 4;
    if (kind == 'IEND') break;
  }
  return _PngHeader(
    width: width,
    height: height,
    bitDepth: bitDepth,
    colorType: colorType,
    cicp: cicp,
    compressedIdat: idat,
  );
}

int _u32(List<int> bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

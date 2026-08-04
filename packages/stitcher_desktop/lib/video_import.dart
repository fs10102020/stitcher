import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

import 'clipboard_import.dart';

typedef DesktopVideoProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);
typedef DesktopVideoPicker = Future<String?> Function();

/// A running extraction process that can be monitored and killed.
abstract interface class DesktopRunningProcess {
  Future<int> get exitCode;
  Stream<String> get stderrLines;
  void kill();
}

/// A process starter so tests can drive staged extraction without real
/// binaries.
typedef DesktopVideoProcessStarter =
    Future<DesktopRunningProcess> Function(
  String executable,
  List<String> arguments,
);

Future<ProcessResult> runDesktopVideoProcess(
  String executable,
  List<String> arguments,
) => Process.run(executable, arguments);

Future<DesktopRunningProcess> startDesktopVideoProcess(
  String executable,
  List<String> arguments,
) async {
  final process = await Process.start(executable, arguments);
  return DesktopNativeRunningProcess(process);
}

class DesktopNativeRunningProcess implements DesktopRunningProcess {
  DesktopNativeRunningProcess(this._process);

  final Process _process;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  Stream<String> get stderrLines => _process.stderr
      .transform(utf8.decoder)
      .transform(const LineSplitter());

  @override
  void kill() {
    try {
      _process.kill(ProcessSignal.sigkill);
    } on ProcessException {
      // The process already exited.
    }
  }
}

Future<String?> pickDesktopVideoFile() async {
  final result = await FilePicker.platform.pickFiles(
    allowMultiple: false,
    type: FileType.video,
    withData: false,
  );
  if (result == null || result.files.isEmpty) return null;
  return result.files.first.path;
}

/// Resolves an optional media tool without invoking a shell. Packaged binaries
/// beside the executable take precedence over PATH; environment overrides are
/// useful for development and distribution recipes that keep FFmpeg separate.
String? findDesktopMediaExecutable(String name) {
  final overrideName = name == 'ffmpeg'
      ? 'STITCHER_FFMPEG'
      : 'STITCHER_FFPROBE';
  final override = Platform.environment[overrideName];
  if (override != null && File(override).existsSync()) return override;

  final executableName = Platform.isWindows ? '$name.exe' : name;
  final executableDirectory = File(Platform.resolvedExecutable).parent;
  final packagedCandidates = [
    p.join(executableDirectory.path, executableName),
    p.join(executableDirectory.path, 'resources', 'bin', executableName),
  ];
  for (final candidate in packagedCandidates) {
    if (File(candidate).existsSync()) return candidate;
  }

  final path = Platform.environment['PATH'];
  if (path == null || path.isEmpty) return null;
  for (final directory in path.split(Platform.isWindows ? ';' : ':')) {
    if (directory.isEmpty) continue;
    final candidate = p.join(directory, executableName);
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

/// A pure-Dart probe result for the video stream color transfer function.
enum DesktopVideoTransfer { sdr, pq, hlg }

class DesktopVideoProbe {
  final int durationMs;
  final DesktopVideoTransfer transfer;

  const DesktopVideoProbe({required this.durationMs, required this.transfer});
}

class DesktopVideoImportService implements VideoImportService {
  final StitchPlatform platform;
  final String ffmpegExecutable;
  final String ffprobeExecutable;
  final DesktopVideoPicker picker;
  final DesktopVideoProcessRunner processRunner;
  final DesktopVideoProcessStarter processStarter;
  final DesktopTemporaryDirectoryProvider temporaryRoot;

  const DesktopVideoImportService({
    required this.platform,
    required this.ffmpegExecutable,
    required this.ffprobeExecutable,
    this.picker = pickDesktopVideoFile,
    this.processRunner = runDesktopVideoProcess,
    this.processStarter = startDesktopVideoProcess,
    this.temporaryRoot = defaultDesktopTemporaryAssetRoot,
  });

  @override
  Future<VideoImportBatch?> pickVideo({
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async {
    if (maximumFrames < 2 || maximumFrames > 120) {
      throw const PlatformServiceException(
        code: 'invalid_video_frame_limit',
        message: 'Video frame limits must be between 2 and 120.',
      );
    }
    if (byteQuota <= 0) {
      throw const PlatformServiceException(
        code: 'invalid_video_byte_quota',
        message: 'Video staging byte quotas must be positive.',
      );
    }

    final selectedPath = await picker();
    if (selectedPath == null) return null;
    final source = File(p.normalize(p.absolute(selectedPath)));
    if (!await source.exists()) {
      throw const PlatformServiceException(
        code: 'video_source_missing',
        message: 'The selected screen recording is no longer available.',
      );
    }
    final sourceStat = await source.stat();

    Directory? outputDirectory;
    try {
      final probe = await _probe(source.path);
      if (probe.durationMs <= 0) {
        throw const PlatformServiceException(
          code: 'video_duration_invalid',
          message: 'The selected recording has no readable duration.',
        );
      }
      final targetFrameCount = ((probe.durationMs / 250).ceil() + 1).clamp(
        2,
        maximumFrames,
      );
      final framesPerSecond = (targetFrameCount - 1) * 1000 / probe.durationMs;
      final root = await temporaryRoot();
      outputDirectory = Directory(
        p.join(root.path, 'video-import', const Uuid().v4()),
      );
      await outputDirectory.create(recursive: true);
      final outputPattern = p.join(outputDirectory.path, 'frame-%06d.png');

      final colorArguments = switch (probe.transfer) {
        // Keep SDR extraction on the existing 8-bit sRGB path.
        DesktopVideoTransfer.sdr => <String>[
          '-vf',
          'fps=${framesPerSecond.toStringAsFixed(8)},format=rgb24',
        ],
        // HDR recordings must keep their transfer metadata so the PNG
        // encoder embeds a cICP chunk the Rust engine tone maps to sRGB.
        DesktopVideoTransfer.pq => <String>[
          '-vf',
          'fps=${framesPerSecond.toStringAsFixed(8)},format=rgb48be',
          '-color_primaries',
          'bt2020',
          '-color_trc',
          'smpte2084',
        ],
        DesktopVideoTransfer.hlg => <String>[
          '-vf',
          'fps=${framesPerSecond.toStringAsFixed(8)},format=rgb48be',
          '-color_primaries',
          'bt2020',
          '-color_trc',
          'arib-std-b67',
        ],
      };

      final extraction = await processStarter(ffmpegExecutable, [
        '-hide_banner',
        '-loglevel',
        'error',
        '-nostdin',
        '-i',
        source.path,
        '-an',
        '-sn',
        '-dn',
        ...colorArguments,
        '-frames:v',
        '$targetFrameCount',
        '-y',
        outputPattern,
      ]);
      final monitoring = _monitorStaging(
        outputDirectory,
        byteQuota,
        targetFrameCount,
        cancellationToken,
        onProgress,
        extraction,
      );
      // Wait for both at once so an early monitor error (quota, cancellation)
      // is observed through the awaited future and never reported as an
      // unlistened async error.
      final completed = await Future.wait<Object?>([
        extraction.exitCode,
        monitoring,
      ]);
      final exitCode = completed.first as int;
      if (exitCode != 0) {
        final stderr = await extraction.stderrLines.join('\n');
        throw PlatformServiceException(
          code: 'video_decode_failed',
          message: 'FFmpeg could not decode the selected recording.',
          cause: stderr.isEmpty ? null : stderr,
        );
      }

      final files = await outputDirectory
          .list()
          .where((entry) => entry is File && entry.path.endsWith('.png'))
          .cast<File>()
          .toList();
      files.sort((left, right) => left.path.compareTo(right.path));
      if (files.length < 2) {
        throw const PlatformServiceException(
          code: 'video_frames_insufficient',
          message: 'The recording did not contain enough readable frames.',
        );
      }
      final recordingStart = sourceStat.modified.toUtc().subtract(
        Duration(milliseconds: probe.durationMs),
      );
      final frames = <VideoFrameAsset>[];
      for (var index = 0; index < files.length; index++) {
        final file = files[index];
        final stat = await file.stat();
        final timestampMs = (index * 1000 / framesPerSecond)
            .round()
            .clamp(0, probe.durationMs - 1)
            .toInt();
        frames.add(
          VideoFrameAsset(
            timestampMs: timestampMs,
            asset: PlatformAsset(
              id: 'video-frame-${const Uuid().v4()}',
              displayName: 'Frame ${index + 1}',
              localPath: file.path,
              originalReference: source.path,
              capturedAtUtc: recordingStart.add(
                Duration(milliseconds: timestampMs),
              ),
              byteLength: stat.size,
              mimeType: 'image/png',
              sourcePlatform: platform,
              isTemporary: true,
            ),
          ),
        );
      }
      return VideoImportBatch(
        displayName: p.basenameWithoutExtension(source.path),
        originalReference: source.path,
        durationMs: probe.durationMs,
        frames: List.unmodifiable(frames),
      );
    } on PlatformServiceException {
      await _deletePartialOutput(outputDirectory);
      rethrow;
    } catch (error) {
      await _deletePartialOutput(outputDirectory);
      throw PlatformServiceException(
        code: 'video_import_failed',
        message: 'The selected screen recording could not be imported.',
        cause: error,
      );
    }
  }

  /// Polls the staging directory while the extractor runs: reports progress,
  /// enforces the byte quota, and honors cooperative cancellation by killing
  /// the extractor. A final check runs after the process exits so a fast
  /// extractor cannot slip past the quota.
  Future<void> _monitorStaging(
    Directory outputDirectory,
    int byteQuota,
    int totalFrames,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
    DesktopRunningProcess process,
  ) async {
    while (true) {
      if (cancellationToken?.isCancelled ?? false) {
        process.kill();
        throw const PlatformServiceException(
          code: 'video_import_cancelled',
          message: 'Video frame extraction was cancelled.',
        );
      }
      var stagedBytes = 0;
      var extractedFrames = 0;
      if (await outputDirectory.exists()) {
        await for (final entry in outputDirectory.list()) {
          if (entry is File) {
            stagedBytes += await entry.length();
            extractedFrames += 1;
          }
        }
      }
      if (stagedBytes > byteQuota) {
        process.kill();
        throw const PlatformServiceException(
          code: 'video_staging_quota_exceeded',
          message:
              'Decoded frames exceed the video staging quota; choose a shorter recording.',
        );
      }
      onProgress?.call(
        VideoImportProgress(
          extractedFrames: extractedFrames,
          totalFrames: totalFrames,
          stagedBytes: stagedBytes,
        ),
      );
      try {
        await process.exitCode.timeout(const Duration(milliseconds: 250));
        break;
      } on TimeoutException {
        // Still extracting; poll again.
      }
    }
    // Final accounting: the process exited, so nothing can stage more bytes.
    if (cancellationToken?.isCancelled ?? false) {
      process.kill();
      throw const PlatformServiceException(
        code: 'video_import_cancelled',
        message: 'Video frame extraction was cancelled.',
      );
    }
    var stagedBytes = 0;
    var extractedFrames = 0;
    if (await outputDirectory.exists()) {
      await for (final entry in outputDirectory.list()) {
        if (entry is File) {
          stagedBytes += await entry.length();
          extractedFrames += 1;
        }
      }
    }
    if (stagedBytes > byteQuota) {
      process.kill();
      throw const PlatformServiceException(
        code: 'video_staging_quota_exceeded',
        message:
            'Decoded frames exceed the video staging quota; choose a shorter recording.',
      );
    }
    onProgress?.call(
      VideoImportProgress(
        extractedFrames: extractedFrames,
        totalFrames: totalFrames,
        stagedBytes: stagedBytes,
      ),
    );
  }

  Future<DesktopVideoProbe> _probe(String path) async {
    final result = await processRunner(ffprobeExecutable, [
      '-v',
      'error',
      '-show_entries',
      'format=duration:stream=codec_type,color_transfer',
      '-of',
      'json',
      path,
    ]);
    if (result.exitCode != 0) {
      throw PlatformServiceException(
        code: 'video_probe_failed',
        message: 'FFprobe could not inspect the selected recording.',
        cause: result.stderr,
      );
    }
    final decoded = jsonDecode(result.stdout as String);
    final format = decoded is Map ? decoded['format'] : null;
    final durationText = format is Map ? format['duration'] as String? : null;
    final durationSeconds = double.tryParse(durationText ?? '');
    if (durationSeconds == null || !durationSeconds.isFinite) return const DesktopVideoProbe(durationMs: 0, transfer: DesktopVideoTransfer.sdr);
    final streams = decoded is Map ? decoded['streams'] : null;
    var transfer = DesktopVideoTransfer.sdr;
    if (streams is List) {
      for (final stream in streams) {
        if (stream is Map && stream['codec_type'] == 'video') {
          transfer = switch (stream['color_transfer']) {
            'smpte2084' => DesktopVideoTransfer.pq,
            'arib-std-b67' => DesktopVideoTransfer.hlg,
            _ => DesktopVideoTransfer.sdr,
          };
          break;
        }
      }
    }
    return DesktopVideoProbe(
      durationMs: (durationSeconds * 1000).round(),
      transfer: transfer,
    );
  }

  Future<void> _deletePartialOutput(Directory? directory) async {
    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

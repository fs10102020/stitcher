import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

import 'clipboard_import.dart';
import 'portal_file_dialogs.dart';

typedef DesktopVideoProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);
typedef DesktopVideoPicker = Future<String?> Function();

/// A running extraction process that can be monitored and killed.
abstract interface class DesktopRunningProcess {
  Future<int> get exitCode;
  Future<String> get stderrText;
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
  DesktopNativeRunningProcess(this._process)
    : _stderrText = _captureStderr(_process.stderr) {
    unawaited(_process.stdout.drain<void>());
  }

  final Process _process;
  final Future<String> _stderrText;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  Future<String> get stderrText => _stderrText;

  @override
  void kill() {
    try {
      _process.kill(ProcessSignal.sigkill);
    } on ProcessException {
      // The process already exited.
    }
  }
}

const _maxCapturedVideoStderrCharacters = 64 * 1024;

Future<String> _captureStderr(Stream<List<int>> stderr) async {
  final lines = <String>[];
  var capturedCharacters = 0;
  var truncated = false;
  await for (final line
      in stderr.transform(utf8.decoder).transform(const LineSplitter())) {
    if (capturedCharacters >= _maxCapturedVideoStderrCharacters) {
      truncated = true;
      continue;
    }
    final remaining = _maxCapturedVideoStderrCharacters - capturedCharacters;
    if (line.length <= remaining) {
      lines.add(line);
      capturedCharacters += line.length;
    } else {
      lines.add(line.substring(0, remaining));
      capturedCharacters = _maxCapturedVideoStderrCharacters;
      truncated = true;
    }
  }
  if (truncated) lines.add('[FFmpeg stderr truncated]');
  return lines.join('\n');
}

Future<String?> pickDesktopVideoFile({
  PortalFileDialogService? portalDialogs,
}) async {
  if (portalDialogs != null) {
    try {
      if (await portalDialogs.isAvailable) {
        final paths = await portalDialogs.open(
          title: 'Choose a screen recording',
          multiple: false,
          filters: const [
            (
              'Videos',
              [
                (0, '*.mp4'),
                (0, '*.mkv'),
                (0, '*.webm'),
                (0, '*.mov'),
                (0, '*.m4v'),
                (1, 'video/*'),
              ],
            ),
          ],
        );
        if (paths == null || paths.isEmpty) return null;
        return paths.first;
      }
    } catch (_) {
      // Portal failed; fall back to the classic file picker.
    }
  }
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
  final overrideName = switch (name) {
    'ffmpeg' => 'STITCHER_FFMPEG',
    'ffprobe' => 'STITCHER_FFPROBE',
    _ => 'STITCHER_${name.toUpperCase()}',
  };
  final override = Platform.environment[overrideName];
  if (override != null && _isRunnableDesktopExecutable(override)) {
    return override;
  }

  final executableName = Platform.isWindows ? '$name.exe' : name;
  final executableDirectory = File(Platform.resolvedExecutable).parent;
  final packagedCandidates = [
    p.join(executableDirectory.path, executableName),
    p.join(executableDirectory.path, 'resources', 'bin', executableName),
  ];
  for (final candidate in packagedCandidates) {
    if (_isRunnableDesktopExecutable(candidate)) return candidate;
  }

  final path = Platform.environment['PATH'];
  if (path == null || path.isEmpty) return null;
  for (final directory in path.split(Platform.isWindows ? ';' : ':')) {
    if (directory.isEmpty) continue;
    final candidate = p.join(directory, executableName);
    if (_isRunnableDesktopExecutable(candidate)) return candidate;
  }
  return null;
}

bool _isRunnableDesktopExecutable(String path) {
  final file = File(path);
  if (!file.existsSync()) return false;
  if (Platform.isWindows) return true;
  try {
    return (file.statSync().mode & 0x49) != 0;
  } on FileSystemException {
    return false;
  }
}

/// A pure-Dart probe result for the video stream color transfer function.
enum DesktopVideoTransfer { sdr, pq, hlg }

class DesktopVideoProbe {
  final int durationMs;
  final DesktopVideoTransfer transfer;

  const DesktopVideoProbe({required this.durationMs, required this.transfer});
}

class DesktopVideoImportService implements LocalVideoStagingService {
  final StitchPlatform platform;
  final String? ffmpegExecutable;
  final String? ffprobeExecutable;
  final PortalFileDialogService? portalDialogs;
  final DesktopVideoPicker? _pickerOverride;
  final DesktopVideoProcessRunner processRunner;
  final DesktopVideoProcessStarter processStarter;
  final DesktopTemporaryDirectoryProvider temporaryRoot;
  final Duration probeTimeout;

  const DesktopVideoImportService({
    required this.platform,
    required this.ffmpegExecutable,
    required this.ffprobeExecutable,
    this.portalDialogs,
    DesktopVideoPicker? picker,
    this.processRunner = runDesktopVideoProcess,
    this.processStarter = startDesktopVideoProcess,
    this.temporaryRoot = defaultDesktopTemporaryAssetRoot,
    this.probeTimeout = const Duration(seconds: 30),
  }) : _pickerOverride = picker;

  Future<String?> _pickVideo() {
    final override = _pickerOverride;
    if (override != null) return override();
    return pickDesktopVideoFile(portalDialogs: portalDialogs);
  }

  bool get isAvailable =>
      ffmpegExecutable?.trim().isNotEmpty == true &&
      ffprobeExecutable?.trim().isNotEmpty == true;

  void _validateStagingRequest({
    required int maximumFrames,
    required int byteQuota,
  }) {
    if (maximumFrames < 2) {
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
    if (!isAvailable) {
      throw const PlatformServiceException(
        code: 'desktop_video_backend_unavailable',
        message:
            'Desktop video import requires FFmpeg and FFprobe. Install both tools or configure STITCHER_FFMPEG and STITCHER_FFPROBE.',
      );
    }
  }

  @override
  Future<VideoImportBatch?> pickVideo({
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async {
    _validateStagingRequest(maximumFrames: maximumFrames, byteQuota: byteQuota);
    final selectedPath = await _pickVideo();
    if (selectedPath == null) return null;
    return stageVideoFile(
      selectedPath,
      maximumFrames: maximumFrames,
      byteQuota: byteQuota,
      cancellationToken: cancellationToken,
      onProgress: onProgress,
    );
  }

  @override
  Future<VideoImportBatch> stageVideoFile(
    String localPath, {
    int maximumFrames = 120,
    int byteQuota = defaultVideoImportByteQuota,
    VideoImportCancellationToken? cancellationToken,
    void Function(VideoImportProgress progress)? onProgress,
  }) async {
    _validateStagingRequest(maximumFrames: maximumFrames, byteQuota: byteQuota);
    final effectiveMaximum = maximumFrames.clamp(2, 120).toInt();
    if (cancellationToken?.isCancelled ?? false) {
      throw const PlatformServiceException(
        code: 'video_import_cancelled',
        message: 'Video frame extraction was cancelled.',
      );
    }
    final trimmed = localPath.trim();
    if (trimmed.isEmpty) {
      throw const PlatformServiceException(
        code: 'video_source_missing',
        message: 'The selected screen recording is no longer available.',
      );
    }
    final source = File(p.normalize(p.absolute(trimmed)));
    if (!await source.exists()) {
      throw const PlatformServiceException(
        code: 'video_source_missing',
        message: 'The selected screen recording is no longer available.',
      );
    }
    final sourceStat = await source.stat();

    Directory? outputDirectory;
    DesktopRunningProcess? extraction;
    try {
      final probe = await _probe(
        source.path,
        cancellationToken: cancellationToken,
      );
      if (probe.durationMs < 2) {
        throw const PlatformServiceException(
          code: 'video_duration_invalid',
          message: 'The selected recording has no readable duration.',
        );
      }
      if (cancellationToken?.isCancelled ?? false) {
        throw const PlatformServiceException(
          code: 'video_import_cancelled',
          message: 'Video frame extraction was cancelled.',
        );
      }
      final maxDistinctFrames = probe.durationMs < effectiveMaximum
          ? probe.durationMs
          : effectiveMaximum;
      final targetFrameCount = ((probe.durationMs / 250).ceil() + 1)
          .clamp(2, maxDistinctFrames)
          .toInt();
      final framesPerSecond = (targetFrameCount - 1) * 1000 / probe.durationMs;
      final progress = VideoImportProgressReporter(
        totalFrameLimit: targetFrameCount,
        byteQuota: byteQuota,
        onProgress: onProgress,
      );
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
          'fps=${framesPerSecond.toStringAsFixed(8)},tpad=stop_mode=clone:stop_duration=1,format=rgb24',
        ],
        // HDR recordings must keep their transfer metadata so the PNG
        // encoder embeds a cICP chunk the Rust engine tone maps to sRGB.
        DesktopVideoTransfer.pq => <String>[
          '-vf',
          'fps=${framesPerSecond.toStringAsFixed(8)},tpad=stop_mode=clone:stop_duration=1,format=rgb48be',
          '-color_primaries',
          'bt2020',
          '-color_trc',
          'smpte2084',
        ],
        DesktopVideoTransfer.hlg => <String>[
          '-vf',
          'fps=${framesPerSecond.toStringAsFixed(8)},tpad=stop_mode=clone:stop_duration=1,format=rgb48be',
          '-color_primaries',
          'bt2020',
          '-color_trc',
          'arib-std-b67',
        ],
      };

      try {
        extraction = await processStarter(ffmpegExecutable!, [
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
      } on ProcessException catch (error) {
        throw PlatformServiceException(
          code: 'desktop_video_backend_unavailable',
          message:
              'Desktop video import requires FFmpeg and FFprobe. Install both tools or configure STITCHER_FFMPEG and STITCHER_FFPROBE.',
          cause: error,
        );
      }
      final runningExtraction = extraction;
      final monitoring = _monitorStaging(
        outputDirectory,
        byteQuota,
        targetFrameCount,
        cancellationToken,
        progress,
        runningExtraction,
      );
      // Wait for both at once so an early monitor error (quota, cancellation)
      // is observed through the awaited future and never reported as an
      // unlistened async error.
      final completed = await Future.wait<Object?>([
        runningExtraction.exitCode,
        monitoring,
      ]);
      if (cancellationToken?.isCancelled ?? false) {
        throw const PlatformServiceException(
          code: 'video_import_cancelled',
          message: 'Video frame extraction was cancelled.',
        );
      }
      final exitCode = completed.first as int;
      if (exitCode != 0) {
        final stderr = await runningExtraction.stderrText;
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
      var previousTimestamp = -1;
      for (var index = 0; index < files.length; index++) {
        final file = files[index];
        final stat = await file.stat();
        final remainingAfter = files.length - 1 - index;
        final maxAllowed = probe.durationMs - 1 - remainingAfter;
        final computed = (index * 1000 / framesPerSecond).round();
        final minAllowed = previousTimestamp + 1;
        final timestampMs = maxAllowed <= minAllowed
            ? minAllowed.clamp(0, probe.durationMs - 1).toInt()
            : computed.clamp(minAllowed, maxAllowed).toInt();
        previousTimestamp = timestampMs;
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
      if (cancellationToken?.isCancelled ?? false) {
        throw const PlatformServiceException(
          code: 'video_import_cancelled',
          message: 'Video frame extraction was cancelled.',
        );
      }
      return VideoImportBatch(
        displayName: p.basenameWithoutExtension(source.path),
        originalReference: source.path,
        durationMs: probe.durationMs,
        frames: List.unmodifiable(frames),
      );
    } on PlatformServiceException {
      final process = extraction;
      if (process != null) await _abortProcess(process);
      await _deletePartialOutput(outputDirectory);
      rethrow;
    } catch (error) {
      final process = extraction;
      if (process != null) await _abortProcess(process);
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
    VideoImportProgressReporter progress,
    DesktopRunningProcess process,
  ) async {
    while (true) {
      if (cancellationToken?.isCancelled ?? false) {
        await _abortProcess(process);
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
            if (entry.path.toLowerCase().endsWith('.png')) {
              extractedFrames += 1;
            }
          }
        }
      }
      if (stagedBytes > byteQuota) {
        await _abortProcess(process);
        throw const PlatformServiceException(
          code: 'video_staging_quota_exceeded',
          message:
              'Decoded frames exceed the video staging quota; choose a shorter recording.',
        );
      }
      progress.report(
        extractedFrames: extractedFrames,
        totalFrames: totalFrames,
        stagedBytes: stagedBytes,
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
      await _abortProcess(process);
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
          if (entry.path.toLowerCase().endsWith('.png')) {
            extractedFrames += 1;
          }
        }
      }
    }
    if (stagedBytes > byteQuota) {
      await _abortProcess(process);
      throw const PlatformServiceException(
        code: 'video_staging_quota_exceeded',
        message:
            'Decoded frames exceed the video staging quota; choose a shorter recording.',
      );
    }
    progress.report(
      extractedFrames: extractedFrames,
      totalFrames: totalFrames,
      stagedBytes: stagedBytes,
    );
  }

  Future<DesktopVideoProbe> _probe(
    String path, {
    VideoImportCancellationToken? cancellationToken,
  }) async {
    if (cancellationToken?.isCancelled ?? false) {
      throw const PlatformServiceException(
        code: 'video_import_cancelled',
        message: 'Video frame extraction was cancelled.',
      );
    }
    final ProcessResult result;
    try {
      final probeFuture = processRunner(ffprobeExecutable!, [
        '-v',
        'error',
        '-show_entries',
        'format=duration:stream=codec_type,color_transfer',
        '-of',
        'json',
        path,
      ]);
      if (cancellationToken == null) {
        result = await probeFuture.timeout(
          probeTimeout,
          onTimeout: () => throw const PlatformServiceException(
            code: 'video_probe_timeout',
            message: 'FFprobe timed out while inspecting the recording.',
          ),
        );
      } else {
        final deadline = Stopwatch()..start();
        var done = false;
        ProcessResult? completed;
        Object? probeError;
        StackTrace? probeStack;
        unawaited(
          probeFuture.then(
            (value) {
              completed = value;
              done = true;
            },
            onError: (Object error, StackTrace stackTrace) {
              probeError = error;
              probeStack = stackTrace;
              done = true;
            },
          ),
        );
        while (!done) {
          if (cancellationToken.isCancelled) {
            throw const PlatformServiceException(
              code: 'video_import_cancelled',
              message: 'Video frame extraction was cancelled.',
            );
          }
          if (deadline.elapsed >= probeTimeout) {
            throw const PlatformServiceException(
              code: 'video_probe_timeout',
              message: 'FFprobe timed out while inspecting the recording.',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        if (probeError != null) {
          Error.throwWithStackTrace(probeError!, probeStack!);
        }
        result = completed!;
      }
    } on PlatformServiceException {
      rethrow;
    } on ProcessException catch (error) {
      throw PlatformServiceException(
        code: 'desktop_video_backend_unavailable',
        message:
            'Desktop video import requires FFmpeg and FFprobe. Install both tools or configure STITCHER_FFMPEG and STITCHER_FFPROBE.',
        cause: error,
      );
    }
    if (result.exitCode != 0) {
      throw PlatformServiceException(
        code: 'video_probe_failed',
        message: 'FFprobe could not inspect the selected recording.',
        cause: result.stderr,
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(result.stdout as String);
    } on FormatException catch (error) {
      throw PlatformServiceException(
        code: 'video_probe_failed',
        message: 'FFprobe returned unreadable recording metadata.',
        cause: error,
      );
    }
    final format = decoded is Map ? decoded['format'] : null;
    final durationText = format is Map ? format['duration'] as String? : null;
    final durationSeconds = double.tryParse(durationText ?? '');
    if (durationSeconds == null || !durationSeconds.isFinite)
      return const DesktopVideoProbe(
        durationMs: 0,
        transfer: DesktopVideoTransfer.sdr,
      );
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
    if (directory == null) return;
    try {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
        final parent = Directory(p.dirname(directory.path));
        if (await parent.exists() && await parent.list().isEmpty) {
          await parent.delete();
        }
      }
    } catch (_) {
      // Staging cleanup is best effort and must not mask the import error.
    }
  }
}

Future<void> _abortProcess(DesktopRunningProcess process) async {
  try {
    process.kill();
  } catch (_) {
    // The process may have exited between the quota/cancellation check.
  }
  try {
    await process.exitCode.timeout(const Duration(seconds: 2));
  } catch (_) {
    // A failed or stuck exit-code read must not prevent staging cleanup.
  }
}

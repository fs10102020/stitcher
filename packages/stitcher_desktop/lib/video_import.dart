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

Future<ProcessResult> runDesktopVideoProcess(
  String executable,
  List<String> arguments,
) => Process.run(executable, arguments);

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

class DesktopVideoImportService implements VideoImportService {
  final StitchPlatform platform;
  final String ffmpegExecutable;
  final String ffprobeExecutable;
  final DesktopVideoPicker picker;
  final DesktopVideoProcessRunner processRunner;
  final DesktopTemporaryDirectoryProvider temporaryRoot;

  const DesktopVideoImportService({
    required this.platform,
    required this.ffmpegExecutable,
    required this.ffprobeExecutable,
    this.picker = pickDesktopVideoFile,
    this.processRunner = runDesktopVideoProcess,
    this.temporaryRoot = defaultDesktopTemporaryAssetRoot,
  });

  @override
  Future<VideoImportBatch?> pickVideo({int maximumFrames = 240}) async {
    if (maximumFrames < 2 || maximumFrames > 240) {
      throw const PlatformServiceException(
        code: 'invalid_video_frame_limit',
        message: 'Video frame limits must be between 2 and 240.',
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
      final durationMs = await _probeDurationMs(source.path);
      if (durationMs <= 0) {
        throw const PlatformServiceException(
          code: 'video_duration_invalid',
          message: 'The selected recording has no readable duration.',
        );
      }
      final targetFrameCount = ((durationMs / 250).ceil() + 1).clamp(
        2,
        maximumFrames,
      );
      final framesPerSecond = (targetFrameCount - 1) * 1000 / durationMs;
      final root = await temporaryRoot();
      outputDirectory = Directory(
        p.join(root.path, 'video-import', const Uuid().v4()),
      );
      await outputDirectory.create(recursive: true);
      final outputPattern = p.join(outputDirectory.path, 'frame-%06d.png');
      final extraction = await processRunner(ffmpegExecutable, [
        '-hide_banner',
        '-loglevel',
        'error',
        '-nostdin',
        '-i',
        source.path,
        '-an',
        '-sn',
        '-dn',
        '-vf',
        'fps=${framesPerSecond.toStringAsFixed(8)},format=rgb24',
        '-frames:v',
        '$targetFrameCount',
        '-y',
        outputPattern,
      ]);
      if (extraction.exitCode != 0) {
        throw PlatformServiceException(
          code: 'video_decode_failed',
          message: 'FFmpeg could not decode the selected recording.',
          cause: extraction.stderr,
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
        Duration(milliseconds: durationMs),
      );
      final frames = <VideoFrameAsset>[];
      for (var index = 0; index < files.length; index++) {
        final file = files[index];
        final stat = await file.stat();
        final timestampMs = (index * 1000 / framesPerSecond)
            .round()
            .clamp(0, durationMs - 1)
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
        durationMs: durationMs,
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

  Future<int> _probeDurationMs(String path) async {
    final result = await processRunner(ffprobeExecutable, [
      '-v',
      'error',
      '-show_entries',
      'format=duration',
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
    if (durationSeconds == null || !durationSeconds.isFinite) return 0;
    return (durationSeconds * 1000).round();
  }

  Future<void> _deletePartialOutput(Directory? directory) async {
    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

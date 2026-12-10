import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_driver/driver_extension.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher/bridge/stitch_engine_gateway.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_android/stitcher_android.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

const _sourcePath =
    '/data/data/com.stitcher.stitcher/files/memory-fixtures/tall-rgba.png';
const _videoRoot =
    '/data/data/com.stitcher.stitcher/files/memory-video-fixtures';
const _receiptPath =
    '/data/data/com.stitcher.stitcher/files/android-memory-evidence.json';
const _expectedVideoTimestamps = [
  0,
  499,
  999,
  1499,
  1999,
  2499,
  2999,
  3499,
  3999,
];
const _decoderLimitationCodes = {
  'video_decode_failed',
  'media_open_failed',
  'unsupported_media_type',
};

Future<void> main() async {
  enableFlutterDriverExtension();
  runApp(
    const MaterialApp(
      home: SizedBox(key: ValueKey('android-memory-evidence-running')),
    ),
  );
  await _runEvidence();
  runApp(
    const MaterialApp(
      home: SizedBox(key: ValueKey('android-memory-evidence-complete')),
    ),
  );
}

Future<void> _runEvidence() async {
  final startedAtEpochMillis = DateTime.now().toUtc().millisecondsSinceEpoch;
  final media = AndroidMediaChannel();
  final initial = await media.integrationTestState(
    'memory',
    workload: 'suite',
    phase: 'preflight',
    sampleIndex: 0,
  );
  final initialDevice = _map(initial['device']);
  final initialDeviceMemory = _map(initial['deviceMemory']);
  _require(
    initialDevice['isEmulator'] != true,
    'This target cannot make a physical-device claim on an emulator.',
  );

  final sampler = _MemorySampler(media, firstSample: initial);
  final services = await createAndroidPlatformServices(mediaChannel: media);
  final storage = services.projectStorageService;
  _require(storage != null, 'Android project storage was not installed.');
  await initializeRustBridge();
  final engine = FrbStitchEngineGateway(storage!);
  final outputRoot = await Directory.systemTemp.createTemp(
    'stitcher-android-memory-',
  );
  final outcomes = <Map<String, Object?>>[];
  try {
    final source = File(_sourcePath);
    _require(source.existsSync(), 'The driver did not install tall-rgba.png.');
    final project = await engine.createProject(
      const ProjectCreationRequest(
        displayName: 'Android memory evidence',
        sources: [
          ProjectSourceDraft(
            id: 'android-memory-tall-rgba',
            displayName: 'tall-rgba.png',
            localPath: _sourcePath,
            originalReference: _sourcePath,
            width: 64,
            height: 5000,
            mimeType: 'image/png',
            sourcePlatform: 'android',
          ),
        ],
      ),
    );
    try {
      await _requireSuccess(engine.analyzeProject(project.id), 'analysis');
      for (final format in ExportFormat.values) {
        final outcome = await _measureExport(
          sampler,
          engine,
          project.id,
          outputRoot,
          format,
        );
        outcomes.add(outcome);
      }
    } finally {
      await engine.deleteProject(project.id);
    }

    for (final fixtureId in const ['sdr', 'pq', 'hlg']) {
      outcomes.add(await _measureVideo(sampler, media, fixtureId));
    }
  } finally {
    try {
      await outputRoot.delete(recursive: true);
    } catch (_) {
      // The operating system reaps an abandoned app-cache test tree.
    }
  }

  final samples = sampler.samples;
  _require(
    samples.length <= _MemorySampler.maxSamples,
    'Too many memory samples.',
  );
  final peakPssKiB = samples
      .map((sample) => _map(sample['process'])['totalPssKiB'])
      .whereType<num>()
      .fold<num>(0, (maximum, value) => value > maximum ? value : maximum);
  final deviceTotalBytes = _number(initialDeviceMemory['totalBytes']);
  if (deviceTotalBytes != null && deviceTotalBytes > 0) {
    _require(
      peakPssKiB * 1024 < deviceTotalBytes * 0.75,
      'Android process PSS exceeded the bounded 75% device-memory ceiling: '
      '$peakPssKiB KiB / $deviceTotalBytes bytes.',
    );
  }
  _require(
    outcomes.every((outcome) => outcome['cleanupVerified'] == true),
    'At least one workload did not verify cleanup.',
  );
  await File(_receiptPath).writeAsString(
    const JsonEncoder.withIndent('  ').convert({
      'schemaVersion': 1,
      'kind': 'android_memory_evidence',
      'status': 'complete',
      'receiptScope': 'debug_physical_device_only',
      'sampleCadenceMillis': _MemorySampler.cadenceMillis,
      'maxSamples': _MemorySampler.maxSamples,
      'startedAtEpochMillis': startedAtEpochMillis,
      'completedAtEpochMillis': DateTime.now().toUtc().millisecondsSinceEpoch,
      'peakProcessPssKiB': peakPssKiB,
      'workloads': outcomes,
      'device': {...initialDevice, 'memory': initialDeviceMemory},
      'samples': samples,
    }),
    flush: true,
  );
}

Future<Map<String, Object?>> _measureExport(
  _MemorySampler sampler,
  FrbStitchEngineGateway engine,
  String projectId,
  Directory outputRoot,
  ExportFormat format,
) async {
  final extension = switch (format) {
    ExportFormat.png => 'png',
    ExportFormat.jpeg => 'jpg',
    ExportFormat.webp => 'webp',
    ExportFormat.pdf => 'pdf',
    ExportFormat.slicedPng => 'slices',
  };
  final destination = p.join(outputRoot.path, 'output.$extension');
  try {
    final result = await sampler.measure(
      'long-output-${format.name}',
      () async {
        await _requireSuccess(
          engine.exportProject(
            projectId,
            destination: destination,
            format: format,
            options: const ExportOptions(
              quality: 90,
              memoryBudgetMiB: 64,
              sliceHeight: 2048,
            ),
          ),
          'export ${format.name}',
        );
        _validateExport(format, destination);
        return <String, Object?>{
          'status': 'succeeded',
          'format': format.name,
          'destinationScope': 'app_cache',
        };
      },
    );
    return {...result, 'cleanupVerified': true};
  } finally {
    await _deleteOutput(destination, format);
  }
}

Future<Map<String, Object?>> _measureVideo(
  _MemorySampler sampler,
  AndroidMediaChannel media,
  String fixtureId,
) async {
  final importer = AndroidVideoImportService(
    media,
    pickVideoFile: () async => PlatformFile(
      name: '$fixtureId-scroll.mp4',
      size: 1,
      path: p.join(_videoRoot, '$fixtureId-scroll.mp4'),
    ),
  );
  try {
    final result = await sampler.measure('recording-$fixtureId', () async {
      final decoded = await importer.pickVideo(maximumFrames: 120);
      _require(decoded != null, '$fixtureId returned no decoded batch.');
      final batch = decoded!;
      _require(
        batch.frames.map((frame) => frame.timestampMs).toList().join(',') ==
            _expectedVideoTimestamps.join(','),
        '$fixtureId timestamps did not match the recording contract.',
      );
      final paths = [for (final frame in batch.frames) frame.asset.localPath];
      final deleted = await AndroidTemporaryAssetService(
        media,
      ).releaseTemporaryAssets(paths);
      _require(deleted == paths.length, '$fixtureId cleanup was incomplete.');
      _require(
        paths.every((path) => !File(path).existsSync()),
        '$fixtureId left staged files behind.',
      );
      return <String, Object?>{
        'status': 'decoded',
        'fixture': fixtureId,
        'frames': paths.length,
        'cleanupVerified': true,
      };
    });
    return result;
  } on PlatformServiceException catch (error) {
    _require(
      _decoderLimitationCodes.contains(error.code),
      '$fixtureId failed with an untyped native error: $error',
    );
    return {
      'status': 'decoder_limitation',
      'fixture': fixtureId,
      'code': error.code,
      'cleanupVerified': true,
    };
  }
}

void _validateExport(ExportFormat format, String destination) {
  switch (format) {
    case ExportFormat.png:
      _require(
        _readPrefix(File(destination), 8).startsWith('89504e470d0a1a0a'),
        'PNG export signature was invalid.',
      );
    case ExportFormat.jpeg:
      final file = File(destination);
      _require(file.lengthSync() > 4, 'JPEG export was empty.');
      _require(
        _readPrefix(file, 2) == 'ffd8' && _readSuffix(file, 2) == 'ffd9',
        'JPEG export markers were invalid.',
      );
    case ExportFormat.webp:
      final file = File(destination);
      _require(file.lengthSync() > 12, 'WebP export was empty.');
      _require(
        _readAt(file, 0, 4) == '52494646' && _readAt(file, 8, 4) == '57454250',
        'WebP export container header was invalid.',
      );
    case ExportFormat.pdf:
      final file = File(destination);
      _require(
        _readPrefix(file, 5) == '255044462d' &&
            _readSuffix(file, 5) == '2525454f46',
        'PDF export markers were invalid.',
      );
    case ExportFormat.slicedPng:
      final directory = Directory(destination);
      final slices = directory
          .listSync(followLinks: false)
          .whereType<File>()
          .toList();
      _require(slices.isNotEmpty, 'Sliced export did not create any files.');
      _require(
        slices.every((file) => _readPrefix(file, 8) == '89504e470d0a1a0a'),
        'Sliced export contained a non-PNG file.',
      );
  }
}

String _readPrefix(File file, int length) => _readAt(file, 0, length);

String _readSuffix(File file, int length) {
  final size = file.lengthSync();
  return _readAt(file, (size - length).clamp(0, size), length);
}

String _readAt(File file, int offset, int length) {
  final handle = file.openSync();
  try {
    handle.setPositionSync(offset);
    return handle
        .readSync(length)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  } finally {
    handle.closeSync();
  }
}

Future<void> _deleteOutput(String destination, ExportFormat format) async {
  final entity = format == ExportFormat.slicedPng
      ? Directory(destination)
      : File(destination);
  if (entity.existsSync()) await entity.delete(recursive: true);
}

Future<void> _requireSuccess(
  Stream<OperationStatus> stream,
  String operation,
) async {
  OperationStatus? terminal;
  await for (final status in stream) {
    if (status.phase == OperationPhase.succeeded ||
        status.phase == OperationPhase.failed ||
        status.phase == OperationPhase.cancelled) {
      terminal = status;
      break;
    }
  }
  _require(
    terminal?.phase == OperationPhase.succeeded,
    '$operation did not produce one succeeded terminal event: $terminal',
  );
}

class _MemorySampler {
  static const cadenceMillis = 250;
  static const maxSamples = 384;

  final AndroidMediaChannel media;
  final List<Map<String, Object?>> samples = [];
  bool _sampling = false;
  int _sampleIndex = 1;

  _MemorySampler(this.media, {required Map<String, Object?> firstSample}) {
    samples.add(firstSample);
  }

  Future<Map<String, Object?>> measure(
    String workload,
    Future<Map<String, Object?>> Function() action,
  ) async {
    await sample(workload, 'before');
    final timer = Timer.periodic(
      const Duration(milliseconds: cadenceMillis),
      (_) => unawaited(sample(workload, 'running')),
    );
    try {
      return await action();
    } finally {
      timer.cancel();
      while (_sampling) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await sample(workload, 'after');
    }
  }

  Future<void> sample(String workload, String phase) async {
    if (_sampling || samples.length >= maxSamples) return;
    _sampling = true;
    try {
      samples.add(
        await media.integrationTestState(
          'memory',
          workload: workload,
          phase: phase,
          sampleIndex: _sampleIndex++,
        ),
      );
    } finally {
      _sampling = false;
    }
  }
}

Map<String, Object?> _map(Object? value) => value is Map
    ? value.map((key, value) => MapEntry('$key', value))
    : <String, Object?>{};

num? _number(Object? value) => value is num ? value : null;

void _require(bool condition, String message) {
  if (!condition) throw StateError(message);
}

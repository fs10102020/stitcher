import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_driver/driver_extension.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_android/stitcher_android.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

const _fixtureRoot = '/data/data/com.stitcher.stitcher/files/video-fixtures';
const _evidencePath =
    '/data/data/com.stitcher.stitcher/files/video-evidence.log';
const _fixtureIds = ['sdr', 'pq', 'hlg'];
const _expectedTimestamps = [0, 499, 999, 1499, 1999, 2499, 2999, 3499, 3999];

Future<void> main() async {
  enableFlutterDriverExtension();
  runApp(
    const MaterialApp(
      home: SizedBox(key: ValueKey('android-video-recording-running')),
    ),
  );
  await _runEvidence();
}

Future<void> _runEvidence() async {
  final media = AndroidMediaChannel();
  final temporaryAssets = AndroidTemporaryAssetService(media);
  final evidenceFile = File(_evidencePath);
  await evidenceFile.writeAsString('');
  await _waitForFixtures();

  for (final fixtureId in _fixtureIds) {
    final sourcePath = p.join(_fixtureRoot, '$fixtureId-scroll.mp4');
    final importer = AndroidVideoImportService(
      media,
      pickVideoFile: () async => PlatformFile(
        name: '$fixtureId-scroll.mp4',
        size: 1,
        path: sourcePath,
      ),
    );

    VideoImportBatch? batch;
    try {
      batch = await importer.pickVideo(maximumFrames: 120);
    } on PlatformServiceException catch (error) {
      if (fixtureId == 'sdr') rethrow;
      _require(
        const {
          'video_decode_failed',
          'media_open_failed',
          'unsupported_media_type',
        }.contains(error.code),
        '$fixtureId may be unavailable on the pinned system decoder, '
        'but arbitrary native failures are not accepted: $error',
      );
      await _appendEvidence(
        evidenceFile,
        'fixture=$fixtureId status=decoder_limitation code=${error.code}\n',
      );
      continue;
    }

    final extracted = batch;
    _require(extracted != null, '$fixtureId returned no decoded batch.');
    final actualBatch = extracted!;
    _require(
      actualBatch.durationMs == 4000,
      '$fixtureId duration was ${actualBatch.durationMs}, expected 4000.',
    );
    _require(
      _sameInts(
        actualBatch.frames.map((frame) => frame.timestampMs).toList(),
        _expectedTimestamps,
      ),
      '$fixtureId Android sampling contract was '
      '${actualBatch.frames.map((frame) => frame.timestampMs).toList()}.',
    );
    _require(
      actualBatch.frames.length == _expectedTimestamps.length,
      '$fixtureId returned ${actualBatch.frames.length} frames.',
    );
    _require(
      !actualBatch.originalReference.startsWith('content://'),
      '$fixtureId leaked a provider URI as its managed directory.',
    );
    _require(
      actualBatch.frames.every((frame) => frame.asset.isTemporary),
      '$fixtureId frames must be temporary native assets.',
    );

    for (final frame in actualBatch.frames) {
      final file = File(frame.asset.localPath);
      _require(
        file.existsSync(),
        'Missing staged frame ${frame.asset.localPath}.',
      );
      final png = file.readAsBytesSync();
      _require(
        _sameInts(png.take(8).toList(), const [
          137,
          80,
          78,
          71,
          13,
          10,
          26,
          10,
        ]),
        '$fixtureId must normalize frames to PNG.',
      );
      _require(
        png.length > 24 && png[24] == 8,
        '$fixtureId Android PNG bit depth was '
        '${png.length > 24 ? png[24] : 'missing'}.',
      );
    }

    if (fixtureId != 'sdr') {
      await _appendEvidence(
        evidenceFile,
        'fixture=$fixtureId status=decoded output=8-bit-png '
        'source-cicp=not-preserved\n',
      );
    }

    final paths = [
      for (final frame in actualBatch.frames) frame.asset.localPath,
    ];
    final deleted = await temporaryAssets.releaseTemporaryAssets(paths);
    _require(
      deleted == paths.length,
      '$fixtureId native cleanup deleted $deleted/${paths.length} frames.',
    );
    _require(
      paths.every((path) => !File(path).existsSync()),
      '$fixtureId native cleanup must remove every frame.',
    );
    await _appendEvidence(
      evidenceFile,
      'fixture=$fixtureId status=decoded frames=${paths.length} cleanup=$deleted\n',
    );
  }

  runApp(
    const MaterialApp(
      home: SizedBox(key: ValueKey('android-video-recording-complete')),
    ),
  );
}

Future<void> _appendEvidence(File file, String line) async {
  await file.writeAsString(line, mode: FileMode.append, flush: true);
}

void _require(bool condition, String message) {
  if (!condition) throw StateError(message);
}

bool _sameInts(Iterable<int> actual, Iterable<int> expected) {
  final actualList = actual.toList();
  final expectedList = expected.toList();
  if (actualList.length != expectedList.length) return false;
  for (var index = 0; index < actualList.length; index++) {
    if (actualList[index] != expectedList[index]) return false;
  }
  return true;
}

Future<void> _waitForFixtures() async {
  // The driver copies all three files into the app's private files directory
  // immediately after connecting. Give that transfer a bounded head start;
  // the production decoder reports a concrete invalid reference if it failed.
  await Future<void>.delayed(const Duration(seconds: 10));
}

import 'dart:io';

import 'package:flutter_driver/flutter_driver.dart';
import 'package:path/path.dart' as p;

const _deviceId = 'emulator-5554';
const _packageName = 'com.stitcher.stitcher';
const _pushRoot = '/data/local/tmp/stitcher-video-fixtures';
const _fixtureIds = ['sdr', 'pq', 'hlg'];

Future<void> main() async {
  final root = _repositoryRoot();
  final adb = Platform.environment['ANDROID_HOME'] == null
      ? 'adb'
      : p.join(Platform.environment['ANDROID_HOME']!, 'platform-tools', 'adb');
  await _run(adb, ['-s', _deviceId, 'shell', 'mkdir', '-p', _pushRoot]);

  final driver = await FlutterDriver.connect();
  try {
    for (final fixtureId in _fixtureIds) {
      await _run(adb, [
        '-s',
        _deviceId,
        'push',
        p.join(root, 'fixtures', 'video', '$fixtureId-scroll.mp4'),
        '$_pushRoot/$fixtureId-scroll.mp4',
      ]);
    }
    await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'run-as',
      _packageName,
      'mkdir',
      '-p',
      'files/video-fixtures',
    ]);
    for (final fixtureId in _fixtureIds) {
      await _run(adb, [
        '-s',
        _deviceId,
        'shell',
        'run-as',
        _packageName,
        'cp',
        '$_pushRoot/$fixtureId-scroll.mp4',
        'files/video-fixtures/$fixtureId-scroll.mp4',
      ]);
    }
    await driver.waitFor(
      find.byValueKey('android-video-recording-complete'),
      timeout: const Duration(minutes: 5),
    );
    final evidence = await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'run-as',
      _packageName,
      'cat',
      'files/video-evidence.log',
    ]);
    stderr.writeln('ANDROID_VIDEO_EVIDENCE:\n${evidence.stdout}');
  } finally {
    await driver.close();
    await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'run-as',
      _packageName,
      'rm',
      '-rf',
      'files/video-fixtures',
    ]).catchError((_) => ProcessResult(0, 0, '', ''));
    await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'run-as',
      _packageName,
      'rm',
      '-f',
      'files/video-evidence.log',
    ]).catchError((_) => ProcessResult(0, 0, '', ''));
    await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'rm',
      '-rf',
      _pushRoot,
    ]).catchError((_) => ProcessResult(0, 0, '', ''));
  }
}

String _repositoryRoot() {
  var directory = Directory.current;
  while (!File(p.join(directory.path, 'Cargo.toml')).existsSync()) {
    if (directory.parent.path == directory.path) {
      throw StateError('Could not locate the repository root.');
    }
    directory = directory.parent;
  }
  return directory.path;
}

Future<ProcessResult> _run(String executable, List<String> arguments) async {
  final result = await Process.run(executable, arguments);
  if (result.exitCode != 0) {
    throw ProcessException(
      executable,
      arguments,
      '${result.stdout}\n${result.stderr}',
      result.exitCode,
    );
  }
  return result;
}

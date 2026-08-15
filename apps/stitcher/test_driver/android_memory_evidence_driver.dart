import 'dart:io';

import 'package:flutter_driver/flutter_driver.dart';
import 'package:path/path.dart' as p;

const _defaultDeviceId = 'emulator-5554';
const _packageName = 'com.stitcher.stitcher';
const _pushRoot = '/data/local/tmp/stitcher-android-memory';
const _fixtureNames = [
  'tall-rgba.png',
  'sdr-scroll.mp4',
  'pq-scroll.mp4',
  'hlg-scroll.mp4',
];

Future<void> main() async {
  final root = _repositoryRoot();
  final deviceId =
      Platform.environment['STITCHER_ANDROID_DEVICE_ID'] ??
      Platform.environment['ANDROID_SERIAL'] ??
      _defaultDeviceId;
  final adb =
      Platform.environment['STITCHER_ANDROID_ADB'] ??
      p.join(root, '.tooling', 'android-sdk', 'platform-tools', 'adb');
  await _run(adb, ['-s', deviceId, 'shell', 'mkdir', '-p', _pushRoot]);

  final driver = await FlutterDriver.connect();
  try {
    for (final name in _fixtureNames) {
      final source = name == 'tall-rgba.png'
          ? p.join(root, 'fixtures', 'export-formats', name)
          : p.join(root, 'fixtures', 'video', name);
      await _run(adb, ['-s', deviceId, 'push', source, '$_pushRoot/$name']);
    }
    await _run(adb, [
      '-s',
      deviceId,
      'shell',
      'run-as',
      _packageName,
      'mkdir',
      '-p',
      'files/memory-fixtures',
    ]);
    await _run(adb, [
      '-s',
      deviceId,
      'shell',
      'run-as',
      _packageName,
      'mkdir',
      '-p',
      'files/memory-video-fixtures',
    ]);
    await _run(adb, [
      '-s',
      deviceId,
      'shell',
      'run-as',
      _packageName,
      'cp',
      '$_pushRoot/tall-rgba.png',
      'files/memory-fixtures/tall-rgba.png',
    ]);
    for (final name in _fixtureNames.skip(1)) {
      await _run(adb, [
        '-s',
        deviceId,
        'shell',
        'run-as',
        _packageName,
        'cp',
        '$_pushRoot/$name',
        'files/memory-video-fixtures/$name',
      ]);
    }
    await driver.waitFor(
      find.byValueKey('android-memory-evidence-complete'),
      timeout: const Duration(minutes: 10),
    );
    final receipt = await _run(adb, [
      '-s',
      deviceId,
      'shell',
      'run-as',
      _packageName,
      'cat',
      'files/android-memory-evidence.json',
    ]);
    stderr.writeln('ANDROID_MEMORY_EVIDENCE_BYTES=${receipt.stdout.length}');
  } finally {
    await driver.close();
    await _run(adb, [
      '-s',
      deviceId,
      'shell',
      'run-as',
      _packageName,
      'rm',
      '-rf',
      'files/memory-fixtures',
    ]).catchError((_) => ProcessResult(0, 0, '', ''));
    await _run(adb, [
      '-s',
      deviceId,
      'shell',
      'run-as',
      _packageName,
      'rm',
      '-rf',
      'files/memory-video-fixtures',
    ]).catchError((_) => ProcessResult(0, 0, '', ''));
    await _run(adb, [
      '-s',
      deviceId,
      'shell',
      'run-as',
      _packageName,
      'rm',
      '-f',
      'files/android-memory-evidence.json',
    ]).catchError((_) => ProcessResult(0, 0, '', ''));
    await _run(adb, [
      '-s',
      deviceId,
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

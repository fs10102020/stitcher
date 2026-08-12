import 'dart:async';
import 'dart:io';

import 'package:flutter_driver/flutter_driver.dart';
import 'package:path/path.dart' as p;

const _deviceId = 'emulator-5554';
const _packageName = 'com.stitcher.stitcher';

Future<void> main() async {
  final adb = Platform.environment['ANDROID_HOME'] == null
      ? 'adb'
      : p.join(Platform.environment['ANDROID_HOME']!, 'platform-tools', 'adb');
  final driver = await FlutterDriver.connect();
  try {
    for (final permission in const [
      'android.permission.READ_MEDIA_IMAGES',
      'android.permission.READ_MEDIA_VISUAL_USER_SELECTED',
    ]) {
      await _run(adb, [
        '-s',
        _deviceId,
        'shell',
        'pm',
        'revoke',
        _packageName,
        permission,
      ]);
      await _run(adb, [
        '-s',
        _deviceId,
        'shell',
        'pm',
        'clear-permission-flags',
        _packageName,
        permission,
        'user-set',
      ]);
    }

    final onboarding = find.byValueKey('onboarding-skip');
    try {
      await driver.waitFor(onboarding, timeout: const Duration(seconds: 5));
      await driver.tap(onboarding);
    } on DriverError {
      // A retained emulator may already have completed onboarding.
    }
    await driver.waitFor(find.byType('NavigationBar'));
    await driver.tap(find.text('Recent'));

    await _until(
      () async => (await _run(adb, [
        '-s',
        _deviceId,
        'shell',
        'dumpsys',
        'window',
      ])).stdout.toString().contains('permission.ui.GrantPermissionsActivity'),
      'Android photo permission dialog did not appear',
    );
    final uiDump = await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'uiautomator',
      'dump',
      '/sdcard/stitcher-permission.xml',
    ]);
    final permissionXml = (await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'cat',
      '/sdcard/stitcher-permission.xml',
    ])).stdout.toString();
    final deny = RegExp(
      r'text="(?:Don.t allow|Deny)"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"',
      caseSensitive: false,
    ).firstMatch(permissionXml);
    if (deny == null) {
      throw StateError(
        'The permission dialog had no deny control: $uiDump\n$permissionXml',
      );
    }
    final x = (int.parse(deny.group(1)!) + int.parse(deny.group(3)!)) ~/ 2;
    final y = (int.parse(deny.group(2)!) + int.parse(deny.group(4)!)) ~/ 2;
    await _run(adb, ['-s', _deviceId, 'shell', 'input', 'tap', '$x', '$y']);

    await driver.waitFor(
      find.byValueKey('discovery-error'),
      timeout: const Duration(seconds: 30),
    );
    await driver.waitFor(
      find.text('Photo access is required to discover recent screenshots.'),
    );
  } finally {
    await driver.close();
    await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'pm',
      'grant',
      _packageName,
      'android.permission.READ_MEDIA_IMAGES',
    ]);
  }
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

Future<void> _until(Future<bool> Function() condition, String failure) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (DateTime.now().isBefore(deadline)) {
    if (await condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  throw TimeoutException(failure);
}

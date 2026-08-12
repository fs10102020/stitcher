import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_driver/flutter_driver.dart';
import 'package:path/path.dart' as p;

const _deviceId = 'emulator-5554';
const _packageName = 'com.stitcher.stitcher';
const _activity = '$_packageName/.MainActivity';
const _seedNames = [
  'Screenshot_stitcher_e2e_01.png',
  'Screenshot_stitcher_e2e_02.png',
  'Screenshot_stitcher_e2e_03.png',
];

Future<void> main() async {
  final adb = Platform.environment['ANDROID_HOME'] == null
      ? 'adb'
      : p.join(Platform.environment['ANDROID_HOME']!, 'platform-tools', 'adb');
  _step('connect');
  final driver = await FlutterDriver.connect();
  try {
    await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'pm',
      'grant',
      _packageName,
      'android.permission.READ_MEDIA_IMAGES',
    ]);
    await _seedMediaStore(adb);
    _step('media seeded');
    await _runProductJourney(driver, adb);
  } finally {
    await driver.close();
    await _run(adb, [
      '-s',
      _deviceId,
      'uninstall',
      'com.stitcher.e2esender',
    ]).catchError((_) => ProcessResult(0, 0, '', ''));
  }
}

Future<void> _runProductJourney(FlutterDriver driver, String adb) async {
  _step('onboarding');
  final onboarding = find.byValueKey('onboarding-skip');
  try {
    await driver.waitFor(onboarding, timeout: const Duration(seconds: 5));
    await driver.tap(onboarding);
  } on DriverError {
    // A retained emulator may already have completed onboarding.
  }
  await driver.waitFor(find.byType('NavigationBar'));

  _step('contract');
  final contract = await _request(driver, 'contract');
  _expect(
    contract['contractVersion'] == 2,
    'native contract v2 was not negotiated: $contract',
  );
  _expect(contract['sdkInt'] == 34, 'journey must run on API 34: $contract');
  _expect(
    contract['photoAccess'] == 'full',
    'seeded MediaStore access must be full: $contract',
  );

  _step('discovery');
  await driver.tap(find.text('Recent'));
  await driver.waitFor(
    find.byValueKey('discovery-create-selected'),
    timeout: const Duration(minutes: 2),
  );
  await driver.tap(find.byValueKey('discovery-create-selected'));
  await driver.waitFor(find.byValueKey('manual-import-create-project'));
  await driver.tap(find.byValueKey('manual-import-create-project'));
  await driver.waitFor(
    find.byValueKey('composer-toolbar-export'),
    timeout: const Duration(minutes: 3),
  );

  _step('managed project analyzed');
  final projectEvidence = await _request(driver, 'contract');
  final project = projectEvidence['app'] as Map<String, dynamic>;
  _expect(
    project['currentProjectSourceCount'] == 3,
    'managed project must contain all seeded sources: $project',
  );
  _expect(
    project['projectJsonExists'] == true,
    'Rust project.json must be durable: $project',
  );
  _expect(
    (project['managedSourceCount'] as num?)?.toInt() == 3,
    'all Android inputs must be managed copies: $project',
  );

  _step('export');
  await driver.tap(find.byValueKey('composer-toolbar-export'));
  await driver.scrollUntilVisible(
    find.byValueKey('export-scroll'),
    find.byValueKey('export-button'),
    dyScroll: -500,
    timeout: const Duration(seconds: 30),
  );
  await driver.tap(find.byValueKey('export-button'));
  await driver.waitFor(
    find.byValueKey('export-completed'),
    timeout: const Duration(minutes: 2),
  );
  final exportEvidence = await _request(
    driver,
    'mediaStore',
    uri:
        (await _request(driver, 'contract'))['app']['lastExportPath'] as String,
  );
  final export = {
    ...exportEvidence,
    'scheme': Uri.parse(exportEvidence['uri'] as String).scheme,
  };
  _expect(
    export['scheme'] == 'content',
    'export must return a MediaStore URI: $export',
  );
  _expect(
    export['exists'] == true && export['isPending'] == 0,
    'published export must be durable and no longer pending: $export',
  );
  _expect(
    (export['byteLength'] as num?)?.toInt() != null &&
        (export['byteLength'] as num).toInt() > 8,
    'published export must contain bytes: $export',
  );

  await driver.tap(find.pageBack());
  await driver.waitForAbsent(find.byValueKey('export-scroll'));
  await driver.tap(find.pageBack());
  await driver.waitForAbsent(find.byValueKey('composer-toolbar-export'));
  await driver.tap(find.text('Projects'));
  await driver.waitFor(
    find.byValueKey('project-browser-project:${project['currentProjectId']}'),
  );
  await driver.tap(
    find.byValueKey('project-browser-project:${project['currentProjectId']}'),
  );
  await driver.waitFor(
    find.byValueKey('composer-toolbar-export'),
    timeout: const Duration(minutes: 2),
  );
  _step('reopened');
  final reopened =
      (await _request(driver, 'contract'))['app'] as Map<String, dynamic>;
  _expect(
    reopened['currentProjectId'] == project['currentProjectId'],
    'reopen must load the same managed project',
  );

  _step('ACTION_SEND');
  final uris = await _seededUris(adb);
  await _sendIntent(adb, action: 'android.intent.action.SEND', uris: [uris[0]]);
  await driver.waitFor(
    find.byValueKey('manual-import-create-project'),
    timeout: const Duration(seconds: 30),
  );
  final singlePending = await _request(driver, 'sharedQueue');
  _expect(
    singlePending['count'] == 1,
    'ACTION_SEND must queue exactly one image: $singlePending',
  );
  await _createSharedProject(driver);
  final singleAcknowledged = await _request(driver, 'sharedQueue');
  _expect(
    singleAcknowledged['count'] == 0,
    'ACTION_SEND must be acknowledged after durable project analysis: '
    '$singleAcknowledged',
  );

  _step('ACTION_SEND_MULTIPLE');
  await _sendMultipleIntent(adb, [uris[1], uris[2], uris[1]]);
  await driver.waitFor(
    find.byValueKey('manual-import-create-project'),
    timeout: const Duration(seconds: 30),
  );
  final pending = await _request(driver, 'sharedQueue');
  _expect(
    pending['count'] == 2,
    'ACTION_SEND_MULTIPLE must suppress the duplicate URI and queue exactly '
    'two unique images: $pending',
  );
  await _createSharedProject(driver);
  final acknowledged = await _request(driver, 'sharedQueue');
  _step('journey complete');
  _expect(
    acknowledged['count'] == 0,
    'shared queue must be acknowledged only after durable project analysis: '
    '$acknowledged',
  );
}

Future<void> _createSharedProject(FlutterDriver driver) async {
  final createButton = find.byValueKey('manual-import-create-project');
  await driver.waitFor(createButton, timeout: const Duration(seconds: 30));
  final center = await driver.getCenter(
    createButton,
    timeout: const Duration(seconds: 30),
  );
  final pixelRatio = await driver.requestData('devicePixelRatio');
  final scale = double.parse(pixelRatio);
  _step('tap shared create at ${center.dx},${center.dy} x $scale');
  final androidHome = Platform.environment['ANDROID_HOME'];
  final adb = androidHome == null
      ? 'adb'
      : p.join(androidHome, 'platform-tools', 'adb');
  await _run(adb, [
    '-s',
    _deviceId,
    'shell',
    'input',
    'tap',
    '${(center.dx * scale).round()}',
    '${(center.dy * scale).round()}',
  ]);
  await driver.waitFor(
    find.byValueKey('composer-toolbar-export'),
    timeout: const Duration(minutes: 3),
  );
  _step('shared project created');
}

Future<Map<String, dynamic>> _request(
  FlutterDriver driver,
  String command, {
  String? uri,
}) async {
  final response = await driver.serviceClient.callServiceExtension(
    'ext.stitcher.androidEvidence',
    isolateId: driver.appIsolate.id,
    args: {'operation': command, if (uri != null) 'uri': uri},
  );
  final responseJson = response.json;
  final rawResult = responseJson?['result'];
  final decoded = rawResult is String ? jsonDecode(rawResult) : rawResult;
  final result = decoded is Map
      ? decoded.map((key, value) => MapEntry('$key', value))
      : responseJson?.map((key, value) => MapEntry(key, value));
  if (result == null) {
    throw StateError('$command returned a non-object response: $decoded');
  }
  if (result['error'] != null) {
    throw StateError('$command failed: ${result['error']}');
  }
  return result;
}

Future<void> _seedMediaStore(String adb) async {
  final root = _repositoryRoot();
  await _run(adb, [
    '-s',
    _deviceId,
    'shell',
    'mkdir',
    '-p',
    '/sdcard/Pictures/Screenshots',
  ]);
  for (var index = 0; index < _seedNames.length; index++) {
    final source = p.join(
      root,
      'fixtures',
      'ordinary-scrolls',
      'light',
      '${'${index + 1}'.padLeft(2, '0')}.png',
    );
    final destination = '/sdcard/Pictures/Screenshots/${_seedNames[index]}';
    await _run(adb, ['-s', _deviceId, 'push', source, destination]);
    await _run(adb, [
      '-s',
      _deviceId,
      'shell',
      'am',
      'broadcast',
      '-a',
      'android.intent.action.MEDIA_SCANNER_SCAN_FILE',
      '-d',
      'file://$destination',
    ]);
  }
  await _until(
    () async => (await _seededUris(adb)).length == _seedNames.length,
    'MediaStore did not index all seeded screenshots',
  );
}

Future<List<String>> _seededUris(String adb) async {
  final result = await _run(adb, [
    '-s',
    _deviceId,
    'shell',
    'content',
    'query',
    '--uri',
    'content://media/external/images/media',
    '--projection',
    '_id:_display_name',
  ]);
  final byName = <String, String>{};
  for (final line in const LineSplitter().convert(result.stdout as String)) {
    final id = RegExp(r'_id=(\d+)').firstMatch(line)?.group(1);
    final name = RegExp(r'_display_name=([^,]+)').firstMatch(line)?.group(1);
    if (id != null && name != null) {
      byName[name] = 'content://media/external/images/media/$id';
    }
  }
  return [
    for (final name in _seedNames)
      if (byName[name] case final String uri) uri,
  ];
}

Future<void> _sendIntent(
  String adb, {
  required String action,
  required List<String> uris,
}) async {
  final args = <String>[
    '-s',
    _deviceId,
    'shell',
    'am',
    'start',
    '-W',
    '-a',
    action,
    '-t',
    'image/png',
    '--grant-read-uri-permission',
  ];
  if (uris.length != 1) {
    throw ArgumentError.value(uris, 'uris', 'ACTION_SEND requires one URI');
  }
  args.addAll(['--eu', 'android.intent.extra.STREAM', uris.single, _activity]);
  await _run(adb, args);
}

Future<void> _sendMultipleIntent(String adb, List<String> uris) async {
  final root = _repositoryRoot();
  final androidHome = Platform.environment['ANDROID_HOME'];
  final javaHome = Platform.environment['JAVA_HOME'];
  if (androidHome == null || javaHome == null) {
    throw StateError('ANDROID_HOME and JAVA_HOME are required');
  }
  final senderApk = p.join(
    Directory.systemTemp.path,
    'stitcher-android-e2e-intent-sender.apk',
  );
  await _run('python3', [
    p.join(root, 'packaging', 'build_android_e2e_intent_sender.py'),
    '--android-sdk',
    androidHome,
    '--java-home',
    javaHome,
    '--output',
    senderApk,
  ]);
  await _run(adb, ['-s', _deviceId, 'install', '-r', senderApk]);
  await _run(adb, [
    '-s',
    _deviceId,
    'shell',
    'pm',
    'grant',
    'com.stitcher.e2esender',
    'android.permission.READ_MEDIA_IMAGES',
  ]);
  await _run(adb, [
    '-s',
    _deviceId,
    'shell',
    'am',
    'start',
    '-W',
    '-n',
    'com.stitcher.e2esender/.ShareIntentSender',
    '--esal',
    'uris',
    uris.join(','),
  ]);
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

Future<void> _until(Future<bool> Function() condition, String failure) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(deadline)) {
    if (await condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  throw StateError(failure);
}

void _step(String message) => stderr.writeln('ANDROID_JOURNEY_STEP: $message');

void _expect(bool condition, String message) {
  if (!condition) throw StateError(message);
}

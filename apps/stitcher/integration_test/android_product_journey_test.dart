import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_driver/driver_extension.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher/main.dart' as app;
import 'package:stitcher/application/providers.dart';
import 'package:stitcher/features/export/export_screen.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:stitcher_android/stitcher_android.dart';

const _fullJourney = bool.fromEnvironment('STITCHER_ANDROID_FULL_JOURNEY');

final _evidenceReady = Completer<void>();
final _media = AndroidMediaChannel();
late PlatformServiceBundle _services;

Future<void> main() async {
  assert(
    _fullJourney,
    'Run this target only with '
    '--dart-define=STITCHER_ANDROID_FULL_JOURNEY=true.',
  );
  enableFlutterDriverExtension(
    handler: (message) async {
      if (message == 'devicePixelRatio') {
        return '${WidgetsBinding.instance.platformDispatcher.views.single.devicePixelRatio}';
      }
      return 'unsupported';
    },
  );

  _services = await createAndroidPlatformServices(mediaChannel: _media);
  developer.registerExtension('ext.stitcher.androidEvidence', (
    _,
    parameters,
  ) async {
    await _evidenceReady.future;
    try {
      final operation = parameters['operation'] ?? 'contract';
      final uri = parameters['uri'];
      final nativeState = await _media.integrationTestState(
        operation,
        uri: uri,
      );
      return developer.ServiceExtensionResponse.result(
        jsonEncode({...nativeState, 'app': await _collectAppEvidence()}),
      );
    } catch (error) {
      return developer.ServiceExtensionResponse.result(
        jsonEncode({'error': '$error', 'app': await _collectAppEvidence()}),
      );
    }
  });

  await app.runStitcherApp(platformServices: _services);
  _evidenceReady.complete();
}

Future<Map<String, Object?>> _collectAppEvidence() async {
  try {
    final container = _findProviderContainer();
    if (container == null) return const {'ready': false};
    final project = container.read(currentProjectProvider);
    final projects = container.read(projectListProvider);
    final export = container.read(exportControllerProvider);
    final evidence = <String, Object?>{
      'ready': true,
      'currentProjectId': project?.id,
      'currentProjectSourceCount': project?.sourceCount,
      'browserProjectIds': [for (final item in projects) item.id],
      'exportBusy': export.busy,
      'exportCompleted': export.completed,
      'lastExportPath': export.destination,
    };
    if (project != null) {
      final directory = await _services.projectStorageService!
          .projectDirectoryForId(project.id);
      final document = File(p.join(directory, 'project.json'));
      evidence['projectJsonExists'] = document.existsSync();
      if (document.existsSync()) {
        final json = jsonDecode(document.readAsStringSync());
        if (json is Map<String, dynamic>) {
          final sources = json['sources'];
          evidence['managedSourceCount'] = sources is List
              ? sources.where((source) {
                  if (source is! Map<String, dynamic>) return false;
                  final localPath = source['localPath'];
                  return localPath is String &&
                      localPath.startsWith('sources/');
                }).length
              : 0;
        }
      }
    }
    return evidence;
  } catch (error) {
    return {'ready': false, 'error': '$error'};
  }
}

ProviderContainer? _findProviderContainer() {
  ProviderContainer? result;

  void visit(Element element) {
    if (result != null) return;
    try {
      result = ProviderScope.containerOf(element, listen: false);
      return;
    } catch (_) {
      element.visitChildElements(visit);
    }
  }

  final root = WidgetsBinding.instance.rootElement;
  if (root != null) visit(root);
  return result;
}

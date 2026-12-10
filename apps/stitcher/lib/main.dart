import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher_android/stitcher_android.dart';
import 'package:stitcher_desktop/stitcher_desktop.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_ios/stitcher_ios.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

import 'application/app.dart';
import 'application/providers.dart';
import 'bridge/stitch_engine_gateway.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  final platformServices = await _createPlatformServices();
  final startupAssets = await _importStartupArguments(
    platformServices,
    arguments,
  );
  await runStitcherApp(
    platformServices: platformServices,
    startupAssets: startupAssets,
  );
}

/// Boots the full product runtime: platform services, the Rust engine, the
/// desktop folder-watch binding, and the [ProviderScope] overrides. Tests may
/// inject any subset; omitted pieces fall back to production wiring.
@visibleForTesting
Future<void> runStitcherApp({
  PlatformServiceBundle? platformServices,
  List<PlatformAsset>? startupAssets,
  StitchEngineGateway? stitchEngine,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  final services = platformServices ?? await _createPlatformServices();
  final engine = stitchEngine ?? await _initializeStitchEngine(services);
  _bindDesktopFolderWatch(services, engine);

  runApp(
    ProviderScope(
      overrides: [
        platformServicesProvider.overrideWith((ref) {
          ref.onDispose(() => unawaited(services.dispose()));
          return services;
        }),
        startupImportAssetsProvider.overrideWithValue(
          startupAssets ?? const [],
        ),
        stitchEngineProvider.overrideWithValue(engine),
      ],
      child: const StitcherApp(),
    ),
  );
}

Future<List<PlatformAsset>> _importStartupArguments(
  PlatformServiceBundle services,
  List<String> arguments,
) async {
  final importer = services.externalFileImportService;
  if (importer == null || arguments.isEmpty) return const [];
  try {
    return await importer.importPaths(arguments);
  } catch (error, stackTrace) {
    debugPrint(
      'File-open arguments could not be imported: $error\n$stackTrace',
    );
    return const [];
  }
}

void _bindDesktopFolderWatch(
  PlatformServiceBundle services,
  StitchEngineGateway engine,
) {
  final watchService = services.folderWatchService;
  if (watchService is DesktopFolderWatchService &&
      engine.availability == EngineAvailability.ready) {
    watchService.bindBackend(_EngineFolderWatchBackend(engine));
  }
}

class _EngineFolderWatchBackend implements DesktopFolderWatchBackend {
  final StitchEngineGateway engine;

  const _EngineFolderWatchBackend(this.engine);

  @override
  Future<String> start(List<String> paths) async {
    final handle = await engine.startFolderWatch(paths);
    return handle.watchId;
  }

  @override
  Future<List<DesktopFolderWatchEvent>> poll(String watchId) async {
    final events = await engine.pollFolderWatch(watchId);
    return [
      for (final event in events)
        DesktopFolderWatchEvent(
          paths: event.paths,
          kind: event.kind,
          error: event.error,
        ),
    ];
  }

  @override
  Future<void> stop(String watchId) => engine.stopFolderWatch(watchId);
}

Future<StitchEngineGateway> _initializeStitchEngine(
  PlatformServiceBundle services,
) async {
  final projectStorage = services.projectStorageService;
  if (projectStorage == null) {
    return UnavailableStitchEngineGateway(
      'The shared Rust image engine is not packaged for ${services.platformLabel}.',
    );
  }
  try {
    await initializeRustBridge();
    return FrbStitchEngineGateway(projectStorage);
  } catch (error, stackTrace) {
    debugPrint('Rust image engine initialization failed: $error\n$stackTrace');
    return UnavailableStitchEngineGateway(
      'The native Rust image engine could not be loaded on '
      '${services.platformLabel}. Import selections remain unchanged and '
      'project creation and export are disabled.',
    );
  }
}

Future<PlatformServiceBundle> _createPlatformServices() async {
  if (kIsWeb) return PlatformServiceBundle.unsupported('Web');
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => await createAndroidPlatformServices(),
    TargetPlatform.windows => createDesktopPlatformServices(
      StitchPlatform.windows,
    ),
    TargetPlatform.linux => createDesktopPlatformServices(StitchPlatform.linux),
    TargetPlatform.iOS => await createIosPlatformServices(),
    TargetPlatform.macOS => PlatformServiceBundle.unsupported('macOS'),
    TargetPlatform.fuchsia => PlatformServiceBundle.unsupported('Fuchsia'),
  };
}

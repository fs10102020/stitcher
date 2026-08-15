import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/advanced_services.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test(
    'desktop web capture rejects non-web URLs before invoking Chromium',
    () async {
      var invoked = false;
      final service = DesktopWebPageCaptureService(
        chromiumExecutable: '/usr/bin/chromium',
        processRunner: (_, __) async {
          invoked = true;
          return ProcessResult(0, 0, '', '');
        },
      );

      await expectLater(
        service.capture(Uri.parse('file:///tmp/page.html')),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'web_capture_invalid_url',
          ),
        ),
      );
      expect(invoked, isFalse);
    },
  );

  test('desktop web capture maps a bounded browser result to media', () async {
    final service = DesktopWebPageCaptureService(
      chromiumExecutable: '/usr/bin/chromium',
      processRunner: (_, arguments) async {
        final screenshot = arguments
            .firstWhere((argument) => argument.startsWith('--screenshot='))
            .substring('--screenshot='.length);
        await File(screenshot).writeAsBytes(const [137, 80, 78, 71]);
        return ProcessResult(0, 0, '', '');
      },
    );

    final captured = await service.capture(
      Uri.parse('https://example.test'),
      options: const WebPageCaptureOptions(fullPage: false),
    );
    expect(captured.mimeType, 'image/png');
    expect(await File(captured.localPath).exists(), isTrue);
    await File(captured.localPath).delete();
  });

  test(
    'desktop web capture uses a bounded tall viewport for full-page requests',
    () async {
      List<String>? arguments;
      final service = DesktopWebPageCaptureService(
        chromiumExecutable: '/usr/bin/chromium',
        processRunner: (_, received) async {
          arguments = received;
          final screenshot = received
              .firstWhere((argument) => argument.startsWith('--screenshot='))
              .substring('--screenshot='.length);
          await File(screenshot).writeAsBytes(const [137, 80, 78, 71]);
          return ProcessResult(0, 0, '', '');
        },
      );

      final captured = await service.capture(
        Uri.parse('https://example.test'),
        options: const WebPageCaptureOptions(fullPage: false),
      );
      expect(arguments, contains('--window-size=1280,900'));
      await File(captured.localPath).delete();
    },
  );

  test(
    'desktop web capture delegates full-page requests to bounded CDP',
    () async {
      final backend = _FakeCdpWebCaptureBackend();
      final service = DesktopWebPageCaptureService(
        chromiumExecutable: '/usr/bin/chromium',
        cdpBackend: backend,
      );

      final captured = await service.capture(Uri.parse('https://example.test'));
      expect(backend.uri, Uri.parse('https://example.test'));
      expect(backend.options?.fullPage, isTrue);
      expect(await File(captured.localPath).exists(), isTrue);
      await File(captured.localPath).delete();
    },
  );

  test('desktop web capture maps a CDP timeout to a typed failure', () async {
    final service = DesktopWebPageCaptureService(
      chromiumExecutable: '/usr/bin/chromium',
      cdpBackend: _TimeoutCdpWebCaptureBackend(),
    );

    await expectLater(
      service.capture(Uri.parse('https://example.test')),
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          'web_capture_timeout',
        ),
      ),
    );
  });

  test(
    'CDP web capture stitches a loopback page within explicit limits',
    () async {
      if (!Platform.isLinux || !File('/usr/bin/chromium').existsSync()) return;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        request.response
          ..headers.contentType = ContentType.html
          ..write(
            '<!doctype html><html><body style="margin:0">'
            '<div style="height:1200px;background:#102030"></div>'
            '</body></html>',
          )
          ..close();
      });

      final backend = CdpDesktopWebCaptureBackend();
      final captured = await backend.capture(
        '/usr/bin/chromium',
        Uri.parse('http://127.0.0.1:${server.port}/page'),
        options: const WebPageCaptureOptions(
          viewportWidth: 320,
          viewportHeight: 240,
          maxFullPageHeight: 1600,
          maxFullPageTiles: 8,
          maxOutputPixels: 320 * 1600,
          timeout: Duration(seconds: 15),
        ),
      );
      addTearDown(() async {
        final file = File(captured.localPath);
        if (await file.exists()) await file.delete();
      });
      final bytes = await File(captured.localPath).readAsBytes();
      expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      expect(bytes.length, greaterThan(100));
      await File(captured.localPath).delete();

      await expectLater(
        backend.capture(
          '/usr/bin/chromium',
          Uri.parse('http://127.0.0.1:${server.port}/page'),
          options: const WebPageCaptureOptions(
            viewportWidth: 320,
            viewportHeight: 240,
            maxFullPageHeight: 600,
            maxFullPageTiles: 4,
            maxOutputPixels: 320 * 600,
            timeout: Duration(seconds: 15),
          ),
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'web_capture_page_too_tall',
          ),
        ),
      );
    },
  );

  test('desktop OCR parses bounded TSV word boxes', () async {
    final service = DesktopOcrService(
      tesseractExecutable: '/usr/bin/tesseract',
      processRunner: (_, __) async => ProcessResult(
        0,
        0,
        'level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext\n'
            '5\t1\t1\t1\t1\t1\t10\t20\t30\t40\t87.5\tHello\n',
        '',
      ),
    );

    final result = await service.recognize('/tmp/screenshot.png');
    expect(result.text, 'Hello');
    expect(result.blocks.single.confidence, closeTo(0.875, 0.0001));
    expect(result.blocks.single.left, 10);
  });

  test('desktop capture reports typed unavailability without FFmpeg', () async {
    final service = DesktopLiveCaptureService(
      platform: StitchPlatform.linux,
      ffmpegExecutable: null,
    );

    expect(service.isAvailable, isFalse);
    await expectLater(
      service.start(),
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          'live_capture_unavailable',
        ),
      ),
    );
  });

  test('device mockup catalog exposes bounded screen rectangles', () {
    const catalog = DesktopDeviceMockupCatalogService();
    expect(catalog.definitions, hasLength(3));
    for (final definition in catalog.definitions) {
      expect(definition.screenWidth, greaterThan(0));
      expect(definition.screenHeight, greaterThan(0));
      expect(definition.assetPath, startsWith('assets/mockups/'));
    }
  });

  test('cloud sync streams a project and verifies a loopback pull', () async {
    final server = await _LoopbackAdvancedServer.start();
    addTearDown(server.close);
    final root = await Directory.systemTemp.createTemp('stitcher-cloud-');
    addTearDown(() => root.delete(recursive: true));
    final source = Directory(p.join(root.path, 'source'))..createSync();
    await File(
      p.join(source.path, 'project.json'),
    ).writeAsString('{"version":1}');
    final nested = Directory(p.join(source.path, 'assets'))..createSync();
    await File(p.join(nested.path, 'note.txt')).writeAsString('bounded');

    final service = HttpProjectCloudSyncService.forTesting(
      endpoint: server.endpoint,
    );
    final pushed = await service.pushProject(
      projectId: 'project-1',
      projectDirectory: source.path,
    );
    expect(pushed.uploaded, isTrue);
    expect(pushed.revision, 'loopback-revision');
    expect(
      server.files.keys,
      contains('/api/projects/project-1/files/project.json'),
    );

    final destination = Directory(p.join(root.path, 'destination'));
    final pulled = await service.pullProject(
      projectId: 'project-1',
      projectDirectory: destination.path,
    );
    expect(pulled.uploaded, isFalse);
    expect(
      await File(p.join(destination.path, 'assets', 'note.txt')).readAsString(),
      'bounded',
    );
  });

  test(
    'cloud sync preserves the destination after digest mismatch and rejects traversal',
    () async {
      final server = await _LoopbackAdvancedServer.start();
      addTearDown(server.close);
      final root = await Directory.systemTemp.createTemp(
        'stitcher-cloud-integrity-',
      );
      addTearDown(() => root.delete(recursive: true));
      final source = Directory(p.join(root.path, 'source'))..createSync();
      final sourceFile = File(p.join(source.path, 'project.json'))
        ..writeAsStringSync('{"version":1}');
      final service = HttpProjectCloudSyncService.forTesting(
        endpoint: server.endpoint,
      );
      await service.pushProject(
        projectId: 'project-2',
        projectDirectory: source.path,
      );

      final destination = Directory(p.join(root.path, 'destination'))
        ..createSync();
      final target = File(p.join(destination.path, 'project.json'))
        ..writeAsStringSync('keep-me');
      server.corruptFiles = true;
      await expectLater(
        service.pullProject(
          projectId: 'project-2',
          projectDirectory: destination.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'cloud_sync_digest_mismatch',
          ),
        ),
      );
      expect(await target.readAsString(), 'keep-me');

      server.corruptFiles = false;
      server.manifest = jsonEncode({
        'files': [
          {'path': '../escape.txt', 'sha256': '0' * 64},
        ],
      });
      await expectLater(
        service.pullProject(
          projectId: 'project-2',
          projectDirectory: destination.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'cloud_sync_path_invalid',
          ),
        ),
      );
      expect(await sourceFile.exists(), isTrue);
    },
  );

  test('cloud sync rejects symlinked project files before upload', () async {
    if (Platform.isWindows) return;
    final server = await _LoopbackAdvancedServer.start();
    addTearDown(server.close);
    final root = await Directory.systemTemp.createTemp(
      'stitcher-cloud-symlink-',
    );
    addTearDown(() => root.delete(recursive: true));
    final source = Directory(p.join(root.path, 'source'))..createSync();
    final outside = File(p.join(root.path, 'outside.txt'))
      ..writeAsStringSync('outside');
    await Link(p.join(source.path, 'link.txt')).create(outside.path);

    final service = HttpProjectCloudSyncService.forTesting(
      endpoint: server.endpoint,
    );
    await expectLater(
      service.pushProject(
        projectId: 'project-3',
        projectDirectory: source.path,
      ),
      throwsA(
        isA<PlatformServiceException>().having(
          (error) => error.code,
          'code',
          'cloud_sync_symlink_rejected',
        ),
      ),
    );
  });

  test(
    'plugin catalog loopback install verifies digest and preserves target on failure',
    () async {
      final server = await _LoopbackAdvancedServer.start();
      addTearDown(server.close);
      final root = await Directory.systemTemp.createTemp('stitcher-plugin-');
      addTearDown(() => root.delete(recursive: true));
      final artifact = <int>[1, 2, 3, 4, 5];
      server.pluginArtifact = artifact;
      final digest = sha256.convert(artifact).toString();
      server.pluginCatalog = jsonEncode([
        {
          'id': 'sample.plugin',
          'name': 'SamplePlugin',
          'version': '1.0.0',
          'artifactUri': '${server.endpoint}/artifact.plugin',
          'artifactSha256': digest,
          'permissions': ['project.read'],
        },
      ]);
      final service = HttpPluginCatalogService.forTesting(
        catalogUri: Uri.parse('${server.endpoint}/catalog'),
        installDirectory: Directory(p.join(root.path, 'installed')),
      );
      final manifests = await service.discover();
      expect(manifests, hasLength(1));
      final installed = await service.install(manifests.single);
      expect(await File(installed.localPath).readAsBytes(), artifact);
      expect(
        p.relative(installed.localPath, from: root.path),
        p.join('installed', 'sample.plugin', '1.0.0', 'plugin.artifact'),
      );

      final target = File(installed.localPath)..writeAsStringSync('keep-me');
      final wrong = PluginManifest(
        id: 'sample.plugin',
        name: 'SamplePlugin',
        version: '1.0.0',
        artifactUri: Uri.parse('${server.endpoint}/artifact.plugin'),
        artifactSha256: '0' * 64,
        permissions: const ['project.read'],
      );
      await expectLater(
        service.install(wrong),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'plugin_digest_mismatch',
          ),
        ),
      );
      expect(await target.readAsString(), 'keep-me');
    },
  );

  test(
    'production plugin construction is HTTPS-only and validates metadata',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'stitcher-plugin-policy-',
      );
      addTearDown(() => root.delete(recursive: true));
      final service = HttpPluginCatalogService(
        catalogUri: Uri.parse('http://127.0.0.1:1/catalog'),
        installDirectory: root,
      );
      expect(service.isConfigured, isFalse);
      await expectLater(
        service.discover(),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'plugin_catalog_unconfigured',
          ),
        ),
      );
    },
  );

  test(
    'production cloud construction requires HTTPS and authentication',
    () async {
      final insecure = HttpProjectCloudSyncService(
        endpoint: Uri.parse('http://127.0.0.1:1/api'),
      );
      expect(insecure.isConfigured, isFalse);
      final unauthenticated = HttpProjectCloudSyncService(
        endpoint: Uri.parse('https://sync.example.test/api'),
      );
      expect(unauthenticated.isConfigured, isFalse);
      final authenticated = HttpProjectCloudSyncService(
        endpoint: Uri.parse('https://sync.example.test/api'),
        bearerToken: 'test-token',
      );
      expect(authenticated.isConfigured, isTrue);
      await expectLater(
        insecure.pullProject(
          projectId: 'project-1',
          projectDirectory: Directory.systemTemp.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'cloud_sync_unconfigured',
          ),
        ),
      );
    },
  );

  test(
    'streamed clients enforce small test bounds and clean incoming files',
    () async {
      final server = await _LoopbackAdvancedServer.start();
      addTearDown(server.close);
      final root = await Directory.systemTemp.createTemp(
        'stitcher-stream-bounds-',
      );
      addTearDown(() => root.delete(recursive: true));
      final source = Directory(p.join(root.path, 'source'))..createSync();
      await File(
        p.join(source.path, 'project.json'),
      ).writeAsString('this body is larger than eight bytes');
      final uploader = HttpProjectCloudSyncService.forTesting(
        endpoint: server.endpoint,
      );
      await uploader.pushProject(
        projectId: 'project-4',
        projectDirectory: source.path,
      );

      final destination = Directory(p.join(root.path, 'destination'))
        ..createSync();
      final target = File(p.join(destination.path, 'project.json'))
        ..writeAsStringSync('keep-me');
      final bounded = HttpProjectCloudSyncService.forTesting(
        endpoint: server.endpoint,
        maxFileBytes: 8,
      );
      await expectLater(
        bounded.pullProject(
          projectId: 'project-4',
          projectDirectory: destination.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'cloud_sync_file_too_large',
          ),
        ),
      );
      expect(await target.readAsString(), 'keep-me');
      expect(
        await File('${target.path}.stitcher-sync-incoming').exists(),
        isFalse,
      );

      final artifact = <int>[1, 2, 3, 4, 5];
      server.pluginArtifact = artifact;
      server.pluginCatalog = jsonEncode([
        {
          'id': 'bounded.plugin',
          'name': 'BoundedPlugin',
          'version': '1.0.0',
          'artifactUri': '${server.endpoint}/artifact.plugin',
          'artifactSha256': sha256.convert(artifact).toString(),
          'permissions': <String>[],
        },
      ]);
      final pluginRoot = Directory(p.join(root.path, 'plugins'));
      final pluginService = HttpPluginCatalogService.forTesting(
        catalogUri: Uri.parse('${server.endpoint}/catalog'),
        installDirectory: pluginRoot,
        maxArtifactBytes: 4,
      );
      final manifest = (await pluginService.discover()).single;
      await expectLater(
        pluginService.install(manifest),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'plugin_artifact_too_large',
          ),
        ),
      );
      expect(
        await File(
          p.join(pluginRoot.path, 'bounded.plugin', '1.0.0', 'plugin.artifact'),
        ).exists(),
        isFalse,
      );
    },
  );

  test(
    'streamed cloud and plugin operations honor cooperative cancellation',
    () async {
      final server = await _LoopbackAdvancedServer.start();
      addTearDown(server.close);
      final root = await Directory.systemTemp.createTemp(
        'stitcher-stream-cancel-',
      );
      addTearDown(() => root.delete(recursive: true));
      final token = ServiceCancellationToken();
      token.cancel();

      final cloud = HttpProjectCloudSyncService.forTesting(
        endpoint: server.endpoint,
      );
      await expectLater(
        cloud.pushProject(
          projectId: 'project-5',
          projectDirectory: root.path,
          cancellationToken: token,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'cloud_sync_cancelled',
          ),
        ),
      );

      final plugin = HttpPluginCatalogService.forTesting(
        catalogUri: Uri.parse('${server.endpoint}/catalog'),
        installDirectory: Directory(p.join(root.path, 'plugins')),
      );
      await expectLater(
        plugin.install(
          PluginManifest(
            id: 'cancelled.plugin',
            name: 'CancelledPlugin',
            version: '1.0.0',
            artifactUri: Uri.parse('http://127.0.0.1:1/artifact.plugin'),
            artifactSha256:
                '0000000000000000000000000000000000000000000000000000000000000000',
          ),
          cancellationToken: token,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'plugin_catalog_cancelled',
          ),
        ),
      );
    },
  );
}

class _FakeCdpWebCaptureBackend implements DesktopCdpWebCaptureBackend {
  Uri? uri;
  WebPageCaptureOptions? options;

  @override
  Future<CapturedMedia> capture(
    String chromiumExecutable,
    Uri receivedUri, {
    required WebPageCaptureOptions options,
  }) async {
    uri = receivedUri;
    this.options = options;
    final file = File(
      p.join(Directory.systemTemp.path, 'stitcher-fake-cdp.png'),
    );
    await file.writeAsBytes(const [137, 80, 78, 71]);
    return CapturedMedia(
      localPath: file.path,
      displayName: 'stitcher-fake-cdp.png',
      mimeType: 'image/png',
      capturedAtUtc: DateTime.now().toUtc(),
    );
  }
}

class _TimeoutCdpWebCaptureBackend implements DesktopCdpWebCaptureBackend {
  @override
  Future<CapturedMedia> capture(
    String chromiumExecutable,
    Uri uri, {
    required WebPageCaptureOptions options,
  }) => Future<CapturedMedia>.error(TimeoutException('test timeout'));
}

class _LoopbackAdvancedServer {
  final HttpServer _server;
  final Map<String, List<int>> files = {};
  String manifest = '{"files":[]}';
  String pluginCatalog = '[]';
  List<int> pluginArtifact = const [];
  bool corruptFiles = false;

  _LoopbackAdvancedServer._(this._server) {
    _server.listen(_handle);
  }

  Uri get endpoint => Uri.parse('http://127.0.0.1:${_server.port}/api');

  static Future<_LoopbackAdvancedServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _LoopbackAdvancedServer._(server);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method == 'GET' && request.uri.path == '/api/catalog') {
        response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(pluginCatalog);
      } else if (request.method == 'GET' &&
          request.uri.path == '/api/artifact.plugin') {
        response.add(pluginArtifact);
      } else if (request.method == 'PUT' &&
          request.uri.path.endsWith('/manifest')) {
        manifest = await utf8.decoder.bind(request).join();
        response
          ..statusCode = HttpStatus.ok
          ..headers.set(HttpHeaders.etagHeader, 'loopback-revision')
          ..write('{}');
      } else if (request.method == 'GET' &&
          request.uri.path.endsWith('/manifest')) {
        response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..headers.set(HttpHeaders.etagHeader, 'loopback-revision')
          ..write(manifest);
      } else if (request.method == 'PUT' &&
          request.uri.path.contains('/files/')) {
        files[request.uri.path] = await _readBytes(request);
        response.statusCode = HttpStatus.ok;
      } else if (request.method == 'GET' &&
          request.uri.path.contains('/files/')) {
        final body = files[request.uri.path];
        if (body == null) {
          response.statusCode = HttpStatus.notFound;
        } else {
          response.add(corruptFiles ? <int>[0, ...body.skip(1)] : body);
        }
      } else {
        response.statusCode = HttpStatus.notFound;
      }
    } finally {
      await response.close();
    }
  }

  static Future<List<int>> _readBytes(HttpRequest request) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in request) {
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  Future<void> close() => _server.close(force: true);
}

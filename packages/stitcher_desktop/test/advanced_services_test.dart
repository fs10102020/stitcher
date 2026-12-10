import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/stitcher_desktop.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  final discoveredChromium = findDesktopChromiumExecutable();
  final discoveredFirefox = findDesktopFirefoxExecutable();
  final discoveredTesseract = findDesktopMediaExecutable('tesseract');

  test(
    'desktop web capture rejects non-web URLs and embedded credentials before invoking browser',
    () async {
      var invoked = false;
      final service = DesktopWebPageCaptureService(
        chromiumExecutable: '/usr/bin/chromium',
        processRunner: (_, __) async {
          invoked = true;
          return ProcessResult(0, 0, '', '');
        },
      );

      for (final badUri in [
        Uri.parse('file:///tmp/page.html'),
        Uri.parse('https://user:secret@example.test/page'),
        Uri.parse('https:///no-host'),
      ]) {
        await expectLater(
          service.capture(badUri),
          throwsA(
            isA<PlatformServiceException>().having(
              (error) => error.code,
              'code',
              'web_capture_invalid_url',
            ),
          ),
        );
      }
      expect(invoked, isFalse);
    },
  );

  test(
    'desktop web capture reports unavailable when neither Chromium nor Firefox is configured',
    () async {
      final service = DesktopWebPageCaptureService(
        chromiumExecutable: null,
        firefoxExecutable: null,
      );
      expect(service.isAvailable, isFalse);
      await expectLater(
        service.capture(Uri.parse('https://example.test')),
        throwsA(
          isA<PlatformServiceException>().having(
            (error) => error.code,
            'code',
            'web_capture_unavailable',
          ),
        ),
      );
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
    'desktop web capture uses viewport dimensions for non-full-page requests and maps timeout/failure',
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
        options: const WebPageCaptureOptions(
          fullPage: false,
          userAgent: 'StitcherTest/1.0',
        ),
      );
      expect(arguments, contains('--window-size=1280,900'));
      expect(arguments, contains('--user-agent=StitcherTest/1.0'));
      expect(arguments, isNot(contains('--no-sandbox')));
      await File(captured.localPath).delete();

      final timedOut = DesktopWebPageCaptureService(
        chromiumExecutable: '/usr/bin/chromium',
        processRunner: (_, __) async => ProcessResult(1, 124, '', 'timeout'),
      );
      await expectLater(
        timedOut.capture(
          Uri.parse('https://example.test'),
          options: const WebPageCaptureOptions(fullPage: false),
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'web_capture_timeout',
          ),
        ),
      );

      final failed = DesktopWebPageCaptureService(
        chromiumExecutable: '/usr/bin/chromium',
        processRunner: (_, __) async => ProcessResult(1, 1, '', 'crash'),
      );
      await expectLater(
        failed.capture(
          Uri.parse('https://example.test'),
          options: const WebPageCaptureOptions(fullPage: false),
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'web_capture_failed',
          ),
        ),
      );
    },
  );

  test(
    'desktop web capture delegates full-page requests to bounded CDP and Firefox fallback to BiDi',
    () async {
      final token = ServiceCancellationToken();
      final cdpBackend = _FakeCdpWebCaptureBackend();
      final service = DesktopWebPageCaptureService(
        chromiumExecutable: '/usr/bin/chromium',
        cdpBackend: cdpBackend,
      );

      final captured = await service.capture(
        Uri.parse('https://example.test'),
        cancellationToken: token,
      );
      expect(cdpBackend.uri, Uri.parse('https://example.test'));
      expect(cdpBackend.options?.fullPage, isTrue);
      expect(identical(cdpBackend.cancellationToken, token), isTrue);
      expect(await File(captured.localPath).exists(), isTrue);
      await File(captured.localPath).delete();

      // When Chromium is absent and Firefox is present, delegate to WebDriver BiDi.
      final bidiBackend = _FakeBiDiWebCaptureBackend();
      final firefoxService = DesktopWebPageCaptureService(
        chromiumExecutable: null,
        firefoxExecutable: '/usr/bin/firefox',
        bidiBackend: bidiBackend,
      );
      expect(firefoxService.isAvailable, isTrue);
      final bidiCaptured = await firefoxService.capture(
        Uri.parse('https://example.test/bidi'),
        cancellationToken: token,
      );
      expect(bidiBackend.firefoxExecutable, '/usr/bin/firefox');
      expect(bidiBackend.uri, Uri.parse('https://example.test/bidi'));
      expect(identical(bidiBackend.cancellationToken, token), isTrue);
      expect(await File(bidiCaptured.localPath).exists(), isTrue);
      await File(bidiCaptured.localPath).delete();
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
    'findDesktopChromiumExecutable and findDesktopFirefoxExecutable discover overrides and PATH browsers',
    () async {
      final root = await Directory.systemTemp.createTemp('stitcher-browsers-');
      addTearDown(() => root.delete(recursive: true));

      Future<String> makeExe(
        String subdir,
        String name, {
        bool executable = true,
      }) async {
        final dir = Directory(p.join(root.path, subdir))
          ..createSync(recursive: true);
        final file = File(p.join(dir.path, name))
          ..writeAsStringSync('#!/bin/sh\n');
        if (!Platform.isWindows && executable) {
          await Process.run('chmod', ['+x', file.path]);
        }
        return file.path;
      }

      final emptyExeDir = Directory(p.join(root.path, 'empty'))..createSync();
      final overrideChrome = await makeExe('override', 'custom-chrome');
      final bravePath = await makeExe('linux-path', 'brave-browser');
      final edgePath = await makeExe('edge-path', 'microsoft-edge');
      final vivaldiPath = await makeExe('vivaldi-path', 'vivaldi');
      final nonExec = await makeExe('nonexec', 'chromium', executable: false);
      final winEdge = await makeExe('win-path', 'msedge.exe');
      final overrideFirefox = await makeExe('override', 'custom-firefox');
      final esrFirefox = await makeExe('ff-path', 'firefox-esr');
      final winFirefox = await makeExe('win-ff', 'firefox.exe');

      expect(
        findDesktopChromiumExecutable(
          executableDirectoryPath: emptyExeDir.path,
          isWindowsOverride: false,
          environment: {
            'STITCHER_CHROMIUM': overrideChrome,
            'PATH': p.dirname(bravePath),
          },
        ),
        overrideChrome,
      );
      expect(
        findDesktopChromiumExecutable(
          executableDirectoryPath: emptyExeDir.path,
          isWindowsOverride: false,
          environment: {
            'PATH': '${p.dirname(nonExec)}:${p.dirname(bravePath)}',
          },
        ),
        Platform.isWindows ? nonExec : bravePath,
      );
      expect(
        findDesktopChromiumExecutable(
          executableDirectoryPath: emptyExeDir.path,
          isWindowsOverride: false,
          environment: {'PATH': p.dirname(edgePath)},
        ),
        edgePath,
      );
      expect(
        findDesktopChromiumExecutable(
          executableDirectoryPath: emptyExeDir.path,
          isWindowsOverride: false,
          environment: {'PATH': p.dirname(vivaldiPath)},
        ),
        vivaldiPath,
      );
      expect(
        findDesktopChromiumExecutable(
          executableDirectoryPath: emptyExeDir.path,
          isWindowsOverride: true,
          environment: {'PATH': p.dirname(winEdge)},
        ),
        winEdge,
      );
      expect(
        findDesktopFirefoxExecutable(
          executableDirectoryPath: emptyExeDir.path,
          isWindowsOverride: false,
          environment: {
            'STITCHER_FIREFOX': overrideFirefox,
            'PATH': p.dirname(esrFirefox),
          },
        ),
        overrideFirefox,
      );
      expect(
        findDesktopFirefoxExecutable(
          executableDirectoryPath: emptyExeDir.path,
          isWindowsOverride: false,
          environment: {'PATH': p.dirname(esrFirefox)},
        ),
        esrFirefox,
      );
      expect(
        findDesktopFirefoxExecutable(
          executableDirectoryPath: emptyExeDir.path,
          isWindowsOverride: true,
          environment: {'PATH': p.dirname(winFirefox)},
        ),
        winFirefox,
      );
    },
  );

  test(
    'CdpDesktopWebCaptureBackend deterministically stitches multi-tile loopback WebSocket captures and enforces all bounds/errors',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'stitcher-cdp-mock-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      // 1) Multi-tile happy path (2 tiles: 64x40 + 64x30 = 64x70).
      final happyServer = _MockCdpHarness(pageWidth: 64, pageHeight: 70);
      addTearDown(happyServer.close);
      final backend = CdpDesktopWebCaptureBackend(
        temporaryDirectory: () async => tempDir,
        processStarter: happyServer.startProcess,
      );
      final captured = await backend.capture(
        '/fake/chromium',
        Uri.parse('https://example.test/long'),
        options: const WebPageCaptureOptions(
          viewportWidth: 64,
          viewportHeight: 40,
          maxFullPageHeight: 200,
          maxFullPageTiles: 4,
          maxOutputPixels: 64 * 200,
          userAgent: 'StitcherMockUA/1.0',
          timeout: Duration(seconds: 10),
        ),
      );
      expect(happyServer.launchedArgs, isNot(contains('--no-sandbox')));
      expect(happyServer.receivedUserAgent, 'StitcherMockUA/1.0');
      expect(happyServer.originMatched, isTrue);
      expect(happyServer.capturedClips, [
        {'x': 0, 'y': 0, 'width': 64, 'height': 40, 'scale': 1},
        {'x': 0, 'y': 40, 'width': 64, 'height': 30, 'scale': 1},
      ]);
      expect(Directory(happyServer.profileDir!).existsSync(), isFalse);
      final outputBytes = await File(captured.localPath).readAsBytes();
      expect(outputBytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      final decoded = await _decodePng(outputBytes);
      addTearDown(decoded.dispose);
      expect(decoded.width, 64);
      expect(decoded.height, 70);

      // 2) web_capture_page_too_tall
      final tallServer = _MockCdpHarness(pageWidth: 64, pageHeight: 500);
      addTearDown(tallServer.close);
      await expectLater(
        CdpDesktopWebCaptureBackend(
          temporaryDirectory: () async => tempDir,
          processStarter: tallServer.startProcess,
        ).capture(
          '/fake/chromium',
          Uri.parse('https://example.test/tall'),
          options: const WebPageCaptureOptions(
            viewportWidth: 64,
            viewportHeight: 40,
            maxFullPageHeight: 120,
            maxFullPageTiles: 8,
            maxOutputPixels: 64 * 500,
          ),
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'web_capture_page_too_tall',
          ),
        ),
      );
      expect(Directory(tallServer.profileDir!).existsSync(), isFalse);

      // 3) web_capture_output_too_large
      final pixelServer = _MockCdpHarness(pageWidth: 64, pageHeight: 80);
      addTearDown(pixelServer.close);
      await expectLater(
        CdpDesktopWebCaptureBackend(
          temporaryDirectory: () async => tempDir,
          processStarter: pixelServer.startProcess,
        ).capture(
          '/fake/chromium',
          Uri.parse('https://example.test/pixels'),
          options: const WebPageCaptureOptions(
            viewportWidth: 64,
            viewportHeight: 40,
            maxFullPageHeight: 200,
            maxFullPageTiles: 8,
            maxOutputPixels: 64 * 60,
          ),
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'web_capture_output_too_large',
          ),
        ),
      );

      // 4) web_capture_tile_limit
      final tileLimitServer = _MockCdpHarness(pageWidth: 64, pageHeight: 120);
      addTearDown(tileLimitServer.close);
      await expectLater(
        CdpDesktopWebCaptureBackend(
          temporaryDirectory: () async => tempDir,
          processStarter: tileLimitServer.startProcess,
        ).capture(
          '/fake/chromium',
          Uri.parse('https://example.test/tiles'),
          options: const WebPageCaptureOptions(
            viewportWidth: 64,
            viewportHeight: 40,
            maxFullPageHeight: 200,
            maxFullPageTiles: 2,
            maxOutputPixels: 64 * 200,
          ),
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'web_capture_tile_limit',
          ),
        ),
      );

      // 5) web_capture_page_changed (document grows between tiles)
      final growServer = _MockCdpHarness(
        pageWidth: 64,
        pageHeight: 70,
        growAfterMetricCalls: 3,
      );
      addTearDown(growServer.close);
      await expectLater(
        CdpDesktopWebCaptureBackend(
          temporaryDirectory: () async => tempDir,
          processStarter: growServer.startProcess,
        ).capture(
          '/fake/chromium',
          Uri.parse('https://example.test/growing'),
          options: const WebPageCaptureOptions(
            viewportWidth: 64,
            viewportHeight: 40,
            maxFullPageHeight: 200,
            maxFullPageTiles: 4,
            maxOutputPixels: 64 * 200,
          ),
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'web_capture_page_changed',
          ),
        ),
      );
      expect(Directory(growServer.profileDir!).existsSync(), isFalse);

      // 6) web_capture_timeout reports failed CDP phase and cleans up profile
      final hangServer = _MockCdpHarness(
        pageWidth: 64,
        pageHeight: 70,
        hangOnMethod: 'Page.captureScreenshot',
      );
      addTearDown(hangServer.close);
      await expectLater(
        CdpDesktopWebCaptureBackend(
          temporaryDirectory: () async => tempDir,
          processStarter: hangServer.startProcess,
        ).capture(
          '/fake/chromium',
          Uri.parse('https://example.test/hang'),
          options: const WebPageCaptureOptions(
            viewportWidth: 64,
            viewportHeight: 40,
            maxFullPageHeight: 200,
            maxFullPageTiles: 4,
            maxOutputPixels: 64 * 200,
            timeout: Duration(milliseconds: 800),
          ),
        ),
        throwsA(
          isA<PlatformServiceException>()
              .having((e) => e.code, 'code', 'web_capture_timeout')
              .having((e) => e.message, 'message', contains('tile-0-capture')),
        ),
      );
      expect(Directory(hangServer.profileDir!).existsSync(), isFalse);

      // 7) web_capture_browser_closed when Chromium exits immediately
      String? closedProfileDir;
      await expectLater(
        CdpDesktopWebCaptureBackend(
          temporaryDirectory: () async => tempDir,
          processStarter: (_, args) async {
            closedProfileDir = args
                .firstWhere((arg) => arg.startsWith('--user-data-dir='))
                .substring('--user-data-dir='.length);
            return _FakeCaptureProcess()..completeExit(1);
          },
        ).capture(
          '/fake/chromium',
          Uri.parse('https://example.test/crash'),
          options: const WebPageCaptureOptions(
            viewportWidth: 64,
            viewportHeight: 40,
            timeout: Duration(seconds: 2),
          ),
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'web_capture_browser_closed',
          ),
        ),
      );
      expect(Directory(closedProfileDir!).existsSync(), isFalse);

      // 8) web_capture_cancelled honors cancellation token
      final cancelToken = ServiceCancellationToken()..cancel();
      await expectLater(
        backend.capture(
          '/fake/chromium',
          Uri.parse('https://example.test/cancel'),
          options: const WebPageCaptureOptions(),
          cancellationToken: cancelToken,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'web_capture_cancelled',
          ),
        ),
      );
    },
  );

  test(
    'BiDiDesktopWebCaptureBackend launches Firefox without --no-sandbox and stitches deterministic WebSocket tiles',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'stitcher-bidi-mock-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final bidiServer = _MockBiDiHarness(pageWidth: 64, pageHeight: 70);
      addTearDown(bidiServer.close);
      await bidiServer.startServer();

      final backend = BiDiDesktopWebCaptureBackend(
        temporaryDirectory: () async => tempDir,
        processStarter: bidiServer.startProcess,
        webSocketConnector: bidiServer.connect,
      );
      final captured = await backend.capture(
        '/fake/firefox',
        Uri.parse('https://example.test/bidi'),
        options: const WebPageCaptureOptions(
          viewportWidth: 64,
          viewportHeight: 40,
          maxFullPageHeight: 200,
          maxFullPageTiles: 4,
          maxOutputPixels: 64 * 200,
          userAgent: 'StitcherBiDiUA/1.0',
          timeout: Duration(seconds: 10),
        ),
      );

      expect(bidiServer.launchedArgs, contains('--headless'));
      expect(bidiServer.launchedArgs, contains('--no-remote'));
      expect(bidiServer.launchedArgs, isNot(contains('--no-sandbox')));
      expect(
        bidiServer.launchedArgs.any(
          (arg) => arg.startsWith('--remote-allow-origins=http://127.0.0.1:'),
        ),
        isTrue,
      );
      expect(bidiServer.userJsContent, contains('StitcherBiDiUA/1.0'));
      expect(Directory(bidiServer.profileDir!).existsSync(), isFalse);
      final bytes = await File(captured.localPath).readAsBytes();
      expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      final decoded = await _decodePng(bytes);
      addTearDown(decoded.dispose);
      expect(decoded.width, 64);
      expect(decoded.height, 70);
    },
  );

  test(
    'real Firefox WebDriver BiDi stitches a loopback page without --no-sandbox and enforces height cap',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'stitcher-ff-live-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response
          ..headers.contentType = ContentType.html
          ..write(
            '<!doctype html><html><body style="margin:0">'
            '<div style="height:260px;background:#102030"></div>'
            '<div style="height:260px;background:#305070"></div>'
            '</body></html>',
          );
        await request.response.close();
      });

      final backend = BiDiDesktopWebCaptureBackend(
        temporaryDirectory: () async => tempDir,
      );
      final captured = await backend.capture(
        discoveredFirefox!,
        Uri.parse('http://127.0.0.1:${server.port}/page'),
        options: const WebPageCaptureOptions(
          viewportWidth: 320,
          viewportHeight: 240,
          maxFullPageHeight: 1600,
          maxFullPageTiles: 8,
          maxOutputPixels: 320 * 1600,
          timeout: Duration(seconds: 45),
        ),
      );
      final bytes = await File(captured.localPath).readAsBytes();
      expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      final image = await _decodePng(bytes);
      addTearDown(image.dispose);
      expect(image.width, 320);
      expect(image.height, greaterThanOrEqualTo(520));

      // Viewport-only capture produces exact viewport dimensions.
      final viewportCaptured = await backend.capture(
        discoveredFirefox,
        Uri.parse('http://127.0.0.1:${server.port}/page'),
        options: const WebPageCaptureOptions(
          viewportWidth: 320,
          viewportHeight: 240,
          fullPage: false,
          timeout: Duration(seconds: 45),
        ),
      );
      final vpBytes = await File(viewportCaptured.localPath).readAsBytes();
      final vpImage = await _decodePng(vpBytes);
      addTearDown(vpImage.dispose);
      expect(vpImage.width, 320);
      expect(vpImage.height, 240);

      // Height cap throws web_capture_page_too_tall cleanly.
      await expectLater(
        backend.capture(
          discoveredFirefox,
          Uri.parse('http://127.0.0.1:${server.port}/page'),
          options: const WebPageCaptureOptions(
            viewportWidth: 320,
            viewportHeight: 240,
            maxFullPageHeight: 300,
            maxFullPageTiles: 4,
            maxOutputPixels: 320 * 300,
            timeout: Duration(seconds: 45),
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
    skip: discoveredFirefox == null
        ? 'real Firefox BiDi capture requires Firefox on PATH'
        : null,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'CDP web capture stitches a loopback page within explicit limits',
    () async {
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
        discoveredChromium!,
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
          discoveredChromium,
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
    skip: discoveredChromium == null
        ? 'real Chromium CDP capture requires a Chromium-compatible browser'
        : null,
  );

  test(
    'desktop OCR parses multi-line/paragraph TSV, guards language/flag injection, lists languages, and honors cancel',
    () async {
      List<String>? capturedArgs;
      final service = DesktopOcrService(
        tesseractExecutable: '/usr/bin/tesseract',
        processRunner: (_, args) async {
          capturedArgs = args;
          if (args.contains('--list-langs')) {
            return ProcessResult(
              0,
              0,
              'List of available languages in "/usr/share/tessdata/" (3):\n'
                  'osd\neng\n',
              'afr\n',
            );
          }
          return ProcessResult(
            0,
            0,
            'level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext\n'
                '4\t1\t1\t1\t1\t0\t10\t20\t80\t40\t-1\t\n'
                '5\t1\t1\t1\t1\t1\t10\t20\t30\t40\t120.0\tHello\n'
                '5\t1\t1\t1\t1\t2\t45\t20\t35\t40\t87.5\tWorld\tTab\n'
                '5\t1\t1\t1\t2\t1\t10\t70\t50\t40\t90.0\tLine2\n'
                '5\t1\t1\t2\t1\t1\t10\t140\t60\t40\t75.0\tPara2\n'
                '5\t1\t1\t2\t1\t2\t10\t140\t0\t40\t99.0\tZeroWidth\n'
                '5\t1\t1\t2\t1\t3\t10\t140\t20\t40\t-5.0\tNegConf\n',
            '',
          );
        },
      );

      expect(await service.listAvailableLanguages(), ['afr', 'eng']);

      final result = await service.recognize(
        '-flag-like.png',
        language: 'eng+afr',
      );
      expect(result.language, 'eng+afr');
      expect(result.text, 'Hello World\tTab\nLine2\n\nPara2');
      expect(result.blocks, hasLength(4));
      expect(result.blocks[0].confidence, 1.0);
      expect(result.blocks[1].confidence, closeTo(0.875, 0.0001));
      // Leading '-' filenames are normalized to absolute paths to prevent CLI flag injection.
      expect(p.isAbsolute(capturedArgs!.first), isTrue);
      expect(capturedArgs!.first.startsWith('-'), isFalse);

      // Unavailable executable throws ocr_unavailable and lists no languages.
      const unavailable = DesktopOcrService(tesseractExecutable: null);
      expect(unavailable.isAvailable, isFalse);
      expect(await unavailable.listAvailableLanguages(), isEmpty);
      await expectLater(
        unavailable.recognize('/tmp/x.png'),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'ocr_unavailable',
          ),
        ),
      );

      // Invalid / flag-injected languages are rejected before spawning.
      for (final badLang in const [
        '',
        '   ',
        '-l',
        '--psm',
        'eng;rm',
        '../eng',
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      ]) {
        await expectLater(
          service.recognize('/tmp/x.png', language: badLang),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'ocr_invalid_language',
            ),
          ),
        );
      }

      // Non-zero exit throws ocr_failed.
      final failing = DesktopOcrService(
        tesseractExecutable: '/usr/bin/tesseract',
        processRunner: (_, __) async =>
            ProcessResult(1, 1, '', 'Failed loading language'),
      );
      await expectLater(
        failing.recognize('/tmp/x.png'),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'ocr_failed',
          ),
        ),
      );

      // Cooperative cancellation throws ocr_cancelled.
      final cancelled = ServiceCancellationToken()..cancel();
      await expectLater(
        service.recognize('/tmp/x.png', cancellationToken: cancelled),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'ocr_cancelled',
          ),
        ),
      );
    },
  );

  test(
    'real tesseract OCR recognizes clean synthetic text and rejects unknown language packs',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'stitcher-ocr-live-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final service = DesktopOcrService(
        tesseractExecutable: discoveredTesseract,
      );
      final languages = await service.listAvailableLanguages();
      expect(
        languages,
        isNotEmpty,
        reason: 'tesseract must expose at least one installed language pack',
      );
      final language = languages.contains('eng') ? 'eng' : languages.first;

      final imagePath = p.join(tempDir.path, 'sample-text.png');
      await File(
        imagePath,
      ).writeAsBytes(await _buildOcrSamplePngBytes('THE FILE'), flush: true);

      final result = await service.recognize(imagePath, language: language);
      expect(result.language, language);
      expect(result.text.trim(), isNotEmpty);
      expect(result.text.toUpperCase(), contains('THE'));
      expect(result.text.toUpperCase(), contains('FILE'));
      expect(result.blocks.length, greaterThanOrEqualTo(2));
      for (final block in result.blocks) {
        expect(block.width, greaterThan(0));
        expect(block.height, greaterThan(0));
        expect(block.confidence, inInclusiveRange(0.0, 1.0));
      }

      await expectLater(
        service.recognize(imagePath, language: 'zzz_missing_pack'),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'ocr_failed',
          ),
        ),
      );
    },
    skip: discoveredTesseract == null
        ? 'real OCR integration test requires tesseract on PATH'
        : null,
  );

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

  test(
    'desktop capture selects Wayland GStreamer vs X11 FFmpeg vs Windows backends',
    () async {
      final waylandMissingGst = DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: '/usr/bin/ffmpeg',
        gstLaunchExecutable: null,
        environment: const {'WAYLAND_DISPLAY': 'wayland-1'},
      );
      expect(waylandMissingGst.isAvailable, isFalse);
      expect(waylandMissingGst.backend, LiveCaptureBackend.linuxPipeWire);
      await expectLater(
        waylandMissingGst.start(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_unavailable',
          ),
        ),
      );

      final waylandReady = DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: null,
        gstLaunchExecutable: '/usr/bin/gst-launch-1.0',
        environment: const {'WAYLAND_DISPLAY': 'wayland-1'},
      );
      expect(waylandReady.isAvailable, isTrue);
      expect(waylandReady.backend, LiveCaptureBackend.linuxPipeWire);

      final x11MissingFfmpeg = DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: null,
        gstLaunchExecutable: '/usr/bin/gst-launch-1.0',
        environment: const {'DISPLAY': ':0'},
      );
      expect(x11MissingFfmpeg.isAvailable, isFalse);
      expect(x11MissingFfmpeg.backend, LiveCaptureBackend.ffmpegFallback);

      final x11Ready = DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: '/usr/bin/ffmpeg',
        gstLaunchExecutable: null,
        environment: const {'DISPLAY': ':42.0'},
      );
      expect(x11Ready.isAvailable, isTrue);
      expect(x11Ready.backend, LiveCaptureBackend.ffmpegFallback);

      final windowsGdi = DesktopLiveCaptureService(
        platform: StitchPlatform.windows,
        ffmpegExecutable: r'C:\ffmpeg\ffmpeg.exe',
      );
      expect(windowsGdi.isAvailable, isTrue);
      expect(windowsGdi.backend, LiveCaptureBackend.ffmpegFallback);

      final windowsDda = DesktopLiveCaptureService(
        platform: StitchPlatform.windows,
        ffmpegExecutable: r'C:\ffmpeg\ffmpeg.exe',
        windowsCaptureInput: WindowsCaptureInput.ddagrab,
      );
      expect(windowsDda.isAvailable, isTrue);
      expect(windowsDda.backend, LiveCaptureBackend.windowsGraphicsCapture);
    },
  );

  test(
    'findDesktopGstLaunchExecutable checks STITCHER_GST_LAUNCH, ffmpeg dir, and PATH',
    () async {
      final root = await Directory.systemTemp.createTemp('stitcher-gst-find-');
      addTearDown(() => root.delete(recursive: true));

      Future<String> makeFakeExe(String subdir, String name) async {
        final dir = Directory(p.join(root.path, subdir))
          ..createSync(recursive: true);
        final file = File(p.join(dir.path, name))
          ..writeAsStringSync('#!/bin/sh\n');
        if (!Platform.isWindows) {
          await Process.run('chmod', ['+x', file.path]);
        }
        return file.path;
      }

      final envGst = await makeFakeExe('override', 'gst-launch-1.0');
      final sideFfmpeg = await makeFakeExe('bundle', 'ffmpeg');
      final sideGst = await makeFakeExe('bundle', 'gst-launch-1.0');
      final pathGst = await makeFakeExe('pathbin', 'gst-launch-1.0');
      final emptyExeDir = Directory(p.join(root.path, 'empty-app'))
        ..createSync();

      expect(
        findDesktopGstLaunchExecutable(
          ffmpegExecutable: sideFfmpeg,
          executableDirectoryPath: emptyExeDir.path,
          environment: {
            'STITCHER_GST_LAUNCH': envGst,
            'PATH': p.dirname(pathGst),
          },
        ),
        envGst,
      );
      expect(
        findDesktopGstLaunchExecutable(
          ffmpegExecutable: sideFfmpeg,
          executableDirectoryPath: emptyExeDir.path,
          environment: {'PATH': p.dirname(pathGst)},
        ),
        sideGst,
      );
      expect(
        findDesktopGstLaunchExecutable(
          ffmpegExecutable: null,
          executableDirectoryPath: emptyExeDir.path,
          environment: {'PATH': p.dirname(pathGst)},
        ),
        pathGst,
      );
    },
  );

  test(
    'DbusWaylandScreenCastPortal negotiates CreateSession, SelectSources, Start and closes Session',
    () async {
      final transport = _FakeScreenCastTransport();
      final portal = DbusWaylandScreenCastPortal(
        transportFactory: () async => transport,
      );

      final session = await portal.startSession();
      expect(session.nodeId, 99);
      expect(
        session.sessionHandle,
        '/org/freedesktop/portal/desktop/session/test/s1',
      );
      expect(transport.closed, isFalse);

      final createCall = transport.calls.firstWhere(
        (c) => c.name == 'CreateSession',
      );
      final createOptions = (createCall.values.first as DBusDict)
          .asStringVariantDict();
      expect(createOptions['handle_token'], isA<DBusString>());
      expect(createOptions['session_handle_token'], isA<DBusString>());

      final selectCall = transport.calls.firstWhere(
        (c) => c.name == 'SelectSources',
      );
      expect(
        selectCall.values[0],
        DBusObjectPath('/org/freedesktop/portal/desktop/session/test/s1'),
      );
      final selectOptions = (selectCall.values[1] as DBusDict)
          .asStringVariantDict();
      expect(selectOptions['types'], const DBusUint32(3));
      expect(selectOptions['multiple'], const DBusBoolean(false));
      expect(selectOptions['cursor_mode'], const DBusUint32(2));

      final startCall = transport.calls.firstWhere((c) => c.name == 'Start');
      expect(startCall.values[1], const DBusString(''));

      // Close is idempotent and calls org.freedesktop.portal.Session.Close.
      await session.close();
      await session.close();
      final closeCalls = transport.calls
          .where(
            (c) =>
                c.interface == 'org.freedesktop.portal.Session' &&
                c.name == 'Close',
          )
          .toList();
      expect(closeCalls, hasLength(1));
      expect(
        closeCalls.single.path,
        DBusObjectPath('/org/freedesktop/portal/desktop/session/test/s1'),
      );
      expect(transport.closed, isTrue);
    },
  );

  test(
    'DbusWaylandScreenCastPortal handles pre-reply signals, cancel, and error cleanup',
    () async {
      // Signal emitted synchronously before CreateSession returns request handle.
      final earlyTransport = _FakeScreenCastTransport(emitBeforeReply: true);
      final earlyPortal = DbusWaylandScreenCastPortal(
        transportFactory: () async => earlyTransport,
      );
      final earlySession = await earlyPortal.startSession();
      expect(earlySession.nodeId, 99);
      await earlySession.close();

      // User cancels on Start (response == 1) -> live_capture_cancelled + Session.Close.
      final cancelTransport = _FakeScreenCastTransport(startResponseCode: 1);
      final cancelPortal = DbusWaylandScreenCastPortal(
        transportFactory: () async => cancelTransport,
      );
      await expectLater(
        cancelPortal.startSession(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_cancelled',
          ),
        ),
      );
      expect(
        cancelTransport.calls.any(
          (c) =>
              c.interface == 'org.freedesktop.portal.Session' &&
              c.name == 'Close',
        ),
        isTrue,
      );
      expect(cancelTransport.closed, isTrue);

      // Non-zero error on Start (response == 2) -> live_capture_failed + Session.Close.
      final errorTransport = _FakeScreenCastTransport(startResponseCode: 2);
      final errorPortal = DbusWaylandScreenCastPortal(
        transportFactory: () async => errorTransport,
      );
      await expectLater(
        errorPortal.startSession(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_failed',
          ),
        ),
      );
      expect(
        errorTransport.calls.any(
          (c) =>
              c.interface == 'org.freedesktop.portal.Session' &&
              c.name == 'Close',
        ),
        isTrue,
      );
      expect(errorTransport.closed, isTrue);
    },
  );

  test(
    'DbusWaylandScreenCastPortal handles DBusObjectPath session handles and all D-Bus error edge cases',
    () async {
      // session_handle returned as DBusObjectPath (in addition to DBusString).
      final objPathTransport = _FakeScreenCastTransport(
        sessionHandleAsObjectPath: true,
        nodeId: 123,
      );
      final objSession = await DbusWaylandScreenCastPortal(
        transportFactory: () async => objPathTransport,
      ).startSession();
      expect(objSession.nodeId, 123);
      expect(
        objSession.sessionHandle,
        '/org/freedesktop/portal/desktop/session/test/s1',
      );
      await objSession.close();

      // CreateSession cancel -> live_capture_cancelled (no Session.Close since no handle yet).
      final createCancel = _FakeScreenCastTransport(createResponseCode: 1);
      await expectLater(
        DbusWaylandScreenCastPortal(
          transportFactory: () async => createCancel,
        ).startSession(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_cancelled',
          ),
        ),
      );
      expect(createCancel.closed, isTrue);

      // SelectSources cancel -> live_capture_cancelled + Session.Close.
      final selectCancel = _FakeScreenCastTransport(selectResponseCode: 1);
      await expectLater(
        DbusWaylandScreenCastPortal(
          transportFactory: () async => selectCancel,
        ).startSession(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_cancelled',
          ),
        ),
      );
      expect(
        selectCancel.calls.any(
          (c) =>
              c.interface == 'org.freedesktop.portal.Session' &&
              c.name == 'Close',
        ),
        isTrue,
      );

      // SelectSources error (code 2) -> live_capture_failed + Session.Close.
      final selectError = _FakeScreenCastTransport(selectResponseCode: 2);
      await expectLater(
        DbusWaylandScreenCastPortal(
          transportFactory: () async => selectError,
        ).startSession(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_failed',
          ),
        ),
      );
      expect(
        selectError.calls.any(
          (c) =>
              c.interface == 'org.freedesktop.portal.Session' &&
              c.name == 'Close',
        ),
        isTrue,
      );

      // Missing/invalid session_handle, empty/malformed streams, invalid request handle,
      // malformed Response payload, signal stream onDone, signal stream onError, and timeout.
      for (final transport in [
        _FakeScreenCastTransport(omitSessionHandle: true),
        _FakeScreenCastTransport(invalidSessionHandle: true),
        _FakeScreenCastTransport(emptyStreams: true),
        _FakeScreenCastTransport(malformedStream: true),
        _FakeScreenCastTransport(invalidRequestHandle: true),
        _FakeScreenCastTransport(malformedResponseSignal: true),
        _FakeScreenCastTransport(closeStreamOnStart: true),
        _FakeScreenCastTransport(emitErrorOnStart: true),
        _FakeScreenCastTransport(neverRespond: true),
      ]) {
        await expectLater(
          DbusWaylandScreenCastPortal(
            transportFactory: () async => transport,
            methodTimeout: const Duration(milliseconds: 40),
            userPromptTimeout: const Duration(milliseconds: 40),
          ).startSession(),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'live_capture_failed',
            ),
          ),
        );
        expect(transport.closed, isTrue);
      }
    },
  );

  test(
    'Wayland live capture starts GStreamer PipeWire pipeline, stops via SIGINT, and closes portal session',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('stitcher-wl-');
      addTearDown(() => tempDir.delete(recursive: true));

      var sessionClosed = false;
      final portal = _FakeWaylandPortal(
        nodeId: 77,
        onClose: () async => sessionClosed = true,
      );

      late String startedExecutable;
      late List<String> startedArgs;
      late _FakeCaptureProcess fakeProcess;

      final service = DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: '/usr/bin/ffmpeg',
        gstLaunchExecutable: '/usr/bin/gst-launch-1.0',
        isWayland: true,
        waylandPortal: portal,
        temporaryDirectory: () async => tempDir,
        processStarter: (executable, arguments) async {
          startedExecutable = executable;
          startedArgs = arguments;
          final outputPath = arguments
              .firstWhere((arg) => arg.startsWith('location='))
              .substring('location='.length);
          fakeProcess = _FakeCaptureProcess(
            onKill: (signal) {
              if (signal == ProcessSignal.sigint) {
                File(
                  outputPath,
                ).writeAsBytesSync(const [0, 0, 0, 24, 102, 116, 121, 112]);
                fakeProcess.completeExit(0);
              }
            },
          );
          return fakeProcess;
        },
      );

      final handle = await service.start(
        options: const LiveCaptureOptions(
          maxDuration: Duration(seconds: 30),
          framesPerSecond: 24,
          maxWidth: 1280,
          maxHeight: 720,
        ),
      );

      expect(handle.backend, LiveCaptureBackend.linuxPipeWire);
      expect(startedExecutable, '/usr/bin/gst-launch-1.0');
      expect(
        startedArgs,
        containsAllInOrder([
          '-e',
          'pipewiresrc',
          'path=77',
          'do-timestamp=true',
          'keepalive-time=100',
          '!',
          'videoconvert',
          '!',
          'videorate',
          '!',
          'videoscale',
          'add-borders=false',
          '!',
          'video/x-raw,format=I420,width=[16,1280],height=[16,720],framerate=24/1',
          '!',
          'x264enc',
          'tune=zerolatency',
          'speed-preset=veryfast',
          '!',
          'mp4mux',
          '!',
          'filesink',
        ]),
      );
      expect(sessionClosed, isFalse);

      final media = await handle.stop();
      expect(fakeProcess.killSignals, [ProcessSignal.sigint]);
      expect(sessionClosed, isTrue);
      expect(media.mimeType, 'video/mp4');
      expect(await File(media.localPath).exists(), isTrue);
    },
  );

  test(
    'Wayland live capture probes GStreamer encoders with openh264/vp8 fallback and rejects missing plugins',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'stitcher-gst-enc-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      DesktopLiveCaptureService makeService(
        Set<String> availableElements,
        void Function(List<String> args)? onStart,
      ) => DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: null,
        gstLaunchExecutable: '/usr/bin/gst-launch-1.0',
        gstInspectExecutable: '/usr/bin/gst-inspect-1.0',
        isWayland: true,
        waylandPortal: _FakeWaylandPortal(nodeId: 42, onClose: () async {}),
        temporaryDirectory: () async => tempDir,
        processRunner: (_, args) async => ProcessResult(
          0,
          availableElements.contains(args.single) ? 0 : 1,
          '',
          '',
        ),
        processStarter: (_, args) async {
          onStart?.call(args);
          final out = args
              .firstWhere((a) => a.startsWith('location='))
              .substring('location='.length);
          late _FakeCaptureProcess proc;
          proc = _FakeCaptureProcess(
            onKill: (_) {
              File(out).writeAsBytesSync(const [1, 2, 3, 4]);
              proc.completeExit(0);
            },
          );
          return proc;
        },
      );

      // Missing pipewiresrc -> live_capture_unavailable.
      await expectLater(
        makeService({'mp4mux', 'x264enc'}, null).start(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_unavailable',
          ),
        ),
      );

      // Fallback from missing x264enc to openh264enc.
      late List<String> openh264Args;
      final openh264Handle = await makeService({
        'pipewiresrc',
        'mp4mux',
        'openh264enc',
      }, (args) => openh264Args = args).start();
      expect(openh264Args, contains('openh264enc'));
      expect(openh264Args, contains('mp4mux'));
      final openh264Media = await openh264Handle.stop();
      expect(openh264Media.mimeType, 'video/mp4');

      // Fallback from missing mp4mux to vp8enc + webmmux (video/webm).
      late List<String> vp8Args;
      final vp8Handle = await makeService({
        'pipewiresrc',
        'webmmux',
        'vp8enc',
      }, (args) => vp8Args = args).start();
      expect(
        vp8Args,
        containsAllInOrder(['vp8enc', 'deadline=1', '!', 'webmmux']),
      );
      final vp8Media = await vp8Handle.stop();
      expect(vp8Media.mimeType, 'video/webm');
      expect(vp8Media.localPath, endsWith('.webm'));

      // Missing all encoders -> live_capture_unavailable.
      await expectLater(
        makeService({'pipewiresrc'}, null).start(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_unavailable',
          ),
        ),
      );
    },
  );

  test(
    'Wayland live capture enforces bounded maxDuration via SIGINT and cleans up on cancel/spawn error',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('stitcher-wl-dur-');
      addTearDown(() => tempDir.delete(recursive: true));

      var closedCount = 0;
      final portal = _FakeWaylandPortal(
        nodeId: 55,
        onClose: () async => closedCount++,
      );

      late _FakeCaptureProcess fakeProcess;
      final service = DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: null,
        gstLaunchExecutable: '/usr/bin/gst-launch-1.0',
        isWayland: true,
        waylandPortal: portal,
        temporaryDirectory: () async => tempDir,
        processStarter: (_, arguments) async {
          final outputPath = arguments
              .firstWhere((arg) => arg.startsWith('location='))
              .substring('location='.length);
          fakeProcess = _FakeCaptureProcess(
            onKill: (signal) {
              if (signal == ProcessSignal.sigint) {
                File(outputPath).writeAsBytesSync(const [1, 2, 3, 4]);
                fakeProcess.completeExit(0);
              }
            },
          );
          return fakeProcess;
        },
      );

      final handle = await service.start(
        options: const LiveCaptureOptions(
          maxDuration: Duration(milliseconds: 40),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(fakeProcess.killSignals, [ProcessSignal.sigint]);
      expect(closedCount, 1);

      // Subsequent stop() must not send duplicate SIGINT and returns the file.
      final media = await handle.stop();
      expect(fakeProcess.killSignals, [ProcessSignal.sigint]);
      expect(await File(media.localPath).exists(), isTrue);

      // Cancel deletes output and closes portal session.
      var cancelSessionClosed = false;
      late _FakeCaptureProcess cancelProcess;
      late String cancelOutput;
      final cancelService = DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: null,
        gstLaunchExecutable: '/usr/bin/gst-launch-1.0',
        isWayland: true,
        waylandPortal: _FakeWaylandPortal(
          nodeId: 56,
          onClose: () async => cancelSessionClosed = true,
        ),
        temporaryDirectory: () async => tempDir,
        processStarter: (_, arguments) async {
          cancelOutput = arguments
              .firstWhere((arg) => arg.startsWith('location='))
              .substring('location='.length);
          File(cancelOutput).writeAsBytesSync(const [9, 9]);
          cancelProcess = _FakeCaptureProcess(
            onKill: (_) => cancelProcess.completeExit(1),
          );
          return cancelProcess;
        },
      );
      final cancelHandle = await cancelService.start();
      await cancelHandle.cancel();
      expect(cancelProcess.killSignals, [ProcessSignal.sigterm]);
      expect(cancelSessionClosed, isTrue);
      expect(await File(cancelOutput).exists(), isFalse);
      // Calling stop() after cancel() surfaces live_capture_cancelled.
      await expectLater(
        cancelHandle.stop(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_cancelled',
          ),
        ),
      );

      // Spawn error closes the portal session.
      var spawnErrorClosed = false;
      final spawnFailService = DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: null,
        gstLaunchExecutable: '/usr/bin/gst-launch-1.0',
        isWayland: true,
        waylandPortal: _FakeWaylandPortal(
          nodeId: 57,
          onClose: () async => spawnErrorClosed = true,
        ),
        temporaryDirectory: () async => tempDir,
        processStarter: (_, __) async =>
            throw const ProcessException('gst-launch-1.0', [], 'not found'),
      );
      await expectLater(
        spawnFailService.start(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_failed',
          ),
        ),
      );
      expect(spawnErrorClosed, isTrue);
    },
  );

  test(
    'Windows live capture stops gracefully via FFmpeg stdin q\\n and falls back to kill on timeout',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('stitcher-win-');
      addTearDown(() => tempDir.delete(recursive: true));

      late List<String> gdiArgs;
      late _FakeCaptureProcess gdiProcess;
      final gdiService = DesktopLiveCaptureService(
        platform: StitchPlatform.windows,
        ffmpegExecutable: r'C:\ffmpeg\ffmpeg.exe',
        temporaryDirectory: () async => tempDir,
        processStarter: (_, arguments) async {
          gdiArgs = arguments;
          final outputPath = arguments.last;
          gdiProcess = _FakeCaptureProcess(
            onStdinClosed: (stdinText) {
              if (stdinText == 'q\n') {
                File(outputPath).writeAsBytesSync(const [1, 2, 3, 4, 5]);
                gdiProcess.completeExit(0);
              }
            },
          );
          return gdiProcess;
        },
      );

      final handle = await gdiService.start(
        options: const LiveCaptureOptions(
          maxDuration: Duration(seconds: 10),
          framesPerSecond: 30,
          maxWidth: 1920,
          maxHeight: 1080,
        ),
      );
      expect(handle.backend, LiveCaptureBackend.ffmpegFallback);
      expect(
        gdiArgs,
        containsAllInOrder([
          '-f',
          'gdigrab',
          '-framerate',
          '30',
          '-i',
          'desktop',
          '-vf',
          "scale='min(iw,1920)':'min(ih,1080)':force_original_aspect_ratio=decrease,"
              'scale=trunc(iw/2)*2:trunc(ih/2)*2',
        ]),
      );

      final media = await handle.stop();
      expect(gdiProcess.stdinText, 'q\n');
      expect(gdiProcess.stdinFlushed, isTrue);
      expect(gdiProcess.stdinClosed, isTrue);
      expect(gdiProcess.killSignals, isEmpty);
      expect(await File(media.localPath).exists(), isTrue);

      // ddagrab mode passes filter_complex and reports windowsGraphicsCapture.
      late List<String> ddaArgs;
      late _FakeCaptureProcess ddaProcess;
      final ddaService = DesktopLiveCaptureService(
        platform: StitchPlatform.windows,
        ffmpegExecutable: r'C:\ffmpeg\ffmpeg.exe',
        windowsCaptureInput: WindowsCaptureInput.ddagrab,
        ddagrabStartupProbe: const Duration(milliseconds: 20),
        temporaryDirectory: () async => tempDir,
        processStarter: (_, arguments) async {
          ddaArgs = arguments;
          final outputPath = arguments.last;
          ddaProcess = _FakeCaptureProcess(
            onStdinClosed: (_) {
              File(outputPath).writeAsBytesSync(const [1, 2, 3]);
              ddaProcess.completeExit(0);
            },
          );
          return ddaProcess;
        },
      );
      final ddaHandle = await ddaService.start();
      expect(ddaHandle.backend, LiveCaptureBackend.windowsGraphicsCapture);
      expect(
        ddaArgs,
        containsAllInOrder([
          '-filter_complex',
          "ddagrab=framerate=30,hwdownload,format=bgra,"
              "scale='min(iw,1920)':'min(ih,1080)':force_original_aspect_ratio=decrease,"
              'scale=trunc(iw/2)*2:trunc(ih/2)*2',
        ]),
      );
      await ddaHandle.stop();

      // ddagrab exiting early falls back automatically to gdigrab.
      var ddaFallbackLaunchCount = 0;
      final ddaFallbackService = DesktopLiveCaptureService(
        platform: StitchPlatform.windows,
        ffmpegExecutable: r'C:\ffmpeg\ffmpeg.exe',
        windowsCaptureInput: WindowsCaptureInput.ddagrab,
        ddagrabStartupProbe: const Duration(milliseconds: 50),
        temporaryDirectory: () async => tempDir,
        processStarter: (_, arguments) async {
          ddaFallbackLaunchCount += 1;
          if (ddaFallbackLaunchCount == 1) {
            expect(arguments, contains('-filter_complex'));
            return _FakeCaptureProcess()..completeExit(1);
          }
          expect(arguments, contains('gdigrab'));
          final out = arguments.last;
          late _FakeCaptureProcess proc;
          proc = _FakeCaptureProcess(
            onStdinClosed: (_) {
              File(out).writeAsBytesSync(const [7, 8, 9]);
              proc.completeExit(0);
            },
          );
          return proc;
        },
      );
      final fallbackHandle = await ddaFallbackService.start();
      expect(ddaFallbackLaunchCount, 2);
      expect(fallbackHandle.backend, LiveCaptureBackend.ffmpegFallback);
      await fallbackHandle.stop();

      // Timeout fallback kills process if 'q\n' does not exit within stopTimeout.
      late _FakeCaptureProcess hungProcess;
      final timeoutService = DesktopLiveCaptureService(
        platform: StitchPlatform.windows,
        ffmpegExecutable: r'C:\ffmpeg\ffmpeg.exe',
        temporaryDirectory: () async => tempDir,
        stopTimeout: const Duration(milliseconds: 40),
        processStarter: (_, __) async {
          hungProcess = _FakeCaptureProcess();
          return hungProcess;
        },
      );
      final hungHandle = await timeoutService.start();
      await expectLater(
        hungHandle.stop(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_failed',
          ),
        ),
      );
      expect(hungProcess.stdinText, 'q\n');
      expect(hungProcess.killSignals, [ProcessSignal.sigterm]);

      // Broken stdin (e.g. FFmpeg already exited at -t) is swallowed cleanly.
      late _FakeCaptureProcess exitedProcess;
      final exitedService = DesktopLiveCaptureService(
        platform: StitchPlatform.windows,
        ffmpegExecutable: r'C:\ffmpeg\ffmpeg.exe',
        temporaryDirectory: () async => tempDir,
        processStarter: (_, arguments) async {
          File(arguments.last).writeAsBytesSync(const [1, 2, 3]);
          exitedProcess = _FakeCaptureProcess(throwOnStdinFlush: true)
            ..completeExit(0);
          return exitedProcess;
        },
      );
      final exitedHandle = await exitedService.start();
      final exitedMedia = await exitedHandle.stop();
      expect(await File(exitedMedia.localPath).exists(), isTrue);

      // Windows cancel() terminates immediately without writing 'q\n' and deletes output.
      late _FakeCaptureProcess winCancelProcess;
      late String winCancelOutput;
      final winCancelService = DesktopLiveCaptureService(
        platform: StitchPlatform.windows,
        ffmpegExecutable: r'C:\ffmpeg\ffmpeg.exe',
        temporaryDirectory: () async => tempDir,
        processStarter: (_, arguments) async {
          winCancelOutput = arguments.last;
          File(winCancelOutput).writeAsBytesSync(const [1, 2]);
          winCancelProcess = _FakeCaptureProcess(
            onKill: (_) => winCancelProcess.completeExit(1),
          );
          return winCancelProcess;
        },
      );
      final winCancelHandle = await winCancelService.start();
      await winCancelHandle.cancel();
      expect(winCancelProcess.stdinText, isEmpty);
      expect(winCancelProcess.killSignals, [ProcessSignal.sigterm]);
      expect(await File(winCancelOutput).exists(), isFalse);
      await expectLater(
        winCancelHandle.stop(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_cancelled',
          ),
        ),
      );
    },
  );

  test(
    'Linux X11 live capture uses aspect-preserving even scale, stops via stdin q\\n, and enforces audio/concurrency guards',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('stitcher-x11-');
      addTearDown(() => tempDir.delete(recursive: true));

      late List<String> x11Args;
      late _FakeCaptureProcess x11Process;
      final service = DesktopLiveCaptureService(
        platform: StitchPlatform.linux,
        ffmpegExecutable: '/usr/bin/ffmpeg',
        gstLaunchExecutable: '/usr/bin/gst-launch-1.0',
        environment: const {'DISPLAY': ':99.0'},
        temporaryDirectory: () async => tempDir,
        processStarter: (_, arguments) async {
          x11Args = arguments;
          final outputPath = arguments.last;
          x11Process = _FakeCaptureProcess(
            onStdinClosed: (stdinText) {
              if (stdinText == 'q\n') {
                File(outputPath).writeAsBytesSync(const [1, 2, 3, 4]);
                x11Process.completeExit(0);
              }
            },
          );
          return x11Process;
        },
      );

      // Audio capture is explicitly rejected with live_capture_audio_unsupported.
      await expectLater(
        service.start(options: const LiveCaptureOptions(includeAudio: true)),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_audio_unsupported',
          ),
        ),
      );

      final handle = await service.start(
        options: const LiveCaptureOptions(
          framesPerSecond: 25,
          maxWidth: 801,
          maxHeight: 601,
        ),
      );
      expect(handle.backend, LiveCaptureBackend.ffmpegFallback);
      expect(
        x11Args,
        containsAllInOrder([
          '-f',
          'x11grab',
          '-framerate',
          '25',
          '-i',
          ':99.0',
          '-vf',
          "scale='min(iw,800)':'min(ih,600)':force_original_aspect_ratio=decrease,"
              'scale=trunc(iw/2)*2:trunc(ih/2)*2',
        ]),
      );

      // Single active session guard blocks overlapping starts.
      await expectLater(
        service.start(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_in_progress',
          ),
        ),
      );

      final media = await handle.stop();
      expect(x11Process.stdinText, 'q\n');
      expect(x11Process.stdinFlushed, isTrue);
      expect(x11Process.stdinClosed, isTrue);
      expect(x11Process.killSignals, isEmpty);
      expect(await File(media.localPath).exists(), isTrue);
    },
  );

  test('device mockup catalog exposes all four procedural presets', () {
    const catalog = DesktopDeviceMockupCatalogService();
    expect(catalog.definitions.map((d) => d.id).toList(), const [
      'phone-portrait',
      'tablet-landscape',
      'browser-window',
      'desktop-laptop',
    ]);
    for (final definition in catalog.definitions) {
      expect(definition.assetPath, isNull);
      expect(definition.frameWidth, greaterThan(0));
      expect(definition.frameHeight, greaterThan(0));
      expect(definition.screenWidth, greaterThan(0));
      expect(definition.screenHeight, greaterThan(0));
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

  test(
    'ConfigurableDesktopCloudSyncService enforces security, runs loopback sync, clears cleanly, and redacts secrets',
    () async {
      final server = await _LoopbackAdvancedServer.start();
      addTearDown(server.close);
      final root = await Directory.systemTemp.createTemp(
        'stitcher-configurable-cloud-',
      );
      addTearDown(() => root.delete(recursive: true));
      final source = Directory(p.join(root.path, 'source'))..createSync();
      await File(
        p.join(source.path, 'project.json'),
      ).writeAsString('{"version":1}');
      final destination = Directory(p.join(root.path, 'destination'));

      final prodService = ConfigurableDesktopCloudSyncService();
      expect(prodService.isConfigured, isFalse);
      expect(prodService.configuredEndpoint, isNull);
      expect(prodService.hasBearerToken, isFalse);

      await expectLater(
        prodService.pushProject(
          projectId: 'project-cfg-1',
          projectDirectory: source.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_unconfigured',
          ),
        ),
      );
      await expectLater(
        prodService.pullProject(
          projectId: 'project-cfg-1',
          projectDirectory: destination.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_unconfigured',
          ),
        ),
      );

      for (final invalidUri in [
        Uri.parse('http://127.0.0.1:8080/api'),
        Uri.parse('ftp://sync.example.test/api'),
        Uri.parse('https:///api'),
        Uri.parse('https://user:url-secret@sync.example.test/api'),
      ]) {
        expect(
          () => prodService.configure(
            endpoint: invalidUri,
            bearerToken: 'valid-token',
          ),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'cloud_sync_invalid_endpoint',
            ),
          ),
        );
      }

      for (final invalidToken in ['', '   \t\n  ', 'line1\nline2']) {
        expect(
          () => prodService.configure(
            endpoint: Uri.parse('https://sync.example.test/api'),
            bearerToken: invalidToken,
          ),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'cloud_sync_invalid_token',
            ),
          ),
        );
      }

      const prodSecret = 'prod-cloud-secret-987';
      final validHttps = Uri.parse('https://sync.example.test/api');
      prodService.configure(endpoint: validHttps, bearerToken: prodSecret);
      expect(prodService.isConfigured, isTrue);
      expect(prodService.configuredEndpoint, validHttps);
      expect(prodService.hasBearerToken, isTrue);
      expect(prodService.toString(), isNot(contains(prodSecret)));

      // Failed subsequent configure preserves existing valid configuration.
      expect(
        () => prodService.configure(
          endpoint: Uri.parse('http://insecure.example.test/api'),
          bearerToken: 'other-secret',
        ),
        throwsA(isA<PlatformServiceException>()),
      );
      expect(prodService.isConfigured, isTrue);
      expect(prodService.configuredEndpoint, validHttps);

      // Loopback test seam still rejects empty host, userInfo, and blank tokens.
      final testService = ConfigurableDesktopCloudSyncService.forTesting();
      expect(
        () => testService.configure(
          endpoint: Uri.parse('http://user:pass@127.0.0.1:8080/api'),
          bearerToken: 'token',
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_invalid_endpoint',
          ),
        ),
      );
      expect(
        () => testService.configure(
          endpoint: server.endpoint,
          bearerToken: '   ',
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_invalid_token',
          ),
        ),
      );

      const loopbackToken = 'loopback-cloud-token-xyz';
      server.expectedBearerToken = loopbackToken;
      testService.configure(
        endpoint: server.endpoint,
        bearerToken: '  $loopbackToken  ',
      );
      expect(testService.isConfigured, isTrue);
      expect(testService.configuredEndpoint, server.endpoint);
      expect(testService.hasBearerToken, isTrue);
      expect(testService.toString(), isNot(contains(loopbackToken)));

      final configObject = CloudSyncEndpointConfig(
        endpoint: Uri.parse('https://alice:url-secret@sync.example.test/api'),
        bearerToken: loopbackToken,
      );
      expect(configObject.toString(), isNot(contains(loopbackToken)));
      expect(configObject.toString(), isNot(contains('url-secret')));

      final directHttp = HttpProjectCloudSyncService(
        endpoint: validHttps,
        bearerToken: loopbackToken,
      );
      expect(directHttp.toString(), isNot(contains(loopbackToken)));

      final pushed = await testService.pushProject(
        projectId: 'project-cfg-1',
        projectDirectory: source.path,
      );
      expect(pushed.uploaded, isTrue);
      expect(
        server.receivedAuthorizations,
        everyElement('Bearer $loopbackToken'),
      );

      final pulled = await testService.pullProject(
        projectId: 'project-cfg-1',
        projectDirectory: destination.path,
      );
      expect(pulled.uploaded, isFalse);
      expect(
        await File(p.join(destination.path, 'project.json')).readAsString(),
        '{"version":1}',
      );

      testService.clearConfiguration();
      expect(testService.isConfigured, isFalse);
      expect(testService.configuredEndpoint, isNull);
      expect(testService.hasBearerToken, isFalse);
      await expectLater(
        testService.pushProject(
          projectId: 'project-cfg-1',
          projectDirectory: source.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_unconfigured',
          ),
        ),
      );
    },
  );

  test(
    'ConfigurableDesktopPluginCatalogService enforces security, runs loopback install, clears cleanly, and redacts secrets',
    () async {
      final server = await _LoopbackAdvancedServer.start();
      addTearDown(server.close);
      final root = await Directory.systemTemp.createTemp(
        'stitcher-configurable-plugin-',
      );
      addTearDown(() => root.delete(recursive: true));

      final artifact = <int>[10, 20, 30, 40];
      server.pluginArtifact = artifact;
      server.pluginCatalog = jsonEncode([
        {
          'id': 'cfg.plugin',
          'name': 'ConfigurablePlugin',
          'version': '2.0.0',
          'artifactUri': '${server.endpoint}/artifact.plugin',
          'artifactSha256': sha256.convert(artifact).toString(),
          'permissions': ['project.read'],
        },
      ]);

      final installDir = Directory(p.join(root.path, 'plugins'));
      final prodService = ConfigurableDesktopPluginCatalogService(
        installDirectory: installDir,
      );
      expect(prodService.isConfigured, isFalse);
      expect(prodService.configuredCatalogUri, isNull);
      expect(prodService.hasBearerToken, isFalse);

      await expectLater(
        prodService.discover(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_unconfigured',
          ),
        ),
      );

      for (final invalidUri in [
        Uri.parse('http://127.0.0.1:8080/catalog.json'),
        Uri.parse('https:///catalog.json'),
        Uri.parse('https://user:url-secret@plugins.example.test/catalog.json'),
      ]) {
        expect(
          () => prodService.configure(
            catalogUri: invalidUri,
            bearerToken: 'valid-token',
          ),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'plugin_catalog_invalid_uri',
            ),
          ),
        );
      }

      for (final invalidToken in ['', '   \n\t', 'bad\rtoken']) {
        expect(
          () => prodService.configure(
            catalogUri: Uri.parse('https://plugins.example.test/catalog.json'),
            bearerToken: invalidToken,
          ),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'plugin_catalog_invalid_token',
            ),
          ),
        );
      }

      // Direct HttpPluginCatalogService also requires bearer token in production.
      final unauthProdHttp = HttpPluginCatalogService(
        catalogUri: Uri.parse('https://plugins.example.test/catalog.json'),
        installDirectory: installDir,
      );
      expect(unauthProdHttp.isConfigured, isFalse);
      await expectLater(
        unauthProdHttp.discover(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_unconfigured',
          ),
        ),
      );

      const directSecret = 'direct-catalog-secret-456';
      final authProdHttp = HttpPluginCatalogService(
        catalogUri: Uri.parse('https://plugins.example.test/catalog.json'),
        installDirectory: installDir,
        bearerToken: directSecret,
      );
      expect(authProdHttp.isConfigured, isTrue);
      expect(authProdHttp.toString(), isNot(contains(directSecret)));

      const loopbackToken = 'loopback-plugin-token-abc';
      server.expectedBearerToken = loopbackToken;
      final testService = ConfigurableDesktopPluginCatalogService.forTesting(
        installDirectoryProvider: () async => installDir,
      );
      final catalogUri = Uri.parse('${server.endpoint}/catalog');
      testService.configure(
        catalogUri: catalogUri,
        bearerToken: ' $loopbackToken ',
      );
      expect(testService.isConfigured, isTrue);
      expect(testService.configuredCatalogUri, catalogUri);
      expect(testService.hasBearerToken, isTrue);
      expect(testService.toString(), isNot(contains(loopbackToken)));

      final configObject = PluginCatalogEndpointConfig(
        catalogUri: Uri.parse(
          'https://bob:url-secret@plugins.example.test/catalog.json',
        ),
        bearerToken: loopbackToken,
      );
      expect(configObject.toString(), isNot(contains(loopbackToken)));
      expect(configObject.toString(), isNot(contains('url-secret')));

      final manifests = await testService.discover();
      expect(manifests, hasLength(1));
      final installed = await testService.install(manifests.single);
      expect(await File(installed.localPath).readAsBytes(), artifact);
      expect(p.isWithin(installDir.path, installed.localPath), isTrue);
      expect(
        server.receivedAuthorizations,
        equals(['Bearer $loopbackToken', 'Bearer $loopbackToken']),
      );

      testService.clearConfiguration();
      expect(testService.isConfigured, isFalse);
      expect(testService.configuredCatalogUri, isNull);
      expect(testService.hasBearerToken, isFalse);
      await expectLater(
        testService.discover(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_unconfigured',
          ),
        ),
      );
      await expectLater(
        testService.install(manifests.single),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_unconfigured',
          ),
        ),
      );
    },
  );

  test(
    'createDesktopPlatformServices wires runtime-configurable cloud and plugin services',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'stitcher-desktop-bundle-',
      );
      addTearDown(() => root.delete(recursive: true));

      final bundle = createDesktopPlatformServices(
        StitchPlatform.linux,
        documentsDirectory: () async => root,
      );

      expect(
        bundle.cloudSyncService,
        isA<ConfigurableProjectCloudSyncService>(),
      );
      expect(
        bundle.pluginCatalogService,
        isA<ConfigurablePluginCatalogService>(),
      );
      expect(bundle.supports(PlatformCapability.canCloudSync), isFalse);
      expect(bundle.supports(PlatformCapability.canInstallPlugins), isFalse);

      final cloud =
          bundle.cloudSyncService! as ConfigurableProjectCloudSyncService;
      final plugins =
          bundle.pluginCatalogService! as ConfigurablePluginCatalogService;

      cloud.configure(
        endpoint: Uri.parse('https://sync.example.test/api'),
        bearerToken: 'sync-secret',
      );
      plugins.configure(
        catalogUri: Uri.parse('https://plugins.example.test/catalog.json'),
        bearerToken: 'plugin-secret',
      );

      expect(bundle.supports(PlatformCapability.canCloudSync), isTrue);
      expect(bundle.supports(PlatformCapability.canInstallPlugins), isTrue);

      cloud.clearConfiguration();
      plugins.clearConfiguration();

      expect(bundle.supports(PlatformCapability.canCloudSync), isFalse);
      expect(bundle.supports(PlatformCapability.canInstallPlugins), isFalse);
      await bundle.dispose();
    },
  );

  test(
    'cloud sync and plugin catalog block HTTP redirects (followRedirects == false)',
    () async {
      final server = await _LoopbackAdvancedServer.start();
      addTearDown(server.close);
      final root = await Directory.systemTemp.createTemp('stitcher-redirect-');
      addTearDown(() => root.delete(recursive: true));
      final source = Directory(p.join(root.path, 'source'))..createSync();
      await File(
        p.join(source.path, 'project.json'),
      ).writeAsString('{"version":1}');
      final destination = Directory(p.join(root.path, 'dest'));

      final cloud = HttpProjectCloudSyncService.forTesting(
        endpoint: server.endpoint,
      );
      server.redirectStatus = HttpStatus.found;
      await expectLater(
        cloud.pushProject(
          projectId: 'proj-redir',
          projectDirectory: source.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_redirect_blocked',
          ),
        ),
      );
      await expectLater(
        cloud.pullProject(
          projectId: 'proj-redir',
          projectDirectory: destination.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_redirect_blocked',
          ),
        ),
      );

      final plugins = HttpPluginCatalogService.forTesting(
        catalogUri: Uri.parse('${server.endpoint}/catalog'),
        installDirectory: Directory(p.join(root.path, 'plugins')),
      );
      await expectLater(
        plugins.discover(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_redirect_blocked',
          ),
        ),
      );
      await expectLater(
        plugins.install(
          PluginManifest(
            id: 'redir.plugin',
            name: 'RedirPlugin',
            version: '1.0.0',
            artifactUri: Uri.parse('${server.endpoint}/artifact.plugin'),
            artifactSha256: 'a' * 64,
          ),
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_redirect_blocked',
          ),
        ),
      );
    },
  );

  test(
    'production cloud sync and plugin catalog block SSRF hosts, private IPs, and DNS rebinding',
    () async {
      final root = await Directory.systemTemp.createTemp('stitcher-ssrf-');
      addTearDown(() => root.delete(recursive: true));
      final source = Directory(p.join(root.path, 'source'))..createSync();
      await File(
        p.join(source.path, 'project.json'),
      ).writeAsString('{"version":1}');

      for (final blockedHost in const [
        'localhost',
        'sub.localhost',
        'printer.local',
        'metadata.internal',
        '127.0.0.1',
        '10.0.0.1',
        '100.64.0.1',
        '169.254.169.254',
        '172.16.0.1',
        '192.168.1.1',
        '[::1]',
        '[fe80::1]',
        '[fc00::1]',
        '[::ffff:127.0.0.1]',
      ]) {
        final cloud = HttpProjectCloudSyncService(
          endpoint: Uri.parse('https://$blockedHost/api'),
          bearerToken: 'token',
        );
        expect(
          cloud.isConfigured,
          isFalse,
          reason: 'cloud must block SSRF host $blockedHost',
        );
        await cloud.dispose();

        final plugins = HttpPluginCatalogService(
          catalogUri: Uri.parse('https://$blockedHost/catalog.json'),
          installDirectory: root,
          bearerToken: 'token',
        );
        expect(
          plugins.isConfigured,
          isFalse,
          reason: 'plugins must block SSRF host $blockedHost',
        );
        await plugins.dispose();
      }

      // DNS rebinding to link-local IMDS address is blocked at request time.
      final rebindCloud = HttpProjectCloudSyncService(
        endpoint: Uri.parse('https://sync.example.test/api'),
        bearerToken: 'token',
        dnsLookup: (_) async => [InternetAddress('169.254.169.254')],
      );
      addTearDown(rebindCloud.dispose);
      expect(rebindCloud.isConfigured, isTrue);
      await expectLater(
        rebindCloud.pushProject(
          projectId: 'proj-rebind',
          projectDirectory: source.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_host_blocked',
          ),
        ),
      );

      final rebindPlugin = HttpPluginCatalogService(
        catalogUri: Uri.parse('https://plugins.example.test/catalog.json'),
        installDirectory: root,
        bearerToken: 'token',
        dnsLookup: (_) async => [InternetAddress('10.0.0.5')],
      );
      addTearDown(rebindPlugin.dispose);
      await expectLater(
        rebindPlugin.discover(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_host_blocked',
          ),
        ),
      );

      // DNS resolution SocketException maps to typed network failure.
      final dnsFailPlugin = HttpPluginCatalogService(
        catalogUri: Uri.parse('https://plugins.example.test/catalog.json'),
        installDirectory: root,
        bearerToken: 'token',
        dnsLookup: (_) async => throw const SocketException('NXDOMAIN'),
      );
      addTearDown(dnsFailPlugin.dispose);
      await expectLater(
        dnsFailPlugin.discover(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_network_failed',
          ),
        ),
      );
    },
  );

  test(
    'cloud sync filters disposable paths, performs atomic recovery pulls, and rejects bad manifests/symlinks/HTTP errors',
    () async {
      final server = await _LoopbackAdvancedServer.start();
      addTearDown(server.close);
      final root = await Directory.systemTemp.createTemp('stitcher-atomic-');
      addTearDown(() => root.delete(recursive: true));

      final source = Directory(p.join(root.path, 'source'))..createSync();
      await File(
        p.join(source.path, 'project.json'),
      ).writeAsString('{"version":2}');
      await Directory(p.join(source.path, 'sources')).create();
      await File(
        p.join(source.path, 'sources', 'frame.bin'),
      ).writeAsString('frame-data');
      // Disposable directories and temp files must NOT be uploaded.
      for (final disposable in const [
        'previews/preview.png',
        'exports/out.png',
        'thumbnails/thumb.png',
        'project.json.tmp',
        '.stitcher-temp',
      ]) {
        final f = File(p.join(source.path, disposable));
        await f.parent.create(recursive: true);
        await f.writeAsString('ignore');
      }

      final service = HttpProjectCloudSyncService.forTesting(
        endpoint: server.endpoint,
      );
      await service.pushProject(
        projectId: 'proj-atomic',
        projectDirectory: source.path,
      );
      expect(
        server.files.keys,
        unorderedEquals([
          '/api/projects/proj-atomic/files/project.json',
          '/api/projects/proj-atomic/files/sources/frame.bin',
        ]),
      );

      // Existing destination has project.json v1 -> pull preserves v1 in project.json.recovery.
      final dest = Directory(p.join(root.path, 'dest'))..createSync();
      final destDoc = File(p.join(dest.path, 'project.json'))
        ..writeAsStringSync('{"version":1}');
      final destRecovery = File(p.join(dest.path, 'project.json.recovery'))
        ..writeAsStringSync('{"version":0}');

      // Corrupt pull leaves BOTH project.json and project.json.recovery intact and cleans staging dir.
      server.corruptFiles = true;
      await expectLater(
        service.pullProject(
          projectId: 'proj-atomic',
          projectDirectory: dest.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_digest_mismatch',
          ),
        ),
      );
      expect(await destDoc.readAsString(), '{"version":1}');
      expect(await destRecovery.readAsString(), '{"version":0}');
      expect(
        root.listSync().where(
          (e) => p.basename(e.path).contains('.stitcher-pull-'),
        ),
        isEmpty,
      );

      // Clean pull updates project.json to v2 and moves prior v1 into project.json.recovery.
      server.corruptFiles = false;
      await service.pullProject(
        projectId: 'proj-atomic',
        projectDirectory: dest.path,
      );
      expect(await destDoc.readAsString(), '{"version":2}');
      expect(await destRecovery.readAsString(), '{"version":1}');

      // Pull rejects symlinked target files on POSIX.
      if (!Platform.isWindows) {
        final symlinkDest = Directory(p.join(root.path, 'symdest'))
          ..createSync();
        final outside = File(p.join(root.path, 'secret.txt'))
          ..writeAsStringSync('secret');
        await Link(
          p.join(symlinkDest.path, 'project.json'),
        ).create(outside.path);
        await expectLater(
          service.pullProject(
            projectId: 'proj-atomic',
            projectDirectory: symlinkDest.path,
          ),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'cloud_sync_symlink_rejected',
            ),
          ),
        );
      }

      // Manifest path & structural rejections.
      for (final badPath in const ['/etc/passwd', r'C:evil.txt', r'a\b.txt']) {
        server.manifest = jsonEncode({
          'files': [
            {'path': badPath, 'sha256': 'a' * 64},
            {'path': 'project.json', 'sha256': 'a' * 64},
          ],
        });
        await expectLater(
          service.pullProject(
            projectId: 'proj-atomic',
            projectDirectory: dest.path,
          ),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'cloud_sync_path_invalid',
            ),
          ),
        );
      }

      // Missing project.json in manifest -> cloud_sync_manifest_invalid.
      server.manifest = jsonEncode({
        'files': [
          {'path': 'sources/only.bin', 'sha256': 'a' * 64},
        ],
      });
      await expectLater(
        service.pullProject(
          projectId: 'proj-atomic',
          projectDirectory: dest.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_manifest_invalid',
          ),
        ),
      );

      // Malformed JSON and oversized manifest responses.
      server.manifest = '{not-valid-json';
      await expectLater(
        service.pullProject(
          projectId: 'proj-atomic',
          projectDirectory: dest.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_response_invalid',
          ),
        ),
      );

      server.manifest = '{"files":[${' ' * 128}]}';
      final tinyJsonClient = HttpProjectCloudSyncService.forTesting(
        endpoint: server.endpoint,
        maxJsonBytes: 32,
      );
      await expectLater(
        tinyJsonClient.pullProject(
          projectId: 'proj-atomic',
          projectDirectory: dest.path,
        ),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'cloud_sync_response_too_large',
          ),
        ),
      );

      // HTTP 401/500 error status handling.
      for (final status in const [
        HttpStatus.unauthorized,
        HttpStatus.forbidden,
        HttpStatus.internalServerError,
      ]) {
        server.overrideStatus = status;
        await expectLater(
          service.pullProject(
            projectId: 'proj-atomic',
            projectDirectory: dest.path,
          ),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'cloud_sync_request_failed',
            ),
          ),
        );
      }
      server.overrideStatus = null;
    },
  );

  test(
    'mid-stream download cancellation cleans staging files and plugins support listInstalled/uninstall while unconfigured',
    () async {
      final server = await _LoopbackAdvancedServer.start();
      addTearDown(server.close);
      final root = await Directory.systemTemp.createTemp('stitcher-plugins-');
      addTearDown(() => root.delete(recursive: true));

      final artifactA = List<int>.generate(256, (i) => i % 256);
      final artifactB = <int>[9, 8, 7, 6];
      server.pluginArtifact = artifactA;
      server.pluginCatalog = jsonEncode([
        {
          'id': 'alpha.plugin',
          'name': 'AlphaPlugin',
          'version': '1.0.0',
          'artifactUri': '${server.endpoint}/artifact.plugin',
          'artifactSha256': sha256.convert(artifactA).toString(),
          'permissions': ['project.read'],
        },
        {
          'id': 'beta.plugin',
          'name': 'BetaPlugin',
          'version': '2.1.0',
          'artifactUri': '${server.endpoint}/artifact-b.plugin',
          'artifactSha256': sha256.convert(artifactB).toString(),
          'permissions': <String>[],
        },
      ]);
      server.extraFiles['/api/artifact-b.plugin'] = artifactB;

      final installDir = Directory(p.join(root.path, 'plugins'));
      final catalog = ConfigurableDesktopPluginCatalogService.forTesting(
        installDirectory: installDir,
      );
      catalog.configure(
        catalogUri: Uri.parse('${server.endpoint}/catalog'),
        bearerToken: 'tok',
      );
      final manifests = await catalog.discover();
      expect(manifests, hasLength(2));

      // Mid-stream cancellation during artifact download cleans up .tmp file.
      final midToken = ServiceCancellationToken();
      final firstChunkSent = Completer<void>();
      server.onFirstChunkSent = firstChunkSent;
      server.slowChunkDelay = const Duration(milliseconds: 25);
      final slowInstall = catalog.install(
        manifests.first,
        cancellationToken: midToken,
      );
      await firstChunkSent.future.timeout(const Duration(seconds: 2));
      midToken.cancel();
      await expectLater(
        slowInstall,
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_cancelled',
          ),
        ),
      );
      expect(
        File(
          p.join(
            installDir.path,
            'alpha.plugin',
            '1.0.0',
            'plugin.artifact.tmp',
          ),
        ).existsSync(),
        isFalse,
      );
      server.onFirstChunkSent = null;
      server.slowChunkDelay = Duration.zero;

      // Install both plugins, then clear remote configuration.
      await catalog.install(manifests[0]);
      await catalog.install(manifests[1]);
      catalog.clearConfiguration();
      expect(catalog.isConfigured, isFalse);

      // listInstalled and uninstall still work locally when remote catalog is unconfigured.
      final installed = await catalog.listInstalled();
      expect(
        installed.map((item) => '${item.manifest.id}@${item.manifest.version}'),
        ['alpha.plugin@1.0.0', 'beta.plugin@2.1.0'],
      );

      await catalog.uninstall('alpha.plugin');
      final remaining = await catalog.listInstalled();
      expect(remaining.map((item) => item.manifest.id), ['beta.plugin']);

      // Invalid/reserved plugin IDs are rejected before touching filesystem.
      for (final badId in const ['../escape', 'con', 'bad/id', 'UPPER']) {
        await expectLater(
          catalog.uninstall(badId),
          throwsA(
            isA<PlatformServiceException>().having(
              (e) => e.code,
              'code',
              'plugin_id_invalid',
            ),
          ),
        );
      }

      // Malformed/oversized plugin catalog responses and HTTP errors.
      catalog.configure(
        catalogUri: Uri.parse('${server.endpoint}/catalog'),
        bearerToken: 'tok',
      );
      server.pluginCatalog = 'not-json';
      await expectLater(
        catalog.discover(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_invalid',
          ),
        ),
      );
      server.overrideStatus = HttpStatus.internalServerError;
      await expectLater(
        catalog.discover(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'plugin_catalog_failed',
          ),
        ),
      );
      server.overrideStatus = null;
      await catalog.dispose();
    },
  );
}

Future<ui.Image> _decodePng(List<int> bytes) async {
  final codec = await ui.instantiateImageCodec(
    bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
  );
  try {
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec.dispose();
  }
}

Future<Uint8List> _buildSolidPngBytes({
  required int width,
  required int height,
  required ui.Color color,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

Future<Uint8List> _buildOcrSamplePngBytes(String text) async {
  const glyphs = <String, List<List<int>>>{
    'F': [
      [0, 0, 2, 18],
      [0, 0, 11, 2],
      [0, 8, 9, 2],
    ],
    'I': [
      [4, 0, 2, 18],
    ],
    'L': [
      [0, 0, 2, 18],
      [0, 16, 11, 2],
    ],
    'E': [
      [0, 0, 2, 18],
      [0, 0, 11, 2],
      [0, 8, 9, 2],
      [0, 16, 11, 2],
    ],
    'T': [
      [0, 0, 12, 2],
      [5, 0, 2, 18],
    ],
    'H': [
      [0, 0, 2, 18],
      [9, 0, 2, 18],
      [0, 8, 11, 2],
    ],
    ' ': [],
  };
  const scale = 3.0;
  const margin = 48.0;
  const advance = 16.0 * scale;
  final width = (margin * 2 + text.length * advance).round();
  final height = (margin * 2 + 18.0 * scale).round();

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
  );
  final ink = ui.Paint()..color = const ui.Color(0xFF000000);
  var x0 = margin;
  for (var i = 0; i < text.length; i++) {
    final rects = glyphs[text[i]] ?? const <List<int>>[];
    for (final rect in rects) {
      canvas.drawRect(
        ui.Rect.fromLTWH(
          x0 + rect[0] * scale,
          margin + rect[1] * scale,
          rect[2] * scale,
          rect[3] * scale,
        ),
        ink,
      );
    }
    x0 += advance;
  }
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

class _MockCdpHarness {
  final int pageWidth;
  final int pageHeight;
  final int? growAfterMetricCalls;
  final String? hangOnMethod;

  HttpServer? _server;
  List<String> launchedArgs = const [];
  String? profileDir;
  String? receivedUserAgent;
  bool originMatched = false;
  final List<Map<String, Object?>> capturedClips = [];
  int _metricCalls = 0;

  _MockCdpHarness({
    required this.pageWidth,
    required this.pageHeight,
    this.growAfterMetricCalls,
    this.hangOnMethod,
  });

  Future<Process> startProcess(
    String executable,
    List<String> arguments,
  ) async {
    launchedArgs = arguments;
    profileDir = arguments
        .firstWhere((a) => a.startsWith('--user-data-dir='))
        .substring('--user-data-dir='.length);
    final port = int.parse(
      arguments
          .firstWhere((a) => a.startsWith('--remote-debugging-port='))
          .substring('--remote-debugging-port='.length),
    );
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      port,
      shared: true,
    );
    _server = server;
    server.listen((request) async {
      if (request.uri.path == '/json/list') {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode([
              {
                'type': 'page',
                'webSocketDebuggerUrl': 'ws://127.0.0.1:$port/devtools/page/1',
              },
            ]),
          );
        await request.response.close();
        return;
      }
      if (request.uri.path == '/devtools/page/1') {
        originMatched =
            request.headers.value('origin') == 'http://127.0.0.1:$port';
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((raw) async {
          if (raw is! String) return;
          final msg = jsonDecode(raw) as Map<String, Object?>;
          final id = msg['id'] as int;
          final method = msg['method'] as String;
          final params =
              (msg['params'] as Map?)?.cast<String, Object?>() ??
              const <String, Object?>{};
          if (method == hangOnMethod) return;

          if (method == 'Emulation.setUserAgentOverride') {
            receivedUserAgent = params['userAgent'] as String?;
            socket.add(jsonEncode({'id': id, 'result': <String, Object?>{}}));
            return;
          }
          if (method == 'Page.navigate') {
            socket.add(
              jsonEncode({
                'id': id,
                'result': {'frameId': '1'},
              }),
            );
            socket.add(
              jsonEncode({
                'method': 'Page.loadEventFired',
                'params': <String, Object?>{},
              }),
            );
            return;
          }
          if (method == 'Runtime.evaluate') {
            final expr = params['expression'] as String? ?? '';
            Object? value;
            if (expr.contains('readyState')) {
              value = jsonEncode({
                'readyState': 'complete',
                'href': 'https://example.test/',
              });
            } else if (expr.contains('scrollTo')) {
              value = true;
            } else if (expr.contains('scrollHeight')) {
              _metricCalls += 1;
              final effectiveHeight =
                  (growAfterMetricCalls != null &&
                      _metricCalls >= growAfterMetricCalls!)
                  ? pageHeight + 100
                  : pageHeight;
              value = jsonEncode({
                'width': pageWidth,
                'height': effectiveHeight,
              });
            }
            socket.add(
              jsonEncode({
                'id': id,
                'result': {
                  'result': {'value': value},
                },
              }),
            );
            return;
          }
          if (method == 'Page.captureScreenshot') {
            final clip = (params['clip'] as Map).cast<String, Object?>();
            capturedClips.add(clip);
            final tileW = (clip['width'] as num).toInt();
            final tileH = (clip['height'] as num).toInt();
            final png = await _buildSolidPngBytes(
              width: tileW,
              height: tileH,
              color: capturedClips.length.isOdd
                  ? const ui.Color(0xFF112233)
                  : const ui.Color(0xFF445566),
            );
            socket.add(
              jsonEncode({
                'id': id,
                'result': {'data': base64.encode(png)},
              }),
            );
            return;
          }
          socket.add(jsonEncode({'id': id, 'result': <String, Object?>{}}));
        });
        return;
      }
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    });

    late _FakeCaptureProcess process;
    process = _FakeCaptureProcess(
      onKill: (_) {
        process.completeExit(0);
      },
    );
    return process;
  }

  Future<void> close() async {
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }
}

class _MockBiDiHarness {
  final int pageWidth;
  final int pageHeight;
  HttpServer? _server;
  List<String> launchedArgs = const [];
  String? profileDir;
  String? userJsContent;

  _MockBiDiHarness({required this.pageWidth, required this.pageHeight});

  Future<void> startServer() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((request) async {
      if (request.uri.path != '/session') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((raw) async {
        if (raw is! String) return;
        final msg = jsonDecode(raw) as Map<String, Object?>;
        final id = msg['id'] as int;
        final method = msg['method'] as String;
        final params =
            (msg['params'] as Map?)?.cast<String, Object?>() ??
            const <String, Object?>{};
        switch (method) {
          case 'session.new':
            socket.add(
              jsonEncode({
                'id': id,
                'type': 'success',
                'result': {
                  'sessionId': 'bidi-1',
                  'capabilities': <String, Object?>{},
                },
              }),
            );
          case 'browsingContext.getTree':
            socket.add(
              jsonEncode({
                'id': id,
                'type': 'success',
                'result': {
                  'contexts': [
                    {'context': 'ctx-1'},
                  ],
                },
              }),
            );
          case 'script.evaluate':
            final expr = params['expression'] as String? ?? '';
            final value = expr.contains('scrollHeight')
                ? jsonEncode({'width': pageWidth, 'height': pageHeight})
                : true;
            socket.add(
              jsonEncode({
                'id': id,
                'type': 'success',
                'result': {
                  'type': 'success',
                  'result': {'value': value},
                },
              }),
            );
          case 'browsingContext.captureScreenshot':
            final clip = (params['clip'] as Map?)?.cast<String, Object?>();
            final tileW = (clip?['width'] as num?)?.toInt() ?? pageWidth;
            final tileH = (clip?['height'] as num?)?.toInt() ?? pageHeight;
            final png = await _buildSolidPngBytes(
              width: tileW,
              height: tileH,
              color: const ui.Color(0xFF224466),
            );
            socket.add(
              jsonEncode({
                'id': id,
                'type': 'success',
                'result': {'data': base64.encode(png)},
              }),
            );
          default:
            socket.add(
              jsonEncode({
                'id': id,
                'type': 'success',
                'result': <String, Object?>{},
              }),
            );
        }
      });
    });
  }

  Future<Process> startProcess(
    String executable,
    List<String> arguments,
  ) async {
    launchedArgs = arguments;
    final idx = arguments.indexOf('--profile');
    if (idx >= 0 && idx + 1 < arguments.length) {
      profileDir = arguments[idx + 1];
      final userJs = File(p.join(profileDir!, 'user.js'));
      if (await userJs.exists()) {
        userJsContent = await userJs.readAsString();
      }
    }
    late _FakeCaptureProcess process;
    process = _FakeCaptureProcess(onKill: (_) => process.completeExit(0));
    return process;
  }

  Future<WebSocket> connect(String url, {Map<String, dynamic>? headers}) =>
      WebSocket.connect(
        'ws://127.0.0.1:${_server!.port}/session',
        headers: headers,
      );

  Future<void> close() async {
    final server = _server;
    _server = null;
    if (server != null) await server.close(force: true);
  }
}

class _FakeCdpWebCaptureBackend implements DesktopCdpWebCaptureBackend {
  Uri? uri;
  WebPageCaptureOptions? options;
  ServiceCancellationToken? cancellationToken;

  @override
  Future<CapturedMedia> capture(
    String chromiumExecutable,
    Uri receivedUri, {
    required WebPageCaptureOptions options,
    ServiceCancellationToken? cancellationToken,
  }) async {
    uri = receivedUri;
    this.options = options;
    this.cancellationToken = cancellationToken;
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
    ServiceCancellationToken? cancellationToken,
  }) => Future<CapturedMedia>.error(TimeoutException('test timeout'));
}

class _FakeBiDiWebCaptureBackend implements DesktopBiDiWebCaptureBackend {
  String? firefoxExecutable;
  Uri? uri;
  WebPageCaptureOptions? options;
  ServiceCancellationToken? cancellationToken;

  @override
  Future<CapturedMedia> capture(
    String firefoxExecutable,
    Uri receivedUri, {
    required WebPageCaptureOptions options,
    ServiceCancellationToken? cancellationToken,
  }) async {
    this.firefoxExecutable = firefoxExecutable;
    uri = receivedUri;
    this.options = options;
    this.cancellationToken = cancellationToken;
    final file = File(
      p.join(Directory.systemTemp.path, 'stitcher-fake-bidi.png'),
    );
    await file.writeAsBytes(const [137, 80, 78, 71]);
    return CapturedMedia(
      localPath: file.path,
      displayName: 'stitcher-fake-bidi.png',
      mimeType: 'image/png',
      capturedAtUtc: DateTime.now().toUtc(),
    );
  }
}

class _LoopbackAdvancedServer {
  final HttpServer _server;
  final Map<String, List<int>> files = {};
  final Map<String, List<int>> extraFiles = {};
  final List<String?> receivedAuthorizations = [];
  String? expectedBearerToken;
  String manifest = '{"files":[]}';
  String pluginCatalog = '[]';
  List<int> pluginArtifact = const [];
  bool corruptFiles = false;
  int? redirectStatus;
  int? overrideStatus;
  Duration slowChunkDelay = Duration.zero;
  Completer<void>? onFirstChunkSent;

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
      final authHeader = request.headers.value(HttpHeaders.authorizationHeader);
      receivedAuthorizations.add(authHeader);
      final expectedToken = expectedBearerToken;
      if (expectedToken != null && authHeader != 'Bearer $expectedToken') {
        response.statusCode = HttpStatus.unauthorized;
        return;
      }
      if (redirectStatus != null) {
        response
          ..statusCode = redirectStatus!
          ..headers.set(
            HttpHeaders.locationHeader,
            'http://127.0.0.1/redirected',
          );
        return;
      }
      if (overrideStatus != null) {
        response.statusCode = overrideStatus!;
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/api/catalog') {
        response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(pluginCatalog);
      } else if (request.method == 'GET' &&
          request.uri.path == '/api/artifact.plugin') {
        await _writeBytes(response, pluginArtifact);
      } else if (request.method == 'GET' &&
          extraFiles.containsKey(request.uri.path)) {
        await _writeBytes(response, extraFiles[request.uri.path]!);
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
          await _writeBytes(
            response,
            corruptFiles ? <int>[0, ...body.skip(1)] : body,
          );
        }
      } else {
        response.statusCode = HttpStatus.notFound;
      }
    } catch (_) {
      // Client may abort mid-stream on cancellation.
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> _writeBytes(HttpResponse response, List<int> data) async {
    if (slowChunkDelay == Duration.zero) {
      response.add(data);
      return;
    }
    const chunkSize = 16;
    for (var offset = 0; offset < data.length; offset += chunkSize) {
      final end = (offset + chunkSize).clamp(0, data.length);
      response.add(data.sublist(offset, end));
      await response.flush();
      if (offset == 0 &&
          onFirstChunkSent != null &&
          !onFirstChunkSent!.isCompleted) {
        onFirstChunkSent!.complete();
      }
      await Future<void>.delayed(slowChunkDelay);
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

class _RecordedDbusCall {
  final String destination;
  final DBusObjectPath path;
  final String interface;
  final String name;
  final List<DBusValue> values;

  _RecordedDbusCall(
    this.destination,
    this.path,
    this.interface,
    this.name,
    this.values,
  );
}

class _FakeScreenCastTransport implements ScreenCastPortalTransport {
  final bool emitBeforeReply;
  final int createResponseCode;
  final int selectResponseCode;
  final int startResponseCode;
  final int nodeId;
  final bool sessionHandleAsObjectPath;
  final bool omitSessionHandle;
  final bool invalidSessionHandle;
  final bool emptyStreams;
  final bool malformedStream;
  final bool invalidRequestHandle;
  final bool malformedResponseSignal;
  final bool neverRespond;
  final bool closeStreamOnStart;
  final bool emitErrorOnStart;
  final List<_RecordedDbusCall> calls = [];
  final StreamController<DBusSignal> _signals =
      StreamController<DBusSignal>.broadcast();
  bool closed = false;
  int _requestCounter = 0;

  _FakeScreenCastTransport({
    this.emitBeforeReply = false,
    this.createResponseCode = 0,
    this.selectResponseCode = 0,
    this.startResponseCode = 0,
    this.nodeId = 99,
    this.sessionHandleAsObjectPath = false,
    this.omitSessionHandle = false,
    this.invalidSessionHandle = false,
    this.emptyStreams = false,
    this.malformedStream = false,
    this.invalidRequestHandle = false,
    this.malformedResponseSignal = false,
    this.neverRespond = false,
    this.closeStreamOnStart = false,
    this.emitErrorOnStart = false,
  });

  @override
  Future<void> connect() async {}

  @override
  Stream<DBusSignal> requestResponseSignals(DBusObjectPath pathNamespace) =>
      _signals.stream;

  @override
  Future<DBusMethodSuccessResponse> callMethod({
    required String destination,
    required DBusObjectPath path,
    required String interface,
    required String name,
    List<DBusValue> values = const [],
    DBusSignature? replySignature,
  }) async {
    calls.add(_RecordedDbusCall(destination, path, interface, name, values));
    if (name == 'Ping' ||
        (interface == 'org.freedesktop.portal.Session' && name == 'Close')) {
      return DBusMethodSuccessResponse(const []);
    }

    if (invalidRequestHandle) {
      return DBusMethodSuccessResponse([const DBusString('not-an-object')]);
    }

    _requestCounter++;
    final requestPath = DBusObjectPath(
      '/org/freedesktop/portal/desktop/request/test/r$_requestCounter',
    );
    if (neverRespond) {
      return DBusMethodSuccessResponse([requestPath]);
    }
    if (name == 'Start' && closeStreamOnStart) {
      scheduleMicrotask(() {
        if (!_signals.isClosed) unawaited(_signals.close());
      });
      return DBusMethodSuccessResponse([requestPath]);
    }
    if (name == 'Start' && emitErrorOnStart) {
      scheduleMicrotask(() {
        if (!_signals.isClosed) {
          _signals.addError(StateError('dbus signal error'));
        }
      });
      return DBusMethodSuccessResponse([requestPath]);
    }
    if (malformedResponseSignal) {
      final badSignal = DBusSignal(
        sender: ':1.42',
        path: requestPath,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        values: [const DBusString('malformed')],
      );
      scheduleMicrotask(() {
        if (!_signals.isClosed) _signals.add(badSignal);
      });
      return DBusMethodSuccessResponse([requestPath]);
    }

    final DBusSignal responseSignal;
    if (name == 'CreateSession') {
      final results = <String, DBusValue>{};
      if (!omitSessionHandle) {
        if (invalidSessionHandle) {
          results['session_handle'] = const DBusString('relative-handle');
        } else if (sessionHandleAsObjectPath) {
          results['session_handle'] = DBusObjectPath(
            '/org/freedesktop/portal/desktop/session/test/s1',
          );
        } else {
          results['session_handle'] = const DBusString(
            '/org/freedesktop/portal/desktop/session/test/s1',
          );
        }
      }
      responseSignal = DBusSignal(
        sender: ':1.42',
        path: requestPath,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        values: [
          DBusUint32(createResponseCode),
          DBusDict.stringVariant(results),
        ],
      );
    } else if (name == 'SelectSources') {
      responseSignal = DBusSignal(
        sender: ':1.42',
        path: requestPath,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        values: [
          DBusUint32(selectResponseCode),
          DBusDict.stringVariant(const {}),
        ],
      );
    } else if (name == 'Start') {
      final startResults = <String, DBusValue>{};
      if (startResponseCode == 0 && !emptyStreams) {
        if (malformedStream) {
          startResults['streams'] = DBusArray(DBusSignature('s'), [
            const DBusString('not-a-struct'),
          ]);
        } else {
          startResults['streams'] = DBusArray(DBusSignature('(ua{sv})'), [
            DBusStruct([
              DBusUint32(nodeId),
              DBusDict.stringVariant({'source_type': const DBusUint32(1)}),
            ]),
          ]);
        }
      } else if (startResponseCode == 0 && emptyStreams) {
        startResults['streams'] = DBusArray(
          DBusSignature('(ua{sv})'),
          const [],
        );
      }
      responseSignal = DBusSignal(
        sender: ':1.42',
        path: requestPath,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        values: [
          DBusUint32(startResponseCode),
          DBusDict.stringVariant(startResults),
        ],
      );
    } else {
      return DBusMethodSuccessResponse(const []);
    }

    if (emitBeforeReply) {
      _signals.add(responseSignal);
    } else {
      scheduleMicrotask(() {
        if (!_signals.isClosed) _signals.add(responseSignal);
      });
    }
    return DBusMethodSuccessResponse([requestPath]);
  }

  @override
  Future<void> close() async {
    closed = true;
    if (!_signals.isClosed) {
      await _signals.close();
    }
  }
}

class _FakeWaylandPortal implements WaylandScreenCastPortal {
  final int nodeId;
  final Future<void> Function() onClose;

  _FakeWaylandPortal({required this.nodeId, required this.onClose});

  @override
  Future<WaylandScreenCastSession> startSession() async =>
      WaylandScreenCastSession(nodeId: nodeId, close: onClose);
}

class _FakeCaptureProcess implements Process {
  final Completer<int> _exitCompleter = Completer<int>();
  final void Function(ProcessSignal signal)? onKill;
  final void Function(String stdinText)? onStdinClosed;
  final List<ProcessSignal> killSignals = [];
  late final _FakeIOSink _stdin;

  _FakeCaptureProcess({
    this.onKill,
    this.onStdinClosed,
    bool throwOnStdinFlush = false,
  }) {
    _stdin = _FakeIOSink(
      onClose: (text) => onStdinClosed?.call(text),
      throwOnFlush: throwOnStdinFlush,
    );
  }

  void completeExit(int code) {
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(code);
    }
  }

  String get stdinText => _stdin.buffer.toString();
  bool get stdinFlushed => _stdin.flushed;
  bool get stdinClosed => _stdin.closed;

  @override
  Future<int> get exitCode => _exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killSignals.add(signal);
    onKill?.call(signal);
    return true;
  }

  @override
  int get pid => 12345;

  @override
  IOSink get stdin => _stdin;

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();
}

class _FakeIOSink implements IOSink {
  final StringBuffer buffer = StringBuffer();
  final void Function(String text)? onClose;
  final bool throwOnFlush;
  final Completer<void> _done = Completer<void>();
  bool flushed = false;
  bool closed = false;

  _FakeIOSink({this.onClose, this.throwOnFlush = false});

  @override
  Encoding encoding = utf8;

  @override
  void add(List<int> data) => buffer.write(encoding.decode(data));

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      add(chunk);
    }
  }

  @override
  Future<void> close() async {
    if (!closed) {
      closed = true;
      onClose?.call(buffer.toString());
      if (!_done.isCompleted) _done.complete();
    }
  }

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> flush() async {
    if (throwOnFlush) {
      throw const SocketException('Broken pipe');
    }
    flushed = true;
  }

  @override
  void write(Object? object) {
    if (object != null) buffer.write(object);
  }

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      buffer.writeAll(objects, separator);

  @override
  void writeCharCode(int charCode) => buffer.writeCharCode(charCode);

  @override
  void writeln([Object? object = '']) => buffer.writeln(object);
}

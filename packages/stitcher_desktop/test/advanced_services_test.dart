import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/advanced_services.dart';
import 'package:stitcher_desktop/stitcher_desktop.dart';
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
          '!',
          'videoconvert',
          '!',
          'videorate',
          '!',
          'videoscale',
          '!',
          'video/x-raw,format=I420,width=1280,height=720,framerate=24/1',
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
      await expectLater(
        cancelHandle.cancel(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_cancelled',
          ),
        ),
      );
      expect(cancelProcess.killSignals, [ProcessSignal.sigterm]);
      expect(cancelSessionClosed, isTrue);
      expect(await File(cancelOutput).exists(), isFalse);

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
          '-video_size',
          '1920x1080',
          '-i',
          'desktop',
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
          'ddagrab=framerate=30:video_size=1920x1080,hwdownload,format=bgra',
        ]),
      );
      await ddaHandle.stop();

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
      await expectLater(
        winCancelHandle.cancel(),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'live_capture_cancelled',
          ),
        ),
      );
      expect(winCancelProcess.stdinText, isEmpty);
      expect(winCancelProcess.killSignals, [ProcessSignal.sigterm]);
      expect(await File(winCancelOutput).exists(), isFalse);
    },
  );

  test(
    'Linux X11 live capture invokes x11grab with DISPLAY and stops via SIGINT',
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
            onKill: (signal) {
              if (signal == ProcessSignal.sigint) {
                File(outputPath).writeAsBytesSync(const [1, 2, 3, 4]);
                x11Process.completeExit(0);
              }
            },
          );
          return x11Process;
        },
      );

      final handle = await service.start(
        options: const LiveCaptureOptions(
          framesPerSecond: 25,
          maxWidth: 800,
          maxHeight: 600,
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
          '-video_size',
          '800x600',
          '-i',
          ':99.0',
        ]),
      );
      final media = await handle.stop();
      expect(x11Process.killSignals, [ProcessSignal.sigint]);
      expect(await File(media.localPath).exists(), isTrue);
    },
  );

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
  final List<String?> receivedAuthorizations = [];
  String? expectedBearerToken;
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
      final authHeader = request.headers.value(HttpHeaders.authorizationHeader);
      receivedAuthorizations.add(authHeader);
      final expectedToken = expectedBearerToken;
      if (expectedToken != null && authHeader != 'Bearer $expectedToken') {
        response.statusCode = HttpStatus.unauthorized;
        return;
      }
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
  final int startResponseCode;
  final int nodeId;
  final List<_RecordedDbusCall> calls = [];
  final StreamController<DBusSignal> _signals =
      StreamController<DBusSignal>.broadcast();
  bool closed = false;
  int _requestCounter = 0;

  _FakeScreenCastTransport({
    this.emitBeforeReply = false,
    this.startResponseCode = 0,
    this.nodeId = 99,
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

    _requestCounter++;
    final requestPath = DBusObjectPath(
      '/org/freedesktop/portal/desktop/request/test/r$_requestCounter',
    );
    final DBusSignal responseSignal;
    if (name == 'CreateSession') {
      responseSignal = DBusSignal(
        sender: ':1.42',
        path: requestPath,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        values: [
          const DBusUint32(0),
          DBusDict.stringVariant({
            // Spec notes session_handle is returned as string ('s') in practice.
            'session_handle': const DBusString(
              '/org/freedesktop/portal/desktop/session/test/s1',
            ),
          }),
        ],
      );
    } else if (name == 'SelectSources') {
      responseSignal = DBusSignal(
        sender: ':1.42',
        path: requestPath,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        values: [const DBusUint32(0), DBusDict.stringVariant(const {})],
      );
    } else if (name == 'Start') {
      responseSignal = DBusSignal(
        sender: ':1.42',
        path: requestPath,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        values: [
          DBusUint32(startResponseCode),
          DBusDict.stringVariant({
            if (startResponseCode == 0)
              'streams': DBusArray(DBusSignature('(ua{sv})'), [
                DBusStruct([
                  DBusUint32(nodeId),
                  DBusDict.stringVariant({'source_type': const DBusUint32(1)}),
                ]),
              ]),
          }),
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
    await _signals.close();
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

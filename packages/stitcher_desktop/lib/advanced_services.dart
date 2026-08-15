import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

typedef DesktopProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);
typedef DesktopProcessStarter =
    Future<Process> Function(String executable, List<String> arguments);

const _maxCloudJsonBytes = 1024 * 1024;
const _maxCloudFileBytes = 512 * 1024 * 1024;
const _maxPluginCatalogBytes = 1024 * 1024;
const _maxPluginArtifactBytes = 256 * 1024 * 1024;

/// Streams a bounded desktop screen capture to an FFmpeg-owned file.
///
/// Linux prefers PipeWire on Wayland and uses X11 capture otherwise. Windows
/// uses the Desktop Duplication-compatible `gdigrab` input. This is an
/// adapter fallback: native Windows Graphics Capture and Android
/// MediaProjection use the same [LiveCaptureService] contract when their host
/// plugins are installed.
class DesktopLiveCaptureService implements LiveCaptureService {
  final StitchPlatform platform;
  final String? ffmpegExecutable;
  final Future<Directory> Function() temporaryDirectory;
  final Future<Process> Function(String executable, List<String> arguments)
  _processStarter;

  DesktopLiveCaptureService({
    required this.platform,
    required this.ffmpegExecutable,
    this.temporaryDirectory = _defaultTemporaryDirectory,
    Future<Process> Function(String executable, List<String> arguments)?
    processStarter,
  }) : _processStarter = processStarter ?? Process.start;

  @override
  bool get isAvailable =>
      ffmpegExecutable != null &&
      (platform == StitchPlatform.linux || platform == StitchPlatform.windows);

  @override
  LiveCaptureBackend get backend {
    if (platform == StitchPlatform.windows) {
      return LiveCaptureBackend.windowsGraphicsCapture;
    }
    return Platform.environment['WAYLAND_DISPLAY']?.isNotEmpty == true
        ? LiveCaptureBackend.linuxPipeWire
        : LiveCaptureBackend.ffmpegFallback;
  }

  @override
  Future<LiveCaptureHandle> start({
    LiveCaptureOptions options = const LiveCaptureOptions(),
  }) async {
    final executable = ffmpegExecutable;
    if (!isAvailable || executable == null) {
      throw const PlatformServiceException(
        code: 'live_capture_unavailable',
        message: 'A supported desktop capture backend is not available.',
      );
    }
    final directory = await temporaryDirectory();
    await directory.create(recursive: true);
    final output = File(
      p.join(directory.path, 'stitcher-capture-${const Uuid().v4()}.mp4'),
    );
    final process = await _processStarter(
      executable,
      _arguments(options, output.path),
    );
    // FFmpeg must be drained continuously or a verbose backend can block on
    // its pipe before the capture reaches its duration limit.
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    return _DesktopLiveCaptureHandle(
      process: process,
      output: output,
      backend: backend,
    );
  }

  List<String> _arguments(LiveCaptureOptions options, String output) {
    final size = '${options.maxWidth}x${options.maxHeight}';
    final common = <String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-t',
      (options.maxDuration.inMilliseconds / 1000).toString(),
    ];
    final input = switch (platform) {
      StitchPlatform.windows => <String>[
        '-f',
        'gdigrab',
        '-framerate',
        '${options.framesPerSecond}',
        '-video_size',
        size,
        '-i',
        'desktop',
      ],
      StitchPlatform.linux when backend == LiveCaptureBackend.linuxPipeWire =>
        <String>[
          '-f',
          'pipewire',
          '-framerate',
          '${options.framesPerSecond}',
          '-video_size',
          size,
          '-i',
          '0',
        ],
      _ => <String>[
        '-f',
        'x11grab',
        '-framerate',
        '${options.framesPerSecond}',
        '-video_size',
        size,
        '-i',
        '${Platform.environment['DISPLAY'] ?? ':0.0'}',
      ],
    };
    return [
      ...common,
      ...input,
      '-an',
      '-c:v',
      'libx264',
      '-preset',
      'veryfast',
      '-pix_fmt',
      'yuv420p',
      output,
    ];
  }
}

class _DesktopLiveCaptureHandle implements LiveCaptureHandle {
  final Process process;
  final File output;
  @override
  final LiveCaptureBackend backend;
  final String _id = const Uuid().v4();
  Future<CapturedMedia>? _stopping;

  _DesktopLiveCaptureHandle({
    required this.process,
    required this.output,
    required this.backend,
  });

  @override
  String get id => _id;

  @override
  Future<CapturedMedia> stop() => _stopping ??= _finish(cancelled: false);

  @override
  Future<void> cancel() async {
    await (_stopping ??= _finish(cancelled: true));
  }

  Future<CapturedMedia> _finish({required bool cancelled}) async {
    if (cancelled) {
      if (Platform.isWindows) {
        process.kill();
      } else {
        process.kill(ProcessSignal.sigterm);
      }
    } else {
      // SIGINT asks FFmpeg to write the trailer before it exits. On Windows
      // the default kill is the only portable option exposed by dart:io.
      if (Platform.isWindows) {
        process.kill();
      } else {
        process.kill(ProcessSignal.sigint);
      }
    }
    final exitCode = await process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    if (cancelled) {
      await _deleteOutput();
      throw const PlatformServiceException(
        code: 'live_capture_cancelled',
        message: 'Live capture was cancelled.',
      );
    }
    if (exitCode != 0 || !await output.exists() || await output.length() == 0) {
      await _deleteOutput();
      throw PlatformServiceException(
        code: 'live_capture_failed',
        message: 'The desktop capture backend did not produce a recording.',
      );
    }
    return CapturedMedia(
      localPath: output.path,
      displayName: p.basename(output.path),
      mimeType: 'video/mp4',
      capturedAtUtc: DateTime.now().toUtc(),
    );
  }

  Future<void> _deleteOutput() async {
    try {
      if (await output.exists()) await output.delete();
    } catch (_) {
      // Best-effort cleanup must not mask the typed capture failure.
    }
  }
}

abstract interface class DesktopCdpWebCaptureBackend {
  Future<CapturedMedia> capture(
    String chromiumExecutable,
    Uri uri, {
    required WebPageCaptureOptions options,
  });
}

class DesktopWebPageCaptureService implements WebPageCaptureService {
  final String? chromiumExecutable;
  final DesktopProcessRunner processRunner;
  final Future<Directory> Function() temporaryDirectory;
  final DesktopCdpWebCaptureBackend cdpBackend;

  DesktopWebPageCaptureService({
    required this.chromiumExecutable,
    this.processRunner = _runProcess,
    this.temporaryDirectory = _defaultTemporaryDirectory,
    DesktopCdpWebCaptureBackend? cdpBackend,
  }) : cdpBackend =
           cdpBackend ??
           CdpDesktopWebCaptureBackend(temporaryDirectory: temporaryDirectory);

  @override
  bool get isAvailable => chromiumExecutable != null;

  @override
  Future<CapturedMedia> capture(
    Uri uri, {
    WebPageCaptureOptions options = const WebPageCaptureOptions(),
  }) async {
    if (!isAvailable || chromiumExecutable == null) {
      throw const PlatformServiceException(
        code: 'web_capture_unavailable',
        message: 'A Chromium-compatible browser is not installed.',
      );
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw const PlatformServiceException(
        code: 'web_capture_invalid_url',
        message: 'Web capture accepts only HTTP and HTTPS URLs.',
      );
    }
    if (options.fullPage) {
      try {
        return await cdpBackend.capture(
          chromiumExecutable!,
          uri,
          options: options,
        );
      } on PlatformServiceException {
        rethrow;
      } on TimeoutException catch (error) {
        throw PlatformServiceException(
          code: 'web_capture_timeout',
          message: 'The browser timed out while capturing the page.',
          cause: error,
        );
      } catch (error) {
        throw PlatformServiceException(
          code: 'web_capture_failed',
          message: 'The browser could not capture the requested page.',
          cause: error,
        );
      }
    }
    final directory = await temporaryDirectory();
    await directory.create(recursive: true);
    final output = File(
      p.join(directory.path, 'stitcher-web-${const Uuid().v4()}.png'),
    );
    // Chromium's CLI screenshot mode is retained for explicitly bounded
    // viewport captures. Full-page requests use the CDP path above so a
    // caller never mistakes a truncated viewport for a complete document.
    final captureHeight = options.viewportHeight;
    final arguments = <String>[
      '--headless=new',
      '--disable-gpu',
      '--hide-scrollbars',
      '--window-size=${options.viewportWidth},$captureHeight',
      '--virtual-time-budget=1000',
      '--screenshot=${output.path}',
      if (options.userAgent != null) '--user-agent=${options.userAgent}',
      uri.toString(),
    ];
    final result = await processRunner(chromiumExecutable!, arguments).timeout(
      options.timeout,
      onTimeout: () => ProcessResult(-1, 124, '', 'web capture timed out'),
    );
    if (result.exitCode != 0 || !await output.exists()) {
      throw PlatformServiceException(
        code: result.exitCode == 124
            ? 'web_capture_timeout'
            : 'web_capture_failed',
        message: 'The browser could not capture the requested page.',
        cause: result.stderr,
      );
    }
    return CapturedMedia(
      localPath: output.path,
      displayName: 'web-capture.png',
      mimeType: 'image/png',
      capturedAtUtc: DateTime.now().toUtc(),
    );
  }
}

/// Chromium DevTools Protocol backend for bounded full-page capture.
///
/// The page is captured as viewport-sized tiles after scrolling. The final
/// Flutter image is explicitly capped by [WebPageCaptureOptions], and the
/// browser profile/socket are always removed when the operation ends.
class CdpDesktopWebCaptureBackend implements DesktopCdpWebCaptureBackend {
  final DesktopProcessStarter processStarter;
  final Future<Directory> Function() temporaryDirectory;

  CdpDesktopWebCaptureBackend({
    DesktopProcessStarter? processStarter,
    this.temporaryDirectory = _defaultTemporaryDirectory,
  }) : processStarter = processStarter ?? Process.start;

  @override
  Future<CapturedMedia> capture(
    String chromiumExecutable,
    Uri uri, {
    required WebPageCaptureOptions options,
  }) async {
    final profile = await Directory.systemTemp.createTemp(
      'stitcher-cdp-profile-',
    );
    final outputDirectory = await temporaryDirectory();
    await outputDirectory.create(recursive: true);
    final output = File(
      p.join(outputDirectory.path, 'stitcher-web-${const Uuid().v4()}.png'),
    );
    final portProbe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = portProbe.port;
    await portProbe.close();

    Process? process;
    WebSocket? socket;
    _CdpSession? session;
    try {
      process = await processStarter(chromiumExecutable, [
        '--headless=new',
        '--disable-gpu',
        '--disable-dev-shm-usage',
        '--no-first-run',
        '--no-default-browser-check',
        '--remote-allow-origins=http://127.0.0.1:$port',
        '--remote-debugging-address=127.0.0.1',
        '--remote-debugging-port=$port',
        '--user-data-dir=${profile.path}',
        'about:blank',
      ]);
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());

      final websocketUri = await _waitForPageTarget(port, options.timeout);
      socket = await WebSocket.connect(
        websocketUri.toString(),
      ).timeout(options.timeout);
      session = _CdpSession(socket);
      await session.call('Page.enable', timeout: options.timeout);
      await session.call('Runtime.enable', timeout: options.timeout);
      await session.call(
        'Emulation.setDeviceMetricsOverride',
        params: {
          'width': options.viewportWidth,
          'height': options.viewportHeight,
          'deviceScaleFactor': 1,
          'mobile': false,
        },
        timeout: options.timeout,
      );
      await session.call(
        'Page.navigate',
        params: {'url': uri.toString()},
        timeout: options.timeout,
      );
      await _waitForDocument(session, options);

      final metrics = await _pageMetrics(session, options);
      final width = options.viewportWidth;
      final pageHeight = metrics.height;
      if (pageHeight > options.maxFullPageHeight) {
        throw const PlatformServiceException(
          code: 'web_capture_page_too_tall',
          message: 'The web page exceeds the bounded capture height.',
        );
      }
      final outputPixels = width * pageHeight;
      if (outputPixels > options.maxOutputPixels) {
        throw const PlatformServiceException(
          code: 'web_capture_output_too_large',
          message: 'The web capture exceeds its bounded pixel budget.',
        );
      }
      final tileCount =
          (pageHeight + options.viewportHeight - 1) ~/ options.viewportHeight;
      if (tileCount > options.maxFullPageTiles) {
        throw const PlatformServiceException(
          code: 'web_capture_tile_limit',
          message: 'The web page requires too many bounded capture tiles.',
        );
      }

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      for (var index = 0; index < tileCount; index++) {
        final currentMetrics = await _pageMetrics(session, options);
        if (currentMetrics.height > pageHeight) {
          throw const PlatformServiceException(
            code: 'web_capture_page_changed',
            message: 'The web page grew while its bounded tiles were captured.',
          );
        }
        final requestedY = index * options.viewportHeight;
        await _evaluate(
          session,
          'window.scrollTo(0, $requestedY);',
          options.timeout,
        );
        final actualY = await _scrollY(session, options.timeout);
        final tile = await _captureTile(session, options);
        final visibleHeight = (pageHeight - actualY).clamp(
          0,
          options.viewportHeight,
        );
        if (visibleHeight > 0) {
          canvas.drawImageRect(
            tile,
            ui.Rect.fromLTWH(0, 0, width.toDouble(), visibleHeight.toDouble()),
            ui.Rect.fromLTWH(
              0,
              actualY.toDouble(),
              width.toDouble(),
              visibleHeight.toDouble(),
            ),
            ui.Paint(),
          );
        }
        tile.dispose();
      }

      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(width, pageHeight);
        try {
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data == null) {
            throw const PlatformServiceException(
              code: 'web_capture_encode_failed',
              message: 'The bounded web capture could not be encoded.',
            );
          }
          await output.writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true,
          );
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }

      return CapturedMedia(
        localPath: output.path,
        displayName: p.basename(output.path),
        mimeType: 'image/png',
        capturedAtUtc: DateTime.now().toUtc(),
      );
    } on PlatformServiceException {
      await _deleteCaptureOutput(output);
      rethrow;
    } catch (_) {
      await _deleteCaptureOutput(output);
      rethrow;
    } finally {
      try {
        await socket?.close();
      } catch (_) {
        // Browser cleanup is best effort after the bounded operation ends.
      }
      session?.dispose();
      final ownedProcess = process;
      if (ownedProcess != null) {
        ownedProcess.kill();
        try {
          await ownedProcess.exitCode.timeout(const Duration(seconds: 1));
        } catch (_) {
          // Browser cleanup is best effort after the bounded operation ends.
        }
      }
      try {
        await profile.delete(recursive: true);
      } catch (_) {
        // The profile is disposable and must not mask the capture result.
      }
    }
  }

  Future<Uri> _waitForPageTarget(int port, Duration timeout) async {
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = timeout;
    final stopwatch = Stopwatch()..start();
    try {
      while (stopwatch.elapsed < timeout) {
        try {
          final request = await client.getUrl(
            Uri.parse('http://127.0.0.1:$port/json/list'),
          );
          final response = await request.close();
          final bodyBytes = BytesBuilder(copy: false);
          var bodyLength = 0;
          await for (final chunk in response) {
            bodyLength += chunk.length;
            if (bodyLength > 64 * 1024) break;
            bodyBytes.add(chunk);
          }
          if (bodyLength > 64 * 1024) {
            throw const PlatformServiceException(
              code: 'web_capture_target_response_too_large',
              message: 'Chromium returned an oversized DevTools target list.',
            );
          }
          final body = utf8.decode(bodyBytes.takeBytes());
          if (response.statusCode == HttpStatus.ok) {
            final decoded = jsonDecode(body);
            if (decoded is List) {
              for (final item in decoded) {
                if (item is Map &&
                    item['type'] == 'page' &&
                    item['webSocketDebuggerUrl'] is String) {
                  return Uri.parse(item['webSocketDebuggerUrl'] as String);
                }
              }
            }
          }
        } catch (_) {
          // Chromium may need several polls to bind its debugging endpoint.
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    } finally {
      client.close(force: true);
    }
    throw const PlatformServiceException(
      code: 'web_capture_timeout',
      message: 'Chromium did not expose a DevTools page before the timeout.',
    );
  }

  Future<void> _waitForDocument(
    _CdpSession session,
    WebPageCaptureOptions options,
  ) async {
    final stopwatch = Stopwatch()..start();
    while (stopwatch.elapsed < options.timeout) {
      final value = await _evaluate(
        session,
        'document.readyState',
        options.timeout,
      );
      if (value == 'complete' || value == 'interactive') return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw const PlatformServiceException(
      code: 'web_capture_timeout',
      message: 'The page did not finish loading before the timeout.',
    );
  }

  Future<_CdpPageMetrics> _pageMetrics(
    _CdpSession session,
    WebPageCaptureOptions options,
  ) async {
    final value = await _evaluate(
      session,
      'JSON.stringify({height: Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0, window.innerHeight), width: Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0, window.innerWidth)})',
      options.timeout,
    );
    if (value is! String) {
      throw const PlatformServiceException(
        code: 'web_capture_metrics_invalid',
        message: 'Chromium returned invalid page metrics.',
      );
    }
    final decoded = jsonDecode(value);
    if (decoded is! Map ||
        decoded['height'] is! num ||
        decoded['width'] is! num) {
      throw const PlatformServiceException(
        code: 'web_capture_metrics_invalid',
        message: 'Chromium returned invalid page metrics.',
      );
    }
    return _CdpPageMetrics(
      width: (decoded['width'] as num).ceil(),
      height: (decoded['height'] as num).ceil(),
    );
  }

  Future<int> _scrollY(_CdpSession session, Duration timeout) async {
    final value = await _evaluate(session, 'window.scrollY', timeout);
    if (value is! num) {
      throw const PlatformServiceException(
        code: 'web_capture_scroll_invalid',
        message: 'Chromium returned an invalid scroll position.',
      );
    }
    return value.round();
  }

  Future<ui.Image> _captureTile(
    _CdpSession session,
    WebPageCaptureOptions options,
  ) async {
    final reply = await session.call(
      'Page.captureScreenshot',
      params: {
        'format': 'png',
        'fromSurface': true,
        'captureBeyondViewport': false,
      },
      timeout: options.timeout,
    );
    final result = reply['result'];
    final encoded = result is Map ? result['data'] : null;
    if (encoded is! String) {
      throw const PlatformServiceException(
        code: 'web_capture_tile_invalid',
        message: 'Chromium returned an invalid screenshot tile.',
      );
    }
    final bytes = base64.decode(encoded);
    if (bytes.length > 16 * 1024 * 1024) {
      throw const PlatformServiceException(
        code: 'web_capture_tile_too_large',
        message: 'A web capture tile exceeded its bounded byte limit.',
      );
    }
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  }

  Future<Object?> _evaluate(
    _CdpSession session,
    String expression,
    Duration timeout,
  ) async {
    final reply = await session.call(
      'Runtime.evaluate',
      params: {
        'expression': expression,
        'returnByValue': true,
        'awaitPromise': true,
      },
      timeout: timeout,
    );
    final result = reply['result'];
    if (result is! Map) {
      throw const PlatformServiceException(
        code: 'web_capture_cdp_error',
        message: 'Chromium returned an invalid evaluation result.',
      );
    }
    if (result['exceptionDetails'] != null) {
      throw PlatformServiceException(
        code: 'web_capture_page_error',
        message: 'The page script failed during capture.',
        cause: result['exceptionDetails'],
      );
    }
    final value = result['result'];
    return value is Map ? value['value'] : null;
  }
}

class _CdpPageMetrics {
  final int width;
  final int height;

  const _CdpPageMetrics({required this.width, required this.height});
}

class _CdpSession {
  final WebSocket _socket;
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  late final StreamSubscription<Object?> _subscription;
  int _nextId = 0;

  _CdpSession(this._socket) {
    _subscription = _socket.listen(
      _handleMessage,
      onError: _handleError,
      onDone: _handleDone,
    );
  }

  Future<Map<String, Object?>> call(
    String method, {
    Map<String, Object?> params = const {},
    required Duration timeout,
  }) async {
    final id = ++_nextId;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    try {
      _socket.add(jsonEncode({'id': id, 'method': method, 'params': params}));
      return await completer.future.timeout(timeout);
    } finally {
      _pending.remove(id);
    }
  }

  void _handleMessage(Object? message) {
    if (message is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(message);
    } on FormatException {
      return;
    }
    if (decoded is! Map || decoded['id'] is! num) return;
    final completer = _pending[(decoded['id'] as num).toInt()];
    if (completer == null || completer.isCompleted) return;
    final error = decoded['error'];
    if (error != null) {
      completer.completeError(
        PlatformServiceException(
          code: 'web_capture_cdp_error',
          message: 'Chromium rejected the DevTools command.',
          cause: error,
        ),
      );
    } else {
      completer.complete(Map<String, Object?>.from(decoded));
    }
  }

  void _handleError(Object error, StackTrace stackTrace) {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }
  }

  void _handleDone() {
    final error = const PlatformServiceException(
      code: 'web_capture_browser_closed',
      message: 'Chromium closed the DevTools session during capture.',
    );
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
  }

  void dispose() {
    unawaited(_subscription.cancel());
    _pending.clear();
  }
}

class DesktopOcrService implements OcrService {
  final String? tesseractExecutable;
  final DesktopProcessRunner processRunner;

  const DesktopOcrService({
    required this.tesseractExecutable,
    this.processRunner = _runProcess,
  });

  @override
  bool get isAvailable => tesseractExecutable != null;

  @override
  Future<OcrResult> recognize(
    String localPath, {
    String language = 'eng',
  }) async {
    final executable = tesseractExecutable;
    if (executable == null) {
      throw const PlatformServiceException(
        code: 'ocr_unavailable',
        message: 'Tesseract is not installed on this desktop.',
      );
    }
    if (language.trim().isEmpty ||
        language.length > 32 ||
        !RegExp(r'^[A-Za-z0-9_+-]+$').hasMatch(language)) {
      throw const PlatformServiceException(
        code: 'ocr_invalid_language',
        message: 'The OCR language code is invalid.',
      );
    }
    final result = await processRunner(executable, [
      localPath,
      'stdout',
      '-l',
      language,
      '--psm',
      '6',
      'tsv',
    ]);
    if (result.exitCode != 0) {
      throw PlatformServiceException(
        code: 'ocr_failed',
        message: 'The OCR backend could not read the image.',
        cause: result.stderr,
      );
    }
    return _parseTsv(language, result.stdout.toString());
  }

  OcrResult _parseTsv(String language, String value) {
    final blocks = <OcrTextBlock>[];
    final lines = value.split('\n');
    for (final line in lines.skip(1)) {
      final fields = line.split('\t');
      if (fields.length < 12) continue;
      final text = fields[11].trim();
      final confidence = double.tryParse(fields[10]) ?? -1;
      final left = double.tryParse(fields[6]);
      final top = double.tryParse(fields[7]);
      final width = double.tryParse(fields[8]);
      final height = double.tryParse(fields[9]);
      if (text.isEmpty ||
          confidence < 0 ||
          left == null ||
          top == null ||
          width == null ||
          height == null) {
        continue;
      }
      blocks.add(
        OcrTextBlock(
          text: text,
          left: left,
          top: top,
          width: width,
          height: height,
          confidence: confidence / 100,
        ),
      );
    }
    return OcrResult(
      language: language,
      text: blocks.map((block) => block.text).join(' '),
      blocks: blocks,
    );
  }
}

class DesktopDeviceMockupCatalogService implements DeviceMockupCatalogService {
  const DesktopDeviceMockupCatalogService();

  @override
  List<DeviceMockupDefinition> get definitions => const [
    DeviceMockupDefinition(
      id: 'phone-portrait',
      label: 'Phone portrait',
      assetPath: 'assets/mockups/phone-portrait.png',
      screenLeft: 48,
      screenTop: 86,
      screenWidth: 304,
      screenHeight: 628,
      cornerRadius: 28,
    ),
    DeviceMockupDefinition(
      id: 'tablet-landscape',
      label: 'Tablet landscape',
      assetPath: 'assets/mockups/tablet-landscape.png',
      screenLeft: 82,
      screenTop: 48,
      screenWidth: 836,
      screenHeight: 604,
      cornerRadius: 24,
    ),
    DeviceMockupDefinition(
      id: 'browser-window',
      label: 'Browser window',
      assetPath: 'assets/mockups/browser-window.png',
      screenLeft: 32,
      screenTop: 72,
      screenWidth: 936,
      screenHeight: 596,
      cornerRadius: 4,
    ),
  ];
}

/// File-oriented HTTPS sync client for a small, explicit server contract.
///
/// The client streams every project file and verifies its SHA-256 while it is
/// uploaded or downloaded. It never materializes a full project or source
/// image in memory. The server exposes PUT/GET `/projects/<id>/files/<path>`
/// and a JSON `/projects/<id>/manifest` endpoint.
class HttpProjectCloudSyncService implements ProjectCloudSyncService {
  final Uri endpoint;
  final String? bearerToken;
  final HttpClient client;
  final bool _allowInsecureHttp;
  final int maxJsonBytes;
  final int maxFileBytes;

  HttpProjectCloudSyncService({
    required this.endpoint,
    this.bearerToken,
    HttpClient? client,
    this.maxJsonBytes = _maxCloudJsonBytes,
    this.maxFileBytes = _maxCloudFileBytes,
  }) : client = client ?? _boundedHttpClient(),
       _allowInsecureHttp = false,
       assert(maxJsonBytes > 0),
       assert(maxFileBytes > 0);

  /// Local loopback-only test seam. Production synchronization requires
  /// HTTPS and a bearer token so project data is not sent anonymously.
  HttpProjectCloudSyncService.forTesting({
    required this.endpoint,
    this.bearerToken,
    HttpClient? client,
    this.maxJsonBytes = _maxCloudJsonBytes,
    this.maxFileBytes = _maxCloudFileBytes,
  }) : client = client ?? _boundedHttpClient(),
       _allowInsecureHttp = true,
       assert(maxJsonBytes > 0),
       assert(maxFileBytes > 0);

  @override
  bool get isConfigured =>
      (endpoint.scheme == 'https' ||
          (_allowInsecureHttp && endpoint.scheme == 'http')) &&
      endpoint.host.isNotEmpty &&
      (_allowInsecureHttp || bearerToken?.trim().isNotEmpty == true);

  @override
  Future<CloudSyncReceipt> pushProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) async {
    _validateProjectId(projectId);
    _requireConfigured();
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    final root = Directory(projectDirectory);
    final files = await _projectFiles(root);
    if (files.isEmpty) {
      throw const PlatformServiceException(
        code: 'cloud_sync_project_empty',
        message: 'The project directory has no portable files to sync.',
      );
    }
    final manifest = <Map<String, Object?>>[];
    for (final file in files) {
      _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
      final relative = _relativePath(root, file);
      final digest = await _sha256File(
        file,
        cancellationToken: cancellationToken,
        cancellationCode: 'cloud_sync_cancelled',
      );
      await _uploadFile(
        projectId,
        relative,
        file,
        digest,
        cancellationToken: cancellationToken,
      );
      manifest.add({
        'path': relative,
        'bytes': await file.length(),
        'sha256': digest,
      });
    }
    final manifestBody = jsonEncode({'files': manifest});
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    final response = await _requestJson(
      'PUT',
      _endpointFor(projectId, 'manifest'),
      manifestBody,
      cancellationToken: cancellationToken,
    );
    return CloudSyncReceipt(
      projectId: projectId,
      revision:
          response.headers.value('etag') ??
          sha256.convert(utf8.encode(manifestBody)).toString(),
      completedAtUtc: DateTime.now().toUtc(),
      uploaded: true,
    );
  }

  @override
  Future<CloudSyncReceipt> pullProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) async {
    _validateProjectId(projectId);
    _requireConfigured();
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    final response = await _getJson(
      _endpointFor(projectId, 'manifest'),
      cancellationToken: cancellationToken,
    );
    final rawFiles = response.body['files'];
    if (rawFiles is! List) {
      throw const PlatformServiceException(
        code: 'cloud_sync_manifest_invalid',
        message: 'The cloud manifest did not contain a file list.',
      );
    }
    final root = Directory(projectDirectory);
    await root.create(recursive: true);
    for (final raw in rawFiles) {
      _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
      if (raw is! Map) continue;
      final relative = raw['path'];
      final expectedSha = raw['sha256'];
      if (relative is! String || expectedSha is! String) {
        throw const PlatformServiceException(
          code: 'cloud_sync_manifest_invalid',
          message: 'The cloud manifest contains an invalid file entry.',
        );
      }
      final target = _safeChild(root, relative);
      await _downloadFile(
        projectId,
        relative,
        target,
        expectedSha,
        managedRoot: root,
        cancellationToken: cancellationToken,
      );
    }
    final revision =
        response.headers.value('etag') ??
        sha256.convert(utf8.encode(jsonEncode(response.body))).toString();
    return CloudSyncReceipt(
      projectId: projectId,
      revision: revision,
      completedAtUtc: DateTime.now().toUtc(),
      uploaded: false,
    );
  }

  Future<void> _uploadFile(
    String projectId,
    String relative,
    File file,
    String digest, {
    required ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    final request = await client.putUrl(
      _endpointFor(projectId, 'files/$relative'),
    );
    _authorize(request);
    request.headers.contentType = ContentType.binary;
    request.headers.set('x-stitcher-sha256', digest);
    request.headers.contentLength = await file.length();
    await request.addStream(
      file.openRead().map((chunk) {
        _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
        return chunk;
      }),
    );
    final response = await request.close();
    await response.drain<void>();
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PlatformServiceException(
        code: 'cloud_sync_upload_failed',
        message: 'The cloud server rejected $relative.',
      );
    }
  }

  Future<void> _downloadFile(
    String projectId,
    String relative,
    File target,
    String expectedSha, {
    required Directory managedRoot,
    required ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    final response = await client.getUrl(
      _endpointFor(projectId, 'files/$relative'),
    );
    _authorize(response);
    final result = await response.close();
    if (result.statusCode != 200) {
      await result.drain<void>();
      throw PlatformServiceException(
        code: 'cloud_sync_download_failed',
        message: 'The cloud server could not return $relative.',
      );
    }
    await _ensureSafeParent(root: target.parent, managedRoot: managedRoot);
    await target.parent.create(recursive: true);
    final temporary = File('${target.path}.stitcher-sync-incoming');
    try {
      if (await temporary.exists()) await temporary.delete();
      await _copyResponseToFile(
        result,
        temporary,
        maximumBytes: maxFileBytes,
        tooLargeCode: 'cloud_sync_file_too_large',
        cancellationToken: cancellationToken,
      );
      final actualSha = await _sha256File(
        temporary,
        cancellationToken: cancellationToken,
        cancellationCode: 'cloud_sync_cancelled',
      );
      if (actualSha.toLowerCase() != expectedSha.toLowerCase()) {
        throw PlatformServiceException(
          code: 'cloud_sync_digest_mismatch',
          message:
              'The downloaded cloud file failed its SHA-256 check: $relative.',
        );
      }
      if (await target.exists()) await target.delete();
      await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<_JsonResponse> _getJson(
    Uri uri, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    final request = await client.getUrl(uri);
    _authorize(request);
    final response = await request.close();
    final body = await _readBoundedResponseText(
      response,
      maxJsonBytes,
      cancellationToken: cancellationToken,
      cancellationCode: 'cloud_sync_cancelled',
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PlatformServiceException(
        code: 'cloud_sync_request_failed',
        message:
            'The cloud sync request failed with HTTP ${response.statusCode}.',
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const PlatformServiceException(
        code: 'cloud_sync_response_invalid',
        message: 'The cloud sync server returned a non-object response.',
      );
    }
    return _JsonResponse(response, Map<String, Object?>.from(decoded));
  }

  Future<_JsonResponse> _requestJson(
    String method,
    Uri uri,
    String body, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    final request = await client.openUrl(method, uri);
    _authorize(request);
    request.headers.contentType = ContentType.json;
    request.headers.contentLength = utf8.encode(body).length;
    request.write(body);
    final response = await request.close();
    final responseBody = await _readBoundedResponseText(
      response,
      maxJsonBytes,
      cancellationToken: cancellationToken,
      cancellationCode: 'cloud_sync_cancelled',
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PlatformServiceException(
        code: 'cloud_sync_request_failed',
        message:
            'The cloud sync request failed with HTTP ${response.statusCode}.',
      );
    }
    final decoded = responseBody.isEmpty
        ? <String, Object?>{}
        : jsonDecode(responseBody);
    return _JsonResponse(
      response,
      decoded is Map ? Map<String, Object?>.from(decoded) : const {},
    );
  }

  void _authorize(HttpClientRequest request) {
    final token = bearerToken;
    if (token != null && token.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
  }

  Uri _endpointFor(String projectId, String suffix) {
    final base = endpoint.path.endsWith('/')
        ? endpoint.path
        : '${endpoint.path}/';
    final encodedSuffix = suffix.split('/').map(Uri.encodeComponent).join('/');
    return endpoint.replace(
      path: '${base}projects/${Uri.encodeComponent(projectId)}/$encodedSuffix',
      query: '',
    );
  }

  void _requireConfigured() {
    if (!isConfigured) {
      throw const PlatformServiceException(
        code: 'cloud_sync_unconfigured',
        message: 'Cloud synchronization has not been configured.',
      );
    }
  }
}

class _JsonResponse {
  final HttpClientResponse response;
  final Map<String, Object?> body;

  const _JsonResponse(this.response, this.body);

  HttpHeaders get headers => response.headers;
}

class HttpPluginCatalogService implements PluginCatalogService {
  final Uri catalogUri;
  final Directory installDirectory;
  final HttpClient client;
  final bool _allowInsecureHttp;
  final int maxCatalogBytes;
  final int maxArtifactBytes;

  HttpPluginCatalogService({
    required this.catalogUri,
    required this.installDirectory,
    HttpClient? client,
    this.maxCatalogBytes = _maxPluginCatalogBytes,
    this.maxArtifactBytes = _maxPluginArtifactBytes,
  }) : client = client ?? _boundedHttpClient(),
       _allowInsecureHttp = false,
       assert(maxCatalogBytes > 0),
       assert(maxArtifactBytes > 0);

  /// Local loopback-only test seam. Production construction remains HTTPS-only.
  HttpPluginCatalogService.forTesting({
    required this.catalogUri,
    required this.installDirectory,
    HttpClient? client,
    this.maxCatalogBytes = _maxPluginCatalogBytes,
    this.maxArtifactBytes = _maxPluginArtifactBytes,
  }) : client = client ?? _boundedHttpClient(),
       _allowInsecureHttp = true,
       assert(maxCatalogBytes > 0),
       assert(maxArtifactBytes > 0);

  @override
  bool get isConfigured =>
      (catalogUri.scheme == 'https' ||
          (_allowInsecureHttp && catalogUri.scheme == 'http')) &&
      catalogUri.host.isNotEmpty;

  @override
  Future<List<PluginManifest>> discover({
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'plugin_catalog_cancelled');
    if (!isConfigured) {
      throw const PlatformServiceException(
        code: 'plugin_catalog_unconfigured',
        message: 'The plugin catalog requires an HTTPS URL.',
      );
    }
    final request = await client.getUrl(catalogUri);
    final response = await request.close();
    final body = await _readBoundedResponseText(
      response,
      maxCatalogBytes,
      cancellationToken: cancellationToken,
      cancellationCode: 'plugin_catalog_cancelled',
    );
    if (response.statusCode != 200) {
      throw const PlatformServiceException(
        code: 'plugin_catalog_failed',
        message: 'The plugin catalog could not be loaded.',
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! List) return const [];
    return [
      for (final raw in decoded)
        if (raw is Map) _manifestFromJson(raw),
    ];
  }

  @override
  Future<InstalledPlugin> install(
    PluginManifest manifest, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'plugin_catalog_cancelled');
    if (!isConfigured) {
      throw const PlatformServiceException(
        code: 'plugin_catalog_unconfigured',
        message: 'The plugin catalog requires an HTTPS URL.',
      );
    }
    _validatePluginManifest(
      manifest,
      catalogUri: catalogUri,
      allowInsecureHttp: _allowInsecureHttp,
    );
    final response = await client.getUrl(manifest.artifactUri);
    final result = await response.close();
    if (result.statusCode != 200) {
      await result.drain<void>();
      throw const PlatformServiceException(
        code: 'plugin_download_failed',
        message: 'The plugin artifact could not be downloaded.',
      );
    }
    await _ensurePluginDirectory(installDirectory);
    final pluginDirectory = Directory(
      p.join(installDirectory.path, manifest.id),
    );
    await _ensurePluginDirectory(pluginDirectory);
    final versionDirectory = Directory(
      p.join(pluginDirectory.path, manifest.version),
    );
    await _ensurePluginDirectory(versionDirectory);
    final target = File(p.join(versionDirectory.path, 'plugin.artifact'));
    if (await FileSystemEntity.type(target.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const PlatformServiceException(
        code: 'plugin_install_path_invalid',
        message: 'The plugin target cannot be a symbolic link.',
      );
    }
    final temporary = File('${target.path}.tmp');
    if (await temporary.exists()) await temporary.delete();
    try {
      await _copyResponseToFile(
        result,
        temporary,
        maximumBytes: maxArtifactBytes,
        tooLargeCode: 'plugin_artifact_too_large',
        cancellationToken: cancellationToken,
        cancellationCode: 'plugin_catalog_cancelled',
      );
      final digest = await _sha256File(
        temporary,
        cancellationToken: cancellationToken,
        cancellationCode: 'plugin_catalog_cancelled',
      );
      if (digest.toLowerCase() != manifest.artifactSha256.toLowerCase()) {
        throw const PlatformServiceException(
          code: 'plugin_digest_mismatch',
          message: 'The plugin artifact failed its SHA-256 verification.',
        );
      }
      if (await target.exists()) await target.delete();
      await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
    return InstalledPlugin(manifest: manifest, localPath: target.path);
  }

  PluginManifest _manifestFromJson(Map raw) {
    final id = raw['id'];
    final name = raw['name'];
    final version = raw['version'];
    final artifact = raw['artifactUri'];
    final digest = raw['artifactSha256'];
    if (id is! String ||
        name is! String ||
        version is! String ||
        artifact is! String ||
        digest is! String) {
      throw const PlatformServiceException(
        code: 'plugin_manifest_invalid',
        message: 'The plugin manifest fields are invalid.',
      );
    }
    final uri = Uri.tryParse(artifact);
    if (uri == null) {
      throw const PlatformServiceException(
        code: 'plugin_manifest_invalid',
        message: 'The plugin artifact URI is invalid.',
      );
    }
    final permissions = raw['permissions'];
    final manifest = PluginManifest(
      id: id,
      name: name,
      version: version,
      artifactUri: uri,
      artifactSha256: digest,
      permissions: permissions is List
          ? [
              for (final item in permissions)
                if (item is String) item,
            ]
          : const [],
    );
    _validatePluginManifest(
      manifest,
      catalogUri: catalogUri,
      allowInsecureHttp: _allowInsecureHttp,
    );
    return manifest;
  }
}

Future<List<File>> _projectFiles(Directory root) async {
  if (!await root.exists()) return const [];
  final files = <File>[];
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw const PlatformServiceException(
        code: 'cloud_sync_symlink_rejected',
        message: 'Cloud sync refuses symlinked project files.',
      );
    }
    if (type == FileSystemEntityType.file && entity is File) files.add(entity);
  }
  files.sort((left, right) => left.path.compareTo(right.path));
  return files;
}

Future<void> _ensurePluginDirectory(Directory directory) async {
  final type = await FileSystemEntity.type(directory.path, followLinks: false);
  if (type == FileSystemEntityType.link) {
    throw const PlatformServiceException(
      code: 'plugin_install_path_invalid',
      message: 'The plugin install path cannot contain a symbolic link.',
    );
  }
  if (type != FileSystemEntityType.notFound &&
      type != FileSystemEntityType.directory) {
    throw const PlatformServiceException(
      code: 'plugin_install_path_invalid',
      message: 'The plugin install path is not a directory.',
    );
  }
  await directory.create(recursive: true);
}

String _relativePath(Directory root, File file) {
  final relative = p.relative(file.path, from: root.path).replaceAll('\\', '/');
  if (relative.isEmpty || relative.startsWith('../') || relative == '..') {
    throw const PlatformServiceException(
      code: 'cloud_sync_path_invalid',
      message: 'A project file escaped its managed directory.',
    );
  }
  return relative;
}

File _safeChild(Directory root, String relative) {
  if (relative.isEmpty || p.isAbsolute(relative)) {
    throw const PlatformServiceException(
      code: 'cloud_sync_path_invalid',
      message: 'The cloud manifest contains an absolute path.',
    );
  }
  final normalized = p.normalize(relative);
  if (normalized == '..' || normalized.startsWith('..${p.separator}')) {
    throw const PlatformServiceException(
      code: 'cloud_sync_path_invalid',
      message: 'The cloud manifest contains a path escape.',
    );
  }
  return File(p.join(root.path, normalized));
}

Future<void> _ensureSafeParent({
  required Directory root,
  required Directory managedRoot,
}) async {
  final normalizedRoot = p.normalize(p.absolute(managedRoot.path));
  final normalizedParent = p.normalize(p.absolute(root.path));
  if (normalizedParent != normalizedRoot &&
      !p.isWithin(normalizedRoot, normalizedParent)) {
    throw const PlatformServiceException(
      code: 'cloud_sync_path_invalid',
      message: 'The cloud manifest contains a path escape.',
    );
  }
  final relative = p.relative(normalizedParent, from: normalizedRoot);
  var current = Directory(normalizedRoot);
  for (final segment in p.split(relative)) {
    if (segment.isEmpty || segment == '.') continue;
    current = Directory(p.join(current.path, segment));
    final type = await FileSystemEntity.type(current.path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw const PlatformServiceException(
        code: 'cloud_sync_symlink_rejected',
        message: 'Cloud sync refuses symlinked project directories.',
      );
    }
  }
}

Future<String> _sha256File(
  File file, {
  ServiceCancellationToken? cancellationToken,
  String cancellationCode = 'service_cancelled',
}) async {
  final output = AccumulatorSink<Digest>();
  final input = sha256.startChunkedConversion(output);
  await for (final chunk in file.openRead()) {
    _throwIfCancelled(cancellationToken, cancellationCode);
    input.add(chunk);
  }
  input.close();
  return output.events.single.toString();
}

Future<String> _readBoundedResponseText(
  HttpClientResponse response,
  int maximumBytes, {
  ServiceCancellationToken? cancellationToken,
  required String cancellationCode,
}) async {
  final bytes = BytesBuilder(copy: false);
  var total = 0;
  await for (final chunk in response) {
    _throwIfCancelled(cancellationToken, cancellationCode);
    total += chunk.length;
    if (total > maximumBytes) {
      throw const PlatformServiceException(
        code: 'cloud_sync_response_too_large',
        message: 'The cloud response exceeded its bounded size limit.',
      );
    }
    bytes.add(chunk);
  }
  return utf8.decode(bytes.takeBytes());
}

Future<void> _copyResponseToFile(
  HttpClientResponse response,
  File target, {
  required int maximumBytes,
  required String tooLargeCode,
  ServiceCancellationToken? cancellationToken,
  String cancellationCode = 'service_cancelled',
}) async {
  final sink = target.openWrite();
  var total = 0;
  try {
    await for (final chunk in response) {
      _throwIfCancelled(cancellationToken, cancellationCode);
      total += chunk.length;
      if (total > maximumBytes) {
        throw PlatformServiceException(
          code: tooLargeCode,
          message: 'The downloaded file exceeded its bounded size limit.',
        );
      }
      sink.add(chunk);
    }
  } finally {
    await sink.close();
  }
}

void _throwIfCancelled(
  ServiceCancellationToken? cancellationToken,
  String code,
) {
  if (cancellationToken?.isCancelled != true) return;
  throw PlatformServiceException(
    code: code,
    message: 'The streamed operation was cancelled.',
  );
}

void _validateProjectId(String id) {
  if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id)) {
    throw const PlatformServiceException(
      code: 'cloud_sync_project_id_invalid',
      message: 'The cloud project ID is invalid.',
    );
  }
}

void _validatePluginId(String id) {
  if (!RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$').hasMatch(id)) {
    throw const PlatformServiceException(
      code: 'plugin_id_invalid',
      message: 'The plugin ID is invalid.',
    );
  }
}

void _validatePluginManifest(
  PluginManifest manifest, {
  required Uri catalogUri,
  required bool allowInsecureHttp,
}) {
  _validatePluginId(manifest.id);
  if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$').hasMatch(manifest.name)) {
    throw const PlatformServiceException(
      code: 'plugin_manifest_invalid',
      message: 'The plugin name is invalid or too long.',
    );
  }
  if (!RegExp(
    r'^[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}$',
  ).hasMatch(manifest.version)) {
    throw const PlatformServiceException(
      code: 'plugin_manifest_invalid',
      message: 'The plugin version is invalid or too long.',
    );
  }
  final allowedScheme = allowInsecureHttp ? 'http' : 'https';
  if (manifest.artifactUri.scheme != allowedScheme ||
      manifest.artifactUri.host.isEmpty ||
      manifest.artifactUri.host != catalogUri.host) {
    throw const PlatformServiceException(
      code: 'plugin_artifact_uri_invalid',
      message: 'Plugin artifacts must use HTTPS on the catalog host.',
    );
  }
  if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(manifest.artifactSha256)) {
    throw const PlatformServiceException(
      code: 'plugin_digest_invalid',
      message: 'A plugin must declare a SHA-256 artifact digest.',
    );
  }
  if (manifest.permissions.length > 16 ||
      manifest.permissions.toSet().length != manifest.permissions.length ||
      manifest.permissions.any(
        (permission) =>
            !RegExp(r'^[a-z][a-z0-9_.-]{0,63}$').hasMatch(permission),
      )) {
    throw const PlatformServiceException(
      code: 'plugin_permissions_invalid',
      message: 'Plugin permissions must be unique bounded identifiers.',
    );
  }
}

HttpClient _boundedHttpClient() {
  return HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 30)
    ..maxConnectionsPerHost = 2;
}

Future<Directory> _defaultTemporaryDirectory() async => Directory.systemTemp;

Future<void> _deleteCaptureOutput(File output) async {
  try {
    if (await output.exists()) await output.delete();
  } catch (_) {
    // Best-effort cleanup must not mask the typed capture failure.
  }
}

Future<ProcessResult> _runProcess(String executable, List<String> arguments) =>
    Process.run(executable, arguments);

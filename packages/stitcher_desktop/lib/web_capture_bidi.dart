import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

typedef BiDiProcessStarter =
    Future<Process> Function(String executable, List<String> arguments);
typedef BiDiWebSocketConnector =
    Future<WebSocket> Function(String url, {Map<String, dynamic>? headers});

abstract interface class DesktopBiDiWebCaptureBackend {
  Future<CapturedMedia> capture(
    String firefoxExecutable,
    Uri uri, {
    required WebPageCaptureOptions options,
    ServiceCancellationToken? cancellationToken,
  });
}

/// W3C WebDriver BiDi backend for bounded full-page and viewport capture on
/// Firefox (`--headless --no-remote --remote-debugging-port=<port>`).
///
/// Never disables browser sandboxing, binds strictly to `127.0.0.1` with an
/// exact `--remote-allow-origins=http://127.0.0.1:<port>` allowlist, captures
/// bounded document-space strips via `browsingContext.captureScreenshot`, and
/// always tears down its isolated profile and browser process.
class BiDiDesktopWebCaptureBackend implements DesktopBiDiWebCaptureBackend {
  final BiDiProcessStarter processStarter;
  final BiDiWebSocketConnector webSocketConnector;
  final Future<Directory> Function() temporaryDirectory;

  BiDiDesktopWebCaptureBackend({
    BiDiProcessStarter? processStarter,
    BiDiWebSocketConnector? webSocketConnector,
    this.temporaryDirectory = _defaultTemporaryDirectory,
  }) : processStarter = processStarter ?? _defaultBiDiProcessStarter,
       webSocketConnector = webSocketConnector ?? _defaultWebSocketConnect;

  @override
  Future<CapturedMedia> capture(
    String firefoxExecutable,
    Uri uri, {
    required WebPageCaptureOptions options,
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken);
    final profile = await Directory.systemTemp.createTemp(
      'stitcher-bidi-profile-',
    );
    final outputDirectory = await temporaryDirectory();
    await outputDirectory.create(recursive: true);
    final output = File(
      p.join(outputDirectory.path, 'stitcher-web-${const Uuid().v4()}.png'),
    );
    final portProbe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = portProbe.port;
    await portProbe.close();

    final stopwatch = Stopwatch()..start();
    Duration remainingTimeout(String phase) {
      _throwIfCancelled(cancellationToken);
      final remaining = options.timeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        throw PlatformServiceException(
          code: 'web_capture_timeout',
          message: 'Firefox timed out during $phase.',
        );
      }
      return remaining;
    }

    await _writeProfilePrefs(profile, userAgent: options.userAgent);

    Process? process;
    Future<String>? stderrFuture;
    WebSocket? socket;
    _BiDiSession? session;
    var sessionStarted = false;
    var currentPhase = 'launch';
    var processExited = false;
    int? earlyExitCode;

    try {
      process = await processStarter(firefoxExecutable, [
        '--headless',
        '--no-remote',
        '--remote-debugging-port=$port',
        '--remote-allow-origins=http://127.0.0.1:$port',
        '--profile',
        profile.path,
        'about:blank',
      ]);
      unawaited(process.stdout.drain<void>());
      stderrFuture = _captureBoundedStderr(process.stderr);
      unawaited(
        process.exitCode.then(
          (code) {
            processExited = true;
            earlyExitCode = code;
          },
          onError: (_, __) {
            processExited = true;
          },
        ),
      );

      currentPhase = 'websocket-connect';
      socket = await _waitForBiDiSocket(
        port: port,
        remainingTimeout: () => remainingTimeout('websocket-connect'),
        hasExited: () => processExited,
        exitCode: () => earlyExitCode,
        cancellationToken: cancellationToken,
      );
      session = _BiDiSession(socket);

      currentPhase = 'session.new';
      await session.call(
        'session.new',
        params: {
          'capabilities': {
            'alwaysMatch': {'acceptInsecureCerts': false},
          },
        },
        timeout: remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );
      sessionStarted = true;

      currentPhase = 'browsingContext.getTree';
      final tree = await session.call(
        'browsingContext.getTree',
        timeout: remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );
      final contextId = _extractContextId(tree);

      currentPhase = 'browsingContext.setViewport';
      await session.call(
        'browsingContext.setViewport',
        params: {
          'context': contextId,
          'viewport': {
            'width': options.viewportWidth,
            'height': options.viewportHeight,
          },
          'devicePixelRatio': 1,
        },
        timeout: remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );

      currentPhase = 'browsingContext.navigate';
      await session.call(
        'browsingContext.navigate',
        params: {
          'context': contextId,
          'url': uri.toString(),
          'wait': 'complete',
        },
        timeout: remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );

      // Let layout/paint flush one animation frame after load completes.
      currentPhase = 'paint-settle';
      await _evaluate(
        session,
        contextId,
        'new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))))',
        remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );

      if (!options.fullPage) {
        currentPhase = 'browsingContext.captureScreenshot';
        final bytes = await _captureScreenshotBytes(
          session,
          params: {
            'context': contextId,
            'origin': 'viewport',
            'format': {'type': 'image/png'},
          },
          timeout: remainingTimeout(currentPhase),
          cancellationToken: cancellationToken,
        );
        await output.writeAsBytes(bytes, flush: true);
        return CapturedMedia(
          localPath: output.path,
          displayName: p.basename(output.path),
          mimeType: 'image/png',
          capturedAtUtc: DateTime.now().toUtc(),
        );
      }

      currentPhase = 'metrics';
      final metrics = await _pageMetrics(
        session,
        contextId,
        remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );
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
        currentPhase = 'tile-$index-metrics';
        final currentMetrics = await _pageMetrics(
          session,
          contextId,
          remainingTimeout(currentPhase),
          cancellationToken: cancellationToken,
        );
        if (currentMetrics.height > pageHeight) {
          throw const PlatformServiceException(
            code: 'web_capture_page_changed',
            message: 'The web page grew while its bounded tiles were captured.',
          );
        }
        final tileY = index * options.viewportHeight;
        final tileHeight = (pageHeight - tileY).clamp(
          0,
          options.viewportHeight,
        );
        if (tileHeight <= 0) break;

        currentPhase = 'tile-$index-capture';
        final tileBytes = await _captureScreenshotBytes(
          session,
          params: {
            'context': contextId,
            'origin': 'document',
            'format': {'type': 'image/png'},
            'clip': {
              'type': 'box',
              'x': 0,
              'y': tileY,
              'width': width,
              'height': tileHeight,
            },
          },
          timeout: remainingTimeout(currentPhase),
          cancellationToken: cancellationToken,
        );
        final tile = await _decodePngTile(tileBytes);
        try {
          final srcWidth = tile.width < width ? tile.width : width;
          final srcHeight = tile.height < tileHeight ? tile.height : tileHeight;
          if (srcWidth > 0 && srcHeight > 0) {
            canvas.drawImageRect(
              tile,
              ui.Rect.fromLTWH(0, 0, srcWidth.toDouble(), srcHeight.toDouble()),
              ui.Rect.fromLTWH(
                0,
                tileY.toDouble(),
                srcWidth.toDouble(),
                srcHeight.toDouble(),
              ),
              ui.Paint(),
            );
          }
        } finally {
          tile.dispose();
        }
      }

      currentPhase = 'encode';
      _throwIfCancelled(cancellationToken);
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
    } on PlatformServiceException catch (error) {
      await _deleteOutput(output);
      if (error.code == 'web_capture_timeout' && error.cause == null) {
        final stderrText = await _readOptionalStderr(stderrFuture);
        if (stderrText != null && stderrText.isNotEmpty) {
          throw PlatformServiceException(
            code: error.code,
            message: error.message,
            cause: 'phase=$currentPhase; stderr=$stderrText',
          );
        }
      }
      rethrow;
    } on TimeoutException catch (error) {
      await _deleteOutput(output);
      final stderrText = await _readOptionalStderr(stderrFuture);
      throw PlatformServiceException(
        code: 'web_capture_timeout',
        message: 'Firefox timed out during $currentPhase.',
        cause: stderrText == null || stderrText.isEmpty
            ? error
            : 'phase=$currentPhase; stderr=$stderrText',
      );
    } catch (error) {
      await _deleteOutput(output);
      final stderrText = await _readOptionalStderr(stderrFuture);
      throw PlatformServiceException(
        code: 'web_capture_failed',
        message: 'Firefox failed during $currentPhase.',
        cause: stderrText == null || stderrText.isEmpty
            ? error
            : '$error (stderr=$stderrText)',
      );
    } finally {
      if (sessionStarted && session != null) {
        try {
          await session.call(
            'session.end',
            timeout: const Duration(seconds: 1),
          );
        } catch (_) {}
      }
      try {
        await socket?.close();
      } catch (_) {}
      session?.dispose();
      await _terminateProcess(process);
      try {
        await profile.delete(recursive: true);
      } catch (_) {}
    }
  }

  Future<WebSocket> _waitForBiDiSocket({
    required int port,
    required Duration Function() remainingTimeout,
    required bool Function() hasExited,
    required int? Function() exitCode,
    ServiceCancellationToken? cancellationToken,
  }) async {
    final url = 'ws://127.0.0.1:$port/session';
    final headers = <String, dynamic>{'Origin': 'http://127.0.0.1:$port'};
    while (true) {
      final remaining = remainingTimeout();
      if (hasExited()) {
        throw PlatformServiceException(
          code: 'web_capture_browser_closed',
          message:
              'Firefox exited before exposing its WebDriver BiDi endpoint (exit ${exitCode() ?? -1}).',
        );
      }
      try {
        return await webSocketConnector(
          url,
          headers: headers,
        ).timeout(remaining);
      } on PlatformServiceException {
        rethrow;
      } catch (_) {
        _throwIfCancelled(cancellationToken);
        final wait = remaining < const Duration(milliseconds: 50)
            ? remaining
            : const Duration(milliseconds: 50);
        await Future<void>.delayed(wait);
      }
    }
  }

  String _extractContextId(Map<String, Object?> response) {
    final result = response['result'];
    final contexts = result is Map ? result['contexts'] : null;
    if (contexts is List) {
      for (final item in contexts) {
        if (item is Map &&
            item['context'] is String &&
            (item['context'] as String).isNotEmpty) {
          return item['context'] as String;
        }
      }
    }
    throw const PlatformServiceException(
      code: 'web_capture_bidi_error',
      message: 'Firefox did not expose an active browsing context.',
    );
  }

  Future<({int width, int height})> _pageMetrics(
    _BiDiSession session,
    String contextId,
    Duration timeout, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    final value = await _evaluate(
      session,
      contextId,
      'JSON.stringify({height: Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0, window.innerHeight), width: Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0, window.innerWidth)})',
      timeout,
      cancellationToken: cancellationToken,
    );
    if (value is! String) {
      throw const PlatformServiceException(
        code: 'web_capture_metrics_invalid',
        message: 'Firefox returned invalid page metrics.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(value);
    } on FormatException {
      throw const PlatformServiceException(
        code: 'web_capture_metrics_invalid',
        message: 'Firefox returned invalid page metrics.',
      );
    }
    if (decoded is! Map ||
        decoded['height'] is! num ||
        decoded['width'] is! num) {
      throw const PlatformServiceException(
        code: 'web_capture_metrics_invalid',
        message: 'Firefox returned invalid page metrics.',
      );
    }
    return (
      width: (decoded['width'] as num).ceil(),
      height: (decoded['height'] as num).ceil(),
    );
  }

  Future<Object?> _evaluate(
    _BiDiSession session,
    String contextId,
    String expression,
    Duration timeout, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    final reply = await session.call(
      'script.evaluate',
      params: {
        'expression': expression,
        'target': {'context': contextId},
        'awaitPromise': true,
        'resultOwnership': 'none',
      },
      timeout: timeout,
      cancellationToken: cancellationToken,
    );
    final result = reply['result'];
    if (result is! Map) {
      throw const PlatformServiceException(
        code: 'web_capture_bidi_error',
        message: 'Firefox returned an invalid script evaluation response.',
      );
    }
    if (result['type'] == 'exception') {
      throw PlatformServiceException(
        code: 'web_capture_page_error',
        message: 'The page script failed during capture.',
        cause: result['exceptionDetails'],
      );
    }
    final inner = result['result'];
    return inner is Map ? inner['value'] : null;
  }

  Future<List<int>> _captureScreenshotBytes(
    _BiDiSession session, {
    required Map<String, Object?> params,
    required Duration timeout,
    ServiceCancellationToken? cancellationToken,
  }) async {
    final reply = await session.call(
      'browsingContext.captureScreenshot',
      params: params,
      timeout: timeout,
      cancellationToken: cancellationToken,
    );
    final result = reply['result'];
    final encoded = result is Map ? result['data'] : null;
    if (encoded is! String || encoded.isEmpty) {
      throw const PlatformServiceException(
        code: 'web_capture_tile_invalid',
        message: 'Firefox returned an invalid screenshot tile.',
      );
    }
    final List<int> bytes;
    try {
      bytes = base64.decode(encoded);
    } on FormatException {
      throw const PlatformServiceException(
        code: 'web_capture_tile_invalid',
        message: 'Firefox returned malformed screenshot data.',
      );
    }
    if (bytes.length > 16 * 1024 * 1024) {
      throw const PlatformServiceException(
        code: 'web_capture_tile_too_large',
        message: 'A web capture tile exceeded its bounded byte limit.',
      );
    }
    return bytes;
  }

  Future<ui.Image> _decodePngTile(List<int> bytes) async {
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

  Future<void> _writeProfilePrefs(
    Directory profile, {
    String? userAgent,
  }) async {
    final buffer = StringBuffer()
      ..writeln('user_pref("ui.useOverlayScrollbars", 1);')
      ..writeln('user_pref("widget.gtk.overlay-scrollbars.enabled", true);')
      ..writeln('user_pref("browser.startup.page", 0);')
      ..writeln('user_pref("browser.startup.homepage", "about:blank");')
      ..writeln('user_pref("browser.aboutwelcome.enabled", false);')
      ..writeln(
        'user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);',
      )
      ..writeln('user_pref("browser.shell.checkDefaultBrowser", false);');
    if (userAgent != null && userAgent.isNotEmpty) {
      buffer.writeln(
        'user_pref("general.useragent.override", ${jsonEncode(userAgent)});',
      );
    }
    await File(
      p.join(profile.path, 'user.js'),
    ).writeAsString(buffer.toString(), flush: true);
  }
}

class _BiDiSession {
  final WebSocket _socket;
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  late final StreamSubscription<Object?> _subscription;
  int _nextId = 0;

  _BiDiSession(this._socket) {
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
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken);
    final id = ++_nextId;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    Timer? cancelPoller;
    if (cancellationToken != null) {
      cancelPoller = Timer.periodic(const Duration(milliseconds: 50), (_) {
        if (cancellationToken.isCancelled && !completer.isCompleted) {
          completer.completeError(
            const PlatformServiceException(
              code: 'web_capture_cancelled',
              message: 'Web page capture was cancelled.',
            ),
          );
        }
      });
    }
    try {
      _socket.add(jsonEncode({'id': id, 'method': method, 'params': params}));
      return await completer.future.timeout(timeout);
    } finally {
      cancelPoller?.cancel();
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
    if (decoded['type'] == 'error' || decoded['error'] != null) {
      completer.completeError(
        PlatformServiceException(
          code: 'web_capture_bidi_error',
          message:
              'Firefox rejected the WebDriver BiDi command: ${decoded['message'] ?? decoded['error']}.',
          cause: decoded,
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
    const error = PlatformServiceException(
      code: 'web_capture_browser_closed',
      message: 'Firefox closed the WebDriver BiDi session during capture.',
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

void _throwIfCancelled(ServiceCancellationToken? token) {
  if (token?.isCancelled != true) return;
  throw const PlatformServiceException(
    code: 'web_capture_cancelled',
    message: 'Web page capture was cancelled.',
  );
}

Future<Process> _defaultBiDiProcessStarter(
  String executable,
  List<String> arguments,
) => Process.start(
  executable,
  arguments,
  // Firefox 136+ gates direct WebDriver BiDi (/session without geckodriver)
  // behind MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1. Browser content sandboxing stays
  // fully enabled (never passes --no-sandbox).
  environment: const {'MOZ_REMOTE_ALLOW_SYSTEM_ACCESS': '1'},
);

Future<WebSocket> _defaultWebSocketConnect(
  String url, {
  Map<String, dynamic>? headers,
}) => WebSocket.connect(url, headers: headers);

Future<Directory> _defaultTemporaryDirectory() async => Directory.systemTemp;

Future<String> _captureBoundedStderr(
  Stream<List<int>> stderr, {
  int maxBytes = 16 * 1024,
}) async {
  final buffer = BytesBuilder(copy: false);
  var total = 0;
  try {
    await for (final chunk in stderr) {
      if (total < maxBytes) {
        final take = (maxBytes - total).clamp(0, chunk.length);
        buffer.add(take == chunk.length ? chunk : chunk.sublist(0, take));
        total += take;
      }
    }
  } catch (_) {}
  return utf8.decode(buffer.takeBytes(), allowMalformed: true).trim();
}

Future<String?> _readOptionalStderr(Future<String>? future) async {
  if (future == null) return null;
  try {
    return await future.timeout(const Duration(milliseconds: 200));
  } catch (_) {
    return null;
  }
}

Future<void> _terminateProcess(Process? process) async {
  if (process == null) return;
  try {
    process.kill();
  } catch (_) {}
  try {
    await process.exitCode.timeout(const Duration(seconds: 1));
    return;
  } catch (_) {}
  try {
    if (!Platform.isWindows) {
      process.kill(ProcessSignal.sigkill);
    } else {
      process.kill();
    }
    await process.exitCode.timeout(const Duration(milliseconds: 500));
  } catch (_) {}
}

Future<void> _deleteOutput(File output) async {
  try {
    if (await output.exists()) await output.delete();
  } catch (_) {}
}

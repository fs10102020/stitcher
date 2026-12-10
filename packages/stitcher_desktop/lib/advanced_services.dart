import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:uuid/uuid.dart';

import 'wayland_screen_cast.dart';
import 'web_capture_bidi.dart';

export 'wayland_screen_cast.dart';
export 'web_capture_bidi.dart';

typedef DesktopProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);
typedef DesktopProcessStarter =
    Future<Process> Function(String executable, List<String> arguments);

const _maxCloudJsonBytes = 1024 * 1024;
const _maxCloudFileBytes = 512 * 1024 * 1024;
const _maxPluginCatalogBytes = 1024 * 1024;
const _maxPluginArtifactBytes = 256 * 1024 * 1024;
const _maxCaptureStderrBytes = 16 * 1024;
const _maxOcrStdoutBytes = 16 * 1024 * 1024;
const _maxOcrStderrBytes = 64 * 1024;

/// Discovers a Chromium-family browser executable without invoking a shell.
///
/// Checks `STITCHER_CHROMIUM` first, then packaged binaries beside the host
/// executable, then standard Linux/Windows Chromium, Chrome, Brave, Vivaldi,
/// and Edge executable names on `PATH` and standard Windows install folders.
String? findDesktopChromiumExecutable({
  Map<String, String>? environment,
  String? executableDirectoryPath,
  bool? isWindowsOverride,
}) {
  final env = environment ?? Platform.environment;
  final isWindows = isWindowsOverride ?? Platform.isWindows;
  final override = env['STITCHER_CHROMIUM'];
  if (override != null &&
      override.trim().isNotEmpty &&
      _isRunnableBrowser(override, isWindows: isWindows)) {
    return override;
  }

  final names = isWindows
      ? const [
          'chrome.exe',
          'chromium.exe',
          'msedge.exe',
          'brave.exe',
          'vivaldi.exe',
        ]
      : const [
          'chromium',
          'chromium-browser',
          'google-chrome',
          'google-chrome-stable',
          'brave',
          'brave-browser',
          'vivaldi',
          'vivaldi-stable',
          'microsoft-edge',
          'microsoft-edge-stable',
        ];
  final exeDir =
      executableDirectoryPath ?? File(Platform.resolvedExecutable).parent.path;
  for (final name in names) {
    for (final candidate in [
      p.join(exeDir, name),
      p.join(exeDir, 'resources', 'bin', name),
    ]) {
      if (_isRunnableBrowser(candidate, isWindows: isWindows)) return candidate;
    }
  }

  final pathValue = env['PATH'];
  if (pathValue != null && pathValue.isNotEmpty) {
    final separator = isWindows ? ';' : ':';
    for (final directory in pathValue.split(separator)) {
      if (directory.isEmpty) continue;
      for (final name in names) {
        final candidate = p.join(directory, name);
        if (_isRunnableBrowser(candidate, isWindows: isWindows)) {
          return candidate;
        }
      }
    }
  }

  if (isWindows) {
    final roots = [
      env['ProgramFiles'],
      env['ProgramFiles(x86)'],
      env['LocalAppData'],
    ].whereType<String>().where((dir) => dir.isNotEmpty);
    const relativeInstallPaths = [
      r'Google\Chrome\Application\chrome.exe',
      r'Microsoft\Edge\Application\msedge.exe',
      r'BraveSoftware\Brave-Browser\Application\brave.exe',
      r'Vivaldi\Application\vivaldi.exe',
      r'Chromium\Application\chrome.exe',
    ];
    for (final root in roots) {
      for (final relative in relativeInstallPaths) {
        final candidate = p.join(root, relative);
        if (_isRunnableBrowser(candidate, isWindows: true)) return candidate;
      }
    }
  }
  return null;
}

/// Discovers a Firefox executable for W3C WebDriver BiDi web capture.
String? findDesktopFirefoxExecutable({
  Map<String, String>? environment,
  String? executableDirectoryPath,
  bool? isWindowsOverride,
}) {
  final env = environment ?? Platform.environment;
  final isWindows = isWindowsOverride ?? Platform.isWindows;
  final override = env['STITCHER_FIREFOX'];
  if (override != null &&
      override.trim().isNotEmpty &&
      _isRunnableBrowser(override, isWindows: isWindows)) {
    return override;
  }

  final names = isWindows
      ? const ['firefox.exe']
      : const ['firefox', 'firefox-esr', 'firefox-developer-edition'];
  final exeDir =
      executableDirectoryPath ?? File(Platform.resolvedExecutable).parent.path;
  for (final name in names) {
    for (final candidate in [
      p.join(exeDir, name),
      p.join(exeDir, 'resources', 'bin', name),
    ]) {
      if (_isRunnableBrowser(candidate, isWindows: isWindows)) return candidate;
    }
  }

  final pathValue = env['PATH'];
  if (pathValue != null && pathValue.isNotEmpty) {
    final separator = isWindows ? ';' : ':';
    for (final directory in pathValue.split(separator)) {
      if (directory.isEmpty) continue;
      for (final name in names) {
        final candidate = p.join(directory, name);
        if (_isRunnableBrowser(candidate, isWindows: isWindows)) {
          return candidate;
        }
      }
    }
  }

  if (isWindows) {
    final roots = [
      env['ProgramFiles'],
      env['ProgramFiles(x86)'],
      env['LocalAppData'],
    ].whereType<String>().where((dir) => dir.isNotEmpty);
    for (final root in roots) {
      final candidate = p.join(root, 'Mozilla Firefox', 'firefox.exe');
      if (_isRunnableBrowser(candidate, isWindows: true)) return candidate;
    }
  }
  return null;
}

bool _isRunnableBrowser(String path, {required bool isWindows}) {
  final file = File(path);
  if (!file.existsSync()) return false;
  if (isWindows) return true;
  try {
    return (file.statSync().mode & 0x49) != 0;
  } on FileSystemException {
    return false;
  }
}

/// Windows FFmpeg screen-capture input mode.
///
/// [gdigrab] works universally across desktop, RDP, and headless Windows CI
/// runners without requiring D3D11/DXGI Desktop Duplication. [ddagrab] uses
/// FFmpeg's DXGI Desktop Duplication filter (`-filter_complex
/// ddagrab=...,hwdownload,format=bgra`), which requires a D3D11 display output.
enum WindowsCaptureInput { gdigrab, ddagrab }

class _GstEncoderChoice {
  final List<String> encoderArgs;
  final String muxer;
  final String extension;
  final String mimeType;

  const _GstEncoderChoice({
    required this.encoderArgs,
    required this.muxer,
    required this.extension,
    required this.mimeType,
  });

  static const x264 = _GstEncoderChoice(
    encoderArgs: ['x264enc', 'tune=zerolatency', 'speed-preset=veryfast'],
    muxer: 'mp4mux',
    extension: 'mp4',
    mimeType: 'video/mp4',
  );

  static const openh264 = _GstEncoderChoice(
    encoderArgs: ['openh264enc'],
    muxer: 'mp4mux',
    extension: 'mp4',
    mimeType: 'video/mp4',
  );

  static const vp8 = _GstEncoderChoice(
    encoderArgs: ['vp8enc', 'deadline=1'],
    muxer: 'webmmux',
    extension: 'webm',
    mimeType: 'video/webm',
  );
}

/// Streams a bounded desktop screen capture to a media-tool-owned recording.
///
/// - Linux Wayland negotiates a ScreenCast session over D-Bus
///   (`org.freedesktop.portal.ScreenCast`) and captures the PipeWire stream via
///   `gst-launch-1.0 -e pipewiresrc path=<node_id> keepalive-time=100 ...`,
///   selecting an available encoder (`x264enc` -> `openh264enc` -> `vp8enc`)
///   and sending `SIGINT` so `-e` flushes EOS and writes a valid container
///   trailer.
/// - Linux X11 captures through FFmpeg `x11grab` and stops cleanly by writing
///   `'q\n'` to `stdin` (so FFmpeg exits `0` instead of `-2` on `SIGINT`).
/// - Windows supports FFmpeg `ddagrab` (`LiveCaptureBackend.windowsGraphicsCapture`)
///   with automatic fallback to `gdigrab` (`LiveCaptureBackend.ffmpegFallback`)
///   when D3D11/DXGI capture cannot initialize, stopping cleanly via `'q\n'`.
class DesktopLiveCaptureService implements LiveCaptureService {
  final StitchPlatform platform;
  final String? ffmpegExecutable;
  final String? gstLaunchExecutable;
  final String? gstInspectExecutable;
  final WindowsCaptureInput windowsCaptureInput;
  final bool allowWindowsGdigrabFallback;
  final Future<Directory> Function() temporaryDirectory;
  final Future<Process> Function(String executable, List<String> arguments)
  _processStarter;
  final DesktopProcessRunner _processRunner;
  final WaylandScreenCastPortal? _waylandPortal;
  final bool? _isWaylandOverride;
  final Map<String, String> _environment;
  final Duration _stopTimeout;
  final Duration _ddagrabStartupProbe;

  _DesktopLiveCaptureHandle? _activeHandle;

  DesktopLiveCaptureService({
    required this.platform,
    required this.ffmpegExecutable,
    this.gstLaunchExecutable,
    this.gstInspectExecutable,
    this.windowsCaptureInput = WindowsCaptureInput.gdigrab,
    this.allowWindowsGdigrabFallback = true,
    this.temporaryDirectory = _defaultTemporaryDirectory,
    Future<Process> Function(String executable, List<String> arguments)?
    processStarter,
    DesktopProcessRunner? processRunner,
    WaylandScreenCastPortal? waylandPortal,
    bool? isWayland,
    Map<String, String>? environment,
    Duration stopTimeout = const Duration(seconds: 5),
    Duration ddagrabStartupProbe = const Duration(milliseconds: 200),
  }) : _processStarter = processStarter ?? Process.start,
       _processRunner = processRunner ?? _runProcess,
       _waylandPortal = waylandPortal,
       _isWaylandOverride = isWayland,
       _environment = environment ?? Platform.environment,
       _stopTimeout = stopTimeout,
       _ddagrabStartupProbe = ddagrabStartupProbe;

  bool get _isWayland =>
      platform == StitchPlatform.linux &&
      (_isWaylandOverride ??
          (_environment['WAYLAND_DISPLAY']?.isNotEmpty == true));

  @override
  bool get isAvailable {
    if (platform == StitchPlatform.windows) {
      return ffmpegExecutable?.isNotEmpty == true;
    }
    if (platform == StitchPlatform.linux) {
      if (_isWayland) {
        return gstLaunchExecutable?.isNotEmpty == true;
      }
      return ffmpegExecutable?.isNotEmpty == true;
    }
    return false;
  }

  @override
  LiveCaptureBackend get backend {
    if (platform == StitchPlatform.windows) {
      return windowsCaptureInput == WindowsCaptureInput.ddagrab
          ? LiveCaptureBackend.windowsGraphicsCapture
          : LiveCaptureBackend.ffmpegFallback;
    }
    return _isWayland
        ? LiveCaptureBackend.linuxPipeWire
        : LiveCaptureBackend.ffmpegFallback;
  }

  @override
  Future<LiveCaptureHandle> start({
    LiveCaptureOptions options = const LiveCaptureOptions(),
  }) async {
    if (!options.isValid) {
      throw const PlatformServiceException(
        code: 'invalid_arguments',
        message: 'Live capture options exceed bounded desktop limits.',
      );
    }
    if (!isAvailable) {
      throw const PlatformServiceException(
        code: 'live_capture_unavailable',
        message: 'A supported desktop capture backend is not available.',
      );
    }
    if (options.includeAudio) {
      throw const PlatformServiceException(
        code: 'live_capture_audio_unsupported',
        message: 'Desktop live capture audio is not enabled in this build.',
      );
    }
    if (_activeHandle != null) {
      throw const PlatformServiceException(
        code: 'live_capture_in_progress',
        message: 'Another desktop live capture is already active.',
      );
    }

    final activeBackend = backend;
    final directory = await temporaryDirectory();
    await directory.create(recursive: true);

    if (activeBackend == LiveCaptureBackend.linuxPipeWire) {
      final gstExecutable = gstLaunchExecutable!;
      final encoder = await _selectGstEncoder();
      final output = File(
        p.join(
          directory.path,
          'stitcher-capture-${const Uuid().v4()}.${encoder.extension}',
        ),
      );
      final portal = _waylandPortal ?? DbusWaylandScreenCastPortal();
      final session = await portal.startSession();
      final Process process;
      try {
        process = await _processStarter(
          gstExecutable,
          _gstArguments(options, session.nodeId, output.path, encoder),
        );
      } catch (error) {
        await session.close();
        if (error is PlatformServiceException) rethrow;
        throw PlatformServiceException(
          code: 'live_capture_failed',
          message: 'Could not launch GStreamer for Wayland screen capture.',
          cause: error,
        );
      }
      unawaited(process.stdout.drain<void>());
      final stderrFuture = _captureBoundedStreamText(
        process.stderr,
        _maxCaptureStderrBytes,
      );
      late final _DesktopLiveCaptureHandle handle;
      handle = _DesktopLiveCaptureHandle(
        process: process,
        output: output,
        mimeType: encoder.mimeType,
        backend: activeBackend,
        platform: platform,
        stderrFuture: stderrFuture,
        maxDuration: options.maxDuration,
        waylandSession: session,
        stopTimeout: _stopTimeout,
        onReleased: () {
          if (identical(_activeHandle, handle)) _activeHandle = null;
        },
      );
      _activeHandle = handle;
      return handle;
    }

    final executable = ffmpegExecutable!;
    final output = File(
      p.join(directory.path, 'stitcher-capture-${const Uuid().v4()}.mp4'),
    );
    var resolvedBackend = activeBackend;
    var inputMode = windowsCaptureInput;
    Process process;
    Future<String> stderrFuture;

    try {
      process = await _processStarter(
        executable,
        _ffmpegArguments(options, output.path, inputMode: inputMode),
      );
      unawaited(process.stdout.drain<void>());
      stderrFuture = _captureBoundedStreamText(
        process.stderr,
        _maxCaptureStderrBytes,
      );
    } catch (error) {
      if (platform == StitchPlatform.windows &&
          inputMode == WindowsCaptureInput.ddagrab &&
          allowWindowsGdigrabFallback) {
        inputMode = WindowsCaptureInput.gdigrab;
        resolvedBackend = LiveCaptureBackend.ffmpegFallback;
        try {
          process = await _processStarter(
            executable,
            _ffmpegArguments(options, output.path, inputMode: inputMode),
          );
          unawaited(process.stdout.drain<void>());
          stderrFuture = _captureBoundedStreamText(
            process.stderr,
            _maxCaptureStderrBytes,
          );
        } catch (fallbackError) {
          if (fallbackError is PlatformServiceException) rethrow;
          throw PlatformServiceException(
            code: 'live_capture_failed',
            message: 'Could not launch FFmpeg for desktop screen capture.',
            cause: fallbackError,
          );
        }
      } else {
        if (error is PlatformServiceException) rethrow;
        throw PlatformServiceException(
          code: 'live_capture_failed',
          message: 'Could not launch FFmpeg for desktop screen capture.',
          cause: error,
        );
      }
    }

    // If Windows ddagrab exits immediately with a non-zero code (for example
    // on RDP or headless runners without a D3D11 desktop output), fall back
    // cleanly to gdigrab before handing the active handle to the caller.
    if (platform == StitchPlatform.windows &&
        inputMode == WindowsCaptureInput.ddagrab &&
        allowWindowsGdigrabFallback &&
        _ddagrabStartupProbe > Duration.zero) {
      final earlyExit = await Future.any<int?>([
        process.exitCode.then<int?>((code) => code, onError: (_, __) => -1),
        Future<int?>.delayed(_ddagrabStartupProbe, () => null),
      ]);
      if (earlyExit != null && earlyExit != 0) {
        await _deleteCaptureOutput(output);
        inputMode = WindowsCaptureInput.gdigrab;
        resolvedBackend = LiveCaptureBackend.ffmpegFallback;
        try {
          process = await _processStarter(
            executable,
            _ffmpegArguments(options, output.path, inputMode: inputMode),
          );
          unawaited(process.stdout.drain<void>());
          stderrFuture = _captureBoundedStreamText(
            process.stderr,
            _maxCaptureStderrBytes,
          );
        } catch (fallbackError) {
          if (fallbackError is PlatformServiceException) rethrow;
          throw PlatformServiceException(
            code: 'live_capture_failed',
            message: 'Could not launch FFmpeg for desktop screen capture.',
            cause: fallbackError,
          );
        }
      }
    }

    late final _DesktopLiveCaptureHandle handle;
    handle = _DesktopLiveCaptureHandle(
      process: process,
      output: output,
      mimeType: 'video/mp4',
      backend: resolvedBackend,
      platform: platform,
      stderrFuture: stderrFuture,
      stopTimeout: _stopTimeout,
      onReleased: () {
        if (identical(_activeHandle, handle)) _activeHandle = null;
      },
    );
    _activeHandle = handle;
    return handle;
  }

  Future<_GstEncoderChoice> _selectGstEncoder() async {
    final inspect = gstInspectExecutable;
    if (inspect == null || inspect.isEmpty) {
      return _GstEncoderChoice.x264;
    }
    Future<bool> hasElement(String element) async {
      try {
        final result = await _processRunner(inspect, [element]).timeout(
          const Duration(seconds: 3),
          onTimeout: () => ProcessResult(-1, 124, '', ''),
        );
        return result.exitCode == 0;
      } catch (_) {
        return false;
      }
    }

    if (!await hasElement('pipewiresrc')) {
      throw const PlatformServiceException(
        code: 'live_capture_unavailable',
        message: 'GStreamer pipewiresrc plugin is not installed.',
      );
    }
    if (await hasElement('mp4mux')) {
      if (await hasElement('x264enc')) return _GstEncoderChoice.x264;
      if (await hasElement('openh264enc')) return _GstEncoderChoice.openh264;
    }
    if (await hasElement('webmmux') && await hasElement('vp8enc')) {
      return _GstEncoderChoice.vp8;
    }
    throw const PlatformServiceException(
      code: 'live_capture_unavailable',
      message:
          'No supported GStreamer video encoder (x264enc, openh264enc, or vp8enc) is installed.',
    );
  }

  List<String> _gstArguments(
    LiveCaptureOptions options,
    int nodeId,
    String output,
    _GstEncoderChoice encoder,
  ) {
    final width = _evenDimension(options.maxWidth);
    final height = _evenDimension(options.maxHeight);
    return <String>[
      '-e',
      'pipewiresrc',
      'path=$nodeId',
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
      'video/x-raw,format=I420,width=[16,$width],height=[16,$height],framerate=${options.framesPerSecond}/1',
      '!',
      ...encoder.encoderArgs,
      '!',
      encoder.muxer,
      '!',
      'filesink',
      'location=$output',
    ];
  }

  List<String> _ffmpegArguments(
    LiveCaptureOptions options,
    String output, {
    required WindowsCaptureInput inputMode,
  }) {
    final maxW = _evenDimension(options.maxWidth);
    final maxH = _evenDimension(options.maxHeight);
    final duration = (options.maxDuration.inMilliseconds / 1000).toString();
    final scaleFilter =
        "scale='min(iw,$maxW)':'min(ih,$maxH)':force_original_aspect_ratio=decrease,"
        'scale=trunc(iw/2)*2:trunc(ih/2)*2';
    final common = <String>['-hide_banner', '-loglevel', 'error', '-y'];
    final input = switch (platform) {
      StitchPlatform.windows when inputMode == WindowsCaptureInput.ddagrab =>
        <String>[
          '-filter_complex',
          'ddagrab=framerate=${options.framesPerSecond},hwdownload,format=bgra,$scaleFilter',
        ],
      StitchPlatform.windows => <String>[
        '-f',
        'gdigrab',
        '-framerate',
        '${options.framesPerSecond}',
        '-i',
        'desktop',
        '-vf',
        scaleFilter,
      ],
      _ => <String>[
        '-f',
        'x11grab',
        '-framerate',
        '${options.framesPerSecond}',
        '-i',
        '${_environment['DISPLAY'] ?? ':0.0'}',
        '-vf',
        scaleFilter,
      ],
    };
    return [
      ...common,
      ...input,
      '-t',
      duration,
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

  static int _evenDimension(int value) =>
      value > 2 && value.isOdd ? value - 1 : (value < 2 ? 2 : value);
}

class _DesktopLiveCaptureHandle implements LiveCaptureHandle {
  final Process process;
  final File output;
  final String mimeType;
  @override
  final LiveCaptureBackend backend;
  final StitchPlatform platform;
  final Future<String> stderrFuture;
  final WaylandScreenCastSession? waylandSession;
  final Duration stopTimeout;
  final void Function() onReleased;
  final String _id = const Uuid().v4();
  Timer? _maxDurationTimer;
  Timer? _killFallbackTimer;
  bool _processExited = false;
  bool _gracefulStopSent = false;
  bool _cancelled = false;
  bool _released = false;
  Future<CapturedMedia?>? _finishing;

  _DesktopLiveCaptureHandle({
    required this.process,
    required this.output,
    required this.mimeType,
    required this.backend,
    required this.platform,
    required this.stderrFuture,
    required this.onReleased,
    this.waylandSession,
    Duration? maxDuration,
    this.stopTimeout = const Duration(seconds: 5),
  }) {
    unawaited(
      process.exitCode.then(
        (_) {
          _processExited = true;
          _maxDurationTimer?.cancel();
          _killFallbackTimer?.cancel();
          if (waylandSession != null && _finishing == null) {
            unawaited(waylandSession!.close());
          }
        },
        onError: (_, __) {
          _processExited = true;
          _maxDurationTimer?.cancel();
          _killFallbackTimer?.cancel();
          if (waylandSession != null && _finishing == null) {
            unawaited(waylandSession!.close());
          }
        },
      ),
    );
    if (maxDuration != null) {
      _maxDurationTimer = Timer(maxDuration, _handleMaxDurationReached);
    }
  }

  void _release() {
    if (_released) return;
    _released = true;
    onReleased();
  }

  void _handleMaxDurationReached() {
    if (_processExited || _finishing != null || _gracefulStopSent) return;
    _gracefulStopSent = true;
    // gst-launch-1.0 -e turns SIGINT into EOS so mp4mux/webmmux finalizes cleanly.
    try {
      process.kill(ProcessSignal.sigint);
    } catch (_) {
      // Process may have already exited.
    }
    _killFallbackTimer ??= Timer(stopTimeout, () {
      if (!_processExited) {
        try {
          process.kill(ProcessSignal.sigkill);
        } catch (_) {}
      }
    });
  }

  @override
  String get id => _id;

  @override
  Future<CapturedMedia> stop() async {
    final future = _finishing ??= _finish(cancelled: false);
    final media = await future;
    if (media == null || _cancelled) {
      throw const PlatformServiceException(
        code: 'live_capture_cancelled',
        message: 'Live capture was cancelled.',
      );
    }
    return media;
  }

  @override
  Future<void> cancel() async {
    if (_finishing != null) {
      try {
        await _finishing;
      } catch (_) {}
      if (!_cancelled) {
        _cancelled = true;
        await _deleteOutput();
      }
      return;
    }
    _cancelled = true;
    _finishing = _finish(cancelled: true);
    await _finishing;
  }

  Future<CapturedMedia?> _finish({required bool cancelled}) async {
    _maxDurationTimer?.cancel();
    _killFallbackTimer?.cancel();
    final isWindows = platform == StitchPlatform.windows;
    final usesGstreamer = backend == LiveCaptureBackend.linuxPipeWire;

    final int exitCode;
    try {
      if (cancelled) {
        if (!_processExited) {
          try {
            if (isWindows) {
              process.kill();
            } else {
              process.kill(ProcessSignal.sigterm);
            }
          } catch (_) {}
        }
      } else if (!_processExited && !_gracefulStopSent) {
        _gracefulStopSent = true;
        if (usesGstreamer) {
          try {
            process.kill(ProcessSignal.sigint);
          } catch (_) {}
        } else {
          // FFmpeg exits 0 cleanly when sent 'q\n' on stdin on BOTH Linux X11
          // and Windows (SIGINT causes FFmpeg to exit -2 / 255 on Linux).
          try {
            process.stdin.write('q\n');
            await process.stdin.flush();
            await process.stdin.close();
          } catch (_) {
            // Process may have already exited; exitCode check below decides outcome.
          }
        }
      }
      exitCode = await process.exitCode.timeout(
        stopTimeout,
        onTimeout: () async {
          try {
            if (isWindows) {
              process.kill();
            } else {
              process.kill(ProcessSignal.sigkill);
            }
          } catch (_) {}
          try {
            await process.exitCode.timeout(const Duration(milliseconds: 500));
          } catch (_) {}
          return -1;
        },
      );
    } finally {
      _killFallbackTimer?.cancel();
      await waylandSession?.close();
      _release();
    }

    if (cancelled) {
      await _deleteOutput();
      return null;
    }
    if (exitCode != 0 || !await output.exists() || await output.length() == 0) {
      final stderrText = await _readOptionalBoundedText(stderrFuture);
      await _deleteOutput();
      throw PlatformServiceException(
        code: 'live_capture_failed',
        message: 'The desktop capture backend did not produce a recording.',
        cause: stderrText == null || stderrText.isEmpty
            ? 'exitCode=$exitCode'
            : 'exitCode=$exitCode; stderr=$stderrText',
      );
    }
    return CapturedMedia(
      localPath: output.path,
      displayName: p.basename(output.path),
      mimeType: mimeType,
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
    ServiceCancellationToken? cancellationToken,
  });
}

class DesktopWebPageCaptureService implements WebPageCaptureService {
  final String? chromiumExecutable;
  final String? firefoxExecutable;
  final DesktopProcessRunner? _processRunnerOverride;
  final DesktopProcessStarter _processStarter;
  final Future<Directory> Function() temporaryDirectory;
  final DesktopCdpWebCaptureBackend cdpBackend;
  final DesktopBiDiWebCaptureBackend bidiBackend;

  DesktopWebPageCaptureService({
    required this.chromiumExecutable,
    this.firefoxExecutable,
    DesktopProcessRunner? processRunner,
    DesktopProcessStarter? processStarter,
    this.temporaryDirectory = _defaultTemporaryDirectory,
    DesktopCdpWebCaptureBackend? cdpBackend,
    DesktopBiDiWebCaptureBackend? bidiBackend,
  }) : _processRunnerOverride = processRunner,
       _processStarter = processStarter ?? Process.start,
       cdpBackend =
           cdpBackend ??
           CdpDesktopWebCaptureBackend(temporaryDirectory: temporaryDirectory),
       bidiBackend =
           bidiBackend ??
           BiDiDesktopWebCaptureBackend(temporaryDirectory: temporaryDirectory);

  @override
  bool get isAvailable =>
      (chromiumExecutable?.isNotEmpty ?? false) ||
      (firefoxExecutable?.isNotEmpty ?? false);

  @override
  Future<CapturedMedia> capture(
    Uri uri, {
    WebPageCaptureOptions options = const WebPageCaptureOptions(),
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'web_capture_cancelled');
    if (!isAvailable) {
      throw const PlatformServiceException(
        code: 'web_capture_unavailable',
        message: 'A Chromium-compatible browser or Firefox is not installed.',
      );
    }
    final scheme = uri.scheme.toLowerCase();
    if ((scheme != 'http' && scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (uri.hasPort && uri.port <= 0)) {
      throw const PlatformServiceException(
        code: 'web_capture_invalid_url',
        message:
            'Web capture accepts only valid HTTP and HTTPS URLs without embedded credentials.',
      );
    }

    if (chromiumExecutable == null || chromiumExecutable!.isEmpty) {
      try {
        return await bidiBackend.capture(
          firefoxExecutable!,
          uri,
          options: options,
          cancellationToken: cancellationToken,
        );
      } on PlatformServiceException {
        rethrow;
      } on TimeoutException catch (error) {
        throw PlatformServiceException(
          code: 'web_capture_timeout',
          message: 'Firefox timed out while capturing the page.',
          cause: error,
        );
      } catch (error) {
        throw PlatformServiceException(
          code: 'web_capture_failed',
          message: 'Firefox could not capture the requested page.',
          cause: error,
        );
      }
    }

    if (options.fullPage) {
      try {
        return await cdpBackend.capture(
          chromiumExecutable!,
          uri,
          options: options,
          cancellationToken: cancellationToken,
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

    if (_processRunnerOverride != null) {
      final result =
          await _processRunnerOverride(chromiumExecutable!, arguments).timeout(
            options.timeout,
            onTimeout: () =>
                ProcessResult(-1, 124, '', 'web capture timed out'),
          );
      _throwIfCancelled(cancellationToken, 'web_capture_cancelled');
      if (result.exitCode != 0 || !await output.exists()) {
        await _deleteCaptureOutput(output);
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

    Process? process;
    Future<String>? stderrFuture;
    try {
      process = await _processStarter(chromiumExecutable!, arguments);
      unawaited(process.stdout.drain<void>());
      stderrFuture = _captureBoundedStreamText(
        process.stderr,
        _maxCaptureStderrBytes,
      );
      final exitCode = await _waitForProcessWithCancel(
        process: process,
        timeout: options.timeout,
        cancellationToken: cancellationToken,
        timeoutCode: 'web_capture_timeout',
        timeoutMessage: 'The browser timed out while capturing the page.',
        cancelCode: 'web_capture_cancelled',
        cancelMessage: 'Web page capture was cancelled.',
      );
      if (exitCode != 0 || !await output.exists()) {
        final stderrText = await _readOptionalBoundedText(stderrFuture);
        await _deleteCaptureOutput(output);
        throw PlatformServiceException(
          code: 'web_capture_failed',
          message: 'The browser could not capture the requested page.',
          cause: stderrText == null || stderrText.isEmpty
              ? 'exitCode=$exitCode'
              : 'exitCode=$exitCode; stderr=$stderrText',
        );
      }
      return CapturedMedia(
        localPath: output.path,
        displayName: 'web-capture.png',
        mimeType: 'image/png',
        capturedAtUtc: DateTime.now().toUtc(),
      );
    } on PlatformServiceException {
      await _deleteCaptureOutput(output);
      rethrow;
    } catch (error) {
      await _deleteCaptureOutput(output);
      throw PlatformServiceException(
        code: 'web_capture_failed',
        message: 'The browser could not capture the requested page.',
        cause: error,
      );
    } finally {
      await _terminateSubprocess(process);
    }
  }
}

/// Chromium DevTools Protocol backend for bounded full-page capture.
///
/// Captures bounded document-space PNG strips via `Page.captureScreenshot`
/// with `captureBeyondViewport: true` and an explicit viewport-sized `clip`
/// (eliminating sticky/fixed element duplication and smooth-scroll races).
/// The final Flutter image is capped by [WebPageCaptureOptions], and the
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
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'web_capture_cancelled');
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

    final stopwatch = Stopwatch()..start();
    var currentPhase = 'launch';
    Duration remainingTimeout(String phase) {
      _throwIfCancelled(cancellationToken, 'web_capture_cancelled');
      final remaining = options.timeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        throw PlatformServiceException(
          code: 'web_capture_timeout',
          message: 'Chromium timed out during $phase.',
        );
      }
      return remaining;
    }

    Process? process;
    Future<String>? stderrFuture;
    WebSocket? socket;
    _CdpSession? session;
    var processExited = false;
    int? earlyExitCode;
    try {
      process = await processStarter(chromiumExecutable, [
        '--headless=new',
        '--disable-gpu',
        '--disable-dev-shm-usage',
        '--hide-scrollbars',
        '--no-first-run',
        '--no-default-browser-check',
        '--remote-allow-origins=http://127.0.0.1:$port',
        '--remote-debugging-address=127.0.0.1',
        '--remote-debugging-port=$port',
        '--user-data-dir=${profile.path}',
        'about:blank',
      ]);
      unawaited(process.stdout.drain<void>());
      stderrFuture = _captureBoundedStreamText(
        process.stderr,
        _maxCaptureStderrBytes,
      );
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

      currentPhase = 'devtools-target';
      final websocketUri = await _waitForPageTarget(
        port,
        remainingTimeout: () => remainingTimeout('devtools-target'),
        hasExited: () => processExited,
        exitCode: () => earlyExitCode,
        cancellationToken: cancellationToken,
      );
      currentPhase = 'websocket-connect';
      socket = await WebSocket.connect(
        websocketUri.toString(),
        headers: {'Origin': 'http://127.0.0.1:$port'},
      ).timeout(remainingTimeout(currentPhase));
      session = _CdpSession(socket);

      currentPhase = 'Page.enable';
      await session.call(
        'Page.enable',
        timeout: remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );
      currentPhase = 'Runtime.enable';
      await session.call(
        'Runtime.enable',
        timeout: remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );
      if (options.userAgent != null && options.userAgent!.isNotEmpty) {
        currentPhase = 'Emulation.setUserAgentOverride';
        await session.call(
          'Emulation.setUserAgentOverride',
          params: {'userAgent': options.userAgent!},
          timeout: remainingTimeout(currentPhase),
          cancellationToken: cancellationToken,
        );
      }
      currentPhase = 'Emulation.setDeviceMetricsOverride';
      await session.call(
        'Emulation.setDeviceMetricsOverride',
        params: {
          'width': options.viewportWidth,
          'height': options.viewportHeight,
          'deviceScaleFactor': 1,
          'mobile': false,
        },
        timeout: remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );

      // Register load-event waiter BEFORE Page.navigate so we never race
      // about:blank's readyState === 'complete'.
      currentPhase = 'Page.navigate';
      final loadEventFuture = session.waitForEvent('Page.loadEventFired');
      await session.call(
        'Page.navigate',
        params: {'url': uri.toString()},
        timeout: remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );
      currentPhase = 'document-load';
      await _waitForDocument(
        session,
        loadEventFuture: loadEventFuture,
        remainingTimeout: () => remainingTimeout('document-load'),
        cancellationToken: cancellationToken,
      );

      // Reset scroll instantly and let layout/paint flush one animation frame.
      currentPhase = 'paint-settle';
      await _evaluate(
        session,
        'new Promise(resolve => { window.scrollTo({top: 0, left: 0, behavior: "instant"}); requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))); })',
        remainingTimeout(currentPhase),
        cancellationToken: cancellationToken,
      );

      currentPhase = 'metrics';
      final metrics = await _pageMetrics(
        session,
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
        final tile = await _captureTile(
          session,
          x: 0,
          y: tileY,
          width: width,
          height: tileHeight,
          timeout: remainingTimeout(currentPhase),
          cancellationToken: cancellationToken,
        );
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
      _throwIfCancelled(cancellationToken, 'web_capture_cancelled');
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
      await _deleteCaptureOutput(output);
      if (error.code == 'web_capture_timeout' && error.cause == null) {
        final stderrText = await _readOptionalBoundedText(stderrFuture);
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
      await _deleteCaptureOutput(output);
      final stderrText = await _readOptionalBoundedText(stderrFuture);
      throw PlatformServiceException(
        code: 'web_capture_timeout',
        message: 'Chromium timed out during $currentPhase.',
        cause: stderrText == null || stderrText.isEmpty
            ? error
            : 'phase=$currentPhase; stderr=$stderrText',
      );
    } catch (_) {
      await _deleteCaptureOutput(output);
      rethrow;
    } finally {
      try {
        await socket?.close();
      } catch (_) {}
      session?.dispose();
      await _terminateSubprocess(process);
      try {
        await profile.delete(recursive: true);
      } catch (_) {}
    }
  }

  Future<Uri> _waitForPageTarget(
    int port, {
    required Duration Function() remainingTimeout,
    required bool Function() hasExited,
    required int? Function() exitCode,
    ServiceCancellationToken? cancellationToken,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 2)
      ..idleTimeout = const Duration(seconds: 2);
    try {
      while (true) {
        final remaining = remainingTimeout();
        if (hasExited()) {
          throw PlatformServiceException(
            code: 'web_capture_browser_closed',
            message:
                'Chromium exited before exposing a DevTools page (exit ${exitCode() ?? -1}).',
          );
        }
        try {
          final request = await client
              .getUrl(Uri.parse('http://127.0.0.1:$port/json/list'))
              .timeout(remaining);
          request.followRedirects = false;
          final response = await request.close().timeout(remaining);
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
        } on PlatformServiceException {
          rethrow;
        } catch (_) {
          // Chromium may need several polls to bind its debugging endpoint.
        }
        _throwIfCancelled(cancellationToken, 'web_capture_cancelled');
        final wait = remaining < const Duration(milliseconds: 50)
            ? remaining
            : const Duration(milliseconds: 50);
        await Future<void>.delayed(wait);
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _waitForDocument(
    _CdpSession session, {
    required Future<void> loadEventFuture,
    required Duration Function() remainingTimeout,
    ServiceCancellationToken? cancellationToken,
  }) async {
    try {
      await loadEventFuture.timeout(remainingTimeout());
    } on TimeoutException {
      throw const PlatformServiceException(
        code: 'web_capture_timeout',
        message: 'The page did not finish loading before the timeout.',
      );
    }
    while (true) {
      final remaining = remainingTimeout();
      final state = await _evaluate(
        session,
        'JSON.stringify({readyState: document.readyState, href: location.href})',
        remaining,
        cancellationToken: cancellationToken,
      );
      if (state is String) {
        try {
          final decoded = jsonDecode(state);
          if (decoded is Map &&
              decoded['readyState'] == 'complete' &&
              decoded['href'] != 'about:blank') {
            return;
          }
        } on FormatException {
          // Poll again if serialization was transient.
        }
      }
      _throwIfCancelled(cancellationToken, 'web_capture_cancelled');
      final wait = remaining < const Duration(milliseconds: 50)
          ? remaining
          : const Duration(milliseconds: 50);
      await Future<void>.delayed(wait);
    }
  }

  Future<_CdpPageMetrics> _pageMetrics(
    _CdpSession session,
    Duration timeout, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    final value = await _evaluate(
      session,
      'JSON.stringify({height: Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0, window.innerHeight), width: Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0, window.innerWidth)})',
      timeout,
      cancellationToken: cancellationToken,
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

  Future<ui.Image> _captureTile(
    _CdpSession session, {
    required int x,
    required int y,
    required int width,
    required int height,
    required Duration timeout,
    ServiceCancellationToken? cancellationToken,
  }) async {
    final reply = await session.call(
      'Page.captureScreenshot',
      params: {
        'format': 'png',
        'fromSurface': true,
        'captureBeyondViewport': true,
        'clip': {'x': x, 'y': y, 'width': width, 'height': height, 'scale': 1},
      },
      timeout: timeout,
      cancellationToken: cancellationToken,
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
    Duration timeout, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    final reply = await session.call(
      'Runtime.evaluate',
      params: {
        'expression': expression,
        'returnByValue': true,
        'awaitPromise': true,
      },
      timeout: timeout,
      cancellationToken: cancellationToken,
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
  final Map<String, List<Completer<void>>> _eventWaiters = {};
  late final StreamSubscription<Object?> _subscription;
  int _nextId = 0;

  _CdpSession(this._socket) {
    _subscription = _socket.listen(
      _handleMessage,
      onError: _handleError,
      onDone: _handleDone,
    );
  }

  Future<void> waitForEvent(String method) {
    final completer = Completer<void>();
    (_eventWaiters[method] ??= []).add(completer);
    return completer.future;
  }

  Future<Map<String, Object?>> call(
    String method, {
    Map<String, Object?> params = const {},
    required Duration timeout,
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'web_capture_cancelled');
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
    if (decoded is! Map) return;
    if (decoded['id'] is num) {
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
      return;
    }
    final method = decoded['method'];
    if (method is String) {
      final waiters = _eventWaiters.remove(method);
      if (waiters != null) {
        for (final waiter in waiters) {
          if (!waiter.isCompleted) waiter.complete();
        }
      }
    }
  }

  void _handleError(Object error, StackTrace stackTrace) {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }
    for (final waiters in _eventWaiters.values) {
      for (final waiter in waiters) {
        if (!waiter.isCompleted) waiter.completeError(error, stackTrace);
      }
    }
  }

  void _handleDone() {
    const error = PlatformServiceException(
      code: 'web_capture_browser_closed',
      message: 'Chromium closed the DevTools session during capture.',
    );
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    for (final waiters in _eventWaiters.values) {
      for (final waiter in waiters) {
        if (!waiter.isCompleted) waiter.completeError(error);
      }
    }
  }

  void dispose() {
    unawaited(_subscription.cancel());
    _pending.clear();
    _eventWaiters.clear();
  }
}

class DesktopOcrService implements OcrService {
  final String? tesseractExecutable;
  final DesktopProcessRunner? _processRunnerOverride;
  final DesktopProcessStarter _processStarter;
  final Duration timeout;

  const DesktopOcrService({
    required this.tesseractExecutable,
    DesktopProcessRunner? processRunner,
    DesktopProcessStarter? processStarter,
    this.timeout = const Duration(seconds: 60),
  }) : _processRunnerOverride = processRunner,
       _processStarter = processStarter ?? Process.start;

  @override
  bool get isAvailable => tesseractExecutable != null;

  @override
  Future<List<String>> listAvailableLanguages() async {
    final executable = tesseractExecutable;
    if (executable == null) return const [];
    final ProcessResult result;
    try {
      final runner = _processRunnerOverride ?? _runProcess;
      result = await runner(executable, const ['--list-langs']).timeout(
        const Duration(seconds: 10),
        onTimeout: () => ProcessResult(-1, 124, '', 'list-langs timed out'),
      );
    } catch (_) {
      return const [];
    }
    if (result.exitCode != 0) return const [];
    // Some Tesseract builds print the language list to stdout, others to stderr.
    final raw = '${result.stdout}\n${result.stderr}';
    final lines = raw.split(RegExp(r'\r?\n'));
    final languages = <String>{};
    var sawHeader = false;
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.toLowerCase().startsWith('list of available languages')) {
        sawHeader = true;
        continue;
      }
      if (!sawHeader && line.contains(' ')) continue;
      if (line == 'osd') continue;
      if (_validOcrLanguagePattern.hasMatch(line) && line.length <= 32) {
        languages.add(line);
      }
    }
    final sorted = languages.toList()..sort();
    return List.unmodifiable(sorted);
  }

  @override
  Future<OcrResult> recognize(
    String localPath, {
    String language = 'eng',
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'ocr_cancelled');
    final executable = tesseractExecutable;
    if (executable == null) {
      throw const PlatformServiceException(
        code: 'ocr_unavailable',
        message: 'Tesseract is not installed on this desktop.',
      );
    }
    final trimmedLanguage = language.trim();
    if (trimmedLanguage.isEmpty ||
        trimmedLanguage.length > 32 ||
        !_validOcrLanguagePattern.hasMatch(trimmedLanguage)) {
      throw const PlatformServiceException(
        code: 'ocr_invalid_language',
        message: 'The OCR language code is invalid.',
      );
    }
    final safePath = localPath.startsWith('-')
        ? p.normalize(p.absolute(localPath))
        : localPath;
    final arguments = <String>[
      safePath,
      'stdout',
      '-l',
      trimmedLanguage,
      '--psm',
      '6',
      'tsv',
    ];

    if (_processRunnerOverride != null) {
      final result = await _processRunnerOverride(executable, arguments)
          .timeout(
            timeout,
            onTimeout: () => throw const PlatformServiceException(
              code: 'ocr_timeout',
              message: 'Tesseract timed out while reading the image.',
            ),
          );
      _throwIfCancelled(cancellationToken, 'ocr_cancelled');
      if (result.exitCode != 0) {
        throw PlatformServiceException(
          code: 'ocr_failed',
          message: 'The OCR backend could not read the image.',
          cause: _truncateStderr(result.stderr.toString()),
        );
      }
      return _parseTsv(trimmedLanguage, result.stdout.toString());
    }

    Process? process;
    try {
      process = await _processStarter(executable, arguments);
      final stdoutFuture = _captureBoundedStreamText(
        process.stdout,
        _maxOcrStdoutBytes,
      );
      final stderrFuture = _captureBoundedStreamText(
        process.stderr,
        _maxOcrStderrBytes,
      );
      final exitCode = await _waitForProcessWithCancel(
        process: process,
        timeout: timeout,
        cancellationToken: cancellationToken,
        timeoutCode: 'ocr_timeout',
        timeoutMessage: 'Tesseract timed out while reading the image.',
        cancelCode: 'ocr_cancelled',
        cancelMessage: 'OCR recognition was cancelled.',
      );
      final stdoutText = await stdoutFuture;
      final stderrText = await stderrFuture;
      if (exitCode != 0) {
        throw PlatformServiceException(
          code: 'ocr_failed',
          message: 'The OCR backend could not read the image.',
          cause: stderrText.isEmpty ? 'exitCode=$exitCode' : stderrText,
        );
      }
      return _parseTsv(trimmedLanguage, stdoutText);
    } on PlatformServiceException {
      rethrow;
    } on ProcessException catch (error) {
      throw PlatformServiceException(
        code: 'ocr_unavailable',
        message: 'Tesseract could not be executed on this desktop.',
        cause: error,
      );
    } finally {
      await _terminateSubprocess(process);
    }
  }

  static final RegExp _validOcrLanguagePattern = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9_]*(?:\+[A-Za-z0-9][A-Za-z0-9_]*)*$',
  );

  static String _truncateStderr(String value) {
    final trimmed = value.trim();
    if (trimmed.length <= _maxOcrStderrBytes) return trimmed;
    return '${trimmed.substring(0, _maxOcrStderrBytes)} [truncated]';
  }

  OcrResult _parseTsv(String language, String value) {
    final blocks = <OcrTextBlock>[];
    final textBuffer = StringBuffer();
    String? previousParagraphKey;
    String? previousLineKey;
    final lines = value.split(RegExp(r'\r?\n'));
    for (final line in lines.skip(1)) {
      if (line.isEmpty) continue;
      final fields = line.split('\t');
      if (fields.length < 12) continue;
      if (fields[0].trim() != '5') continue;
      final text = fields.sublist(11).join('\t').trim();
      final confidence = double.tryParse(fields[10].trim()) ?? -1;
      final left = double.tryParse(fields[6].trim());
      final top = double.tryParse(fields[7].trim());
      final width = double.tryParse(fields[8].trim());
      final height = double.tryParse(fields[9].trim());
      if (text.isEmpty ||
          !confidence.isFinite ||
          confidence < 0 ||
          left == null ||
          top == null ||
          width == null ||
          height == null ||
          left < 0 ||
          top < 0 ||
          width <= 0 ||
          height <= 0) {
        continue;
      }
      blocks.add(
        OcrTextBlock(
          text: text,
          left: left,
          top: top,
          width: width,
          height: height,
          confidence: (confidence / 100).clamp(0.0, 1.0).toDouble(),
        ),
      );
      final paragraphKey =
          '${fields[1].trim()}:${fields[2].trim()}:${fields[3].trim()}';
      final lineKey = '$paragraphKey:${fields[4].trim()}';
      if (previousLineKey != null) {
        if (paragraphKey != previousParagraphKey) {
          textBuffer.write('\n\n');
        } else if (lineKey != previousLineKey) {
          textBuffer.write('\n');
        } else {
          textBuffer.write(' ');
        }
      }
      textBuffer.write(text);
      previousParagraphKey = paragraphKey;
      previousLineKey = lineKey;
    }
    return OcrResult(
      language: language,
      text: textBuffer.toString(),
      blocks: blocks,
    );
  }
}

class DesktopDeviceMockupCatalogService
    extends BuiltInDeviceMockupCatalogService {
  const DesktopDeviceMockupCatalogService();
}

/// File-oriented HTTPS sync client for a small, explicit server contract.
///
/// The client streams every project file and verifies its SHA-256 while it is
/// uploaded or downloaded. It never materializes a full project or source
/// image in memory. The server exposes PUT/GET `/projects/<id>/files/<path>`
/// and a JSON `/projects/<id>/manifest` endpoint.
class HttpProjectCloudSyncService
    implements ProjectCloudSyncService, DisposablePlatformService {
  final Uri endpoint;
  final String? bearerToken;
  final HttpClient client;
  final bool _ownsClient;
  final bool _allowInsecureHttp;
  final int maxJsonBytes;
  final int maxFileBytes;
  final Future<List<InternetAddress>> Function(String host) _dnsLookup;

  HttpProjectCloudSyncService({
    required this.endpoint,
    this.bearerToken,
    HttpClient? client,
    this.maxJsonBytes = _maxCloudJsonBytes,
    this.maxFileBytes = _maxCloudFileBytes,
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
  }) : _ownsClient = client == null,
       client = client ?? _boundedHttpClient(),
       _allowInsecureHttp = false,
       _dnsLookup = dnsLookup ?? InternetAddress.lookup,
       assert(maxJsonBytes > 0),
       assert(maxFileBytes > 0);

  /// Local loopback-only test seam. Production synchronization requires
  /// HTTPS, a public routable host, and a bearer token so project data is
  /// never sent anonymously or over cleartext.
  HttpProjectCloudSyncService.forTesting({
    required this.endpoint,
    this.bearerToken,
    HttpClient? client,
    this.maxJsonBytes = _maxCloudJsonBytes,
    this.maxFileBytes = _maxCloudFileBytes,
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
  }) : _ownsClient = client == null,
       client = client ?? _boundedHttpClient(),
       _allowInsecureHttp = true,
       _dnsLookup = dnsLookup ?? InternetAddress.lookup,
       assert(maxJsonBytes > 0),
       assert(maxFileBytes > 0);

  @override
  bool get isConfigured =>
      (endpoint.scheme == 'https' ||
          (_allowInsecureHttp && endpoint.scheme == 'http')) &&
      endpoint.host.isNotEmpty &&
      endpoint.userInfo.isEmpty &&
      (!endpoint.hasPort || endpoint.port > 0) &&
      (_allowInsecureHttp || !_isBlockedHostName(endpoint.host)) &&
      (_allowInsecureHttp || _isValidBearerToken(bearerToken));

  @override
  Future<void> dispose() async {
    if (_ownsClient) {
      client.close(force: true);
    }
  }

  @override
  Future<CloudSyncReceipt> pushProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) async {
    _validateProjectId(projectId);
    _requireConfigured();
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    await _assertSafeUri(
      endpoint,
      allowInsecureHttp: _allowInsecureHttp,
      dnsLookup: _dnsLookup,
      blockedHostCode: 'cloud_sync_host_blocked',
      networkErrorCode: 'cloud_sync_network_failed',
    );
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
      final hashed = await _hashAndCountFile(
        file,
        cancellationToken: cancellationToken,
        cancellationCode: 'cloud_sync_cancelled',
      );
      await _uploadFile(
        projectId,
        relative,
        file,
        expectedDigest: hashed.digest,
        expectedBytes: hashed.byteLength,
        cancellationToken: cancellationToken,
      );
      manifest.add({
        'path': relative,
        'bytes': hashed.byteLength,
        'sha256': hashed.digest,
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
    await _assertSafeUri(
      endpoint,
      allowInsecureHttp: _allowInsecureHttp,
      dnsLookup: _dnsLookup,
      blockedHostCode: 'cloud_sync_host_blocked',
      networkErrorCode: 'cloud_sync_network_failed',
    );
    final response = await _getJson(
      _endpointFor(projectId, 'manifest'),
      cancellationToken: cancellationToken,
    );
    final rawFiles = response.body['files'];
    if (rawFiles is! List || rawFiles.isEmpty) {
      throw const PlatformServiceException(
        code: 'cloud_sync_manifest_invalid',
        message: 'The cloud manifest did not contain a valid file list.',
      );
    }

    // Validate every manifest entry before creating or touching local files.
    final entries = <({String relative, String expectedSha})>[];
    final seenPaths = <String>{};
    for (final raw in rawFiles) {
      if (raw is! Map) {
        throw const PlatformServiceException(
          code: 'cloud_sync_manifest_invalid',
          message: 'The cloud manifest contains a non-object file entry.',
        );
      }
      final relative = raw['path'];
      final expectedSha = raw['sha256'];
      if (relative is! String || expectedSha is! String) {
        throw const PlatformServiceException(
          code: 'cloud_sync_manifest_invalid',
          message: 'The cloud manifest contains an invalid file entry.',
        );
      }
      final normalizedRelative = _validateSafeRelativePath(relative);
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(expectedSha)) {
        throw const PlatformServiceException(
          code: 'cloud_sync_manifest_invalid',
          message: 'The cloud manifest contains an invalid SHA-256 digest.',
        );
      }
      if (!seenPaths.add(normalizedRelative)) {
        throw const PlatformServiceException(
          code: 'cloud_sync_manifest_invalid',
          message: 'The cloud manifest contains duplicate file entries.',
        );
      }
      entries.add((relative: normalizedRelative, expectedSha: expectedSha));
    }
    if (!seenPaths.contains('project.json')) {
      throw const PlatformServiceException(
        code: 'cloud_sync_manifest_invalid',
        message: 'The cloud manifest does not include project.json.',
      );
    }

    final root = Directory(p.normalize(p.absolute(projectDirectory)));
    await root.parent.create(recursive: true);
    final stagingDir = Directory(
      '${root.path}.stitcher-pull-${const Uuid().v4()}',
    );
    await stagingDir.create(recursive: true);
    try {
      final stagedFiles = <({String relative, File stagedFile})>[];
      for (final entry in entries) {
        _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
        final stagedTarget = _safeChild(stagingDir, entry.relative);
        await _downloadFile(
          projectId,
          entry.relative,
          stagedTarget,
          entry.expectedSha,
          managedRoot: stagingDir,
          cancellationToken: cancellationToken,
        );
        stagedFiles.add((relative: entry.relative, stagedFile: stagedTarget));
      }

      // All files downloaded and verified. Now validate destination and commit
      // non-project.json assets first, then project.json last (preserving
      // project.json.recovery for any previously valid document).
      _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
      final rootType = await FileSystemEntity.type(
        root.path,
        followLinks: false,
      );
      if (rootType == FileSystemEntityType.link) {
        throw const PlatformServiceException(
          code: 'cloud_sync_symlink_rejected',
          message: 'Cloud sync refuses symlinked project directories.',
        );
      }
      await root.create(recursive: true);

      ({String relative, File stagedFile})? stagedProjectJson;
      for (final item in stagedFiles) {
        final target = _safeChild(root, item.relative);
        await _ensureSafeParent(root: target.parent, managedRoot: root);
        final existingType = await FileSystemEntity.type(
          target.path,
          followLinks: false,
        );
        if (existingType == FileSystemEntityType.link) {
          throw const PlatformServiceException(
            code: 'cloud_sync_symlink_rejected',
            message: 'Cloud sync refuses symlinked project files.',
          );
        }
        if (item.relative == 'project.json') {
          stagedProjectJson = item;
          continue;
        }
        await target.parent.create(recursive: true);
        await item.stagedFile.rename(target.path);
      }

      if (stagedProjectJson != null) {
        final target = _safeChild(root, 'project.json');
        final recovery = File(p.join(root.path, 'project.json.recovery'));
        final recoveryType = await FileSystemEntity.type(
          recovery.path,
          followLinks: false,
        );
        if (recoveryType == FileSystemEntityType.link) {
          throw const PlatformServiceException(
            code: 'cloud_sync_symlink_rejected',
            message: 'Cloud sync refuses symlinked recovery files.',
          );
        }
        if (await FileSystemEntity.type(target.path, followLinks: false) ==
            FileSystemEntityType.file) {
          final recoveryTmp = File('${recovery.path}.tmp');
          await target.copy(recoveryTmp.path);
          await recoveryTmp.rename(recovery.path);
        }
        await stagedProjectJson.stagedFile.rename(target.path);
      }
    } finally {
      try {
        if (await stagingDir.exists()) {
          await stagingDir.delete(recursive: true);
        }
      } catch (_) {
        // Best-effort cleanup of staging directory.
      }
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
    File file, {
    required String expectedDigest,
    required int expectedBytes,
    required ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    return _wrapCloudNetworkErrors(() async {
      final request = await client.putUrl(
        _endpointFor(projectId, 'files/$relative'),
      );
      request.followRedirects = false;
      _authorize(request);
      request.headers.contentType = ContentType.binary;
      request.headers.set('x-stitcher-sha256', expectedDigest);
      request.headers.contentLength = expectedBytes;

      final digestSink = AccumulatorSink<Digest>();
      final hasher = sha256.startChunkedConversion(digestSink);
      var streamedBytes = 0;
      try {
        await request.addStream(
          file.openRead().map((chunk) {
            _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
            streamedBytes += chunk.length;
            if (streamedBytes > expectedBytes) {
              throw PlatformServiceException(
                code: 'cloud_sync_file_changed',
                message: 'The local file changed while uploading: $relative.',
              );
            }
            hasher.add(chunk);
            return chunk;
          }),
        );
        hasher.close();
        if (streamedBytes != expectedBytes ||
            digestSink.events.single.toString() != expectedDigest) {
          throw PlatformServiceException(
            code: 'cloud_sync_file_changed',
            message: 'The local file changed while uploading: $relative.',
          );
        }
      } catch (_) {
        try {
          request.abort();
        } catch (_) {}
        rethrow;
      }

      final response = await request.close();
      await response.drain<void>();
      _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
      _rejectRedirect(
        response,
        code: 'cloud_sync_redirect_blocked',
        message: 'Cloud sync refuses HTTP redirects.',
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw PlatformServiceException(
          code: 'cloud_sync_upload_failed',
          message: 'The cloud server rejected $relative.',
        );
      }
    });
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
    return _wrapCloudNetworkErrors(() async {
      final request = await client.getUrl(
        _endpointFor(projectId, 'files/$relative'),
      );
      request.followRedirects = false;
      _authorize(request);
      final result = await request.close();
      if (result.isRedirect ||
          (result.statusCode >= 300 && result.statusCode < 400)) {
        await result.drain<void>();
        throw const PlatformServiceException(
          code: 'cloud_sync_redirect_blocked',
          message: 'Cloud sync refuses HTTP redirects.',
        );
      }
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
      if (await FileSystemEntity.type(temporary.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const PlatformServiceException(
          code: 'cloud_sync_symlink_rejected',
          message: 'Cloud sync refuses symlinked temporary files.',
        );
      }
      try {
        if (await temporary.exists()) await temporary.delete();
        final actualSha = await _copyResponseToFileAndHash(
          result,
          temporary,
          maximumBytes: maxFileBytes,
          tooLargeCode: 'cloud_sync_file_too_large',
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
        await temporary.rename(target.path);
      } finally {
        if (await FileSystemEntity.type(temporary.path, followLinks: false) ==
            FileSystemEntityType.file) {
          await temporary.delete();
        }
      }
    });
  }

  Future<_JsonResponse> _getJson(
    Uri uri, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    return _wrapCloudNetworkErrors(() async {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      _authorize(request);
      final response = await request.close();
      if (response.isRedirect ||
          (response.statusCode >= 300 && response.statusCode < 400)) {
        await response.drain<void>();
        throw const PlatformServiceException(
          code: 'cloud_sync_redirect_blocked',
          message: 'Cloud sync refuses HTTP redirects.',
        );
      }
      final body = await _readBoundedResponseText(
        response,
        maxJsonBytes,
        tooLargeCode: 'cloud_sync_response_too_large',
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
    });
  }

  Future<_JsonResponse> _requestJson(
    String method,
    Uri uri,
    String body, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'cloud_sync_cancelled');
    return _wrapCloudNetworkErrors(() async {
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      _authorize(request);
      request.headers.contentType = ContentType.json;
      final bodyBytes = utf8.encode(body);
      request.headers.contentLength = bodyBytes.length;
      request.add(bodyBytes);
      final response = await request.close();
      if (response.isRedirect ||
          (response.statusCode >= 300 && response.statusCode < 400)) {
        await response.drain<void>();
        throw const PlatformServiceException(
          code: 'cloud_sync_redirect_blocked',
          message: 'Cloud sync refuses HTTP redirects.',
        );
      }
      final responseBody = await _readBoundedResponseText(
        response,
        maxJsonBytes,
        tooLargeCode: 'cloud_sync_response_too_large',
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
    });
  }

  Future<T> _wrapCloudNetworkErrors<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on PlatformServiceException {
      rethrow;
    } on FormatException catch (error) {
      throw PlatformServiceException(
        code: 'cloud_sync_response_invalid',
        message: 'The cloud sync server returned malformed JSON.',
        cause: error,
      );
    } on TimeoutException catch (error) {
      throw PlatformServiceException(
        code: 'cloud_sync_network_failed',
        message: 'The cloud sync request timed out.',
        cause: error,
      );
    } on HandshakeException catch (error) {
      throw PlatformServiceException(
        code: 'cloud_sync_network_failed',
        message: 'TLS handshake failed for the cloud sync endpoint.',
        cause: error,
      );
    } on TlsException catch (error) {
      throw PlatformServiceException(
        code: 'cloud_sync_network_failed',
        message: 'TLS error communicating with the cloud sync endpoint.',
        cause: error,
      );
    } on HttpException catch (error) {
      throw PlatformServiceException(
        code: 'cloud_sync_network_failed',
        message: 'HTTP error communicating with the cloud sync endpoint.',
        cause: error,
      );
    } on SocketException catch (error) {
      throw PlatformServiceException(
        code: 'cloud_sync_network_failed',
        message: 'Network error communicating with the cloud sync endpoint.',
        cause: error,
      );
    }
  }

  void _authorize(HttpClientRequest request) {
    final token = bearerToken?.trim();
    if (_isValidBearerToken(token)) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
  }

  Uri _endpointFor(String projectId, String suffix) {
    final base = endpoint.path.endsWith('/')
        ? endpoint.path
        : '${endpoint.path}/';
    final encodedSuffix = suffix.split('/').map(Uri.encodeComponent).join('/');
    return Uri(
      scheme: endpoint.scheme,
      host: endpoint.host,
      port: endpoint.hasPort ? endpoint.port : null,
      path: '${base}projects/${Uri.encodeComponent(projectId)}/$encodedSuffix',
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

  @override
  String toString() =>
      'HttpProjectCloudSyncService(endpoint: ${_redactUriCredentials(endpoint)}, configured: $isConfigured, hasBearerToken: ${_isValidBearerToken(bearerToken)})';
}

/// Runtime-configurable desktop project cloud sync service.
///
/// Starts unconfigured by default and retains endpoint and bearer token only
/// in memory for the active session.
class ConfigurableDesktopCloudSyncService
    implements ConfigurableProjectCloudSyncService, DisposablePlatformService {
  final bool _allowInsecureHttp;
  final HttpClient? _injectedClient;
  final Future<List<InternetAddress>> Function(String host)? _dnsLookup;
  final int maxJsonBytes;
  final int maxFileBytes;

  HttpProjectCloudSyncService? _activeService;
  Uri? _configuredEndpoint;
  bool _hasBearerToken = false;
  bool _ownsActiveClient = false;

  ConfigurableDesktopCloudSyncService({
    Uri? initialEndpoint,
    String? initialBearerToken,
    HttpClient? client,
    this.maxJsonBytes = _maxCloudJsonBytes,
    this.maxFileBytes = _maxCloudFileBytes,
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
  }) : _allowInsecureHttp = false,
       _injectedClient = client,
       _dnsLookup = dnsLookup,
       assert(maxJsonBytes > 0),
       assert(maxFileBytes > 0) {
    _applyInitialConfiguration(
      endpoint: initialEndpoint,
      bearerToken: initialBearerToken,
    );
  }

  /// Local loopback-only test seam allowing HTTP endpoints while still
  /// requiring a non-empty host, no embedded credentials, and a bearer token.
  ConfigurableDesktopCloudSyncService.forTesting({
    Uri? initialEndpoint,
    String? initialBearerToken,
    HttpClient? client,
    this.maxJsonBytes = _maxCloudJsonBytes,
    this.maxFileBytes = _maxCloudFileBytes,
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
  }) : _allowInsecureHttp = true,
       _injectedClient = client,
       _dnsLookup = dnsLookup,
       assert(maxJsonBytes > 0),
       assert(maxFileBytes > 0) {
    _applyInitialConfiguration(
      endpoint: initialEndpoint,
      bearerToken: initialBearerToken,
    );
  }

  void _applyInitialConfiguration({
    required Uri? endpoint,
    required String? bearerToken,
  }) {
    if (endpoint == null && bearerToken == null) return;
    if (endpoint == null) {
      throw const PlatformServiceException(
        code: 'cloud_sync_invalid_endpoint',
        message: 'Cloud synchronization requires an endpoint URL.',
      );
    }
    if (bearerToken == null) {
      throw const PlatformServiceException(
        code: 'cloud_sync_invalid_token',
        message: 'Cloud synchronization requires a non-empty bearer token.',
      );
    }
    configure(endpoint: endpoint, bearerToken: bearerToken);
  }

  @override
  bool get isConfigured => _activeService?.isConfigured ?? false;

  @override
  Uri? get configuredEndpoint => _configuredEndpoint;

  @override
  bool get hasBearerToken => _hasBearerToken;

  @override
  void configure({required Uri endpoint, required String bearerToken}) {
    final validated = _validateEndpointConfiguration(
      uri: endpoint,
      bearerToken: bearerToken,
      allowInsecureHttp: _allowInsecureHttp,
      invalidUriCode: 'cloud_sync_invalid_endpoint',
      invalidTokenCode: 'cloud_sync_invalid_token',
      serviceLabel: 'Cloud synchronization',
    );
    final previousService = _activeService;
    final previousOwned = _ownsActiveClient;
    final client = _injectedClient ?? _boundedHttpClient();
    final ownsClient = _injectedClient == null;
    final nextService = _allowInsecureHttp
        ? HttpProjectCloudSyncService.forTesting(
            endpoint: validated.uri,
            bearerToken: validated.bearerToken,
            client: client,
            maxJsonBytes: maxJsonBytes,
            maxFileBytes: maxFileBytes,
            dnsLookup: _dnsLookup,
          )
        : HttpProjectCloudSyncService(
            endpoint: validated.uri,
            bearerToken: validated.bearerToken,
            client: client,
            maxJsonBytes: maxJsonBytes,
            maxFileBytes: maxFileBytes,
            dnsLookup: _dnsLookup,
          );
    _activeService = nextService;
    _configuredEndpoint = validated.uri;
    _hasBearerToken = true;
    _ownsActiveClient = ownsClient;
    if (previousOwned) {
      previousService?.client.close(force: true);
    }
  }

  @override
  void clearConfiguration() {
    final previousService = _activeService;
    final previousOwned = _ownsActiveClient;
    _activeService = null;
    _configuredEndpoint = null;
    _hasBearerToken = false;
    _ownsActiveClient = false;
    if (previousOwned) {
      previousService?.client.close(force: true);
    }
  }

  @override
  Future<void> dispose() async {
    clearConfiguration();
  }

  @override
  Future<CloudSyncReceipt> pushProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) async {
    final service = _activeService;
    if (service == null || !service.isConfigured) {
      throw const PlatformServiceException(
        code: 'cloud_sync_unconfigured',
        message: 'Cloud synchronization has not been configured.',
      );
    }
    return service.pushProject(
      projectId: projectId,
      projectDirectory: projectDirectory,
      cancellationToken: cancellationToken,
    );
  }

  @override
  Future<CloudSyncReceipt> pullProject({
    required String projectId,
    required String projectDirectory,
    ServiceCancellationToken? cancellationToken,
  }) async {
    final service = _activeService;
    if (service == null || !service.isConfigured) {
      throw const PlatformServiceException(
        code: 'cloud_sync_unconfigured',
        message: 'Cloud synchronization has not been configured.',
      );
    }
    return service.pullProject(
      projectId: projectId,
      projectDirectory: projectDirectory,
      cancellationToken: cancellationToken,
    );
  }

  @override
  String toString() =>
      'ConfigurableDesktopCloudSyncService(endpoint: ${_configuredEndpoint == null ? null : _redactUriCredentials(_configuredEndpoint!)}, configured: $isConfigured, hasBearerToken: $hasBearerToken)';
}

class _JsonResponse {
  final HttpClientResponse response;
  final Map<String, Object?> body;

  const _JsonResponse(this.response, this.body);

  HttpHeaders get headers => response.headers;
}

class HttpPluginCatalogService
    implements PluginCatalogService, DisposablePlatformService {
  final Uri catalogUri;
  final Directory? installDirectory;
  final Future<Directory> Function() _installDirectoryProvider;
  final String? bearerToken;
  final HttpClient client;
  final bool _ownsClient;
  final bool _allowInsecureHttp;
  final int maxCatalogBytes;
  final int maxArtifactBytes;
  final Future<List<InternetAddress>> Function(String host) _dnsLookup;

  HttpPluginCatalogService({
    required this.catalogUri,
    required Directory this.installDirectory,
    this.bearerToken,
    HttpClient? client,
    this.maxCatalogBytes = _maxPluginCatalogBytes,
    this.maxArtifactBytes = _maxPluginArtifactBytes,
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
  }) : _installDirectoryProvider = (() async => installDirectory),
       _ownsClient = client == null,
       client = client ?? _boundedHttpClient(),
       _allowInsecureHttp = false,
       _dnsLookup = dnsLookup ?? InternetAddress.lookup,
       assert(maxCatalogBytes > 0),
       assert(maxArtifactBytes > 0);

  /// Local loopback-only test seam. Production construction remains HTTPS-only.
  HttpPluginCatalogService.forTesting({
    required this.catalogUri,
    required Directory this.installDirectory,
    this.bearerToken,
    HttpClient? client,
    this.maxCatalogBytes = _maxPluginCatalogBytes,
    this.maxArtifactBytes = _maxPluginArtifactBytes,
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
  }) : _installDirectoryProvider = (() async => installDirectory),
       _ownsClient = client == null,
       client = client ?? _boundedHttpClient(),
       _allowInsecureHttp = true,
       _dnsLookup = dnsLookup ?? InternetAddress.lookup,
       assert(maxCatalogBytes > 0),
       assert(maxArtifactBytes > 0);

  HttpPluginCatalogService._withDirectoryProvider({
    required this.catalogUri,
    required Future<Directory> Function() installDirectoryProvider,
    required bool allowInsecureHttp,
    this.bearerToken,
    HttpClient? client,
    this.maxCatalogBytes = _maxPluginCatalogBytes,
    this.maxArtifactBytes = _maxPluginArtifactBytes,
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
  }) : installDirectory = null,
       _installDirectoryProvider = installDirectoryProvider,
       _ownsClient = client == null,
       client = client ?? _boundedHttpClient(),
       _allowInsecureHttp = allowInsecureHttp,
       _dnsLookup = dnsLookup ?? InternetAddress.lookup,
       assert(maxCatalogBytes > 0),
       assert(maxArtifactBytes > 0);

  @override
  bool get isConfigured =>
      (catalogUri.scheme == 'https' ||
          (_allowInsecureHttp && catalogUri.scheme == 'http')) &&
      catalogUri.host.isNotEmpty &&
      catalogUri.userInfo.isEmpty &&
      (!catalogUri.hasPort || catalogUri.port > 0) &&
      (_allowInsecureHttp || !_isBlockedHostName(catalogUri.host)) &&
      (_allowInsecureHttp || _isValidBearerToken(bearerToken));

  @override
  Future<void> dispose() async {
    if (_ownsClient) {
      client.close(force: true);
    }
  }

  @override
  Future<List<PluginManifest>> discover({
    ServiceCancellationToken? cancellationToken,
  }) async {
    _throwIfCancelled(cancellationToken, 'plugin_catalog_cancelled');
    if (!isConfigured) {
      throw const PlatformServiceException(
        code: 'plugin_catalog_unconfigured',
        message: 'The plugin catalog requires an HTTPS URL and a bearer token.',
      );
    }
    await _assertSafeUri(
      catalogUri,
      allowInsecureHttp: _allowInsecureHttp,
      dnsLookup: _dnsLookup,
      blockedHostCode: 'plugin_catalog_host_blocked',
      networkErrorCode: 'plugin_catalog_network_failed',
    );
    return _wrapPluginNetworkErrors(() async {
      final request = await client.getUrl(catalogUri);
      request.followRedirects = false;
      _authorize(request, catalogUri);
      final response = await request.close();
      if (response.isRedirect ||
          (response.statusCode >= 300 && response.statusCode < 400)) {
        await response.drain<void>();
        throw const PlatformServiceException(
          code: 'plugin_catalog_redirect_blocked',
          message: 'The plugin catalog refuses HTTP redirects.',
        );
      }
      final body = await _readBoundedResponseText(
        response,
        maxCatalogBytes,
        tooLargeCode: 'plugin_catalog_too_large',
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
      if (decoded is! List) {
        throw const PlatformServiceException(
          code: 'plugin_catalog_invalid',
          message: 'The plugin catalog response was not a JSON array.',
        );
      }
      final manifests = <PluginManifest>[];
      for (final raw in decoded) {
        if (raw is! Map) {
          throw const PlatformServiceException(
            code: 'plugin_manifest_invalid',
            message: 'The plugin catalog contains a non-object manifest entry.',
          );
        }
        manifests.add(_manifestFromJson(raw));
      }
      return manifests;
    });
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
        message: 'The plugin catalog requires an HTTPS URL and a bearer token.',
      );
    }
    _validatePluginManifest(
      manifest,
      catalogUri: catalogUri,
      allowInsecureHttp: _allowInsecureHttp,
    );
    await _assertSafeUri(
      manifest.artifactUri,
      allowInsecureHttp: _allowInsecureHttp,
      dnsLookup: _dnsLookup,
      blockedHostCode: 'plugin_catalog_host_blocked',
      networkErrorCode: 'plugin_catalog_network_failed',
    );
    return _wrapPluginNetworkErrors(() async {
      final request = await client.getUrl(manifest.artifactUri);
      request.followRedirects = false;
      _authorize(request, manifest.artifactUri);
      final result = await request.close();
      if (result.isRedirect ||
          (result.statusCode >= 300 && result.statusCode < 400)) {
        await result.drain<void>();
        throw const PlatformServiceException(
          code: 'plugin_catalog_redirect_blocked',
          message: 'The plugin catalog refuses HTTP redirects.',
        );
      }
      if (result.statusCode != 200) {
        await result.drain<void>();
        throw const PlatformServiceException(
          code: 'plugin_download_failed',
          message: 'The plugin artifact could not be downloaded.',
        );
      }
      final resolvedInstallDirectory = await _installDirectoryProvider();
      await _ensurePluginDirectory(resolvedInstallDirectory);
      final pluginDirectory = Directory(
        p.join(resolvedInstallDirectory.path, manifest.id),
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
      if (await FileSystemEntity.type(temporary.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const PlatformServiceException(
          code: 'plugin_install_path_invalid',
          message: 'The plugin staging path cannot be a symbolic link.',
        );
      }
      final manifestFile = File(p.join(versionDirectory.path, 'manifest.json'));
      if (await FileSystemEntity.type(manifestFile.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const PlatformServiceException(
          code: 'plugin_install_path_invalid',
          message: 'The plugin manifest path cannot be a symbolic link.',
        );
      }
      final manifestTmp = File('${manifestFile.path}.tmp');
      if (await FileSystemEntity.type(manifestTmp.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const PlatformServiceException(
          code: 'plugin_install_path_invalid',
          message:
              'The plugin manifest staging path cannot be a symbolic link.',
        );
      }
      if (await temporary.exists()) await temporary.delete();
      try {
        final digest = await _copyResponseToFileAndHash(
          result,
          temporary,
          maximumBytes: maxArtifactBytes,
          tooLargeCode: 'plugin_artifact_too_large',
          cancellationToken: cancellationToken,
          cancellationCode: 'plugin_catalog_cancelled',
        );
        if (digest.toLowerCase() != manifest.artifactSha256.toLowerCase()) {
          throw const PlatformServiceException(
            code: 'plugin_digest_mismatch',
            message: 'The plugin artifact failed its SHA-256 verification.',
          );
        }
        await temporary.rename(target.path);
        final manifestPayload = jsonEncode({
          'id': manifest.id,
          'name': manifest.name,
          'version': manifest.version,
          'artifactUri': manifest.artifactUri.toString(),
          'artifactSha256': manifest.artifactSha256,
          'permissions': manifest.permissions,
          'installedAtUtc': DateTime.now().toUtc().toIso8601String(),
        });
        await manifestTmp.writeAsString(manifestPayload, flush: true);
        await manifestTmp.rename(manifestFile.path);
      } finally {
        if (await FileSystemEntity.type(temporary.path, followLinks: false) ==
            FileSystemEntityType.file) {
          await temporary.delete();
        }
        if (await FileSystemEntity.type(manifestTmp.path, followLinks: false) ==
            FileSystemEntityType.file) {
          await manifestTmp.delete();
        }
      }
      return InstalledPlugin(manifest: manifest, localPath: target.path);
    });
  }

  @override
  Future<List<InstalledPlugin>> listInstalled() =>
      _listInstalledPlugins(_installDirectoryProvider);

  @override
  Future<void> uninstall(String pluginId) =>
      _uninstallPlugin(_installDirectoryProvider, pluginId);

  Future<T> _wrapPluginNetworkErrors<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on PlatformServiceException {
      rethrow;
    } on FormatException catch (error) {
      throw PlatformServiceException(
        code: 'plugin_catalog_invalid',
        message: 'The plugin catalog server returned malformed JSON.',
        cause: error,
      );
    } on TimeoutException catch (error) {
      throw PlatformServiceException(
        code: 'plugin_catalog_network_failed',
        message: 'The plugin catalog request timed out.',
        cause: error,
      );
    } on HandshakeException catch (error) {
      throw PlatformServiceException(
        code: 'plugin_catalog_network_failed',
        message: 'TLS handshake failed for the plugin catalog endpoint.',
        cause: error,
      );
    } on TlsException catch (error) {
      throw PlatformServiceException(
        code: 'plugin_catalog_network_failed',
        message: 'TLS error communicating with the plugin catalog endpoint.',
        cause: error,
      );
    } on HttpException catch (error) {
      throw PlatformServiceException(
        code: 'plugin_catalog_network_failed',
        message: 'HTTP error communicating with the plugin catalog endpoint.',
        cause: error,
      );
    } on SocketException catch (error) {
      throw PlatformServiceException(
        code: 'plugin_catalog_network_failed',
        message:
            'Network error communicating with the plugin catalog endpoint.',
        cause: error,
      );
    }
  }

  PluginManifest _manifestFromJson(Map raw) {
    final manifest = _parsePluginManifestMap(raw);
    _validatePluginManifest(
      manifest,
      catalogUri: catalogUri,
      allowInsecureHttp: _allowInsecureHttp,
    );
    return manifest;
  }

  void _authorize(HttpClientRequest request, Uri targetUri) {
    final token = bearerToken?.trim();
    if (!_isValidBearerToken(token)) return;
    if (targetUri.scheme == catalogUri.scheme &&
        targetUri.host == catalogUri.host &&
        targetUri.port == catalogUri.port) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
  }

  @override
  String toString() =>
      'HttpPluginCatalogService(catalogUri: ${_redactUriCredentials(catalogUri)}, configured: $isConfigured, hasBearerToken: ${_isValidBearerToken(bearerToken)})';
}

/// Runtime-configurable desktop plugin catalog service.
///
/// Starts unconfigured by default and retains catalog URI and bearer token
/// only in memory for the active session.
class ConfigurableDesktopPluginCatalogService
    implements ConfigurablePluginCatalogService, DisposablePlatformService {
  final Future<Directory> Function() _installDirectoryProvider;
  final bool _allowInsecureHttp;
  final HttpClient? _injectedClient;
  final Future<List<InternetAddress>> Function(String host)? _dnsLookup;
  final int maxCatalogBytes;
  final int maxArtifactBytes;

  HttpPluginCatalogService? _activeService;
  Uri? _configuredCatalogUri;
  bool _hasBearerToken = false;
  bool _ownsActiveClient = false;

  ConfigurableDesktopPluginCatalogService({
    Directory? installDirectory,
    Future<Directory> Function()? installDirectoryProvider,
    Uri? initialCatalogUri,
    String? initialBearerToken,
    HttpClient? client,
    this.maxCatalogBytes = _maxPluginCatalogBytes,
    this.maxArtifactBytes = _maxPluginArtifactBytes,
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
  }) : assert(installDirectory == null || installDirectoryProvider == null),
       assert(maxCatalogBytes > 0),
       assert(maxArtifactBytes > 0),
       _installDirectoryProvider =
           installDirectoryProvider ??
           (installDirectory != null
               ? (() async => installDirectory)
               : _defaultPluginInstallDirectory),
       _allowInsecureHttp = false,
       _injectedClient = client,
       _dnsLookup = dnsLookup {
    _applyInitialConfiguration(
      catalogUri: initialCatalogUri,
      bearerToken: initialBearerToken,
    );
  }

  /// Local loopback-only test seam allowing HTTP catalog URIs while still
  /// requiring a non-empty host, no embedded credentials, and a bearer token.
  ConfigurableDesktopPluginCatalogService.forTesting({
    Directory? installDirectory,
    Future<Directory> Function()? installDirectoryProvider,
    Uri? initialCatalogUri,
    String? initialBearerToken,
    HttpClient? client,
    this.maxCatalogBytes = _maxPluginCatalogBytes,
    this.maxArtifactBytes = _maxPluginArtifactBytes,
    Future<List<InternetAddress>> Function(String host)? dnsLookup,
  }) : assert(installDirectory == null || installDirectoryProvider == null),
       assert(maxCatalogBytes > 0),
       assert(maxArtifactBytes > 0),
       _installDirectoryProvider =
           installDirectoryProvider ??
           (installDirectory != null
               ? (() async => installDirectory)
               : _defaultPluginInstallDirectory),
       _allowInsecureHttp = true,
       _injectedClient = client,
       _dnsLookup = dnsLookup {
    _applyInitialConfiguration(
      catalogUri: initialCatalogUri,
      bearerToken: initialBearerToken,
    );
  }

  void _applyInitialConfiguration({
    required Uri? catalogUri,
    required String? bearerToken,
  }) {
    if (catalogUri == null && bearerToken == null) return;
    if (catalogUri == null) {
      throw const PlatformServiceException(
        code: 'plugin_catalog_invalid_uri',
        message: 'The plugin catalog requires a catalog URL.',
      );
    }
    if (bearerToken == null) {
      throw const PlatformServiceException(
        code: 'plugin_catalog_invalid_token',
        message: 'The plugin catalog requires a non-empty bearer token.',
      );
    }
    configure(catalogUri: catalogUri, bearerToken: bearerToken);
  }

  @override
  bool get isConfigured => _activeService?.isConfigured ?? false;

  @override
  Uri? get configuredCatalogUri => _configuredCatalogUri;

  @override
  bool get hasBearerToken => _hasBearerToken;

  @override
  void configure({required Uri catalogUri, required String bearerToken}) {
    final validated = _validateEndpointConfiguration(
      uri: catalogUri,
      bearerToken: bearerToken,
      allowInsecureHttp: _allowInsecureHttp,
      invalidUriCode: 'plugin_catalog_invalid_uri',
      invalidTokenCode: 'plugin_catalog_invalid_token',
      serviceLabel: 'The plugin catalog',
    );
    final previousService = _activeService;
    final previousOwned = _ownsActiveClient;
    final client = _injectedClient ?? _boundedHttpClient();
    final ownsClient = _injectedClient == null;
    final nextService = HttpPluginCatalogService._withDirectoryProvider(
      catalogUri: validated.uri,
      installDirectoryProvider: _installDirectoryProvider,
      allowInsecureHttp: _allowInsecureHttp,
      bearerToken: validated.bearerToken,
      client: client,
      maxCatalogBytes: maxCatalogBytes,
      maxArtifactBytes: maxArtifactBytes,
      dnsLookup: _dnsLookup,
    );
    _activeService = nextService;
    _configuredCatalogUri = validated.uri;
    _hasBearerToken = true;
    _ownsActiveClient = ownsClient;
    if (previousOwned) {
      previousService?.client.close(force: true);
    }
  }

  @override
  void clearConfiguration() {
    final previousService = _activeService;
    final previousOwned = _ownsActiveClient;
    _activeService = null;
    _configuredCatalogUri = null;
    _hasBearerToken = false;
    _ownsActiveClient = false;
    if (previousOwned) {
      previousService?.client.close(force: true);
    }
  }

  @override
  Future<void> dispose() async {
    clearConfiguration();
  }

  @override
  Future<List<PluginManifest>> discover({
    ServiceCancellationToken? cancellationToken,
  }) async {
    final service = _activeService;
    if (service == null || !service.isConfigured) {
      throw const PlatformServiceException(
        code: 'plugin_catalog_unconfigured',
        message: 'The plugin catalog has not been configured.',
      );
    }
    return service.discover(cancellationToken: cancellationToken);
  }

  @override
  Future<InstalledPlugin> install(
    PluginManifest manifest, {
    ServiceCancellationToken? cancellationToken,
  }) async {
    final service = _activeService;
    if (service == null || !service.isConfigured) {
      throw const PlatformServiceException(
        code: 'plugin_catalog_unconfigured',
        message: 'The plugin catalog has not been configured.',
      );
    }
    return service.install(manifest, cancellationToken: cancellationToken);
  }

  @override
  Future<List<InstalledPlugin>> listInstalled() =>
      _listInstalledPlugins(_installDirectoryProvider);

  @override
  Future<void> uninstall(String pluginId) =>
      _uninstallPlugin(_installDirectoryProvider, pluginId);

  @override
  String toString() =>
      'ConfigurableDesktopPluginCatalogService(catalogUri: ${_configuredCatalogUri == null ? null : _redactUriCredentials(_configuredCatalogUri!)}, configured: $isConfigured, hasBearerToken: $hasBearerToken)';
}

PluginManifest _parsePluginManifestMap(Map raw) {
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
  return PluginManifest(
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
}

Future<List<InstalledPlugin>> _listInstalledPlugins(
  Future<Directory> Function() installDirectoryProvider,
) async {
  final root = await installDirectoryProvider();
  final rootType = await FileSystemEntity.type(root.path, followLinks: false);
  if (rootType == FileSystemEntityType.notFound) return const [];
  if (rootType == FileSystemEntityType.link ||
      rootType != FileSystemEntityType.directory) {
    throw const PlatformServiceException(
      code: 'plugin_install_path_invalid',
      message: 'The plugin install directory is invalid.',
    );
  }
  final installed = <InstalledPlugin>[];
  await for (final pluginEntity in root.list(followLinks: false)) {
    final pluginType = await FileSystemEntity.type(
      pluginEntity.path,
      followLinks: false,
    );
    if (pluginType != FileSystemEntityType.directory ||
        pluginEntity is! Directory) {
      continue;
    }
    final pluginId = p.basename(pluginEntity.path);
    await for (final versionEntity in pluginEntity.list(followLinks: false)) {
      final versionType = await FileSystemEntity.type(
        versionEntity.path,
        followLinks: false,
      );
      if (versionType != FileSystemEntityType.directory ||
          versionEntity is! Directory) {
        continue;
      }
      final versionName = p.basename(versionEntity.path);
      final artifactFile = File(p.join(versionEntity.path, 'plugin.artifact'));
      final manifestFile = File(p.join(versionEntity.path, 'manifest.json'));
      if (await FileSystemEntity.type(artifactFile.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await FileSystemEntity.type(manifestFile.path, followLinks: false) !=
              FileSystemEntityType.file) {
        continue;
      }
      try {
        final decoded = jsonDecode(await manifestFile.readAsString());
        if (decoded is! Map) continue;
        final manifest = _parsePluginManifestMap(decoded);
        if (manifest.id != pluginId || manifest.version != versionName) {
          continue;
        }
        installed.add(
          InstalledPlugin(manifest: manifest, localPath: artifactFile.path),
        );
      } catch (_) {
        // Skip corrupt local metadata without breaking listing of valid plugins.
      }
    }
  }
  installed.sort((a, b) {
    final idCompare = a.manifest.id.compareTo(b.manifest.id);
    if (idCompare != 0) return idCompare;
    return a.manifest.version.compareTo(b.manifest.version);
  });
  return List.unmodifiable(installed);
}

Future<void> _uninstallPlugin(
  Future<Directory> Function() installDirectoryProvider,
  String pluginId,
) async {
  _validatePluginId(pluginId);
  final root = await installDirectoryProvider();
  final rootType = await FileSystemEntity.type(root.path, followLinks: false);
  if (rootType == FileSystemEntityType.notFound) return;
  if (rootType == FileSystemEntityType.link ||
      rootType != FileSystemEntityType.directory) {
    throw const PlatformServiceException(
      code: 'plugin_install_path_invalid',
      message: 'The plugin install directory is invalid.',
    );
  }
  final pluginDirectory = Directory(p.join(root.path, pluginId));
  final targetType = await FileSystemEntity.type(
    pluginDirectory.path,
    followLinks: false,
  );
  if (targetType == FileSystemEntityType.notFound) return;
  if (targetType == FileSystemEntityType.link ||
      targetType != FileSystemEntityType.directory) {
    throw const PlatformServiceException(
      code: 'plugin_install_path_invalid',
      message: 'The plugin target cannot be a symbolic link.',
    );
  }
  await pluginDirectory.delete(recursive: true);
}

const _disposableProjectDirs = {'previews', 'exports', 'thumbnails'};

bool _isDisposableProjectPath(String relative) {
  final segments = relative.split('/');
  if (segments.isEmpty) return true;
  if (_disposableProjectDirs.contains(segments.first)) return true;
  final name = segments.last;
  return name.endsWith('.tmp') ||
      name.contains('.stitcher-sync-') ||
      name.startsWith('.project-create-') ||
      name.startsWith('.stitcher-');
}

Future<List<File>> _projectFiles(Directory root) async {
  if (!await root.exists()) return const [];
  final files = <File>[];
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    final relative = p
        .relative(entity.path, from: root.path)
        .replaceAll('\\', '/');
    if (_isDisposableProjectPath(relative)) continue;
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

String _validateSafeRelativePath(String relative) {
  if (relative.isEmpty ||
      relative.contains('\\') ||
      RegExp(r'[\x00-\x1F\x7F]').hasMatch(relative) ||
      RegExp(r'^[A-Za-z]:').hasMatch(relative) ||
      relative.startsWith('/') ||
      p.isAbsolute(relative)) {
    throw const PlatformServiceException(
      code: 'cloud_sync_path_invalid',
      message: 'The cloud manifest contains an invalid or absolute path.',
    );
  }
  final segments = relative.split('/');
  for (final segment in segments) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw const PlatformServiceException(
        code: 'cloud_sync_path_invalid',
        message: 'The cloud manifest contains a path escape.',
      );
    }
  }
  return segments.join('/');
}

File _safeChild(Directory root, String relative) {
  final validated = _validateSafeRelativePath(relative);
  return File(p.joinAll([root.path, ...validated.split('/')]));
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

Future<({String digest, int byteLength})> _hashAndCountFile(
  File file, {
  ServiceCancellationToken? cancellationToken,
  String cancellationCode = 'service_cancelled',
}) async {
  final output = AccumulatorSink<Digest>();
  final input = sha256.startChunkedConversion(output);
  var byteLength = 0;
  await for (final chunk in file.openRead()) {
    _throwIfCancelled(cancellationToken, cancellationCode);
    byteLength += chunk.length;
    input.add(chunk);
  }
  input.close();
  return (digest: output.events.single.toString(), byteLength: byteLength);
}

Future<String> _readBoundedResponseText(
  HttpClientResponse response,
  int maximumBytes, {
  required String tooLargeCode,
  ServiceCancellationToken? cancellationToken,
  required String cancellationCode,
}) async {
  final bytes = BytesBuilder(copy: false);
  var total = 0;
  await for (final chunk in response) {
    _throwIfCancelled(cancellationToken, cancellationCode);
    total += chunk.length;
    if (total > maximumBytes) {
      throw PlatformServiceException(
        code: tooLargeCode,
        message: 'The remote response exceeded its bounded size limit.',
      );
    }
    bytes.add(chunk);
  }
  return utf8.decode(bytes.takeBytes());
}

Future<String> _copyResponseToFileAndHash(
  HttpClientResponse response,
  File target, {
  required int maximumBytes,
  required String tooLargeCode,
  ServiceCancellationToken? cancellationToken,
  String cancellationCode = 'service_cancelled',
}) async {
  final sink = target.openWrite();
  final digestOutput = AccumulatorSink<Digest>();
  final hasher = sha256.startChunkedConversion(digestOutput);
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
      hasher.add(chunk);
      sink.add(chunk);
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
  hasher.close();
  return digestOutput.events.single.toString();
}

void _rejectRedirect(
  HttpClientResponse response, {
  required String code,
  required String message,
}) {
  if (response.isRedirect ||
      (response.statusCode >= 300 && response.statusCode < 400)) {
    throw PlatformServiceException(code: code, message: message);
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

final RegExp _windowsReservedNamePattern = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\..*)?$',
  caseSensitive: false,
);

bool _isUnsafePathSegment(String value) =>
    value.endsWith('.') || _windowsReservedNamePattern.hasMatch(value);

void _validatePluginId(String id) {
  if (!RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$').hasMatch(id) ||
      _isUnsafePathSegment(id)) {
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
  if (manifest.name.trim() != manifest.name ||
      !RegExp(
        r'^[A-Za-z0-9][A-Za-z0-9 ._()-]{0,63}$',
      ).hasMatch(manifest.name)) {
    throw const PlatformServiceException(
      code: 'plugin_manifest_invalid',
      message: 'The plugin name is invalid or too long.',
    );
  }
  if (!RegExp(
        r'^[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}$',
      ).hasMatch(manifest.version) ||
      _isUnsafePathSegment(manifest.version)) {
    throw const PlatformServiceException(
      code: 'plugin_manifest_invalid',
      message: 'The plugin version is invalid or too long.',
    );
  }
  final allowedScheme = allowInsecureHttp ? 'http' : 'https';
  if (manifest.artifactUri.scheme != allowedScheme ||
      manifest.artifactUri.host.isEmpty ||
      manifest.artifactUri.userInfo.isNotEmpty ||
      (!allowInsecureHttp && _isBlockedHostName(manifest.artifactUri.host)) ||
      manifest.artifactUri.host != catalogUri.host ||
      manifest.artifactUri.port != catalogUri.port) {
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

bool _isBlockedHostName(String host) {
  var normalized = host.trim().toLowerCase();
  if (normalized.isEmpty) return true;
  if (normalized.startsWith('[') && normalized.endsWith(']')) {
    normalized = normalized.substring(1, normalized.length - 1);
  }
  if (normalized.endsWith('.')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  if (normalized == 'localhost' ||
      normalized.endsWith('.localhost') ||
      normalized.endsWith('.local') ||
      normalized.endsWith('.internal')) {
    return true;
  }
  final parsedIp = InternetAddress.tryParse(normalized);
  if (parsedIp != null) {
    return _isBlockedIpAddress(parsedIp);
  }
  return false;
}

bool _isBlockedIpAddress(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return true;
  }
  final raw = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && raw.length == 4) {
    return _isBlockedIpv4Bytes(raw[0], raw[1], raw[2], raw[3]);
  }
  if (address.type == InternetAddressType.IPv6 && raw.length == 16) {
    final isAllZero = raw.every((b) => b == 0);
    if (isAllZero) return true;
    // ULA fc00::/7
    if ((raw[0] & 0xfe) == 0xfc) return true;
    // Link-local fe80::/10
    if (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80) return true;
    // Multicast ff00::/8
    if (raw[0] == 0xff) return true;
    // IPv4-mapped ::ffff:0:0/96
    var isIpv4Mapped = true;
    for (var i = 0; i < 10; i++) {
      if (raw[i] != 0) {
        isIpv4Mapped = false;
        break;
      }
    }
    if (isIpv4Mapped && raw[10] == 0xff && raw[11] == 0xff) {
      return _isBlockedIpv4Bytes(raw[12], raw[13], raw[14], raw[15]);
    }
    // NAT64 well-known prefix 64:ff9b::/96
    if (raw[0] == 0x00 &&
        raw[1] == 0x64 &&
        raw[2] == 0xff &&
        raw[3] == 0x9b &&
        raw[4] == 0 &&
        raw[5] == 0 &&
        raw[6] == 0 &&
        raw[7] == 0 &&
        raw[8] == 0 &&
        raw[9] == 0 &&
        raw[10] == 0 &&
        raw[11] == 0) {
      return _isBlockedIpv4Bytes(raw[12], raw[13], raw[14], raw[15]);
    }
  }
  return false;
}

bool _isBlockedIpv4Bytes(int a, int b, int c, int d) {
  if (a == 0) return true; // 0.0.0.0/8
  if (a == 10) return true; // 10.0.0.0/8
  if (a == 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 (CGNAT)
  if (a == 127) return true; // 127.0.0.0/8
  if (a == 169 && b == 254) return true; // 169.254.0.0/16 (link-local/IMDS)
  if (a == 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12
  if (a == 192 && b == 0 && c == 0) return true; // 192.0.0.0/24
  if (a == 192 && b == 168) return true; // 192.168.0.0/16
  if (a == 198 && (b == 18 || b == 19)) return true; // 198.18.0.0/15
  if (a >= 224) return true; // Multicast & reserved (224.0.0.0/4, 240.0.0.0/4)
  return false;
}

Future<void> _assertSafeUri(
  Uri uri, {
  required bool allowInsecureHttp,
  required Future<List<InternetAddress>> Function(String host) dnsLookup,
  required String blockedHostCode,
  required String networkErrorCode,
}) async {
  if (allowInsecureHttp) return;
  if (_isBlockedHostName(uri.host)) {
    throw PlatformServiceException(
      code: blockedHostCode,
      message:
          'Connections to localhost, private, or link-local hosts are not allowed.',
    );
  }
  final List<InternetAddress> addresses;
  try {
    addresses = await dnsLookup(uri.host).timeout(const Duration(seconds: 10));
  } on TimeoutException catch (error) {
    throw PlatformServiceException(
      code: networkErrorCode,
      message: 'DNS lookup timed out for ${uri.host}.',
      cause: error,
    );
  } on SocketException catch (error) {
    throw PlatformServiceException(
      code: networkErrorCode,
      message: 'Could not resolve host ${uri.host}.',
      cause: error,
    );
  }
  if (addresses.isEmpty || addresses.any(_isBlockedIpAddress)) {
    throw PlatformServiceException(
      code: blockedHostCode,
      message:
          'The remote host resolved to a private, loopback, or non-routable address.',
    );
  }
}

bool _isValidBearerToken(String? token) {
  if (token == null) return false;
  final trimmed = token.trim();
  return trimmed.isNotEmpty && !RegExp(r'[\x00-\x1F\x7F]').hasMatch(trimmed);
}

String _redactUriCredentials(Uri uri) {
  if (uri.userInfo.isEmpty) return uri.toString();
  try {
    return uri.replace(userInfo: 'REDACTED').toString();
  } catch (_) {
    return '${uri.scheme}://[REDACTED]';
  }
}

({Uri uri, String bearerToken}) _validateEndpointConfiguration({
  required Uri uri,
  required String bearerToken,
  required bool allowInsecureHttp,
  required String invalidUriCode,
  required String invalidTokenCode,
  required String serviceLabel,
}) {
  final scheme = uri.scheme.toLowerCase();
  final schemeAllowed =
      scheme == 'https' || (allowInsecureHttp && scheme == 'http');
  if (!schemeAllowed) {
    throw PlatformServiceException(
      code: invalidUriCode,
      message: '$serviceLabel requires an HTTPS URL.',
    );
  }
  if (uri.host.isEmpty || (uri.hasPort && uri.port <= 0)) {
    throw PlatformServiceException(
      code: invalidUriCode,
      message: '$serviceLabel requires a valid host.',
    );
  }
  if (uri.userInfo.isNotEmpty) {
    throw PlatformServiceException(
      code: invalidUriCode,
      message: '$serviceLabel URLs must not contain embedded credentials.',
    );
  }
  if (!allowInsecureHttp && _isBlockedHostName(uri.host)) {
    throw PlatformServiceException(
      code: invalidUriCode,
      message:
          '$serviceLabel refuses localhost, private, or link-local endpoints.',
    );
  }
  final trimmedToken = bearerToken.trim();
  if (!_isValidBearerToken(trimmedToken)) {
    throw PlatformServiceException(
      code: invalidTokenCode,
      message: '$serviceLabel requires a valid non-empty bearer token.',
    );
  }
  return (uri: uri, bearerToken: trimmedToken);
}

Future<Directory> _defaultPluginInstallDirectory() async {
  final documents = await getApplicationDocumentsDirectory();
  return Directory(p.join(documents.path, 'plugins'));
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

Future<String> _captureBoundedStreamText(
  Stream<List<int>> stream,
  int maxBytes,
) async {
  final builder = BytesBuilder(copy: false);
  var total = 0;
  var truncated = false;
  try {
    await for (final chunk in stream) {
      if (total < maxBytes) {
        final remaining = maxBytes - total;
        if (chunk.length <= remaining) {
          builder.add(chunk);
          total += chunk.length;
        } else {
          builder.add(chunk.sublist(0, remaining));
          total = maxBytes;
          truncated = true;
        }
      } else {
        truncated = true;
      }
    }
  } catch (_) {
    // Best-effort draining of subprocess output.
  }
  final text = utf8.decode(builder.takeBytes(), allowMalformed: true).trim();
  return truncated ? '$text [truncated]' : text;
}

Future<String?> _readOptionalBoundedText(Future<String>? future) async {
  if (future == null) return null;
  try {
    return await future.timeout(const Duration(milliseconds: 500));
  } catch (_) {
    return null;
  }
}

Future<int> _waitForProcessWithCancel({
  required Process process,
  required Duration timeout,
  required ServiceCancellationToken? cancellationToken,
  required String timeoutCode,
  required String timeoutMessage,
  required String cancelCode,
  required String cancelMessage,
}) async {
  _throwIfCancelled(cancellationToken, cancelCode);
  final completer = Completer<int>();
  Timer? timeoutTimer;
  Timer? cancelPoller;

  timeoutTimer = Timer(timeout, () {
    if (!completer.isCompleted) {
      completer.completeError(
        PlatformServiceException(code: timeoutCode, message: timeoutMessage),
      );
    }
  });
  if (cancellationToken != null) {
    cancelPoller = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (cancellationToken.isCancelled && !completer.isCompleted) {
        completer.completeError(
          PlatformServiceException(code: cancelCode, message: cancelMessage),
        );
      }
    });
  }
  unawaited(
    process.exitCode.then(
      (code) {
        if (!completer.isCompleted) completer.complete(code);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      },
    ),
  );
  try {
    return await completer.future;
  } finally {
    timeoutTimer.cancel();
    cancelPoller?.cancel();
  }
}

Future<void> _terminateSubprocess(Process? process) async {
  if (process == null) return;
  try {
    process.kill(ProcessSignal.sigterm);
  } catch (_) {}
  try {
    await process.exitCode.timeout(const Duration(seconds: 2));
  } on TimeoutException {
    try {
      process.kill(ProcessSignal.sigkill);
    } catch (_) {}
    try {
      await process.exitCode.timeout(const Duration(milliseconds: 500));
    } catch (_) {}
  } catch (_) {}
}

Future<ProcessResult> _runProcess(String executable, List<String> arguments) =>
    Process.run(executable, arguments);

import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

/// Active `org.freedesktop.portal.ScreenCast` session bound to a PipeWire node.
class WaylandScreenCastSession {
  final int nodeId;
  final String? sessionHandle;
  final Future<void> Function() _close;
  Future<void>? _closing;

  WaylandScreenCastSession({
    required this.nodeId,
    required Future<void> Function() close,
    this.sessionHandle,
  }) : _close = close;

  /// Closes the portal session and releases its underlying D-Bus connection.
  Future<void> close() => _closing ??= _close();
}

/// Negotiates a Wayland ScreenCast stream through `xdg-desktop-portal`.
abstract interface class WaylandScreenCastPortal {
  Future<WaylandScreenCastSession> startSession();
}

/// Session-bus transport abstraction for `DbusWaylandScreenCastPortal`, allowing
/// deterministic tests without talking to a live desktop portal.
abstract interface class ScreenCastPortalTransport {
  Future<void> connect();

  Future<DBusMethodSuccessResponse> callMethod({
    required String destination,
    required DBusObjectPath path,
    required String interface,
    required String name,
    List<DBusValue> values = const [],
    DBusSignature? replySignature,
  });

  Stream<DBusSignal> requestResponseSignals(DBusObjectPath pathNamespace);

  Future<void> close();
}

/// Real `package:dbus` session-bus transport for `org.freedesktop.portal.ScreenCast`.
class DbusScreenCastPortalTransport implements ScreenCastPortalTransport {
  final DBusClient _bus;
  String? _portalUniqueName;

  DbusScreenCastPortalTransport([DBusClient? bus])
    : _bus = bus ?? DBusClient.session();

  @override
  Future<void> connect() async {
    // Ping first so D-Bus-activatable xdg-desktop-portal instances start
    // before resolving their unique bus name. Pinning the unique name both
    // opens the session bus before AddMatch and avoids package:dbus's
    // unawaited well-known-name lookup race on incoming Request.Response signals.
    await _bus.callMethod(
      destination: DbusWaylandScreenCastPortal.portalName,
      path: DBusObjectPath(DbusWaylandScreenCastPortal.portalPath),
      interface: 'org.freedesktop.DBus.Peer',
      name: 'Ping',
    );
    final owner = await _bus.getNameOwner(DbusWaylandScreenCastPortal.portalName);
    if (owner == null || owner.isEmpty) {
      throw const PlatformServiceException(
        code: 'live_capture_failed',
        message: 'The xdg-desktop-portal service is not active on D-Bus.',
      );
    }
    _portalUniqueName = owner;
  }

  @override
  Future<DBusMethodSuccessResponse> callMethod({
    required String destination,
    required DBusObjectPath path,
    required String interface,
    required String name,
    List<DBusValue> values = const [],
    DBusSignature? replySignature,
  }) => _bus.callMethod(
    destination: destination,
    path: path,
    interface: interface,
    name: name,
    values: values,
    replySignature: replySignature,
  );

  @override
  Stream<DBusSignal> requestResponseSignals(DBusObjectPath pathNamespace) =>
      DBusSignalStream(
        _bus,
        sender: _portalUniqueName,
        interface: DbusWaylandScreenCastPortal.requestInterface,
        name: 'Response',
        pathNamespace: pathNamespace,
      );

  @override
  Future<void> close() => _bus.close();
}

/// `org.freedesktop.portal.ScreenCast` client over D-Bus.
///
/// PipeWire connection strategy: `OpenPipeWireRemote` returns a Unix FD (`h`)
/// intended for sandboxed clients (`pipewiresrc fd=<n>`). Dart's
/// `Process.start` does not inherit extra FDs into child processes (only
/// stdio is passed and non-stdio FDs remain `O_CLOEXEC`), whereas
/// `gst-inspect-1.0 pipewiresrc` confirms `pipewiresrc` defaults `fd=-1` and
/// accepts `path=<node_id>` to connect directly via the PipeWire daemon socket
/// on standard desktop sessions.
class DbusWaylandScreenCastPortal implements WaylandScreenCastPortal {
  static const portalName = 'org.freedesktop.portal.Desktop';
  static const portalPath = '/org/freedesktop/portal/desktop';
  static const requestPathNamespace = '/org/freedesktop/portal/desktop/request';
  static const screenCastInterface = 'org.freedesktop.portal.ScreenCast';
  static const requestInterface = 'org.freedesktop.portal.Request';
  static const sessionInterface = 'org.freedesktop.portal.Session';

  static int _tokenCounter = 0;

  final Future<ScreenCastPortalTransport> Function() _transportFactory;
  final Duration methodTimeout;
  final Duration userPromptTimeout;
  final Duration closeTimeout;

  DbusWaylandScreenCastPortal({
    Future<ScreenCastPortalTransport> Function()? transportFactory,
    this.methodTimeout = const Duration(seconds: 30),
    this.userPromptTimeout = const Duration(minutes: 2),
    this.closeTimeout = const Duration(seconds: 5),
  }) : _transportFactory =
           transportFactory ?? (() async => DbusScreenCastPortalTransport());

  static String _nextToken(String prefix) {
    _tokenCounter++;
    return 'stitcher_${prefix}_${DateTime.now().microsecondsSinceEpoch}_$_tokenCounter';
  }

  @override
  Future<WaylandScreenCastSession> startSession() async {
    final transport = await _transportFactory();
    var handedOff = false;
    DBusObjectPath? sessionHandle;
    StreamSubscription<DBusSignal>? signalSubscription;

    try {
      await transport.connect().timeout(methodTimeout);

      final bufferedSignals = <DBusSignal>[];
      final pendingWaiters = <DBusObjectPath, Completer<DBusSignal>>{};
      signalSubscription = transport
          .requestResponseSignals(DBusObjectPath(requestPathNamespace))
          .listen(
            (signal) {
              final waiter = pendingWaiters.remove(signal.path);
              if (waiter != null && !waiter.isCompleted) {
                waiter.complete(signal);
              } else {
                if (bufferedSignals.length >= 64) {
                  bufferedSignals.removeAt(0);
                }
                bufferedSignals.add(signal);
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              for (final waiter in pendingWaiters.values) {
                if (!waiter.isCompleted) {
                  waiter.completeError(error, stackTrace);
                }
              }
              pendingWaiters.clear();
            },
            onDone: () {
              for (final waiter in pendingWaiters.values) {
                if (!waiter.isCompleted) {
                  waiter.completeError(
                    StateError('ScreenCast portal signal stream closed.'),
                  );
                }
              }
              pendingWaiters.clear();
            },
          );

      // Flush the signal subscription's AddMatch rule onto the bus before
      // invoking CreateSession so fast portal replies cannot race ahead.
      await transport
          .callMethod(
            destination: portalName,
            path: DBusObjectPath(portalPath),
            interface: 'org.freedesktop.DBus.Peer',
            name: 'Ping',
          )
          .timeout(methodTimeout);

      Future<(int, Map<String, DBusValue>)> callPortalRequest({
        required String name,
        required List<DBusValue> values,
        required Duration responseTimeout,
      }) async {
        final response = await transport
            .callMethod(
              destination: portalName,
              path: DBusObjectPath(portalPath),
              interface: screenCastInterface,
              name: name,
              values: values,
              replySignature: DBusSignature('o'),
            )
            .timeout(methodTimeout);
        if (response.returnValues.isEmpty ||
            response.returnValues.first is! DBusObjectPath) {
          throw const PlatformServiceException(
            code: 'live_capture_failed',
            message: 'The ScreenCast portal returned an invalid request handle.',
          );
        }
        final handle = response.returnValues.first.asObjectPath();
        DBusSignal? buffered;
        for (var i = 0; i < bufferedSignals.length; i++) {
          if (bufferedSignals[i].path == handle) {
            buffered = bufferedSignals.removeAt(i);
            break;
          }
        }
        final DBusSignal signal;
        if (buffered != null) {
          signal = buffered;
        } else {
          final completer = Completer<DBusSignal>();
          pendingWaiters[handle] = completer;
          try {
            signal = await completer.future.timeout(responseTimeout);
          } finally {
            pendingWaiters.remove(handle);
          }
        }
        if (signal.values.length < 2 ||
            signal.values[0] is! DBusUint32 ||
            signal.values[1] is! DBusDict) {
          throw const PlatformServiceException(
            code: 'live_capture_failed',
            message: 'The ScreenCast portal returned an invalid response payload.',
          );
        }
        return (
          signal.values[0].asUint32(),
          signal.values[1].asStringVariantDict(),
        );
      }

      // 1. CreateSession
      final (createCode, createResults) = await callPortalRequest(
        name: 'CreateSession',
        values: [
          DBusDict.stringVariant({
            'handle_token': DBusString(_nextToken('req')),
            'session_handle_token': DBusString(_nextToken('sess')),
          }),
        ],
        responseTimeout: methodTimeout,
      );
      _throwOnPortalError(createCode, 'CreateSession');
      sessionHandle = _extractSessionHandle(createResults);

      // 2. SelectSources: 1 (monitor) | 2 (window) = 3, single source, embedded cursor (2).
      final (selectCode, _) = await callPortalRequest(
        name: 'SelectSources',
        values: [
          sessionHandle,
          DBusDict.stringVariant({
            'handle_token': DBusString(_nextToken('req')),
            'types': const DBusUint32(3),
            'multiple': const DBusBoolean(false),
            'cursor_mode': const DBusUint32(2),
          }),
        ],
        responseTimeout: methodTimeout,
      );
      _throwOnPortalError(selectCode, 'SelectSources');

      // 3. Start (interactive user grant dialog).
      final (startCode, startResults) = await callPortalRequest(
        name: 'Start',
        values: [
          sessionHandle,
          const DBusString(''),
          DBusDict.stringVariant({
            'handle_token': DBusString(_nextToken('req')),
          }),
        ],
        responseTimeout: userPromptTimeout,
      );
      _throwOnPortalError(startCode, 'Start');
      final nodeId = _extractNodeId(startResults);

      final activeSessionHandle = sessionHandle;
      handedOff = true;
      return WaylandScreenCastSession(
        nodeId: nodeId,
        sessionHandle: activeSessionHandle.value,
        close: () => _closeSession(transport, activeSessionHandle),
      );
    } on PlatformServiceException {
      rethrow;
    } catch (error) {
      throw PlatformServiceException(
        code: 'live_capture_failed',
        message: 'Wayland ScreenCast portal negotiation failed.',
        cause: error,
      );
    } finally {
      await signalSubscription?.cancel();
      if (!handedOff) {
        await _closeSession(transport, sessionHandle);
      }
    }
  }

  static void _throwOnPortalError(int responseCode, String methodName) {
    if (responseCode == 0) return;
    if (responseCode == 1) {
      throw const PlatformServiceException(
        code: 'live_capture_cancelled',
        message: 'Wayland screen capture was cancelled.',
      );
    }
    throw PlatformServiceException(
      code: 'live_capture_failed',
      message: 'ScreenCast portal $methodName failed with code $responseCode.',
    );
  }

  static DBusObjectPath _extractSessionHandle(Map<String, DBusValue> results) {
    final rawHandle = results['session_handle'];
    if (rawHandle is DBusObjectPath) {
      return rawHandle;
    }
    if (rawHandle is DBusString && rawHandle.value.startsWith('/')) {
      return DBusObjectPath(rawHandle.value);
    }
    throw const PlatformServiceException(
      code: 'live_capture_failed',
      message: 'The ScreenCast portal did not return a session handle.',
    );
  }

  static int _extractNodeId(Map<String, DBusValue> results) {
    final rawStreams = results['streams'];
    if (rawStreams is! DBusArray || rawStreams.children.isEmpty) {
      throw const PlatformServiceException(
        code: 'live_capture_failed',
        message: 'The ScreenCast portal did not return any PipeWire stream.',
      );
    }
    final first = rawStreams.children.first;
    if (first is! DBusStruct ||
        first.children.isEmpty ||
        first.children.first is! DBusUint32) {
      throw const PlatformServiceException(
        code: 'live_capture_failed',
        message: 'The ScreenCast portal returned an invalid stream entry.',
      );
    }
    return first.children.first.asUint32();
  }

  Future<void> _closeSession(
    ScreenCastPortalTransport transport,
    DBusObjectPath? sessionHandle,
  ) async {
    try {
      if (sessionHandle != null) {
        await transport
            .callMethod(
              destination: portalName,
              path: sessionHandle,
              interface: sessionInterface,
              name: 'Close',
            )
            .timeout(closeTimeout);
      }
    } catch (_) {
      // Best-effort cleanup; closing the D-Bus connection also ends the session.
    } finally {
      try {
        await transport.close();
      } catch (_) {}
    }
  }
}

/// Discovers `gst-launch-1.0` without invoking a shell.
///
/// Checks `STITCHER_GST_LAUNCH` first, then packaged binaries alongside the
/// host executable or [ffmpegExecutable], then `PATH`.
String? findDesktopGstLaunchExecutable({
  String? ffmpegExecutable,
  Map<String, String>? environment,
  String? executableDirectoryPath,
}) {
  final env = environment ?? Platform.environment;
  final override = env['STITCHER_GST_LAUNCH'];
  if (override != null && _isRunnableExecutable(override)) {
    return override;
  }

  const executableName = 'gst-launch-1.0';
  final exeDir =
      executableDirectoryPath ?? File(Platform.resolvedExecutable).parent.path;
  final candidates = <String>[
    p.join(exeDir, executableName),
    p.join(exeDir, 'resources', 'bin', executableName),
    if (ffmpegExecutable != null && ffmpegExecutable.isNotEmpty)
      p.join(File(ffmpegExecutable).parent.path, executableName),
  ];
  for (final candidate in candidates) {
    if (_isRunnableExecutable(candidate)) return candidate;
  }

  final path = env['PATH'];
  if (path == null || path.isEmpty) return null;
  for (final directory in path.split(':')) {
    if (directory.isEmpty) continue;
    final candidate = p.join(directory, executableName);
    if (_isRunnableExecutable(candidate)) return candidate;
  }
  return null;
}

/// Discovers `gst-inspect-1.0` without invoking a shell.
String? findDesktopGstInspectExecutable({
  String? gstLaunchExecutable,
  String? ffmpegExecutable,
  Map<String, String>? environment,
  String? executableDirectoryPath,
}) {
  final env = environment ?? Platform.environment;
  final override = env['STITCHER_GST_INSPECT'];
  if (override != null && _isRunnableExecutable(override)) {
    return override;
  }

  const executableName = 'gst-inspect-1.0';
  final exeDir =
      executableDirectoryPath ?? File(Platform.resolvedExecutable).parent.path;
  final candidates = <String>[
    if (gstLaunchExecutable != null && gstLaunchExecutable.isNotEmpty)
      p.join(File(gstLaunchExecutable).parent.path, executableName),
    p.join(exeDir, executableName),
    p.join(exeDir, 'resources', 'bin', executableName),
    if (ffmpegExecutable != null && ffmpegExecutable.isNotEmpty)
      p.join(File(ffmpegExecutable).parent.path, executableName),
  ];
  for (final candidate in candidates) {
    if (_isRunnableExecutable(candidate)) return candidate;
  }

  final path = env['PATH'];
  if (path == null || path.isEmpty) return null;
  for (final directory in path.split(':')) {
    if (directory.isEmpty) continue;
    final candidate = p.join(directory, executableName);
    if (_isRunnableExecutable(candidate)) return candidate;
  }
  return null;
}

bool _isRunnableExecutable(String path) {
  final file = File(path);
  if (!file.existsSync()) return false;
  if (Platform.isWindows) return true;
  try {
    return (file.statSync().mode & 0x49) != 0;
  } on FileSystemException {
    return false;
  }
}

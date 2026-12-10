import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';

/// The session-bus surface the portal service needs, so tests can fake the
/// bus without touching the real D-Bus stack.
abstract interface class PortalDialogTransport {
  Future<void> connect();

  Future<DBusMethodSuccessResponse> callMethod({
    required String destination,
    required DBusObjectPath path,
    required String interface,
    required String name,
    List<DBusValue> values = const [],
    DBusSignature? replySignature,
  });

  /// Signals on the portal Request interface under [pathNamespace].
  Stream<DBusSignal> responseSignals(DBusObjectPath pathNamespace);

  Future<void> close();
}

/// Real transport over a session bus client.
class DBusPortalDialogTransport implements PortalDialogTransport {
  final DBusClient bus;
  String? _portalUniqueName;

  DBusPortalDialogTransport(this.bus);

  @override
  Future<void> connect() async {
    // Ping first so D-Bus-activatable xdg-desktop-portal instances start
    // before resolving their unique bus name. Pinning the unique sender avoids
    // package:dbus's well-known-name lookup race on incoming Request.Response.
    await bus.callMethod(
      destination: PortalFileDialogService.portalName,
      path: DBusObjectPath(PortalFileDialogService.portalPath),
      interface: 'org.freedesktop.DBus.Peer',
      name: 'Ping',
    );
    final owner = await bus.getNameOwner(PortalFileDialogService.portalName);
    if (owner == null || owner.isEmpty) {
      throw StateError('xdg-desktop-portal has no active D-Bus owner');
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
  }) => bus.callMethod(
    destination: destination,
    path: path,
    interface: interface,
    name: name,
    values: values,
    replySignature: replySignature,
  );

  @override
  Stream<DBusSignal> responseSignals(DBusObjectPath pathNamespace) =>
      DBusSignalStream(
        bus,
        sender: _portalUniqueName,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        pathNamespace: pathNamespace,
      );

  @override
  Future<void> close() => bus.close();
}

/// A thin `org.freedesktop.portal.FileChooser` client. Sandboxed Flatpak
/// builds always route through the portal; bare desktops expose it whenever
/// xdg-desktop-portal is running. Every operation detects availability per
/// call and callers fall back to the classic picker when the portal is
/// missing or a call fails.
class PortalFileDialogService {
  final Future<PortalDialogTransport> Function()? _transportFactory;
  final Duration timeout;
  final Duration? userInteractionTimeout;

  static int _tokenCounter = 0;

  PortalFileDialogService({
    Future<PortalDialogTransport> Function()? transportFactory,
    this.timeout = const Duration(seconds: 30),
    this.userInteractionTimeout,
  }) : _transportFactory = transportFactory;

  static const portalName = 'org.freedesktop.portal.Desktop';
  static const portalPath = '/org/freedesktop/portal/desktop';
  static const _requestNamespace = '/org/freedesktop/portal/desktop/request';
  static const _fileChooser = 'org.freedesktop.portal.FileChooser';

  static String _nextToken() {
    _tokenCounter += 1;
    return 'stitcher_${DateTime.now().microsecondsSinceEpoch}_$_tokenCounter';
  }

  Future<PortalDialogTransport> _connect() async {
    final factory = _transportFactory;
    if (factory != null) return factory();
    return DBusPortalDialogTransport(DBusClient.session());
  }

  /// Whether the session exposes the file chooser portal. Detected per call
  /// so a portal that appears or disappears mid-session is handled.
  Future<bool> get isAvailable async {
    if (!Platform.isLinux) return false;
    final bus = await _connect();
    try {
      await bus.connect().timeout(timeout);
      await bus
          .callMethod(
            destination: portalName,
            path: DBusObjectPath(portalPath),
            interface: 'org.freedesktop.DBus.Peer',
            name: 'Ping',
          )
          .timeout(timeout);
      return true;
    } catch (_) {
      return false;
    } finally {
      await bus.close();
    }
  }

  /// Opens files or (when [directory]) folders through the portal.
  /// Returns the selected paths, `null` when the user cancelled, and throws
  /// when the portal call fails so callers can fall back.
  Future<List<String>?> open({
    required String title,
    bool multiple = false,
    bool directory = false,
    List<(String, List<(int, String)>)> filters = const [],
  }) async {
    final token = _nextToken();
    final options = <String, DBusValue>{
      'handle_token': DBusString(token),
      'modal': DBusBoolean(true),
      'multiple': DBusBoolean(multiple),
      'directory': DBusBoolean(directory),
      if (filters.isNotEmpty)
        'filters': DBusArray(DBusSignature('(sa(us))'), [
          for (final (label, patterns) in filters)
            DBusStruct([
              DBusString(label),
              DBusArray(DBusSignature('(us)'), [
                for (final (kind, pattern) in patterns)
                  DBusStruct([DBusUint32(kind), DBusString(pattern)]),
              ]),
            ]),
        ]),
    };
    final result = await _callChooserRequest(
      method: 'OpenFile',
      values: [
        const DBusString(''), // parent window: none (non-transient)
        DBusString(title),
        DBusDict.stringVariant(options),
      ],
    );
    if (result == null) return null;
    final uris = result['uris']?.asStringArray();
    if (uris == null) return const [];
    final paths = <String>[];
    for (final uri in uris) {
      if (!uri.startsWith('file://')) continue;
      final path = _uriToPath(uri);
      if (path != null) paths.add(path);
    }
    return paths;
  }

  /// Asks for a save location through the portal. Returns the chosen path or
  /// `null` when the user cancels; throws on portal error so callers fall back.
  Future<String?> save({
    required String title,
    required String suggestedName,
  }) async {
    final token = _nextToken();
    final result = await _callChooserRequest(
      method: 'SaveFile',
      values: [
        const DBusString(''),
        DBusString(title),
        DBusDict.stringVariant({
          'handle_token': DBusString(token),
          'modal': DBusBoolean(true),
          'current_name': DBusString(suggestedName),
        }),
      ],
    );
    if (result == null) return null;
    final uris = result['uris']?.asStringArray();
    if (uris == null || uris.isEmpty) return null;
    final uri = uris.first;
    return uri.startsWith('file://') ? _uriToPath(uri) : null;
  }

  Future<Map<String, DBusValue>?> _callChooserRequest({
    required String method,
    required List<DBusValue> values,
  }) async {
    final bus = await _connect();
    StreamSubscription<DBusSignal>? signalSubscription;
    final bufferedSignals = <DBusSignal>[];
    final waiters = <DBusObjectPath, Completer<DBusSignal>>{};
    try {
      await bus.connect().timeout(timeout);
      signalSubscription = bus
          .responseSignals(DBusObjectPath(_requestNamespace))
          .listen(
            (signal) {
              final waiter = waiters.remove(signal.path);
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
              for (final waiter in waiters.values) {
                if (!waiter.isCompleted) {
                  waiter.completeError(error, stackTrace);
                }
              }
              waiters.clear();
            },
            onDone: () {
              for (final waiter in waiters.values) {
                if (!waiter.isCompleted) {
                  waiter.completeError(
                    StateError('portal request never answered'),
                  );
                }
              }
              waiters.clear();
            },
          );

      // Flush AddMatch onto the bus before invoking OpenFile/SaveFile so an
      // immediate Response signal cannot race ahead of the subscription.
      await bus
          .callMethod(
            destination: portalName,
            path: DBusObjectPath(portalPath),
            interface: 'org.freedesktop.DBus.Peer',
            name: 'Ping',
          )
          .timeout(timeout);

      final response = await bus
          .callMethod(
            destination: portalName,
            path: DBusObjectPath(portalPath),
            interface: _fileChooser,
            name: method,
            values: values,
            replySignature: DBusSignature('o'),
          )
          .timeout(timeout);
      if (response.returnValues.isEmpty ||
          response.returnValues.first is! DBusObjectPath) {
        throw StateError('portal $method returned invalid request handle');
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
        waiters[handle] = completer;
        try {
          final interactionTimeout = userInteractionTimeout;
          signal = interactionTimeout == null
              ? await completer.future
              : await completer.future.timeout(interactionTimeout);
        } finally {
          waiters.remove(handle);
        }
      }
      if (signal.values.length < 2 ||
          signal.values[0] is! DBusUint32 ||
          signal.values[1] is! DBusDict) {
        throw StateError('portal $method returned malformed response payload');
      }
      final code = signal.values[0].asUint32();
      if (code == 1) return null; // User cancelled the dialog.
      if (code != 0) {
        throw StateError('portal $method failed with response code $code');
      }
      return signal.values[1].asStringVariantDict();
    } finally {
      await signalSubscription?.cancel();
      await bus.close();
    }
  }

  String? _uriToPath(String uri) {
    try {
      final parsed = Uri.parse(uri);
      if (parsed.scheme != 'file') return null;
      return parsed.toFilePath(windows: Platform.isWindows);
    } on FormatException {
      return null;
    } on UnsupportedError {
      return null;
    }
  }
}

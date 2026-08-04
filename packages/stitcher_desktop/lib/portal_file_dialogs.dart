import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';

/// A thin `org.freedesktop.portal.FileChooser` client. Sandboxed Flatpak
/// builds always route through the portal; bare desktops expose it whenever
/// xdg-desktop-portal is running. Every operation detects availability per
/// call and callers fall back to the classic picker when the portal is
/// missing or a call fails.
/// The session-bus surface the portal service needs, so tests can fake the
/// bus without touching the real D-Bus stack.
abstract interface class PortalDialogTransport {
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

  DBusPortalDialogTransport(this.bus);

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
        sender: PortalFileDialogService.portalName,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        pathNamespace: pathNamespace,
      );

  @override
  Future<void> close() => bus.close();
}

class PortalFileDialogService {
  final Future<PortalDialogTransport> Function()? _transportFactory;
  final Duration timeout;

  PortalFileDialogService({Future<PortalDialogTransport> Function()? transportFactory, this.timeout = const Duration(seconds: 30)})
    : _transportFactory = transportFactory;

  static const portalName = 'org.freedesktop.portal.Desktop';
  static const portalPath = '/org/freedesktop/portal/desktop';
  static const _fileChooser = 'org.freedesktop.portal.FileChooser';

  Future<PortalDialogTransport> _connect() async {
    final factory = _transportFactory;
    if (factory != null) return factory();
    // DBus clients connect lazily on their first call.
    return DBusPortalDialogTransport(DBusClient.session());
  }

  /// Whether the session exposes the file chooser portal. Detected per call
  /// so a portal that appears or disappears mid-session is handled.
  Future<bool> get isAvailable async {
    if (!Platform.isLinux) return false;
    final bus = await _connect();
    try {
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
    final bus = await _connect();
    final subscription = StreamController<DBusSignal>.broadcast();
    try {
      bus
          .responseSignals(
            DBusObjectPath('/org/freedesktop/portal/desktop/request'),
          )
          .listen(subscription.add, onError: subscription.addError);
      final token = 'stitcher_${DateTime.now().microsecondsSinceEpoch}';
      final options = <String, DBusValue>{
        'handle_token': DBusString(token),
        'modal': DBusBoolean(true),
        'multiple': DBusBoolean(multiple),
        'directory': DBusBoolean(directory),
        if (filters.isNotEmpty)
          'filters': DBusArray(
            DBusSignature('(sa(us))'),
            [
              for (final (label, patterns) in filters)
                DBusStruct([
                  DBusString(label),
                  DBusArray(
                    DBusSignature('(us)'),
                    [
                      for (final (kind, pattern) in patterns)
                        DBusStruct([DBusUint32(kind), DBusString(pattern)]),
                    ],
                  ),
                ]),
            ],
          ),
      };
      final response = await bus
          .callMethod(
            destination: portalName,
            path: DBusObjectPath(portalPath),
            interface: _fileChooser,
            name: 'OpenFile',
            values: [
              DBusString(''), // parent window: none (non-transient)
              DBusString(title),
              DBusDict.stringVariant(options),
            ],
            replySignature: DBusSignature('o'),
          )
          .timeout(timeout);
      final handle = response.returnValues[0].asObjectPath();
      final signal = await subscription.stream
          .firstWhere(
            (candidate) => candidate.path == handle,
            orElse: () => throw StateError('portal request never answered'),
          )
          .timeout(timeout);
      final code = signal.values[0].asUint32();
      if (code != 0) return null; // 1 = user cancelled
      final results = signal.values[1].asStringVariantDict();
      final uris = results['uris']?.asStringArray();
      if (uris == null) return const [];
      final paths = <String>[];
      for (final uri in uris) {
        if (!uri.startsWith('file://')) continue;
        final path = _uriToPath(uri);
        if (path != null) paths.add(path);
      }
      return paths;
    } finally {
      await subscription.close();
      await bus.close();
    }
  }

  /// Asks for a save location through the portal. Returns the chosen path or
  /// `null` when the user cancels.
  Future<String?> save({
    required String title,
    required String suggestedName,
  }) async {
    final bus = await _connect();
    final subscription = StreamController<DBusSignal>.broadcast();
    try {
      bus
          .responseSignals(
            DBusObjectPath('/org/freedesktop/portal/desktop/request'),
          )
          .listen(subscription.add, onError: subscription.addError);
      final token = 'stitcher_${DateTime.now().microsecondsSinceEpoch}';
      final response = await bus
          .callMethod(
            destination: portalName,
            path: DBusObjectPath(portalPath),
            interface: _fileChooser,
            name: 'SaveFile',
            values: [
              DBusString(''),
              DBusString(title),
              DBusDict.stringVariant({
                'handle_token': DBusString(token),
                'modal': DBusBoolean(true),
                'current_name': DBusString(suggestedName),
              }),
            ],
            replySignature: DBusSignature('o'),
          )
          .timeout(timeout);
      final handle = response.returnValues[0].asObjectPath();
      final signal = await subscription.stream
          .firstWhere(
            (candidate) => candidate.path == handle,
            orElse: () => throw StateError('portal request never answered'),
          )
          .timeout(timeout);
      final code = signal.values[0].asUint32();
      if (code != 0) return null;
      final results = signal.values[1].asStringVariantDict();
      final uris = results['uris']?.asStringArray();
      if (uris == null || uris.isEmpty) return null;
      final uri = uris.first;
      return uri.startsWith('file://') ? _uriToPath(uri) : null;
    } finally {
      await subscription.close();
      await bus.close();
    }
  }

  String? _uriToPath(String uri) {
    final parsed = Uri.parse(uri);
    final path = parsed.path;
    if (Platform.isWindows && path.isNotEmpty) {
      return path.startsWith('/') && path.length >= 3 && path[2] == ':'
          ? path.substring(1)
          : path;
    }
    return path;
  }
}

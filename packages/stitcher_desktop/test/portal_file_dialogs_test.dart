import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_desktop/portal_file_dialogs.dart';

class _FakeTransport implements PortalDialogTransport {
  _FakeTransport({
    this.connectFails = false,
    this.pingFails = false,
    this.responseCode = 0,
    this.responseUris = const ['file:///tmp/picked.png'],
    this.emitBeforeReply = false,
    this.invalidRequestHandle = false,
    this.malformedResponse = false,
  });

  bool connectFails;
  bool pingFails;
  int responseCode;
  List<String> responseUris;
  bool emitBeforeReply;
  bool invalidRequestHandle;
  bool malformedResponse;
  int connectCount = 0;
  final List<DBusMethodCall> calls = [];
  final StreamController<DBusSignal> _signals =
      StreamController<DBusSignal>.broadcast();
  bool closed = false;

  static final _requestPath = DBusObjectPath(
    '/org/freedesktop/portal/desktop/request/test',
  );

  @override
  Future<void> connect() async {
    connectCount += 1;
    if (connectFails) throw StateError('dbus connect failed');
  }

  @override
  Future<DBusMethodSuccessResponse> callMethod({
    required String destination,
    required DBusObjectPath path,
    required String interface,
    required String name,
    List<DBusValue> values = const [],
    DBusSignature? replySignature,
  }) async {
    calls.add(DBusMethodCall(destination, path, interface, name, values));
    if (name == 'Ping') {
      if (pingFails) throw Exception('portal unavailable');
      return DBusMethodSuccessResponse(const []);
    }
    if (name == 'OpenFile' || name == 'SaveFile') {
      if (invalidRequestHandle) {
        return DBusMethodSuccessResponse([const DBusString('not-an-object')]);
      }
      if (emitBeforeReply) {
        emitResponse();
      }
      return DBusMethodSuccessResponse([_requestPath]);
    }
    return DBusMethodSuccessResponse(const []);
  }

  @override
  Stream<DBusSignal> responseSignals(DBusObjectPath pathNamespace) =>
      _signals.stream;

  void emitResponse() {
    if (malformedResponse) {
      _signals.add(
        DBusSignal(
          sender: 'org.freedesktop.portal.Desktop',
          path: _requestPath,
          interface: 'org.freedesktop.portal.Request',
          name: 'Response',
          values: [const DBusString('bad-payload')],
        ),
      );
      return;
    }
    _signals.add(
      DBusSignal(
        sender: 'org.freedesktop.portal.Desktop',
        path: _requestPath,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        values: [
          DBusUint32(responseCode),
          DBusDict.stringVariant({
            'uris': DBusArray(DBusSignature('s'), [
              for (final uri in responseUris) DBusString(uri),
            ]),
          }),
        ],
      ),
    );
  }

  void emitSignalError(Object error) {
    _signals.addError(error);
  }

  Future<void> closeSignalStream() => _signals.close();

  @override
  Future<void> close() async {
    closed = true;
    if (!_signals.isClosed) {
      await _signals.close();
    }
  }
}

bool? _optionBool(DBusDict dict, String key) {
  for (final entry in dict.children.entries) {
    if (entry.key.asString() == key) return entry.value.asVariant().asBoolean();
  }
  return null;
}

String? _optionString(DBusDict dict, String key) {
  for (final entry in dict.children.entries) {
    if (entry.key.asString() == key) return entry.value.asVariant().asString();
  }
  return null;
}

DBusValue? _optionValue(DBusDict dict, String key) {
  for (final entry in dict.children.entries) {
    if (entry.key.asString() == key) return entry.value.asVariant();
  }
  return null;
}

class DBusMethodCall {
  final String destination;
  final DBusObjectPath path;
  final String interface;
  final String name;
  final List<DBusValue> values;

  DBusMethodCall(
    this.destination,
    this.path,
    this.interface,
    this.name,
    this.values,
  );
}

PortalFileDialogService _service(
  _FakeTransport transport, {
  Duration timeout = const Duration(seconds: 30),
  Duration? userInteractionTimeout,
}) => PortalFileDialogService(
  transportFactory: () async => transport,
  timeout: timeout,
  userInteractionTimeout: userInteractionTimeout,
);

void main() {
  test(
    'availability detects missing, connect-failing, and present portal',
    () async {
      final missing = _FakeTransport(pingFails: true);
      expect(await _service(missing).isAvailable, isFalse);
      expect(missing.closed, isTrue);

      final connectFailed = _FakeTransport(connectFails: true);
      expect(await _service(connectFailed).isAvailable, isFalse);
      expect(connectFailed.closed, isTrue);

      final present = _FakeTransport();
      expect(await _service(present).isAvailable, isTrue);
      expect(present.connectCount, 1);
      expect(present.closed, isTrue);
    },
  );

  test(
    'open maps percent-encoded UTF-8 file URIs and skips non-file URIs',
    () async {
      final transport = _FakeTransport(
        responseUris: const [
          'file:///tmp/my%20shot%20%231.png',
          'file:///tmp/caf%C3%A9.png',
          'https://example.test/ignored.png',
          'content://ignored/uri',
        ],
      );
      final service = _service(transport);

      final request = service.open(title: 'Pick', multiple: true);
      await Future<void>.delayed(Duration.zero);
      transport.emitResponse();

      expect(await request, ['/tmp/my shot #1.png', '/tmp/café.png']);
      // Peer.Ping must flush AddMatch before OpenFile is invoked.
      final callNames = transport.calls.map((c) => c.name).toList();
      expect(
        callNames.indexOf('Ping'),
        lessThan(callNames.indexOf('OpenFile')),
      );
      final openCall = transport.calls.firstWhere(
        (call) => call.name == 'OpenFile',
      );
      final options = openCall.values[2] as DBusDict;
      expect(_optionBool(options, 'multiple'), isTrue);
      expect(_optionBool(options, 'modal'), isTrue);
      expect(transport.closed, isTrue);
    },
  );

  test('open serializes (sa(us)) filters on D-Bus', () async {
    final transport = _FakeTransport(
      responseUris: const ['file:///tmp/photo.png'],
    );
    final service = _service(transport);

    final request = service.open(
      title: 'Images',
      filters: const [
        ('Images', [(0, '*.png'), (1, 'image/*')]),
      ],
    );
    await Future<void>.delayed(Duration.zero);
    transport.emitResponse();
    expect(await request, ['/tmp/photo.png']);

    final openCall = transport.calls.firstWhere(
      (call) => call.name == 'OpenFile',
    );
    final options = openCall.values[2] as DBusDict;
    final filters = _optionValue(options, 'filters')! as DBusArray;
    expect(filters.signature, DBusSignature('a(sa(us))'));
    expect(filters.children, hasLength(1));
    final firstFilter = filters.children.single as DBusStruct;
    expect(firstFilter.children[0], const DBusString('Images'));
    final patterns = firstFilter.children[1] as DBusArray;
    expect(patterns.children, hasLength(2));
    final firstPattern = patterns.children[0] as DBusStruct;
    expect(firstPattern.children[0], const DBusUint32(0));
    expect(firstPattern.children[1], const DBusString('*.png'));
    final secondPattern = patterns.children[1] as DBusStruct;
    expect(secondPattern.children[0], const DBusUint32(1));
    expect(secondPattern.children[1], const DBusString('image/*'));
  });

  test(
    'open distinguishes user cancel (code 1) from portal error (code 2)',
    () async {
      final cancelTransport = _FakeTransport(responseCode: 1);
      final cancelRequest = _service(cancelTransport).open(title: 'Pick');
      await Future<void>.delayed(Duration.zero);
      cancelTransport.emitResponse();
      expect(await cancelRequest, isNull);

      final errorTransport = _FakeTransport(responseCode: 2);
      final errorRequest = _service(errorTransport).open(title: 'Pick');
      await Future<void>.delayed(Duration.zero);
      errorTransport.emitResponse();
      await expectLater(errorRequest, throwsA(isA<StateError>()));
    },
  );

  test(
    'open buffers early Response signals emitted before reply returns',
    () async {
      final transport = _FakeTransport(
        emitBeforeReply: true,
        responseUris: const ['file:///tmp/early.png'],
      );
      expect(await _service(transport).open(title: 'Pick'), ['/tmp/early.png']);
    },
  );

  test(
    'open fails cleanly on invalid handle, malformed payload, stream close, and stream error',
    () async {
      final badHandle = _FakeTransport(invalidRequestHandle: true);
      await expectLater(
        _service(badHandle).open(title: 'Pick'),
        throwsA(isA<StateError>()),
      );

      final badPayload = _FakeTransport(
        emitBeforeReply: true,
        malformedResponse: true,
      );
      await expectLater(
        _service(badPayload).open(title: 'Pick'),
        throwsA(isA<StateError>()),
      );

      final closedStream = _FakeTransport();
      final closedFuture = _service(closedStream).open(title: 'Pick');
      await Future<void>.delayed(Duration.zero);
      await closedStream.closeSignalStream();
      await expectLater(closedFuture, throwsA(isA<StateError>()));

      final errorStream = _FakeTransport();
      final errorFuture = _service(errorStream).open(title: 'Pick');
      await Future<void>.delayed(Duration.zero);
      errorStream.emitSignalError(StateError('dbus disconnect'));
      await expectLater(errorFuture, throwsA(isA<StateError>()));
    },
  );

  test(
    'interactive dialog has no default user timeout but honors explicit userInteractionTimeout',
    () async {
      final slowTransport = _FakeTransport(
        responseUris: const ['file:///tmp/slow-pick.png'],
      );
      final slowService = _service(
        slowTransport,
        timeout: const Duration(milliseconds: 30),
      );
      final slowFuture = slowService.open(title: 'Slow pick');
      // Wait longer than the D-Bus method timeout before the user confirms.
      await Future<void>.delayed(const Duration(milliseconds: 70));
      slowTransport.emitResponse();
      expect(await slowFuture, ['/tmp/slow-pick.png']);

      final boundedTransport = _FakeTransport();
      final boundedService = _service(
        boundedTransport,
        timeout: const Duration(seconds: 5),
        userInteractionTimeout: const Duration(milliseconds: 30),
      );
      await expectLater(
        boundedService.open(title: 'Bounded pick'),
        throwsA(isA<TimeoutException>()),
      );
      expect(boundedTransport.closed, isTrue);
    },
  );

  test('directory mode sets the directory option', () async {
    final transport = _FakeTransport(
      responseUris: const ['file:///home/user/Shots'],
    );
    final service = _service(transport);

    final request = service.open(title: 'Folder', directory: true);
    await Future<void>.delayed(Duration.zero);
    transport.emitResponse();

    expect(await request, ['/home/user/Shots']);
    final openCall = transport.calls.firstWhere(
      (call) => call.name == 'OpenFile',
    );
    final options = openCall.values[2] as DBusDict;
    expect(_optionBool(options, 'directory'), isTrue);
  });

  test(
    'save returns decoded path, null on cancel, and throws on portal error',
    () async {
      final transport = _FakeTransport(
        responseUris: const ['file:///home/user/my%20out.png'],
      );
      final service = _service(transport);

      final request = service.save(title: 'Save', suggestedName: 'stitch.png');
      await Future<void>.delayed(Duration.zero);
      transport.emitResponse();

      expect(await request, '/home/user/my out.png');
      final saveCall = transport.calls.firstWhere(
        (call) => call.name == 'SaveFile',
      );
      final options = saveCall.values[2] as DBusDict;
      expect(_optionString(options, 'current_name'), 'stitch.png');

      final cancelTransport = _FakeTransport(responseCode: 1);
      final cancelSave = _service(
        cancelTransport,
      ).save(title: 'Save', suggestedName: 'stitch.png');
      await Future<void>.delayed(Duration.zero);
      cancelTransport.emitResponse();
      expect(await cancelSave, isNull);

      final errorTransport = _FakeTransport(responseCode: 2);
      final errorSave = _service(
        errorTransport,
      ).save(title: 'Save', suggestedName: 'stitch.png');
      await Future<void>.delayed(Duration.zero);
      errorTransport.emitResponse();
      await expectLater(errorSave, throwsA(isA<StateError>()));
    },
  );
}

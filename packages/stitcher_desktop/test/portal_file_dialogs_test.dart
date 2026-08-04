import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_desktop/portal_file_dialogs.dart';

class _FakeTransport implements PortalDialogTransport {
  _FakeTransport({
    this.pingFails = false,
    this.responseCode = 0,
    this.responseUris = const ['file:///tmp/picked.png'],
  });

  bool pingFails;
  int responseCode;
  List<String> responseUris;
  final List<DBusMethodCall> calls = [];
  final StreamController<DBusSignal> _signals =
      StreamController<DBusSignal>.broadcast();
  bool closed = false;

  @override
  Future<DBusMethodSuccessResponse> callMethod({
    required String destination,
    required DBusObjectPath path,
    required String interface,
    required String name,
    List<DBusValue> values = const [],
    DBusSignature? replySignature,
  }) async {
    calls.add(
      DBusMethodCall(destination, path, interface, name, values),
    );
    if (name == 'Ping') {
      if (pingFails) throw Exception('portal unavailable');
      return DBusMethodSuccessResponse(const []);
    }
    if (name == 'OpenFile' || name == 'SaveFile') {
      return DBusMethodSuccessResponse(
        [DBusObjectPath('/org/freedesktop/portal/desktop/request/test')],
      );
    }
    return DBusMethodSuccessResponse(const []);
  }

  @override
  Stream<DBusSignal> responseSignals(DBusObjectPath pathNamespace) =>
      _signals.stream;

  void emitResponse() {
    _signals.add(
      DBusSignal(
        sender: 'org.freedesktop.portal.Desktop',
        path: DBusObjectPath('/org/freedesktop/portal/desktop/request/test'),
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

  @override
  Future<void> close() async {
    closed = true;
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

class DBusMethodCall {
  final String destination;
  final DBusObjectPath path;
  final String interface;
  final String name;
  final List<DBusValue> values;

  DBusMethodCall(this.destination, this.path, this.interface, this.name, this.values);
}

PortalFileDialogService _service(_FakeTransport transport) =>
    PortalFileDialogService(transportFactory: () async => transport);

void main() {
  test('availability detects a missing portal', () async {
    final transport = _FakeTransport(pingFails: true);
    final service = _service(transport);

    expect(await service.isAvailable, isFalse);
  });

  test('availability detects a present portal', () async {
    final transport = _FakeTransport();
    final service = _service(transport);

    expect(await service.isAvailable, isTrue);
  });

  test('open maps the portal response to local paths', () async {
    final transport = _FakeTransport(responseUris: const [
      'file:///tmp/shot-1.png',
      'file:///tmp/shot-2.png',
    ]);
    final service = _service(transport);

    final request = service.open(title: 'Pick', multiple: true);
    await Future<void>.delayed(Duration.zero);
    transport.emitResponse();

    expect(await request, ['/tmp/shot-1.png', '/tmp/shot-2.png']);
    final openCall = transport.calls.firstWhere((call) => call.name == 'OpenFile');
    final options = openCall.values[2] as DBusDict;
    expect(_optionBool(options, 'multiple'), isTrue);
  });

  test('open returns null when the user cancels', () async {
    final transport = _FakeTransport(responseCode: 1);
    final service = _service(transport);

    final request = service.open(title: 'Pick');
    await Future<void>.delayed(Duration.zero);
    transport.emitResponse();

    expect(await request, isNull);
  });

  test('directory mode sets the directory option', () async {
    final transport = _FakeTransport(responseUris: const ['file:///home/user/Shots']);
    final service = _service(transport);

    final request = service.open(title: 'Folder', directory: true);
    await Future<void>.delayed(Duration.zero);
    transport.emitResponse();

    expect(await request, ['/home/user/Shots']);
    final openCall = transport.calls.firstWhere((call) => call.name == 'OpenFile');
    final options = openCall.values[2] as DBusDict;
    expect(_optionBool(options, 'directory'), isTrue);
  });

  test('save returns the chosen path', () async {
    final transport = _FakeTransport(responseUris: const ['file:///home/user/out.png']);
    final service = _service(transport);

    final request = service.save(title: 'Save', suggestedName: 'stitch.png');
    await Future<void>.delayed(Duration.zero);
    transport.emitResponse();

    expect(await request, '/home/user/out.png');
    final saveCall = transport.calls.firstWhere((call) => call.name == 'SaveFile');
    final options = saveCall.values[2] as DBusDict;
    expect(_optionString(options, 'current_name'), 'stitch.png');
  });
}

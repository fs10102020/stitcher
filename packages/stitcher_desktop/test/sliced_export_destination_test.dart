import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/portal_file_dialogs.dart';
import 'package:stitcher_desktop/stitcher_desktop.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test('selects an absent child and returns slices in numeric order', () async {
    final root = await Directory.systemTemp.createTemp('stitch-slices-');
    addTearDown(() => root.delete(recursive: true));
    final service = DesktopSlicedExportDestinationService(
      pickDirectory: () async => root.path,
    );

    final destination = await service.selectSlicedExportDirectory(
      suggestedName: 'Conversation',
    );

    expect(destination, p.join(root.path, 'Conversation slices'));
    expect(
      await FileSystemEntity.type(destination!),
      FileSystemEntityType.notFound,
    );
    await Directory(destination).create();
    await _png(File(p.join(destination, 'slice_0001.png')));
    await _png(File(p.join(destination, 'slice_0000.png')));

    final receipt = await service.finalizeSlicedEngineOutput(destination);
    expect(receipt.collectionReference, destination);
    expect(receipt.sliceReferences.map(p.basename), [
      'slice_0000.png',
      'slice_0001.png',
    ]);
  });

  test('rejects a sliced export with a missing index', () async {
    final root = await Directory.systemTemp.createTemp('stitch-slice-gap-');
    addTearDown(() => root.delete(recursive: true));
    await _png(File(p.join(root.path, 'slice_0001.png')));
    final service = DesktopSlicedExportDestinationService(
      pickDirectory: () async => null,
    );

    await expectLater(
      service.finalizeSlicedEngineOutput(root.path),
      throwsA(isA<PlatformServiceException>()),
    );
  });

  test(
    'portal cancel in sliced and single export returns null without falling back to classic picker',
    () async {
      final portal = PortalFileDialogService(
        transportFactory: () async => _CancellingPortalTransport(),
      );

      final sliced = DesktopSlicedExportDestinationService(
        portalDialogs: portal,
      );
      expect(
        await sliced.selectSlicedExportDirectory(suggestedName: 'Cancelled'),
        isNull,
      );

      final single = DesktopExportDestinationService(portalDialogs: portal);
      expect(
        await single.selectExportPath(
          suggestedName: 'Cancelled',
          extension: 'png',
        ),
        isNull,
      );
    },
    skip: !Platform.isLinux ? 'portal file dialogs are Linux-only' : null,
  );

  test(
    'DesktopOpenLocationService handles Windows exit 1, Linux file vs directory reveal, and ProcessException',
    () async {
      final root = await Directory.systemTemp.createTemp('stitch-reveal-');
      addTearDown(() => root.delete(recursive: true));
      final subDir = Directory(p.join(root.path, 'slices'))..createSync();
      final exportedFile = File(p.join(root.path, 'result.png'))
        ..writeAsBytesSync(const [1, 2, 3]);

      final winCalls = <(String, List<String>)>[];
      final winService = DesktopOpenLocationService(
        StitchPlatform.windows,
        processRunner: (executable, args) async {
          winCalls.add((executable, args));
          // explorer.exe routinely returns exit code 1 on success.
          return ProcessResult(1, 1, '', '');
        },
      );
      await winService.openContainingFolder(exportedFile.path);
      await winService.openContainingFolder(subDir.path);
      expect(
        [
          for (final call in winCalls) [call.$1, call.$2],
        ],
        [
          [
            'explorer.exe',
            ['/select,${p.normalize(exportedFile.absolute.path)}'],
          ],
          [
            'explorer.exe',
            [p.normalize(subDir.absolute.path)],
          ],
        ],
      );

      final winFailing = DesktopOpenLocationService(
        StitchPlatform.windows,
        processRunner: (_, __) async => ProcessResult(1, 2, '', 'failed'),
      );
      await expectLater(
        winFailing.openContainingFolder(exportedFile.path),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'open_location_failed',
          ),
        ),
      );

      final linuxCalls = <(String, List<String>)>[];
      final linuxService = DesktopOpenLocationService(
        StitchPlatform.linux,
        processRunner: (executable, args) async {
          linuxCalls.add((executable, args));
          return ProcessResult(1, 0, '', '');
        },
      );
      await linuxService.openContainingFolder(exportedFile.path);
      await linuxService.openContainingFolder(subDir.path);
      expect(
        [
          for (final call in linuxCalls) [call.$1, call.$2],
        ],
        [
          [
            'xdg-open',
            [p.normalize(root.absolute.path)],
          ],
          [
            'xdg-open',
            [p.normalize(subDir.absolute.path)],
          ],
        ],
      );

      final missingBinary = DesktopOpenLocationService(
        StitchPlatform.linux,
        processRunner: (_, __) async =>
            throw const ProcessException('xdg-open', [], 'not found'),
      );
      await expectLater(
        missingBinary.openContainingFolder(exportedFile.path),
        throwsA(
          isA<PlatformServiceException>().having(
            (e) => e.code,
            'code',
            'open_location_failed',
          ),
        ),
      );
    },
  );
}

class _CancellingPortalTransport implements PortalDialogTransport {
  final StreamController<DBusSignal> _signals =
      StreamController<DBusSignal>.broadcast();

  static final _requestPath = DBusObjectPath(
    '/org/freedesktop/portal/desktop/request/cancel',
  );

  @override
  Future<void> connect() async {}

  @override
  Stream<DBusSignal> responseSignals(DBusObjectPath pathNamespace) =>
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
    if (name == 'Ping') {
      return DBusMethodSuccessResponse(const []);
    }
    _signals.add(
      DBusSignal(
        sender: 'org.freedesktop.portal.Desktop',
        path: _requestPath,
        interface: 'org.freedesktop.portal.Request',
        name: 'Response',
        values: [
          const DBusUint32(1), // User cancelled.
          DBusDict.stringVariant(const {}),
        ],
      ),
    );
    return DBusMethodSuccessResponse([_requestPath]);
  }

  @override
  Future<void> close() => _signals.close();
}

Future<void> _png(File file) =>
    file.writeAsBytes(const [137, 80, 78, 71, 13, 10, 26, 10], flush: true);

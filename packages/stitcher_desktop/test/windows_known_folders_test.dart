import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_desktop/media_discovery.dart';
import 'package:stitcher_desktop/windows_known_folders.dart';

class _RecordingRegistry implements WindowsKnownFolderResolver {
  final Map<String, String> results;
  final List<String> requested = [];

  _RecordingRegistry(this.results);

  @override
  Future<String?> resolve(String registryValueName) async {
    requested.add(registryValueName);
    return results[registryValueName];
  }
}

void main() {
  test(
    'shell resolver falls back to the registry when the API is unavailable',
    () async {
      // Off-Windows the FFI returns null, so the registry must be consulted.
      final registry = _RecordingRegistry({
        '{B7BEDE81-DF94-4682-A7D8-57A52620B86F}': r'%USERPROFILE%\Pictures',
      });
      final resolver = WindowsShellKnownFolderResolver(
        registryFallback: registry,
      );

      final result = await resolver.resolve(
        '{B7BEDE81-DF94-4682-A7D8-57A52620B86F}',
      );

      expect(registry.requested, ['{B7BEDE81-DF94-4682-A7D8-57A52620B86F}']);
      // The injected registry returns the raw value without expansion.
      expect(result, r'%USERPROFILE%\Pictures');
    },
  );

  test('screenshot adapter prefers the shell resolver', () async {
    final shellCalls = <String>[];
    final resolver = _ShellRecordingResolver(shellCalls);
    final adapter = WindowsScreenshotPathAdapter(
      homeDirectory: r'C:\Users\test',
      environment: const {},
      knownFolders: resolver,
    );

    final directories = await adapter.screenshotDirectories();

    // The shell resolver recorded its folder ids; the adapter still falls
    // back to conventional paths when nothing resolves.
    expect(shellCalls, contains('{B7BEDE81-DF94-4682-A7D8-57A52620B86F}'));
    expect(
      directories.any(
        (directory) => directory.endsWith('Pictures/Screenshots'),
      ),
      isTrue,
    );
  });

  test('folder id parsing matches the canonical GUID layout', () {
    // The known-folder GUID {B7BEDE81-DF94-4682-A7D8-57A52620B86F} has
    // data1=0xB7BEDE81 (LE 81 DE BE B7), data2=0xDF94 (LE 94 DF),
    // data3=0x4682 (LE 82 46), data4 raw A7 D8 57 A5 26 20 B8 6F.
    expect(parseFolderIdForTest('{B7BEDE81-DF94-4682-A7D8-57A52620B86F}'), [
      0x81, 0xDE, 0xBE, 0xB7, 0x94, 0xDF, 0x82, 0x46, //
      0xA7, 0xD8, 0x57, 0xA5, 0x26, 0x20, 0xB8, 0x6F,
    ]);
  });

  test('folder id parsing rejects malformed identifiers', () {
    expect(parseFolderIdForTest('not-a-guid'), isNull);
    expect(
      parseFolderIdForTest('{B7BEDE81-DF94-4682-A7D8-57A52620B86}'),
      isNull,
    );
    expect(
      parseFolderIdForTest('{ZZZZDE81-DF94-4682-A7D8-57A52620B86F}'),
      isNull,
    );
  });
}

class _ShellRecordingResolver implements WindowsKnownFolderResolver {
  _ShellRecordingResolver(this.calls);

  final List<String> calls;

  @override
  Future<String?> resolve(String folderId) async {
    calls.add(folderId);
    return null;
  }
}

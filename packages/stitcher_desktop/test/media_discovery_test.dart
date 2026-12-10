import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:stitcher_desktop/media_discovery.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  late Directory temporary;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('stitcher-desktop-');
  });

  tearDown(() => temporary.delete(recursive: true));

  test('Linux adapter reads XDG user-dirs and injected environment', () async {
    final home = Directory(p.join(temporary.path, 'home'))..createSync();
    final config = Directory(p.join(temporary.path, 'config'))..createSync();
    File(p.join(config.path, 'user-dirs.dirs')).writeAsStringSync(r'''
XDG_PICTURES_DIR="$HOME/Media"
''');

    final adapter = LinuxScreenshotPathAdapter(
      homeDirectory: home.path,
      configDirectory: config.path,
      environment: {
        'HOME': home.path,
        'XDG_CONFIG_HOME': config.path,
        'XDG_SCREENSHOTS_DIR': p.join(home.path, 'Captured'),
      },
    );

    expect(await adapter.screenshotDirectories(), [
      p.join(home.path, 'Captured'),
      p.join(home.path, 'Media', 'Screenshots'),
      p.join(home.path, 'Pictures', 'Screenshots'),
      p.join(home.path, 'Screenshots'),
    ]);
  });

  test(
    'Linux adapter derives HOME and XDG_CONFIG_HOME from injected environment without overrides',
    () async {
      final home = Directory(p.join(temporary.path, 'env-home'))..createSync();
      final config = Directory(p.join(temporary.path, 'env-config'))
        ..createSync();
      File(p.join(config.path, 'user-dirs.dirs')).writeAsStringSync(r'''
XDG_PICTURES_DIR="$HOME/CustomPics"
''');

      final adapter = LinuxScreenshotPathAdapter(
        environment: {'HOME': home.path, 'XDG_CONFIG_HOME': config.path},
      );

      expect(await adapter.screenshotDirectories(), [
        p.join(home.path, 'CustomPics', 'Screenshots'),
        p.join(home.path, 'Pictures', 'Screenshots'),
        p.join(home.path, 'Screenshots'),
      ]);
    },
  );

  test('Windows adapter uses injected USERPROFILE', () async {
    final profile = p.join(temporary.path, 'profile');
    final adapter = WindowsScreenshotPathAdapter(
      environment: {'USERPROFILE': profile},
    );

    expect(await adapter.screenshotDirectories(), [
      p.join(profile, 'Pictures', 'Screenshots'),
    ]);
  });

  test(
    'Windows adapter derives home from injected environment without homeDirectory override',
    () async {
      final profile = p.join(temporary.path, 'env-profile');
      final oneDrive = p.join(temporary.path, 'env-onedrive');
      final adapter = WindowsScreenshotPathAdapter(
        environment: {'USERPROFILE': profile, 'OneDrive': oneDrive},
        knownFolders: const _FixedWindowsKnownFolders({}),
      );

      expect(await adapter.screenshotDirectories(), [
        p.join(oneDrive, 'Pictures', 'Screenshots'),
        p.join(profile, 'Pictures', 'Screenshots'),
      ]);
    },
  );

  test(
    'Windows adapter prefers redirected Known Folders and OneDrive',
    () async {
      final profile = p.join(temporary.path, 'profile');
      final redirectedPictures = p.join(temporary.path, 'redirected-pictures');
      final redirectedScreenshots = p.join(temporary.path, 'captures');
      final oneDrive = p.join(temporary.path, 'OneDrive');
      final adapter = WindowsScreenshotPathAdapter(
        environment: {'USERPROFILE': profile, 'OneDrive': oneDrive},
        knownFolders: _FixedWindowsKnownFolders({
          WindowsScreenshotPathAdapter.screenshotsFolderId:
              redirectedScreenshots,
          WindowsScreenshotPathAdapter.picturesFolderId: redirectedPictures,
        }),
      );

      expect(await adapter.screenshotDirectories(), [
        redirectedScreenshots,
        p.join(redirectedPictures, 'Screenshots'),
        p.join(oneDrive, 'Pictures', 'Screenshots'),
        p.join(profile, 'Pictures', 'Screenshots'),
      ]);
    },
  );

  test(
    'discovery returns newest supported files with deterministic metadata',
    () async {
      final screenshotDirectory = Directory(
        p.join(temporary.path, 'Pictures', 'Screenshots'),
      )..createSync(recursive: true);
      final older = File(p.join(screenshotDirectory.path, 'older.PNG'))
        ..writeAsBytesSync([1, 2, 3]);
      final newer = File(p.join(screenshotDirectory.path, 'newer.jpg'))
        ..writeAsBytesSync([4, 5]);
      File(
        p.join(screenshotDirectory.path, 'notes.txt'),
      ).writeAsStringSync('x');
      final oldTime = DateTime.utc(2026, 1, 1);
      final newTime = DateTime.utc(2026, 1, 2);
      older.setLastModifiedSync(oldTime);
      newer.setLastModifiedSync(newTime);

      final adapter = _FixedAdapter(
        platform: StitchPlatform.linux,
        directories: [screenshotDirectory.path],
      );
      final service = DesktopMediaDiscoveryService(adapter);

      final result = await service.discoverRecentScreenshots(limit: 1);

      expect(result.skipped, isEmpty);
      expect(result.assets, hasLength(1));
      expect(result.assets.single.displayName, 'newer.jpg');
      expect(result.assets.single.localPath, newer.absolute.path);
      expect(result.assets.single.originalReference, newer.absolute.path);
      expect(result.assets.single.capturedAtUtc, newTime);
      expect(result.assets.single.byteLength, 2);
      expect(result.assets.single.mimeType, 'image/jpeg');
      expect(result.assets.single.sourcePlatform, StitchPlatform.linux);
      expect(result.assets.single.isTemporary, isFalse);
    },
  );

  test('discovery deduplicates directories and handles zero limit', () async {
    final directory = Directory(p.join(temporary.path, 'Screenshots'))
      ..createSync();
    File(p.join(directory.path, 'capture.png')).writeAsBytesSync([1]);
    final adapter = _FixedAdapter(
      platform: StitchPlatform.windows,
      directories: [directory.path, directory.path],
    );
    final service = DesktopMediaDiscoveryService(adapter);

    expect((await service.discoverRecentScreenshots(limit: 0)).assets, isEmpty);
    expect((await service.discoverRecentScreenshots()).assets, hasLength(1));
  });

  test('discovery includes configured custom screenshot folders', () async {
    final standard = Directory(p.join(temporary.path, 'standard'))
      ..createSync();
    final custom = Directory(p.join(temporary.path, 'custom'))..createSync();
    File(p.join(standard.path, 'standard.png')).writeAsBytesSync([1]);
    File(p.join(custom.path, 'custom.jpeg')).writeAsBytesSync([2]);

    final service = DesktopMediaDiscoveryService(
      _FixedAdapter(
        platform: StitchPlatform.linux,
        directories: [standard.path],
      ),
    );
    final assets = await service.discoverRecentScreenshots(
      additionalFolders: [custom.path, custom.path],
    );

    expect(
      assets.assets.map((asset) => asset.displayName),
      containsAll(const ['standard.png', 'custom.jpeg']),
    );
    expect(assets.assets, hasLength(2));
  });
}

class _FixedAdapter implements DesktopScreenshotPathAdapter {
  @override
  final StitchPlatform platform;
  final List<String> directories;

  const _FixedAdapter({required this.platform, required this.directories});

  @override
  Future<List<String>> screenshotDirectories() async => directories;
}

class _FixedWindowsKnownFolders implements WindowsKnownFolderResolver {
  final Map<String, String> paths;

  const _FixedWindowsKnownFolders(this.paths);

  @override
  Future<String?> resolve(String registryValueName) async =>
      paths[registryValueName];
}

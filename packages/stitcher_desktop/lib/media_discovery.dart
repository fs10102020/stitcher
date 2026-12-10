import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:stitcher_platform_api/platform_storage_helpers.dart'
    as storage_helpers;
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

/// Resolves the directories a desktop host uses for screenshots.
///
/// Keeping path discovery behind this interface makes the media service
/// independent of host-specific environment variables and gives tests a
/// deterministic way to supply HOME, USERPROFILE, and XDG paths.
abstract interface class DesktopScreenshotPathAdapter {
  StitchPlatform get platform;

  Future<List<String>> screenshotDirectories();
}

/// Linux screenshot locations following the XDG user-dirs convention.
class LinuxScreenshotPathAdapter implements DesktopScreenshotPathAdapter {
  final String homeDirectory;
  final String configDirectory;
  final Map<String, String> environment;

  factory LinuxScreenshotPathAdapter({
    String? homeDirectory,
    String? configDirectory,
    Map<String, String>? environment,
  }) {
    final env = Map<String, String>.unmodifiable(
      environment ?? Platform.environment,
    );
    final resolvedHome = _absoluteOrFallback(
      homeDirectory ?? env['HOME'],
      Directory.current.path,
    );
    final resolvedConfig = _absoluteOrFallback(
      configDirectory ??
          env['XDG_CONFIG_HOME'] ??
          p.join(resolvedHome, '.config'),
      p.join(resolvedHome, '.config'),
    );
    return LinuxScreenshotPathAdapter._(
      environment: env,
      homeDirectory: resolvedHome,
      configDirectory: resolvedConfig,
    );
  }

  const LinuxScreenshotPathAdapter._({
    required this.environment,
    required this.homeDirectory,
    required this.configDirectory,
  });

  @override
  StitchPlatform get platform => StitchPlatform.linux;

  @override
  Future<List<String>> screenshotDirectories() async {
    final candidates = <String>[
      if (environment['XDG_SCREENSHOTS_DIR'] case final screenshots?)
        _expandHome(screenshots),
    ];

    final userDirs = await _readUserDirectories();
    if (userDirs['XDG_SCREENSHOTS_DIR'] case final screenshots?) {
      candidates.add(screenshots);
    }
    if (userDirs['XDG_PICTURES_DIR'] case final pictures?) {
      candidates.add(p.join(pictures, 'Screenshots'));
    }
    if (environment['XDG_PICTURES_DIR'] case final pictures?) {
      candidates.add(p.join(_expandHome(pictures), 'Screenshots'));
    }

    // These defaults cover common desktop environments even when
    // user-dirs.dirs has not been created yet.
    candidates.addAll([
      p.join(homeDirectory, 'Pictures', 'Screenshots'),
      p.join(homeDirectory, 'Screenshots'),
    ]);
    return _uniquePaths(candidates);
  }

  Future<Map<String, String>> _readUserDirectories() async {
    final file = File(p.join(configDirectory, 'user-dirs.dirs'));
    if (!await file.exists()) return const {};

    try {
      final result = <String, String>{};
      for (final line in await file.readAsLines()) {
        final match = RegExp(
          r'^\s*(XDG_(?:PICTURES|SCREENSHOTS)_DIR)\s*=\s*(.+?)\s*$',
        ).firstMatch(line);
        if (match == null) continue;
        var value = match.group(2)!;
        if (value.length >= 2 &&
            ((value.startsWith('"') && value.endsWith('"')) ||
                (value.startsWith("'") && value.endsWith("'")))) {
          value = value.substring(1, value.length - 1);
        }
        if (value == r'$HOME' || value == r'${HOME}') {
          value = homeDirectory;
        } else {
          value = _expandHome(value);
        }
        result[match.group(1)!] = value;
      }
      return result;
    } on FileSystemException {
      return const {};
    }
  }

  String _expandHome(String value) {
    if (value == r'$HOME' || value == r'${HOME}') return homeDirectory;
    if (value.startsWith(r'$HOME/')) {
      return p.join(homeDirectory, value.substring(r'$HOME/'.length));
    }
    if (value.startsWith(r'${HOME}/')) {
      return p.join(homeDirectory, value.substring(r'${HOME}/'.length));
    }
    return value;
  }
}

abstract interface class WindowsKnownFolderResolver {
  Future<String?> resolve(String registryValueName);
}

/// Resolves redirected Windows Known Folders from the current-user shell
/// registry. The adapter retains conventional paths only as a final fallback.
class WindowsRegistryKnownFolderResolver implements WindowsKnownFolderResolver {
  final Map<String, String> environment;

  WindowsRegistryKnownFolderResolver({Map<String, String>? environment})
    : environment = Map.unmodifiable(environment ?? Platform.environment);

  @override
  Future<String?> resolve(String registryValueName) async {
    if (!Platform.isWindows) return null;
    try {
      final result = await Process.run('reg.exe', [
        'query',
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders',
        '/v',
        registryValueName,
      ]);
      if (result.exitCode != 0) return null;
      final lines = (result.stdout as String).split(RegExp(r'[\r\n]+'));
      for (final line in lines) {
        final match = RegExp(
          r'^\s*.+?\s+REG_(?:EXPAND_)?SZ\s+(.+?)\s*$',
        ).firstMatch(line);
        if (match == null) continue;
        return _expandWindowsEnvironment(match.group(1)!, environment);
      }
    } on ProcessException {
      return null;
    }
    return null;
  }
}

/// Windows screenshot locations resolved through FOLDERID_Screenshots and
/// FOLDERID_Pictures, including OneDrive redirection when present.
class WindowsScreenshotPathAdapter implements DesktopScreenshotPathAdapter {
  static const screenshotsFolderId = '{B7BEDE81-DF94-4682-A7D8-57A52620B86F}';
  static const picturesFolderId = '{33E28130-4E1E-4676-835A-98395C3BC3BB}';

  final String homeDirectory;
  final Map<String, String> environment;
  final WindowsKnownFolderResolver knownFolders;

  factory WindowsScreenshotPathAdapter({
    String? homeDirectory,
    Map<String, String>? environment,
    WindowsKnownFolderResolver? knownFolders,
  }) {
    final env = Map<String, String>.unmodifiable(
      environment ?? Platform.environment,
    );
    final resolvedHome = _absoluteOrFallback(
      homeDirectory ?? env['USERPROFILE'] ?? env['HOME'],
      Directory.current.path,
    );
    return WindowsScreenshotPathAdapter._(
      environment: env,
      knownFolders:
          knownFolders ?? WindowsRegistryKnownFolderResolver(environment: env),
      homeDirectory: resolvedHome,
    );
  }

  const WindowsScreenshotPathAdapter._({
    required this.environment,
    required this.knownFolders,
    required this.homeDirectory,
  });

  @override
  StitchPlatform get platform => StitchPlatform.windows;

  @override
  Future<List<String>> screenshotDirectories() async {
    final screenshotFolder = await knownFolders.resolve(screenshotsFolderId);
    final picturesFolder =
        await knownFolders.resolve(picturesFolderId) ??
        await knownFolders.resolve('My Pictures');
    return _uniquePaths([
      if (screenshotFolder != null) screenshotFolder,
      if (picturesFolder != null) p.join(picturesFolder, 'Screenshots'),
      if (environment['OneDrive'] case final oneDrive?)
        p.join(oneDrive, 'Pictures', 'Screenshots'),
      if (environment['OneDriveConsumer'] case final oneDrive?)
        p.join(oneDrive, 'Pictures', 'Screenshots'),
      p.join(homeDirectory, 'Pictures', 'Screenshots'),
    ]);
  }
}

/// Discovers recent screenshot files from a desktop path adapter.
class DesktopMediaDiscoveryService implements MediaDiscoveryService {
  final DesktopScreenshotPathAdapter pathAdapter;

  const DesktopMediaDiscoveryService(this.pathAdapter);

  @override
  Future<ScreenshotDiscoveryResult> discoverRecentScreenshots({
    int limit = 20,
    List<String> additionalFolders = const [],
  }) async {
    final maximum = limit.clamp(0, 100).toInt();
    if (maximum == 0) return const ScreenshotDiscoveryResult(assets: []);

    final files = <String, File>{};
    final directories = _uniquePaths([
      ...await pathAdapter.screenshotDirectories(),
      ...additionalFolders,
    ]);
    for (final directoryPath in directories) {
      final directory = Directory(directoryPath);
      try {
        if (!await directory.exists()) continue;
        await for (final entity in directory.list(followLinks: false)) {
          if (entity is! File || !_isSupportedImage(entity.path)) continue;
          final absolute = entity.absolute.path;
          files[absolute] = entity;
        }
      } on FileSystemException {
        // A missing or inaccessible optional screenshot directory should not
        // hide files found in the other standard locations.
        continue;
      }
    }

    final entries = <_ScreenshotFile>[];
    for (final file in files.values) {
      try {
        final stat = await file.stat();
        if (stat.type != FileSystemEntityType.file) continue;
        entries.add(_ScreenshotFile(file, stat));
      } on FileSystemException {
        // Files can disappear between directory enumeration and stat().
      }
    }
    entries.sort(_compareScreenshotFiles);

    return ScreenshotDiscoveryResult(
      assets: [
        for (final entry in entries.take(maximum)) _assetFor(entry.file, entry.stat),
      ],
    );
  }

  PlatformAsset _assetFor(File file, FileStat stat) {
    final path = file.absolute.path;
    return PlatformAsset(
      id: path,
      displayName: p.basename(path),
      localPath: path,
      originalReference: path,
      capturedAtUtc: stat.modified.toUtc(),
      byteLength: stat.size,
      mimeType: storage_helpers.mimeTypeFor(path),
      sourcePlatform: pathAdapter.platform,
    );
  }
}

class _ScreenshotFile {
  final File file;
  final FileStat stat;

  const _ScreenshotFile(this.file, this.stat);
}

int _compareScreenshotFiles(_ScreenshotFile left, _ScreenshotFile right) {
  final byDate = right.stat.modified.compareTo(left.stat.modified);
  if (byDate != 0) return byDate;
  return left.file.absolute.path.compareTo(right.file.absolute.path);
}

bool _isSupportedImage(String path) {
  return storage_helpers.mimeTypeFor(path)?.startsWith('image/') == true;
}

String _absoluteOrFallback(String? value, String fallback) {
  if (value == null || value.isEmpty) return p.normalize(fallback);
  return p.normalize(p.isAbsolute(value) ? value : p.join(fallback, value));
}

List<String> _uniquePaths(Iterable<String> paths) {
  final seen = <String>{};
  final result = <String>[];
  for (final path in paths) {
    final normalized = p.normalize(path);
    if (seen.add(normalized)) result.add(normalized);
  }
  return result;
}

String _expandWindowsEnvironment(
  String value,
  Map<String, String> environment,
) {
  return value.replaceAllMapped(RegExp(r'%([^%]+)%'), (match) {
    final key = match.group(1)!;
    for (final entry in environment.entries) {
      if (entry.key.toLowerCase() == key.toLowerCase()) return entry.value;
    }
    return match.group(0)!;
  });
}

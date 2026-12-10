import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:uuid/uuid.dart';

const int _defaultClipboardByteLimit = 512 * 1024 * 1024;

typedef DesktopTemporaryDirectoryProvider = Future<Directory> Function();

Future<Directory> defaultDesktopTemporaryAssetRoot() async {
  final temporary = await getTemporaryDirectory();
  return Directory(p.join(temporary.path, 'stitcher', 'temporary-assets'));
}

class DesktopClipboardStagedFile {
  final String path;
  final String displayName;
  final String mimeType;
  final int byteLength;

  const DesktopClipboardStagedFile({
    required this.path,
    required this.displayName,
    required this.mimeType,
    required this.byteLength,
  });
}

abstract interface class DesktopClipboardImageSource {
  Future<DesktopClipboardStagedFile?> stageImage(
    Directory destination, {
    required int maximumBytes,
  });
}

class SystemDesktopClipboardImageSource implements DesktopClipboardImageSource {
  final Duration transferTimeout;

  const SystemDesktopClipboardImageSource({
    this.transferTimeout = const Duration(seconds: 15),
  });

  @override
  Future<DesktopClipboardStagedFile?> stageImage(
    Directory destination, {
    required int maximumBytes,
  }) async {
    final clipboard = SystemClipboard.instance;
    if (clipboard == null) {
      throw const PlatformServiceException(
        code: 'clipboard_unavailable',
        message: 'The system clipboard is unavailable.',
      );
    }
    final reader = await clipboard.read();
    if (reader.canProvide(Formats.png)) {
      return _stageFormat(
        reader,
        Formats.png,
        destination,
        extension: 'png',
        mimeType: 'image/png',
        maximumBytes: maximumBytes,
      );
    }
    if (reader.canProvide(Formats.jpeg)) {
      return _stageFormat(
        reader,
        Formats.jpeg,
        destination,
        extension: 'jpg',
        mimeType: 'image/jpeg',
        maximumBytes: maximumBytes,
      );
    }
    if (reader.canProvide(Formats.webp)) {
      return _stageFormat(
        reader,
        Formats.webp,
        destination,
        extension: 'webp',
        mimeType: 'image/webp',
        maximumBytes: maximumBytes,
      );
    }
    return null;
  }

  Future<DesktopClipboardStagedFile?> _stageFormat(
    ClipboardReader reader,
    FileFormat format,
    Directory destination, {
    required String extension,
    required String mimeType,
    required int maximumBytes,
  }) {
    final result = Completer<DesktopClipboardStagedFile?>();
    final progress = reader.getFile(
      format,
      (clipboardFile) async {
        final reportedSize = clipboardFile.fileSize;
        if (reportedSize != null && reportedSize > maximumBytes) {
          result.completeError(
            const PlatformServiceException(
              code: 'clipboard_image_too_large',
              message: 'The clipboard image is too large to import safely.',
            ),
          );
          return;
        }

        final id = const Uuid().v4();
        final output = File(
          p.join(destination.path, 'clipboard-$id.$extension'),
        );
        IOSink? sink;
        var bytesWritten = 0;
        try {
          sink = output.openWrite(mode: FileMode.writeOnly);
          await for (final chunk in clipboardFile.getStream()) {
            bytesWritten += chunk.length;
            if (bytesWritten > maximumBytes) {
              throw const PlatformServiceException(
                code: 'clipboard_image_too_large',
                message: 'The clipboard image is too large to import safely.',
              );
            }
            sink.add(chunk);
          }
          await sink.flush();
          await sink.close();
          sink = null;
          result.complete(
            DesktopClipboardStagedFile(
              path: output.path,
              displayName: 'Clipboard image.$extension',
              mimeType: mimeType,
              byteLength: bytesWritten,
            ),
          );
        } catch (error, stackTrace) {
          await sink?.close();
          if (await output.exists()) await output.delete();
          if (!result.isCompleted) result.completeError(error, stackTrace);
        }
      },
      onError: (error) {
        if (!result.isCompleted) result.completeError(error);
      },
      allowVirtualFiles: true,
      synthesizeFilesFromURIs: true,
    );
    if (progress == null && !result.isCompleted) result.complete(null);
    return result.future.timeout(
      transferTimeout,
      onTimeout: () {
        throw const PlatformServiceException(
          code: 'clipboard_image_timeout',
          message: 'Timed out while reading the image from the clipboard.',
        );
      },
    );
  }
}

class DesktopClipboardImageImportService
    implements ClipboardImageImportService {
  final StitchPlatform platform;
  final DesktopClipboardImageSource source;
  final DesktopTemporaryDirectoryProvider temporaryRoot;
  final int maximumBytes;

  const DesktopClipboardImageImportService(
    this.platform, {
    this.source = const SystemDesktopClipboardImageSource(),
    this.temporaryRoot = defaultDesktopTemporaryAssetRoot,
    this.maximumBytes = _defaultClipboardByteLimit,
  });

  @override
  Future<PlatformAsset?> importImage() async {
    try {
      final root = await temporaryRoot();
      await root.create(recursive: true);
      final staged = await source.stageImage(root, maximumBytes: maximumBytes);
      if (staged == null) return null;
      return PlatformAsset(
        id: 'clipboard-${const Uuid().v4()}',
        displayName: staged.displayName,
        localPath: staged.path,
        originalReference: 'clipboard://image',
        byteLength: staged.byteLength,
        mimeType: staged.mimeType,
        sourcePlatform: platform,
        isTemporary: true,
      );
    } on PlatformServiceException {
      rethrow;
    } catch (error) {
      throw PlatformServiceException(
        code: 'clipboard_image_import_failed',
        message: 'The clipboard image could not be imported.',
        cause: error,
      );
    }
  }
}

class DesktopTemporaryAssetService implements TemporaryAssetService {
  final DesktopTemporaryDirectoryProvider temporaryRoot;

  const DesktopTemporaryAssetService({
    this.temporaryRoot = defaultDesktopTemporaryAssetRoot,
  });

  @override
  Future<int> releaseTemporaryAssets(List<String> localPaths) async {
    final root = p.normalize(p.absolute((await temporaryRoot()).path));
    var released = 0;
    for (final candidate in localPaths.toSet()) {
      final path = p.normalize(p.absolute(candidate));
      if (!p.isWithin(root, path)) continue;
      try {
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type != FileSystemEntityType.file) continue;
        await File(path).delete();
        released += 1;
        await _pruneEmptyParents(root, p.dirname(path));
      } on FileSystemException {
        // Isolate per-file cleanup failures so remaining temporary files are still released.
      }
    }
    return released;
  }

  Future<void> _pruneEmptyParents(String root, String start) async {
    var current = p.normalize(p.absolute(start));
    while (current != root && p.isWithin(root, current)) {
      final directory = Directory(current);
      try {
        if (!await directory.exists() || !await directory.list().isEmpty) {
          return;
        }
        await directory.delete();
      } on FileSystemException {
        return;
      }
      current = p.dirname(current);
    }
  }
}

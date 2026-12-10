import 'dart:io';

import 'package:path/path.dart' as p;
import 'stitcher_platform_api.dart';

Future<ApplicationIndexQuarantine> quarantineApplicationIndex({
  required Future<Directory> Function() documentsDirectory,
  required String databaseName,
}) async {
  final createdAt = DateTime.now().toUtc();
  final root = await documentsDirectory();
  final paths = <String>[];
  final moved = <(File, File)>[];
  final sources = <File>[];
  for (final suffix in const ['', '-wal', '-shm']) {
    final source = File(p.join(root.path, '$databaseName.sqlite$suffix'));
    if (await source.exists()) sources.add(source);
  }
  final tokenBase = createdAt.microsecondsSinceEpoch.toString();
  var token = tokenBase;
  var collision = 0;
  while (await hasQuarantineCollision(sources, token)) {
    collision += 1;
    token = '$tokenBase-$collision';
  }

  try {
    for (final source in sources) {
      final quarantine = File('${source.path}.quarantine-$token');
      await source.rename(quarantine.path);
      moved.add((source, quarantine));
      paths.add(quarantine.path);
    }
  } catch (error) {
    for (final (source, quarantine) in moved.reversed) {
      try {
        if (await quarantine.exists() && !await source.exists()) {
          await quarantine.rename(source.path);
        }
      } catch (_) {}
    }
    throw PlatformServiceException(
      code: 'application_index_quarantine_failed',
      message: 'The damaged application index could not be quarantined.',
      cause: error,
    );
  }

  return ApplicationIndexQuarantine(
    createdAtUtc: createdAt,
    quarantinedPaths: paths,
  );
}

Future<bool> hasQuarantineCollision(List<File> sources, String token) async {
  for (final source in sources) {
    if (await File('${source.path}.quarantine-$token').exists()) return true;
  }
  return false;
}

Future<List<ManagedProjectDirectory>> listManagedProjectDirectories(
  Directory root,
) async {
  final projects = <ManagedProjectDirectory>[];
  await for (final entity in root.list(followLinks: false)) {
    if (entity is! Directory) continue;
    try {
      final primary = File(p.join(entity.path, 'project.json'));
      final recovery = File(p.join(entity.path, 'project.json.recovery'));
      final hasPrimary = await primary.exists();
      final hasRecovery = await recovery.exists();
      if (!hasPrimary && !hasRecovery) continue;

      final modified = <DateTime>[];
      if (hasPrimary) modified.add((await primary.stat()).modified.toUtc());
      if (hasRecovery) modified.add((await recovery.stat()).modified.toUtc());
      modified.sort();
      projects.add(
        ManagedProjectDirectory(
          projectId: p.basename(entity.path),
          path: entity.absolute.path,
          lastModifiedAtUtc: modified.last,
          hasPrimaryDocument: hasPrimary,
          hasRecoveryDocument: hasRecovery,
        ),
      );
    } on FileSystemException {}
  }
  projects.sort((left, right) {
    final byModified = right.lastModifiedAtUtc.compareTo(
      left.lastModifiedAtUtc,
    );
    return byModified != 0
        ? byModified
        : left.projectId.compareTo(right.projectId);
  });
  return List.unmodifiable(projects);
}

/// Normalizes paths before comparing a platform-resolved project directory
/// with the directory enumerated from managed storage.
String normalizeManagedProjectPath(String path) =>
    p.normalize(p.absolute(path));

const supportedImageExtensions = <String>[
  'png',
  'jpg',
  'jpeg',
  'webp',
  'avif',
  'heic',
  'heif',
];

const supportedExportExtensions = <String>[
  'png',
  'jpg',
  'jpeg',
  'webp',
  'pdf',
];

String? mimeTypeFor(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.avif')) return 'image/avif';
  if (lower.endsWith('.heic')) return 'image/heic';
  if (lower.endsWith('.heif')) return 'image/heif';
  if (lower.endsWith('.pdf')) return 'application/pdf';
  return null;
}

String? exportMimeTypeFor(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.pdf')) return 'application/pdf';
  return null;
}

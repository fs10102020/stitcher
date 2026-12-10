import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

import 'app_index_database.dart';

enum ProjectProcessingState { idle, analyzing, ready, failed }

class IndexedProjectSummary {
  final ProjectSummary project;
  final ProjectProcessingState processingState;

  const IndexedProjectSummary({
    required this.project,
    required this.processingState,
  });
}

/// The only persistence facade used by Flutter feature code.
///
/// It deliberately exposes summaries, scalar settings, and folder paths only.
/// The authoritative `project.json`, source ordering, seams, masks,
/// annotations, and export configuration remain owned by the Rust engine.
class AppIndexRepository {
  AppIndexDatabase? _database;
  AppIndexDatabase? _failedDatabase;
  final ApplicationIndexStorageService? _storage;
  final Map<String, IndexedProjectSummary> _memoryProjects = {};
  final Map<String, Object?> _memorySettings = {};
  final Map<String, String> _memoryWatchedFolders = {};
  final Map<String, ExportPreset> _memoryExportPresets = {};
  Future<void>? _readiness;
  Future<ApplicationIndexQuarantine>? _recovery;
  bool _closed = false;

  AppIndexRepository(AppIndexDatabase database)
    : _database = database,
      _storage = null;

  AppIndexRepository.fromStorage(ApplicationIndexStorageService storage)
    : _database = null,
      _storage = storage;

  AppIndexRepository.disabled() : _database = null, _storage = null;

  bool get isPersistent => _database != null || _storage != null;

  Future<void> ensureReady() async {
    if (_closed) throw StateError('The application index is closed.');
    final recovery = _recovery;
    if (recovery != null) {
      await recovery;
      return;
    }
    if (_database == null && _storage == null) return;
    await _ensureReadiness();
  }

  Future<void> _ensureReadiness() {
    final existing = _readiness;
    if (existing != null) return existing;
    late final Future<void> attempt;
    attempt = _openAndProbe().catchError((Object error, StackTrace stackTrace) {
      if (identical(_readiness, attempt)) {
        _readiness = null;
      }
      Error.throwWithStackTrace(error, stackTrace);
    });
    _readiness = attempt;
    return attempt;
  }

  /// Closes a failed executor, quarantines the exact SQLite file set, and
  /// proves that the replacement index can be opened before returning.
  Future<ApplicationIndexQuarantine> quarantineAndReopen() {
    final active = _recovery;
    if (active != null) return active;
    final storage = _storage;
    if (storage == null) {
      return Future<ApplicationIndexQuarantine>.error(
        StateError('This application index cannot be recreated.'),
      );
    }
    final recovery = _quarantineAndReopen(storage);
    _recovery = recovery;
    unawaited(
      recovery.then<void>(
        (_) {
          if (identical(_recovery, recovery)) _recovery = null;
        },
        onError: (_, _) {
          if (identical(_recovery, recovery)) _recovery = null;
        },
      ),
    );
    return recovery;
  }

  Future<void> _openAndProbe() async {
    var database = _database;
    AppIndexDatabase? openedDatabase;
    if (database == null) {
      final storage = _storage;
      if (storage == null) return;
      // `driftDatabase` deliberately returns a delayed executor. Keeping this
      // call inside the async readiness future catches both synchronous adapter
      // errors and the much more common asynchronous SQLite open failure.
      database = AppIndexDatabase(storage.openApplicationIndex());
      openedDatabase = database;
      _database = database;
    }
    try {
      await database.customSelect('SELECT 1').getSingle();
    } catch (_) {
      // A delayed executor (such as `LazyDatabase`) can fail during open and
      // rethrow the same error from `close()`. Always detach `_database` so a
      // direct `ensureReady()` retry can construct a fresh executor, while
      // retaining any unclosed handle separately for `quarantineAndReopen()`
      // and `close()` to retry closing before renaming SQLite files.
      if (openedDatabase != null && identical(_database, openedDatabase)) {
        _database = null;
        try {
          await openedDatabase.close();
        } catch (_) {
          _failedDatabase = openedDatabase;
        }
      }
      rethrow;
    }
    final staleFailed = _failedDatabase;
    if (staleFailed != null) {
      _failedDatabase = null;
      try {
        await staleFailed.close();
      } catch (_) {
        // Best-effort cleanup of a previously failed delayed executor.
      }
    }
  }

  Future<ApplicationIndexQuarantine> _quarantineAndReopen(
    ApplicationIndexStorageService storage,
  ) async {
    final activeDatabase = _database;
    final failedDatabase = _failedDatabase;
    _database = null;
    _failedDatabase = null;
    _readiness = null;
    for (final handle in [activeDatabase, failedDatabase]) {
      if (handle == null) continue;
      try {
        await handle.close();
      } catch (_) {
        // The executor may never have opened. Quarantine is the authoritative
        // recovery attempt and will report if a live handle still blocks rename.
      }
    }
    final quarantine = await storage.quarantineApplicationIndex();
    await _ensureReadiness();
    return quarantine;
  }

  Future<List<IndexedProjectSummary>> listRecentProjects() async {
    await ensureReady();
    final database = _database;
    if (database == null) {
      final entries = _memoryProjects.values.toList()
        ..sort(
          (left, right) => right.project.lastOpenedAtUtc.compareTo(
            left.project.lastOpenedAtUtc,
          ),
        );
      return List.unmodifiable(entries);
    }

    final query = database.select(database.recentProjects)
      ..orderBy([(table) => OrderingTerm.desc(table.lastOpenedAtUtc)]);
    final rows = await query.get();
    return List.unmodifiable(rows.map(_mapProject));
  }

  Future<void> upsertRecentProject(
    ProjectSummary project, {
    ProjectProcessingState processingState = ProjectProcessingState.idle,
  }) async {
    await ensureReady();
    final database = _database;
    if (database == null) {
      _memoryProjects[project.id] = IndexedProjectSummary(
        project: project,
        processingState: processingState,
      );
      return;
    }

    await database
        .into(database.recentProjects)
        .insertOnConflictUpdate(
          RecentProjectsCompanion.insert(
            id: project.id,
            displayName: project.displayName,
            projectPath: project.projectPath,
            thumbnailPath: Value(project.thumbnailPath),
            lastOpenedAtUtc: project.lastOpenedAtUtc,
            sourceCount: project.sourceCount,
            processingState: Value(processingState.name),
          ),
        );
  }

  Future<void> updateProcessingState(
    String projectId,
    ProjectProcessingState processingState,
  ) async {
    await ensureReady();
    final database = _database;
    if (database == null) {
      final existing = _memoryProjects[projectId];
      if (existing != null) {
        _memoryProjects[projectId] = IndexedProjectSummary(
          project: existing.project,
          processingState: processingState,
        );
      }
      return;
    }

    await (database.update(
      database.recentProjects,
    )..where((table) => table.id.equals(projectId))).write(
      RecentProjectsCompanion(processingState: Value(processingState.name)),
    );
  }

  Future<void> removeRecentProject(String projectId) async {
    await ensureReady();
    final database = _database;
    if (database == null) {
      _memoryProjects.remove(projectId);
      return;
    }
    await (database.delete(
      database.recentProjects,
    )..where((table) => table.id.equals(projectId))).go();
  }

  Future<Object?> readSetting(String key) async {
    await ensureReady();
    final database = _database;
    if (database == null) return _memorySettings[key];
    final query = database.select(database.storedSettings)
      ..where((table) => table.key.equals(key));
    final row = await query.getSingleOrNull();
    if (row == null) return null;
    try {
      return jsonDecode(row.valueJson);
    } on FormatException {
      return null;
    }
  }

  Future<Map<String, Object?>> readSettings(Iterable<String> keys) async {
    final result = <String, Object?>{};
    for (final key in keys) {
      result[key] = await readSetting(key);
    }
    return result;
  }

  Future<void> writeSetting(String key, Object? value) async {
    await ensureReady();
    _assertScalarSetting(value);
    final database = _database;
    if (database == null) {
      _memorySettings[key] = value;
      return;
    }
    await database
        .into(database.storedSettings)
        .insertOnConflictUpdate(
          StoredSettingsCompanion.insert(
            key: key,
            valueJson: jsonEncode(value),
          ),
        );
  }

  Future<List<String>> listWatchedFolders() async {
    await ensureReady();
    final database = _database;
    if (database == null) {
      final paths = _memoryWatchedFolders.keys.toList()..sort();
      return List.unmodifiable(paths);
    }
    final query = database.select(database.watchedFolders)
      ..orderBy([(table) => OrderingTerm.asc(table.addedAtUtc)]);
    return List.unmodifiable((await query.get()).map((row) => row.path));
  }

  Future<void> replaceWatchedFolders(
    Iterable<String> paths, {
    required String platform,
  }) async {
    await ensureReady();
    final normalized = paths.toSet().toList()..sort();
    final database = _database;
    if (database == null) {
      _memoryWatchedFolders
        ..clear()
        ..addEntries(normalized.map((path) => MapEntry(path, platform)));
      return;
    }

    await database.transaction(() async {
      await database.delete(database.watchedFolders).go();
      final now = DateTime.now().toUtc();
      await database.batch((batch) {
        batch.insertAll(database.watchedFolders, [
          for (final path in normalized)
            WatchedFoldersCompanion.insert(path: path, addedAtUtc: now),
        ]);
      });
    });
  }

  Future<List<ExportPreset>> listExportPresets() async {
    await ensureReady();
    final database = _database;
    if (database == null) {
      final presets = _memoryExportPresets.values.toList()
        ..sort((left, right) => left.name.compareTo(right.name));
      return List.unmodifiable(presets);
    }
    final query = database.select(database.exportPresets)
      ..orderBy([(table) => OrderingTerm.asc(table.name)]);
    final rows = await query.get();
    return List.unmodifiable(rows.map(_mapPreset));
  }

  Future<void> saveExportPreset(ExportPreset preset) async {
    await ensureReady();
    final database = _database;
    if (database == null) {
      _memoryExportPresets[preset.id] = preset;
      return;
    }
    await database
        .into(database.exportPresets)
        .insertOnConflictUpdate(
          ExportPresetsCompanion.insert(
            id: preset.id,
            name: preset.name,
            format: preset.format.name,
            quality: Value(preset.quality),
            maxDimension: Value(preset.maxDimension),
            sliceHeight: Value(preset.sliceHeight),
            includeBorders: preset.includeBorders,
            flattenAnnotations: preset.flattenAnnotations,
          ),
        );
  }

  Future<void> deleteExportPreset(String id) async {
    await ensureReady();
    final database = _database;
    if (database == null) {
      _memoryExportPresets.remove(id);
      return;
    }
    await (database.delete(
      database.exportPresets,
    )..where((table) => table.id.equals(id))).go();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _readiness = null;
    try {
      await _recovery;
    } catch (_) {
      // Disposal must still close whatever replacement executor was created.
    }
    final activeDatabase = _database;
    final failedDatabase = _failedDatabase;
    _database = null;
    _failedDatabase = null;
    try {
      await activeDatabase?.close();
    } catch (_) {
      // Best-effort close on teardown.
    }
    if (failedDatabase != null && !identical(failedDatabase, activeDatabase)) {
      try {
        await failedDatabase.close();
      } catch (_) {
        // A delayed executor whose open failed will rethrow on close().
      }
    }
  }

  ExportPreset _mapPreset(ExportPresetRow row) {
    final format = ExportFormat.values
        .where((value) => value.name == row.format)
        .firstOrNull;
    return ExportPreset(
      id: row.id,
      name: row.name,
      format: format ?? ExportFormat.png,
      quality: row.quality,
      maxDimension: row.maxDimension,
      sliceHeight: row.sliceHeight,
      includeBorders: row.includeBorders,
      flattenAnnotations: row.flattenAnnotations,
    );
  }

  IndexedProjectSummary _mapProject(RecentProjectRow row) {
    final processingState = ProjectProcessingState.values
        .where((value) => value.name == row.processingState)
        .firstOrNull;
    return IndexedProjectSummary(
      project: ProjectSummary(
        id: row.id,
        displayName: row.displayName,
        projectPath: row.projectPath,
        thumbnailPath: row.thumbnailPath,
        lastOpenedAtUtc: row.lastOpenedAtUtc.toUtc(),
        sourceCount: row.sourceCount,
      ),
      processingState: processingState ?? ProjectProcessingState.idle,
    );
  }

  static void _assertScalarSetting(Object? value) {
    if (value == null ||
        value is bool ||
        value is int ||
        value is double ||
        value is num ||
        value is String) {
      return;
    }
    throw ArgumentError.value(
      value,
      'setting value',
      'Drift settings store only scalar values (null, bool, num, or String).',
    );
  }
}

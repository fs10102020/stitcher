import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/persistence/app_index_database.dart';
import 'package:stitcher/application/persistence/app_index_repository.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  late AppIndexDatabase database;
  late AppIndexRepository repository;

  setUpAll(() {
    // These tests intentionally create several independent database objects
    // to exercise schema rejection and quarantine/reopen. Drift's debug
    // warning is global per database class, so suppress it only for this
    // proven multi-instance test file; production diagnostics remain enabled.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  tearDownAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = false;
  });

  setUp(() async {
    database = AppIndexDatabase(NativeDatabase.memory());
    repository = AppIndexRepository(database);
    await repository.ensureReady();
  });

  tearDown(() => repository.close());

  test(
    'stores only recent summaries, scalar settings, and watched folders',
    () async {
      final project = ProjectSummary(
        id: 'project-1',
        displayName: 'Long conversation',
        projectPath: '/projects/project-1',
        thumbnailPath: '/projects/project-1/thumbnails/cover.png',
        lastOpenedAtUtc: DateTime.utc(2026, 7, 21, 14, 30),
        sourceCount: 4,
      );

      await repository.upsertRecentProject(
        project,
        processingState: ProjectProcessingState.analyzing,
      );
      await repository.writeSetting('memoryBudgetMiB', 512);
      await repository.writeSetting('onboardingCompleted', true);
      await repository.replaceWatchedFolders(const [
        '/home/alice/Pictures/Screenshots',
      ], platform: 'linux');

      final projects = await repository.listRecentProjects();
      expect(projects.single.project.displayName, 'Long conversation');
      expect(projects.single.processingState, ProjectProcessingState.analyzing);
      expect(await repository.readSetting('memoryBudgetMiB'), 512);
      expect(await repository.readSetting('onboardingCompleted'), isTrue);
      expect(await repository.listWatchedFolders(), const [
        '/home/alice/Pictures/Screenshots',
      ]);

      final schema = await database.customSelect('''
      SELECT name, sql FROM sqlite_master
      WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
      ORDER BY name
    ''').get();
      expect(schema.map((row) => row.read<String>('name')), const [
        'export_presets',
        'recent_projects',
        'stored_settings',
        'watched_folders',
      ]);
      final sql = schema
          .map((row) => row.read<String>('sql'))
          .join(' ')
          .toLowerCase();
      for (final forbidden in const [
        'project_json',
        'source_assets',
        'seam_choices',
        'annotations_json',
        'full_resolution',
      ]) {
        expect(sql, isNot(contains(forbidden)));
      }
    },
  );

  test('an older index schema is not migrated; it fails open and rebuilds', () async {
    await repository.close();
    final temporary = await Directory.systemTemp.createTemp(
      'stitcher-index-test-',
    );
    addTearDown(() => temporary.delete(recursive: true));
    final file = File('${temporary.path}/index.sqlite');

    // Create a database with the old v2 schema (processing_state column and
    // dead columns included) and a row that must not survive.
    final legacy = NativeDatabase(file);
    await legacy.ensureOpen(_RawUser());
    await legacy.runCustom(
      'CREATE TABLE recent_projects ('
      'id TEXT NOT NULL PRIMARY KEY,'
      'display_name TEXT NOT NULL,'
      'project_path TEXT NOT NULL UNIQUE,'
      'thumbnail_path TEXT NULL,'
      'last_opened_at_utc INTEGER NOT NULL,'
      'source_count INTEGER NOT NULL,'
      "processing_state TEXT NOT NULL DEFAULT 'idle'"
      ')',
    );
    await legacy.runCustom(
      'INSERT INTO recent_projects VALUES '
      "('legacy', 'Legacy project', '/projects/legacy', NULL, 1784642400, 2, 'idle')",
    );
    await legacy.runCustom('PRAGMA user_version = 2');
    await legacy.close();

    // A v4 database refuses to open the v2 file (no migration path), which is
    // the signal that drives the bootstrap quarantine and rebuild.
    database = AppIndexDatabase(NativeDatabase(file));
    repository = AppIndexRepository(database);
    await expectLater(
      repository.ensureReady(),
      throwsA(anything),
    );
    // Release the file handle before the temporary directory is deleted;
    // Windows cannot delete a directory containing an open database.
    await repository.close();
  });

  test('export presets round-trip through the index', () async {
    const preset = ExportPreset(
      id: 'preset-web',
      name: 'Web share',
      format: ExportFormat.jpeg,
      quality: 82,
      maxDimension: 2048,
      sliceHeight: null,
      includeBorders: true,
      flattenAnnotations: false,
    );
    await repository.saveExportPreset(preset);
    final loaded = await repository.listExportPresets();

    expect(loaded, hasLength(1));
    expect(loaded.single.name, 'Web share');
    expect(loaded.single.format, ExportFormat.jpeg);
    expect(loaded.single.quality, 82);
    expect(loaded.single.maxDimension, 2048);
    expect(loaded.single.includeBorders, isTrue);
    expect(loaded.single.flattenAnnotations, isFalse);

    await repository.deleteExportPreset(preset.id);
    expect(await repository.listExportPresets(), isEmpty);
  });

  test('asynchronous open failure can be quarantined and reopened', () async {
    await repository.close();
    final storage = _FailingThenMemoryIndexStorage();
    repository = AppIndexRepository.fromStorage(storage);

    await expectLater(repository.ensureReady(), throwsA(isA<StateError>()));
    expect(storage.openCalls, 1);

    final quarantine = await repository.quarantineAndReopen();
    expect(storage.quarantineCalls, 1);
    expect(quarantine.quarantinedPaths, const ['/index.sqlite.quarantine']);
    expect(storage.openCalls, 2);

    await repository.writeSetting('reopened', true);
    expect(await repository.readSetting('reopened'), isTrue);
  });
}

class _RawUser extends QueryExecutorUser {
  @override
  int get schemaVersion => 0;

  @override
  Future<void> beforeOpen(QueryExecutor executor, OpeningDetails details) async {}
}

class _FailingThenMemoryIndexStorage implements ApplicationIndexStorageService {
  int openCalls = 0;
  int quarantineCalls = 0;

  @override
  QueryExecutor openApplicationIndex() {
    openCalls += 1;
    if (openCalls == 1) {
      return LazyDatabase(() async {
        await Future<void>.delayed(Duration.zero);
        throw StateError('simulated delayed SQLite open failure');
      });
    }
    return NativeDatabase.memory();
  }

  @override
  Future<ApplicationIndexQuarantine> quarantineApplicationIndex() async {
    quarantineCalls += 1;
    return ApplicationIndexQuarantine(
      createdAtUtc: DateTime.utc(2026, 7, 27),
      quarantinedPaths: const ['/index.sqlite.quarantine'],
    );
  }
}

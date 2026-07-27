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

  test('migrates v1 data and adds processing state without data loss', () async {
    await repository.close();
    final temporary = await Directory.systemTemp.createTemp(
      'stitcher-index-test-',
    );
    addTearDown(() => temporary.delete(recursive: true));
    final file = File('${temporary.path}/index.sqlite');

    final versionOne = AppIndexDatabase(
      NativeDatabase(file),
      schemaVersionForTesting: 1,
    );
    await versionOne.customSelect('SELECT 1').getSingle();
    await versionOne.customStatement(
      'INSERT INTO recent_projects '
      '(id, display_name, project_path, thumbnail_path, last_opened_at_utc, source_count) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      ['legacy', 'Legacy project', '/projects/legacy', null, 1784642400, 2],
    );
    await versionOne.close();

    database = AppIndexDatabase(NativeDatabase(file));
    repository = AppIndexRepository(database);
    await repository.ensureReady();

    final migrated = await repository.listRecentProjects();
    expect(migrated.single.project.id, 'legacy');
    expect(migrated.single.processingState, ProjectProcessingState.idle);
    final columns = await database
        .customSelect('PRAGMA table_info(recent_projects)')
        .get();
    expect(
      columns.map((row) => row.read<String>('name')),
      contains('processing_state'),
    );
    final version = await database
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(
      version.read<int>('user_version'),
      AppIndexDatabase.currentSchemaVersion,
    );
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

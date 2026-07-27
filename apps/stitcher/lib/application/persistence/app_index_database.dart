import 'package:drift/drift.dart';

part 'app_index_database.g.dart';

@DataClassName('RecentProjectRow')
class RecentProjects extends Table {
  TextColumn get id => text()();
  TextColumn get displayName => text()();
  TextColumn get projectPath => text().unique()();
  TextColumn get thumbnailPath => text().nullable()();
  DateTimeColumn get lastOpenedAtUtc => dateTime()();
  IntColumn get sourceCount => integer()();
  TextColumn get processingState =>
      text().withDefault(const Constant('idle'))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@DataClassName('StoredSettingRow')
class StoredSettings extends Table {
  TextColumn get key => text()();
  TextColumn get valueJson => text()();
  DateTimeColumn get updatedAtUtc => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

@DataClassName('WatchedFolderRow')
class WatchedFolders extends Table {
  TextColumn get path => text()();
  TextColumn get platform => text()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  DateTimeColumn get addedAtUtc => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {path};
}

@DriftDatabase(tables: [RecentProjects, StoredSettings, WatchedFolders])
class AppIndexDatabase extends _$AppIndexDatabase {
  static const currentSchemaVersion = 2;

  final int _targetSchemaVersion;

  // A descriptive public parameter is clearer than the generated superclass'
  // single-letter `e` parameter.
  // ignore: use_super_parameters
  AppIndexDatabase(
    QueryExecutor executor, {
    int schemaVersionForTesting = currentSchemaVersion,
  }) : assert(schemaVersionForTesting > 0),
       _targetSchemaVersion = schemaVersionForTesting,
       super(executor);

  @override
  int get schemaVersion => _targetSchemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      if (_targetSchemaVersion == 1) {
        await _createVersionOneSchema();
        return;
      }
      await migrator.createAll();
      await _createVersionTwoIndexes();
    },
    onUpgrade: (migrator, from, to) async {
      if (to < from) {
        throw StateError(
          'Downgrading the application index from $from to $to is unsupported.',
        );
      }
      if (from < 2 && to >= 2) {
        await migrator.addColumn(
          recentProjects,
          recentProjects.processingState,
        );
        await _createVersionTwoIndexes();
      }
    },
    beforeOpen: (_) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  /// Version 1 is retained as executable migration documentation and for the
  /// migration regression test. New databases are created directly at v2.
  Future<void> _createVersionOneSchema() async {
    await customStatement('''
      CREATE TABLE recent_projects (
        id TEXT NOT NULL PRIMARY KEY,
        display_name TEXT NOT NULL,
        project_path TEXT NOT NULL UNIQUE,
        thumbnail_path TEXT NULL,
        last_opened_at_utc INTEGER NOT NULL,
        source_count INTEGER NOT NULL
      )
    ''');
    await customStatement('''
      CREATE TABLE stored_settings (
        key TEXT NOT NULL PRIMARY KEY,
        value_json TEXT NOT NULL,
        updated_at_utc INTEGER NOT NULL
      )
    ''');
    await customStatement('''
      CREATE TABLE watched_folders (
        path TEXT NOT NULL PRIMARY KEY,
        platform TEXT NOT NULL,
        enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
        added_at_utc INTEGER NOT NULL
      )
    ''');
  }

  Future<void> _createVersionTwoIndexes() async {
    await customStatement('''
      CREATE INDEX IF NOT EXISTS recent_projects_last_opened_idx
      ON recent_projects (last_opened_at_utc DESC)
    ''');
    await customStatement('''
      CREATE INDEX IF NOT EXISTS watched_folders_enabled_idx
      ON watched_folders (enabled, added_at_utc)
    ''');
  }
}

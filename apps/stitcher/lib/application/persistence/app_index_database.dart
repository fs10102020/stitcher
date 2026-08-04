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

  @override
  Set<Column<Object>> get primaryKey => {key};
}

@DataClassName('WatchedFolderRow')
class WatchedFolders extends Table {
  TextColumn get path => text()();
  DateTimeColumn get addedAtUtc => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {path};
}

@DataClassName('ExportPresetRow')
class ExportPresets extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get format => text()();
  IntColumn get quality => integer().nullable()();
  IntColumn get maxDimension => integer().nullable()();
  IntColumn get sliceHeight => integer().nullable()();
  BoolColumn get includeBorders => boolean()();
  BoolColumn get flattenAnnotations => boolean()();
  DateTimeColumn get createdAtUtc => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@DriftDatabase(tables: [RecentProjects, StoredSettings, WatchedFolders, ExportPresets])
class AppIndexDatabase extends _$AppIndexDatabase {
  static const currentSchemaVersion = 4;

  AppIndexDatabase(super.executor);

  @override
  int get schemaVersion => currentSchemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      await migrator.createAll();
    },
    beforeOpen: (_) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );
}

// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_index_database.dart';

// ignore_for_file: type=lint
class $RecentProjectsTable extends RecentProjects
    with TableInfo<$RecentProjectsTable, RecentProjectRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $RecentProjectsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _displayNameMeta = const VerificationMeta(
    'displayName',
  );
  @override
  late final GeneratedColumn<String> displayName = GeneratedColumn<String>(
    'display_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _projectPathMeta = const VerificationMeta(
    'projectPath',
  );
  @override
  late final GeneratedColumn<String> projectPath = GeneratedColumn<String>(
    'project_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways('UNIQUE'),
  );
  static const VerificationMeta _thumbnailPathMeta = const VerificationMeta(
    'thumbnailPath',
  );
  @override
  late final GeneratedColumn<String> thumbnailPath = GeneratedColumn<String>(
    'thumbnail_path',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _lastOpenedAtUtcMeta = const VerificationMeta(
    'lastOpenedAtUtc',
  );
  @override
  late final GeneratedColumn<DateTime> lastOpenedAtUtc =
      GeneratedColumn<DateTime>(
        'last_opened_at_utc',
        aliasedName,
        false,
        type: DriftSqlType.dateTime,
        requiredDuringInsert: true,
      );
  static const VerificationMeta _sourceCountMeta = const VerificationMeta(
    'sourceCount',
  );
  @override
  late final GeneratedColumn<int> sourceCount = GeneratedColumn<int>(
    'source_count',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _processingStateMeta = const VerificationMeta(
    'processingState',
  );
  @override
  late final GeneratedColumn<String> processingState = GeneratedColumn<String>(
    'processing_state',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('idle'),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    displayName,
    projectPath,
    thumbnailPath,
    lastOpenedAtUtc,
    sourceCount,
    processingState,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'recent_projects';
  @override
  VerificationContext validateIntegrity(
    Insertable<RecentProjectRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('display_name')) {
      context.handle(
        _displayNameMeta,
        displayName.isAcceptableOrUnknown(
          data['display_name']!,
          _displayNameMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_displayNameMeta);
    }
    if (data.containsKey('project_path')) {
      context.handle(
        _projectPathMeta,
        projectPath.isAcceptableOrUnknown(
          data['project_path']!,
          _projectPathMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_projectPathMeta);
    }
    if (data.containsKey('thumbnail_path')) {
      context.handle(
        _thumbnailPathMeta,
        thumbnailPath.isAcceptableOrUnknown(
          data['thumbnail_path']!,
          _thumbnailPathMeta,
        ),
      );
    }
    if (data.containsKey('last_opened_at_utc')) {
      context.handle(
        _lastOpenedAtUtcMeta,
        lastOpenedAtUtc.isAcceptableOrUnknown(
          data['last_opened_at_utc']!,
          _lastOpenedAtUtcMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_lastOpenedAtUtcMeta);
    }
    if (data.containsKey('source_count')) {
      context.handle(
        _sourceCountMeta,
        sourceCount.isAcceptableOrUnknown(
          data['source_count']!,
          _sourceCountMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_sourceCountMeta);
    }
    if (data.containsKey('processing_state')) {
      context.handle(
        _processingStateMeta,
        processingState.isAcceptableOrUnknown(
          data['processing_state']!,
          _processingStateMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  RecentProjectRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return RecentProjectRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      displayName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}display_name'],
      )!,
      projectPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}project_path'],
      )!,
      thumbnailPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}thumbnail_path'],
      ),
      lastOpenedAtUtc: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}last_opened_at_utc'],
      )!,
      sourceCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}source_count'],
      )!,
      processingState: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}processing_state'],
      )!,
    );
  }

  @override
  $RecentProjectsTable createAlias(String alias) {
    return $RecentProjectsTable(attachedDatabase, alias);
  }
}

class RecentProjectRow extends DataClass
    implements Insertable<RecentProjectRow> {
  final String id;
  final String displayName;
  final String projectPath;
  final String? thumbnailPath;
  final DateTime lastOpenedAtUtc;
  final int sourceCount;
  final String processingState;
  const RecentProjectRow({
    required this.id,
    required this.displayName,
    required this.projectPath,
    this.thumbnailPath,
    required this.lastOpenedAtUtc,
    required this.sourceCount,
    required this.processingState,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['display_name'] = Variable<String>(displayName);
    map['project_path'] = Variable<String>(projectPath);
    if (!nullToAbsent || thumbnailPath != null) {
      map['thumbnail_path'] = Variable<String>(thumbnailPath);
    }
    map['last_opened_at_utc'] = Variable<DateTime>(lastOpenedAtUtc);
    map['source_count'] = Variable<int>(sourceCount);
    map['processing_state'] = Variable<String>(processingState);
    return map;
  }

  RecentProjectsCompanion toCompanion(bool nullToAbsent) {
    return RecentProjectsCompanion(
      id: Value(id),
      displayName: Value(displayName),
      projectPath: Value(projectPath),
      thumbnailPath: thumbnailPath == null && nullToAbsent
          ? const Value.absent()
          : Value(thumbnailPath),
      lastOpenedAtUtc: Value(lastOpenedAtUtc),
      sourceCount: Value(sourceCount),
      processingState: Value(processingState),
    );
  }

  factory RecentProjectRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return RecentProjectRow(
      id: serializer.fromJson<String>(json['id']),
      displayName: serializer.fromJson<String>(json['displayName']),
      projectPath: serializer.fromJson<String>(json['projectPath']),
      thumbnailPath: serializer.fromJson<String?>(json['thumbnailPath']),
      lastOpenedAtUtc: serializer.fromJson<DateTime>(json['lastOpenedAtUtc']),
      sourceCount: serializer.fromJson<int>(json['sourceCount']),
      processingState: serializer.fromJson<String>(json['processingState']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'displayName': serializer.toJson<String>(displayName),
      'projectPath': serializer.toJson<String>(projectPath),
      'thumbnailPath': serializer.toJson<String?>(thumbnailPath),
      'lastOpenedAtUtc': serializer.toJson<DateTime>(lastOpenedAtUtc),
      'sourceCount': serializer.toJson<int>(sourceCount),
      'processingState': serializer.toJson<String>(processingState),
    };
  }

  RecentProjectRow copyWith({
    String? id,
    String? displayName,
    String? projectPath,
    Value<String?> thumbnailPath = const Value.absent(),
    DateTime? lastOpenedAtUtc,
    int? sourceCount,
    String? processingState,
  }) => RecentProjectRow(
    id: id ?? this.id,
    displayName: displayName ?? this.displayName,
    projectPath: projectPath ?? this.projectPath,
    thumbnailPath: thumbnailPath.present
        ? thumbnailPath.value
        : this.thumbnailPath,
    lastOpenedAtUtc: lastOpenedAtUtc ?? this.lastOpenedAtUtc,
    sourceCount: sourceCount ?? this.sourceCount,
    processingState: processingState ?? this.processingState,
  );
  RecentProjectRow copyWithCompanion(RecentProjectsCompanion data) {
    return RecentProjectRow(
      id: data.id.present ? data.id.value : this.id,
      displayName: data.displayName.present
          ? data.displayName.value
          : this.displayName,
      projectPath: data.projectPath.present
          ? data.projectPath.value
          : this.projectPath,
      thumbnailPath: data.thumbnailPath.present
          ? data.thumbnailPath.value
          : this.thumbnailPath,
      lastOpenedAtUtc: data.lastOpenedAtUtc.present
          ? data.lastOpenedAtUtc.value
          : this.lastOpenedAtUtc,
      sourceCount: data.sourceCount.present
          ? data.sourceCount.value
          : this.sourceCount,
      processingState: data.processingState.present
          ? data.processingState.value
          : this.processingState,
    );
  }

  @override
  String toString() {
    return (StringBuffer('RecentProjectRow(')
          ..write('id: $id, ')
          ..write('displayName: $displayName, ')
          ..write('projectPath: $projectPath, ')
          ..write('thumbnailPath: $thumbnailPath, ')
          ..write('lastOpenedAtUtc: $lastOpenedAtUtc, ')
          ..write('sourceCount: $sourceCount, ')
          ..write('processingState: $processingState')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    displayName,
    projectPath,
    thumbnailPath,
    lastOpenedAtUtc,
    sourceCount,
    processingState,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is RecentProjectRow &&
          other.id == this.id &&
          other.displayName == this.displayName &&
          other.projectPath == this.projectPath &&
          other.thumbnailPath == this.thumbnailPath &&
          other.lastOpenedAtUtc == this.lastOpenedAtUtc &&
          other.sourceCount == this.sourceCount &&
          other.processingState == this.processingState);
}

class RecentProjectsCompanion extends UpdateCompanion<RecentProjectRow> {
  final Value<String> id;
  final Value<String> displayName;
  final Value<String> projectPath;
  final Value<String?> thumbnailPath;
  final Value<DateTime> lastOpenedAtUtc;
  final Value<int> sourceCount;
  final Value<String> processingState;
  final Value<int> rowid;
  const RecentProjectsCompanion({
    this.id = const Value.absent(),
    this.displayName = const Value.absent(),
    this.projectPath = const Value.absent(),
    this.thumbnailPath = const Value.absent(),
    this.lastOpenedAtUtc = const Value.absent(),
    this.sourceCount = const Value.absent(),
    this.processingState = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  RecentProjectsCompanion.insert({
    required String id,
    required String displayName,
    required String projectPath,
    this.thumbnailPath = const Value.absent(),
    required DateTime lastOpenedAtUtc,
    required int sourceCount,
    this.processingState = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       displayName = Value(displayName),
       projectPath = Value(projectPath),
       lastOpenedAtUtc = Value(lastOpenedAtUtc),
       sourceCount = Value(sourceCount);
  static Insertable<RecentProjectRow> custom({
    Expression<String>? id,
    Expression<String>? displayName,
    Expression<String>? projectPath,
    Expression<String>? thumbnailPath,
    Expression<DateTime>? lastOpenedAtUtc,
    Expression<int>? sourceCount,
    Expression<String>? processingState,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (displayName != null) 'display_name': displayName,
      if (projectPath != null) 'project_path': projectPath,
      if (thumbnailPath != null) 'thumbnail_path': thumbnailPath,
      if (lastOpenedAtUtc != null) 'last_opened_at_utc': lastOpenedAtUtc,
      if (sourceCount != null) 'source_count': sourceCount,
      if (processingState != null) 'processing_state': processingState,
      if (rowid != null) 'rowid': rowid,
    });
  }

  RecentProjectsCompanion copyWith({
    Value<String>? id,
    Value<String>? displayName,
    Value<String>? projectPath,
    Value<String?>? thumbnailPath,
    Value<DateTime>? lastOpenedAtUtc,
    Value<int>? sourceCount,
    Value<String>? processingState,
    Value<int>? rowid,
  }) {
    return RecentProjectsCompanion(
      id: id ?? this.id,
      displayName: displayName ?? this.displayName,
      projectPath: projectPath ?? this.projectPath,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      lastOpenedAtUtc: lastOpenedAtUtc ?? this.lastOpenedAtUtc,
      sourceCount: sourceCount ?? this.sourceCount,
      processingState: processingState ?? this.processingState,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (displayName.present) {
      map['display_name'] = Variable<String>(displayName.value);
    }
    if (projectPath.present) {
      map['project_path'] = Variable<String>(projectPath.value);
    }
    if (thumbnailPath.present) {
      map['thumbnail_path'] = Variable<String>(thumbnailPath.value);
    }
    if (lastOpenedAtUtc.present) {
      map['last_opened_at_utc'] = Variable<DateTime>(lastOpenedAtUtc.value);
    }
    if (sourceCount.present) {
      map['source_count'] = Variable<int>(sourceCount.value);
    }
    if (processingState.present) {
      map['processing_state'] = Variable<String>(processingState.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('RecentProjectsCompanion(')
          ..write('id: $id, ')
          ..write('displayName: $displayName, ')
          ..write('projectPath: $projectPath, ')
          ..write('thumbnailPath: $thumbnailPath, ')
          ..write('lastOpenedAtUtc: $lastOpenedAtUtc, ')
          ..write('sourceCount: $sourceCount, ')
          ..write('processingState: $processingState, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $StoredSettingsTable extends StoredSettings
    with TableInfo<$StoredSettingsTable, StoredSettingRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $StoredSettingsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _keyMeta = const VerificationMeta('key');
  @override
  late final GeneratedColumn<String> key = GeneratedColumn<String>(
    'key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _valueJsonMeta = const VerificationMeta(
    'valueJson',
  );
  @override
  late final GeneratedColumn<String> valueJson = GeneratedColumn<String>(
    'value_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [key, valueJson];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'stored_settings';
  @override
  VerificationContext validateIntegrity(
    Insertable<StoredSettingRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('key')) {
      context.handle(
        _keyMeta,
        key.isAcceptableOrUnknown(data['key']!, _keyMeta),
      );
    } else if (isInserting) {
      context.missing(_keyMeta);
    }
    if (data.containsKey('value_json')) {
      context.handle(
        _valueJsonMeta,
        valueJson.isAcceptableOrUnknown(data['value_json']!, _valueJsonMeta),
      );
    } else if (isInserting) {
      context.missing(_valueJsonMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {key};
  @override
  StoredSettingRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return StoredSettingRow(
      key: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}key'],
      )!,
      valueJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}value_json'],
      )!,
    );
  }

  @override
  $StoredSettingsTable createAlias(String alias) {
    return $StoredSettingsTable(attachedDatabase, alias);
  }
}

class StoredSettingRow extends DataClass
    implements Insertable<StoredSettingRow> {
  final String key;
  final String valueJson;
  const StoredSettingRow({required this.key, required this.valueJson});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['key'] = Variable<String>(key);
    map['value_json'] = Variable<String>(valueJson);
    return map;
  }

  StoredSettingsCompanion toCompanion(bool nullToAbsent) {
    return StoredSettingsCompanion(
      key: Value(key),
      valueJson: Value(valueJson),
    );
  }

  factory StoredSettingRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return StoredSettingRow(
      key: serializer.fromJson<String>(json['key']),
      valueJson: serializer.fromJson<String>(json['valueJson']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'key': serializer.toJson<String>(key),
      'valueJson': serializer.toJson<String>(valueJson),
    };
  }

  StoredSettingRow copyWith({String? key, String? valueJson}) =>
      StoredSettingRow(
        key: key ?? this.key,
        valueJson: valueJson ?? this.valueJson,
      );
  StoredSettingRow copyWithCompanion(StoredSettingsCompanion data) {
    return StoredSettingRow(
      key: data.key.present ? data.key.value : this.key,
      valueJson: data.valueJson.present ? data.valueJson.value : this.valueJson,
    );
  }

  @override
  String toString() {
    return (StringBuffer('StoredSettingRow(')
          ..write('key: $key, ')
          ..write('valueJson: $valueJson')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(key, valueJson);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StoredSettingRow &&
          other.key == this.key &&
          other.valueJson == this.valueJson);
}

class StoredSettingsCompanion extends UpdateCompanion<StoredSettingRow> {
  final Value<String> key;
  final Value<String> valueJson;
  final Value<int> rowid;
  const StoredSettingsCompanion({
    this.key = const Value.absent(),
    this.valueJson = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  StoredSettingsCompanion.insert({
    required String key,
    required String valueJson,
    this.rowid = const Value.absent(),
  }) : key = Value(key),
       valueJson = Value(valueJson);
  static Insertable<StoredSettingRow> custom({
    Expression<String>? key,
    Expression<String>? valueJson,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (key != null) 'key': key,
      if (valueJson != null) 'value_json': valueJson,
      if (rowid != null) 'rowid': rowid,
    });
  }

  StoredSettingsCompanion copyWith({
    Value<String>? key,
    Value<String>? valueJson,
    Value<int>? rowid,
  }) {
    return StoredSettingsCompanion(
      key: key ?? this.key,
      valueJson: valueJson ?? this.valueJson,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (key.present) {
      map['key'] = Variable<String>(key.value);
    }
    if (valueJson.present) {
      map['value_json'] = Variable<String>(valueJson.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('StoredSettingsCompanion(')
          ..write('key: $key, ')
          ..write('valueJson: $valueJson, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $WatchedFoldersTable extends WatchedFolders
    with TableInfo<$WatchedFoldersTable, WatchedFolderRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $WatchedFoldersTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _pathMeta = const VerificationMeta('path');
  @override
  late final GeneratedColumn<String> path = GeneratedColumn<String>(
    'path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _addedAtUtcMeta = const VerificationMeta(
    'addedAtUtc',
  );
  @override
  late final GeneratedColumn<DateTime> addedAtUtc = GeneratedColumn<DateTime>(
    'added_at_utc',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [path, addedAtUtc];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'watched_folders';
  @override
  VerificationContext validateIntegrity(
    Insertable<WatchedFolderRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('path')) {
      context.handle(
        _pathMeta,
        path.isAcceptableOrUnknown(data['path']!, _pathMeta),
      );
    } else if (isInserting) {
      context.missing(_pathMeta);
    }
    if (data.containsKey('added_at_utc')) {
      context.handle(
        _addedAtUtcMeta,
        addedAtUtc.isAcceptableOrUnknown(
          data['added_at_utc']!,
          _addedAtUtcMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_addedAtUtcMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {path};
  @override
  WatchedFolderRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return WatchedFolderRow(
      path: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}path'],
      )!,
      addedAtUtc: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}added_at_utc'],
      )!,
    );
  }

  @override
  $WatchedFoldersTable createAlias(String alias) {
    return $WatchedFoldersTable(attachedDatabase, alias);
  }
}

class WatchedFolderRow extends DataClass
    implements Insertable<WatchedFolderRow> {
  final String path;
  final DateTime addedAtUtc;
  const WatchedFolderRow({required this.path, required this.addedAtUtc});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['path'] = Variable<String>(path);
    map['added_at_utc'] = Variable<DateTime>(addedAtUtc);
    return map;
  }

  WatchedFoldersCompanion toCompanion(bool nullToAbsent) {
    return WatchedFoldersCompanion(
      path: Value(path),
      addedAtUtc: Value(addedAtUtc),
    );
  }

  factory WatchedFolderRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return WatchedFolderRow(
      path: serializer.fromJson<String>(json['path']),
      addedAtUtc: serializer.fromJson<DateTime>(json['addedAtUtc']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'path': serializer.toJson<String>(path),
      'addedAtUtc': serializer.toJson<DateTime>(addedAtUtc),
    };
  }

  WatchedFolderRow copyWith({String? path, DateTime? addedAtUtc}) =>
      WatchedFolderRow(
        path: path ?? this.path,
        addedAtUtc: addedAtUtc ?? this.addedAtUtc,
      );
  WatchedFolderRow copyWithCompanion(WatchedFoldersCompanion data) {
    return WatchedFolderRow(
      path: data.path.present ? data.path.value : this.path,
      addedAtUtc: data.addedAtUtc.present
          ? data.addedAtUtc.value
          : this.addedAtUtc,
    );
  }

  @override
  String toString() {
    return (StringBuffer('WatchedFolderRow(')
          ..write('path: $path, ')
          ..write('addedAtUtc: $addedAtUtc')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(path, addedAtUtc);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is WatchedFolderRow &&
          other.path == this.path &&
          other.addedAtUtc == this.addedAtUtc);
}

class WatchedFoldersCompanion extends UpdateCompanion<WatchedFolderRow> {
  final Value<String> path;
  final Value<DateTime> addedAtUtc;
  final Value<int> rowid;
  const WatchedFoldersCompanion({
    this.path = const Value.absent(),
    this.addedAtUtc = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  WatchedFoldersCompanion.insert({
    required String path,
    required DateTime addedAtUtc,
    this.rowid = const Value.absent(),
  }) : path = Value(path),
       addedAtUtc = Value(addedAtUtc);
  static Insertable<WatchedFolderRow> custom({
    Expression<String>? path,
    Expression<DateTime>? addedAtUtc,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (path != null) 'path': path,
      if (addedAtUtc != null) 'added_at_utc': addedAtUtc,
      if (rowid != null) 'rowid': rowid,
    });
  }

  WatchedFoldersCompanion copyWith({
    Value<String>? path,
    Value<DateTime>? addedAtUtc,
    Value<int>? rowid,
  }) {
    return WatchedFoldersCompanion(
      path: path ?? this.path,
      addedAtUtc: addedAtUtc ?? this.addedAtUtc,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (path.present) {
      map['path'] = Variable<String>(path.value);
    }
    if (addedAtUtc.present) {
      map['added_at_utc'] = Variable<DateTime>(addedAtUtc.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('WatchedFoldersCompanion(')
          ..write('path: $path, ')
          ..write('addedAtUtc: $addedAtUtc, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $ExportPresetsTable extends ExportPresets
    with TableInfo<$ExportPresetsTable, ExportPresetRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ExportPresetsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _formatMeta = const VerificationMeta('format');
  @override
  late final GeneratedColumn<String> format = GeneratedColumn<String>(
    'format',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _qualityMeta = const VerificationMeta(
    'quality',
  );
  @override
  late final GeneratedColumn<int> quality = GeneratedColumn<int>(
    'quality',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _maxDimensionMeta = const VerificationMeta(
    'maxDimension',
  );
  @override
  late final GeneratedColumn<int> maxDimension = GeneratedColumn<int>(
    'max_dimension',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _sliceHeightMeta = const VerificationMeta(
    'sliceHeight',
  );
  @override
  late final GeneratedColumn<int> sliceHeight = GeneratedColumn<int>(
    'slice_height',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _includeBordersMeta = const VerificationMeta(
    'includeBorders',
  );
  @override
  late final GeneratedColumn<bool> includeBorders = GeneratedColumn<bool>(
    'include_borders',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("include_borders" IN (0, 1))',
    ),
  );
  static const VerificationMeta _flattenAnnotationsMeta =
      const VerificationMeta('flattenAnnotations');
  @override
  late final GeneratedColumn<bool> flattenAnnotations = GeneratedColumn<bool>(
    'flatten_annotations',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("flatten_annotations" IN (0, 1))',
    ),
  );
  static const VerificationMeta _createdAtUtcMeta = const VerificationMeta(
    'createdAtUtc',
  );
  @override
  late final GeneratedColumn<DateTime> createdAtUtc = GeneratedColumn<DateTime>(
    'created_at_utc',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    name,
    format,
    quality,
    maxDimension,
    sliceHeight,
    includeBorders,
    flattenAnnotations,
    createdAtUtc,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'export_presets';
  @override
  VerificationContext validateIntegrity(
    Insertable<ExportPresetRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('format')) {
      context.handle(
        _formatMeta,
        format.isAcceptableOrUnknown(data['format']!, _formatMeta),
      );
    } else if (isInserting) {
      context.missing(_formatMeta);
    }
    if (data.containsKey('quality')) {
      context.handle(
        _qualityMeta,
        quality.isAcceptableOrUnknown(data['quality']!, _qualityMeta),
      );
    }
    if (data.containsKey('max_dimension')) {
      context.handle(
        _maxDimensionMeta,
        maxDimension.isAcceptableOrUnknown(
          data['max_dimension']!,
          _maxDimensionMeta,
        ),
      );
    }
    if (data.containsKey('slice_height')) {
      context.handle(
        _sliceHeightMeta,
        sliceHeight.isAcceptableOrUnknown(
          data['slice_height']!,
          _sliceHeightMeta,
        ),
      );
    }
    if (data.containsKey('include_borders')) {
      context.handle(
        _includeBordersMeta,
        includeBorders.isAcceptableOrUnknown(
          data['include_borders']!,
          _includeBordersMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_includeBordersMeta);
    }
    if (data.containsKey('flatten_annotations')) {
      context.handle(
        _flattenAnnotationsMeta,
        flattenAnnotations.isAcceptableOrUnknown(
          data['flatten_annotations']!,
          _flattenAnnotationsMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_flattenAnnotationsMeta);
    }
    if (data.containsKey('created_at_utc')) {
      context.handle(
        _createdAtUtcMeta,
        createdAtUtc.isAcceptableOrUnknown(
          data['created_at_utc']!,
          _createdAtUtcMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_createdAtUtcMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  ExportPresetRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ExportPresetRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      format: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}format'],
      )!,
      quality: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}quality'],
      ),
      maxDimension: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}max_dimension'],
      ),
      sliceHeight: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}slice_height'],
      ),
      includeBorders: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}include_borders'],
      )!,
      flattenAnnotations: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}flatten_annotations'],
      )!,
      createdAtUtc: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at_utc'],
      )!,
    );
  }

  @override
  $ExportPresetsTable createAlias(String alias) {
    return $ExportPresetsTable(attachedDatabase, alias);
  }
}

class ExportPresetRow extends DataClass implements Insertable<ExportPresetRow> {
  final String id;
  final String name;
  final String format;
  final int? quality;
  final int? maxDimension;
  final int? sliceHeight;
  final bool includeBorders;
  final bool flattenAnnotations;
  final DateTime createdAtUtc;
  const ExportPresetRow({
    required this.id,
    required this.name,
    required this.format,
    this.quality,
    this.maxDimension,
    this.sliceHeight,
    required this.includeBorders,
    required this.flattenAnnotations,
    required this.createdAtUtc,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['name'] = Variable<String>(name);
    map['format'] = Variable<String>(format);
    if (!nullToAbsent || quality != null) {
      map['quality'] = Variable<int>(quality);
    }
    if (!nullToAbsent || maxDimension != null) {
      map['max_dimension'] = Variable<int>(maxDimension);
    }
    if (!nullToAbsent || sliceHeight != null) {
      map['slice_height'] = Variable<int>(sliceHeight);
    }
    map['include_borders'] = Variable<bool>(includeBorders);
    map['flatten_annotations'] = Variable<bool>(flattenAnnotations);
    map['created_at_utc'] = Variable<DateTime>(createdAtUtc);
    return map;
  }

  ExportPresetsCompanion toCompanion(bool nullToAbsent) {
    return ExportPresetsCompanion(
      id: Value(id),
      name: Value(name),
      format: Value(format),
      quality: quality == null && nullToAbsent
          ? const Value.absent()
          : Value(quality),
      maxDimension: maxDimension == null && nullToAbsent
          ? const Value.absent()
          : Value(maxDimension),
      sliceHeight: sliceHeight == null && nullToAbsent
          ? const Value.absent()
          : Value(sliceHeight),
      includeBorders: Value(includeBorders),
      flattenAnnotations: Value(flattenAnnotations),
      createdAtUtc: Value(createdAtUtc),
    );
  }

  factory ExportPresetRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ExportPresetRow(
      id: serializer.fromJson<String>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      format: serializer.fromJson<String>(json['format']),
      quality: serializer.fromJson<int?>(json['quality']),
      maxDimension: serializer.fromJson<int?>(json['maxDimension']),
      sliceHeight: serializer.fromJson<int?>(json['sliceHeight']),
      includeBorders: serializer.fromJson<bool>(json['includeBorders']),
      flattenAnnotations: serializer.fromJson<bool>(json['flattenAnnotations']),
      createdAtUtc: serializer.fromJson<DateTime>(json['createdAtUtc']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'name': serializer.toJson<String>(name),
      'format': serializer.toJson<String>(format),
      'quality': serializer.toJson<int?>(quality),
      'maxDimension': serializer.toJson<int?>(maxDimension),
      'sliceHeight': serializer.toJson<int?>(sliceHeight),
      'includeBorders': serializer.toJson<bool>(includeBorders),
      'flattenAnnotations': serializer.toJson<bool>(flattenAnnotations),
      'createdAtUtc': serializer.toJson<DateTime>(createdAtUtc),
    };
  }

  ExportPresetRow copyWith({
    String? id,
    String? name,
    String? format,
    Value<int?> quality = const Value.absent(),
    Value<int?> maxDimension = const Value.absent(),
    Value<int?> sliceHeight = const Value.absent(),
    bool? includeBorders,
    bool? flattenAnnotations,
    DateTime? createdAtUtc,
  }) => ExportPresetRow(
    id: id ?? this.id,
    name: name ?? this.name,
    format: format ?? this.format,
    quality: quality.present ? quality.value : this.quality,
    maxDimension: maxDimension.present ? maxDimension.value : this.maxDimension,
    sliceHeight: sliceHeight.present ? sliceHeight.value : this.sliceHeight,
    includeBorders: includeBorders ?? this.includeBorders,
    flattenAnnotations: flattenAnnotations ?? this.flattenAnnotations,
    createdAtUtc: createdAtUtc ?? this.createdAtUtc,
  );
  ExportPresetRow copyWithCompanion(ExportPresetsCompanion data) {
    return ExportPresetRow(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      format: data.format.present ? data.format.value : this.format,
      quality: data.quality.present ? data.quality.value : this.quality,
      maxDimension: data.maxDimension.present
          ? data.maxDimension.value
          : this.maxDimension,
      sliceHeight: data.sliceHeight.present
          ? data.sliceHeight.value
          : this.sliceHeight,
      includeBorders: data.includeBorders.present
          ? data.includeBorders.value
          : this.includeBorders,
      flattenAnnotations: data.flattenAnnotations.present
          ? data.flattenAnnotations.value
          : this.flattenAnnotations,
      createdAtUtc: data.createdAtUtc.present
          ? data.createdAtUtc.value
          : this.createdAtUtc,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ExportPresetRow(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('format: $format, ')
          ..write('quality: $quality, ')
          ..write('maxDimension: $maxDimension, ')
          ..write('sliceHeight: $sliceHeight, ')
          ..write('includeBorders: $includeBorders, ')
          ..write('flattenAnnotations: $flattenAnnotations, ')
          ..write('createdAtUtc: $createdAtUtc')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    format,
    quality,
    maxDimension,
    sliceHeight,
    includeBorders,
    flattenAnnotations,
    createdAtUtc,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ExportPresetRow &&
          other.id == this.id &&
          other.name == this.name &&
          other.format == this.format &&
          other.quality == this.quality &&
          other.maxDimension == this.maxDimension &&
          other.sliceHeight == this.sliceHeight &&
          other.includeBorders == this.includeBorders &&
          other.flattenAnnotations == this.flattenAnnotations &&
          other.createdAtUtc == this.createdAtUtc);
}

class ExportPresetsCompanion extends UpdateCompanion<ExportPresetRow> {
  final Value<String> id;
  final Value<String> name;
  final Value<String> format;
  final Value<int?> quality;
  final Value<int?> maxDimension;
  final Value<int?> sliceHeight;
  final Value<bool> includeBorders;
  final Value<bool> flattenAnnotations;
  final Value<DateTime> createdAtUtc;
  final Value<int> rowid;
  const ExportPresetsCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.format = const Value.absent(),
    this.quality = const Value.absent(),
    this.maxDimension = const Value.absent(),
    this.sliceHeight = const Value.absent(),
    this.includeBorders = const Value.absent(),
    this.flattenAnnotations = const Value.absent(),
    this.createdAtUtc = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ExportPresetsCompanion.insert({
    required String id,
    required String name,
    required String format,
    this.quality = const Value.absent(),
    this.maxDimension = const Value.absent(),
    this.sliceHeight = const Value.absent(),
    required bool includeBorders,
    required bool flattenAnnotations,
    required DateTime createdAtUtc,
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       name = Value(name),
       format = Value(format),
       includeBorders = Value(includeBorders),
       flattenAnnotations = Value(flattenAnnotations),
       createdAtUtc = Value(createdAtUtc);
  static Insertable<ExportPresetRow> custom({
    Expression<String>? id,
    Expression<String>? name,
    Expression<String>? format,
    Expression<int>? quality,
    Expression<int>? maxDimension,
    Expression<int>? sliceHeight,
    Expression<bool>? includeBorders,
    Expression<bool>? flattenAnnotations,
    Expression<DateTime>? createdAtUtc,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (format != null) 'format': format,
      if (quality != null) 'quality': quality,
      if (maxDimension != null) 'max_dimension': maxDimension,
      if (sliceHeight != null) 'slice_height': sliceHeight,
      if (includeBorders != null) 'include_borders': includeBorders,
      if (flattenAnnotations != null) 'flatten_annotations': flattenAnnotations,
      if (createdAtUtc != null) 'created_at_utc': createdAtUtc,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ExportPresetsCompanion copyWith({
    Value<String>? id,
    Value<String>? name,
    Value<String>? format,
    Value<int?>? quality,
    Value<int?>? maxDimension,
    Value<int?>? sliceHeight,
    Value<bool>? includeBorders,
    Value<bool>? flattenAnnotations,
    Value<DateTime>? createdAtUtc,
    Value<int>? rowid,
  }) {
    return ExportPresetsCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      format: format ?? this.format,
      quality: quality ?? this.quality,
      maxDimension: maxDimension ?? this.maxDimension,
      sliceHeight: sliceHeight ?? this.sliceHeight,
      includeBorders: includeBorders ?? this.includeBorders,
      flattenAnnotations: flattenAnnotations ?? this.flattenAnnotations,
      createdAtUtc: createdAtUtc ?? this.createdAtUtc,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (format.present) {
      map['format'] = Variable<String>(format.value);
    }
    if (quality.present) {
      map['quality'] = Variable<int>(quality.value);
    }
    if (maxDimension.present) {
      map['max_dimension'] = Variable<int>(maxDimension.value);
    }
    if (sliceHeight.present) {
      map['slice_height'] = Variable<int>(sliceHeight.value);
    }
    if (includeBorders.present) {
      map['include_borders'] = Variable<bool>(includeBorders.value);
    }
    if (flattenAnnotations.present) {
      map['flatten_annotations'] = Variable<bool>(flattenAnnotations.value);
    }
    if (createdAtUtc.present) {
      map['created_at_utc'] = Variable<DateTime>(createdAtUtc.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ExportPresetsCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('format: $format, ')
          ..write('quality: $quality, ')
          ..write('maxDimension: $maxDimension, ')
          ..write('sliceHeight: $sliceHeight, ')
          ..write('includeBorders: $includeBorders, ')
          ..write('flattenAnnotations: $flattenAnnotations, ')
          ..write('createdAtUtc: $createdAtUtc, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppIndexDatabase extends GeneratedDatabase {
  _$AppIndexDatabase(QueryExecutor e) : super(e);
  $AppIndexDatabaseManager get managers => $AppIndexDatabaseManager(this);
  late final $RecentProjectsTable recentProjects = $RecentProjectsTable(this);
  late final $StoredSettingsTable storedSettings = $StoredSettingsTable(this);
  late final $WatchedFoldersTable watchedFolders = $WatchedFoldersTable(this);
  late final $ExportPresetsTable exportPresets = $ExportPresetsTable(this);
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    recentProjects,
    storedSettings,
    watchedFolders,
    exportPresets,
  ];
}

typedef $$RecentProjectsTableCreateCompanionBuilder =
    RecentProjectsCompanion Function({
      required String id,
      required String displayName,
      required String projectPath,
      Value<String?> thumbnailPath,
      required DateTime lastOpenedAtUtc,
      required int sourceCount,
      Value<String> processingState,
      Value<int> rowid,
    });
typedef $$RecentProjectsTableUpdateCompanionBuilder =
    RecentProjectsCompanion Function({
      Value<String> id,
      Value<String> displayName,
      Value<String> projectPath,
      Value<String?> thumbnailPath,
      Value<DateTime> lastOpenedAtUtc,
      Value<int> sourceCount,
      Value<String> processingState,
      Value<int> rowid,
    });

class $$RecentProjectsTableFilterComposer
    extends Composer<_$AppIndexDatabase, $RecentProjectsTable> {
  $$RecentProjectsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get displayName => $composableBuilder(
    column: $table.displayName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get projectPath => $composableBuilder(
    column: $table.projectPath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get thumbnailPath => $composableBuilder(
    column: $table.thumbnailPath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get lastOpenedAtUtc => $composableBuilder(
    column: $table.lastOpenedAtUtc,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get sourceCount => $composableBuilder(
    column: $table.sourceCount,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get processingState => $composableBuilder(
    column: $table.processingState,
    builder: (column) => ColumnFilters(column),
  );
}

class $$RecentProjectsTableOrderingComposer
    extends Composer<_$AppIndexDatabase, $RecentProjectsTable> {
  $$RecentProjectsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get displayName => $composableBuilder(
    column: $table.displayName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get projectPath => $composableBuilder(
    column: $table.projectPath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get thumbnailPath => $composableBuilder(
    column: $table.thumbnailPath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get lastOpenedAtUtc => $composableBuilder(
    column: $table.lastOpenedAtUtc,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get sourceCount => $composableBuilder(
    column: $table.sourceCount,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get processingState => $composableBuilder(
    column: $table.processingState,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$RecentProjectsTableAnnotationComposer
    extends Composer<_$AppIndexDatabase, $RecentProjectsTable> {
  $$RecentProjectsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get displayName => $composableBuilder(
    column: $table.displayName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get projectPath => $composableBuilder(
    column: $table.projectPath,
    builder: (column) => column,
  );

  GeneratedColumn<String> get thumbnailPath => $composableBuilder(
    column: $table.thumbnailPath,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get lastOpenedAtUtc => $composableBuilder(
    column: $table.lastOpenedAtUtc,
    builder: (column) => column,
  );

  GeneratedColumn<int> get sourceCount => $composableBuilder(
    column: $table.sourceCount,
    builder: (column) => column,
  );

  GeneratedColumn<String> get processingState => $composableBuilder(
    column: $table.processingState,
    builder: (column) => column,
  );
}

class $$RecentProjectsTableTableManager
    extends
        RootTableManager<
          _$AppIndexDatabase,
          $RecentProjectsTable,
          RecentProjectRow,
          $$RecentProjectsTableFilterComposer,
          $$RecentProjectsTableOrderingComposer,
          $$RecentProjectsTableAnnotationComposer,
          $$RecentProjectsTableCreateCompanionBuilder,
          $$RecentProjectsTableUpdateCompanionBuilder,
          (
            RecentProjectRow,
            BaseReferences<
              _$AppIndexDatabase,
              $RecentProjectsTable,
              RecentProjectRow
            >,
          ),
          RecentProjectRow,
          PrefetchHooks Function()
        > {
  $$RecentProjectsTableTableManager(
    _$AppIndexDatabase db,
    $RecentProjectsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$RecentProjectsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$RecentProjectsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$RecentProjectsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> displayName = const Value.absent(),
                Value<String> projectPath = const Value.absent(),
                Value<String?> thumbnailPath = const Value.absent(),
                Value<DateTime> lastOpenedAtUtc = const Value.absent(),
                Value<int> sourceCount = const Value.absent(),
                Value<String> processingState = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => RecentProjectsCompanion(
                id: id,
                displayName: displayName,
                projectPath: projectPath,
                thumbnailPath: thumbnailPath,
                lastOpenedAtUtc: lastOpenedAtUtc,
                sourceCount: sourceCount,
                processingState: processingState,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String displayName,
                required String projectPath,
                Value<String?> thumbnailPath = const Value.absent(),
                required DateTime lastOpenedAtUtc,
                required int sourceCount,
                Value<String> processingState = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => RecentProjectsCompanion.insert(
                id: id,
                displayName: displayName,
                projectPath: projectPath,
                thumbnailPath: thumbnailPath,
                lastOpenedAtUtc: lastOpenedAtUtc,
                sourceCount: sourceCount,
                processingState: processingState,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$RecentProjectsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppIndexDatabase,
      $RecentProjectsTable,
      RecentProjectRow,
      $$RecentProjectsTableFilterComposer,
      $$RecentProjectsTableOrderingComposer,
      $$RecentProjectsTableAnnotationComposer,
      $$RecentProjectsTableCreateCompanionBuilder,
      $$RecentProjectsTableUpdateCompanionBuilder,
      (
        RecentProjectRow,
        BaseReferences<
          _$AppIndexDatabase,
          $RecentProjectsTable,
          RecentProjectRow
        >,
      ),
      RecentProjectRow,
      PrefetchHooks Function()
    >;
typedef $$StoredSettingsTableCreateCompanionBuilder =
    StoredSettingsCompanion Function({
      required String key,
      required String valueJson,
      Value<int> rowid,
    });
typedef $$StoredSettingsTableUpdateCompanionBuilder =
    StoredSettingsCompanion Function({
      Value<String> key,
      Value<String> valueJson,
      Value<int> rowid,
    });

class $$StoredSettingsTableFilterComposer
    extends Composer<_$AppIndexDatabase, $StoredSettingsTable> {
  $$StoredSettingsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get valueJson => $composableBuilder(
    column: $table.valueJson,
    builder: (column) => ColumnFilters(column),
  );
}

class $$StoredSettingsTableOrderingComposer
    extends Composer<_$AppIndexDatabase, $StoredSettingsTable> {
  $$StoredSettingsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get valueJson => $composableBuilder(
    column: $table.valueJson,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$StoredSettingsTableAnnotationComposer
    extends Composer<_$AppIndexDatabase, $StoredSettingsTable> {
  $$StoredSettingsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get key =>
      $composableBuilder(column: $table.key, builder: (column) => column);

  GeneratedColumn<String> get valueJson =>
      $composableBuilder(column: $table.valueJson, builder: (column) => column);
}

class $$StoredSettingsTableTableManager
    extends
        RootTableManager<
          _$AppIndexDatabase,
          $StoredSettingsTable,
          StoredSettingRow,
          $$StoredSettingsTableFilterComposer,
          $$StoredSettingsTableOrderingComposer,
          $$StoredSettingsTableAnnotationComposer,
          $$StoredSettingsTableCreateCompanionBuilder,
          $$StoredSettingsTableUpdateCompanionBuilder,
          (
            StoredSettingRow,
            BaseReferences<
              _$AppIndexDatabase,
              $StoredSettingsTable,
              StoredSettingRow
            >,
          ),
          StoredSettingRow,
          PrefetchHooks Function()
        > {
  $$StoredSettingsTableTableManager(
    _$AppIndexDatabase db,
    $StoredSettingsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$StoredSettingsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$StoredSettingsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$StoredSettingsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> key = const Value.absent(),
                Value<String> valueJson = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => StoredSettingsCompanion(
                key: key,
                valueJson: valueJson,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String key,
                required String valueJson,
                Value<int> rowid = const Value.absent(),
              }) => StoredSettingsCompanion.insert(
                key: key,
                valueJson: valueJson,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$StoredSettingsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppIndexDatabase,
      $StoredSettingsTable,
      StoredSettingRow,
      $$StoredSettingsTableFilterComposer,
      $$StoredSettingsTableOrderingComposer,
      $$StoredSettingsTableAnnotationComposer,
      $$StoredSettingsTableCreateCompanionBuilder,
      $$StoredSettingsTableUpdateCompanionBuilder,
      (
        StoredSettingRow,
        BaseReferences<
          _$AppIndexDatabase,
          $StoredSettingsTable,
          StoredSettingRow
        >,
      ),
      StoredSettingRow,
      PrefetchHooks Function()
    >;
typedef $$WatchedFoldersTableCreateCompanionBuilder =
    WatchedFoldersCompanion Function({
      required String path,
      required DateTime addedAtUtc,
      Value<int> rowid,
    });
typedef $$WatchedFoldersTableUpdateCompanionBuilder =
    WatchedFoldersCompanion Function({
      Value<String> path,
      Value<DateTime> addedAtUtc,
      Value<int> rowid,
    });

class $$WatchedFoldersTableFilterComposer
    extends Composer<_$AppIndexDatabase, $WatchedFoldersTable> {
  $$WatchedFoldersTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get path => $composableBuilder(
    column: $table.path,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get addedAtUtc => $composableBuilder(
    column: $table.addedAtUtc,
    builder: (column) => ColumnFilters(column),
  );
}

class $$WatchedFoldersTableOrderingComposer
    extends Composer<_$AppIndexDatabase, $WatchedFoldersTable> {
  $$WatchedFoldersTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get path => $composableBuilder(
    column: $table.path,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get addedAtUtc => $composableBuilder(
    column: $table.addedAtUtc,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$WatchedFoldersTableAnnotationComposer
    extends Composer<_$AppIndexDatabase, $WatchedFoldersTable> {
  $$WatchedFoldersTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get path =>
      $composableBuilder(column: $table.path, builder: (column) => column);

  GeneratedColumn<DateTime> get addedAtUtc => $composableBuilder(
    column: $table.addedAtUtc,
    builder: (column) => column,
  );
}

class $$WatchedFoldersTableTableManager
    extends
        RootTableManager<
          _$AppIndexDatabase,
          $WatchedFoldersTable,
          WatchedFolderRow,
          $$WatchedFoldersTableFilterComposer,
          $$WatchedFoldersTableOrderingComposer,
          $$WatchedFoldersTableAnnotationComposer,
          $$WatchedFoldersTableCreateCompanionBuilder,
          $$WatchedFoldersTableUpdateCompanionBuilder,
          (
            WatchedFolderRow,
            BaseReferences<
              _$AppIndexDatabase,
              $WatchedFoldersTable,
              WatchedFolderRow
            >,
          ),
          WatchedFolderRow,
          PrefetchHooks Function()
        > {
  $$WatchedFoldersTableTableManager(
    _$AppIndexDatabase db,
    $WatchedFoldersTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$WatchedFoldersTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$WatchedFoldersTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$WatchedFoldersTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> path = const Value.absent(),
                Value<DateTime> addedAtUtc = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => WatchedFoldersCompanion(
                path: path,
                addedAtUtc: addedAtUtc,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String path,
                required DateTime addedAtUtc,
                Value<int> rowid = const Value.absent(),
              }) => WatchedFoldersCompanion.insert(
                path: path,
                addedAtUtc: addedAtUtc,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$WatchedFoldersTableProcessedTableManager =
    ProcessedTableManager<
      _$AppIndexDatabase,
      $WatchedFoldersTable,
      WatchedFolderRow,
      $$WatchedFoldersTableFilterComposer,
      $$WatchedFoldersTableOrderingComposer,
      $$WatchedFoldersTableAnnotationComposer,
      $$WatchedFoldersTableCreateCompanionBuilder,
      $$WatchedFoldersTableUpdateCompanionBuilder,
      (
        WatchedFolderRow,
        BaseReferences<
          _$AppIndexDatabase,
          $WatchedFoldersTable,
          WatchedFolderRow
        >,
      ),
      WatchedFolderRow,
      PrefetchHooks Function()
    >;
typedef $$ExportPresetsTableCreateCompanionBuilder =
    ExportPresetsCompanion Function({
      required String id,
      required String name,
      required String format,
      Value<int?> quality,
      Value<int?> maxDimension,
      Value<int?> sliceHeight,
      required bool includeBorders,
      required bool flattenAnnotations,
      required DateTime createdAtUtc,
      Value<int> rowid,
    });
typedef $$ExportPresetsTableUpdateCompanionBuilder =
    ExportPresetsCompanion Function({
      Value<String> id,
      Value<String> name,
      Value<String> format,
      Value<int?> quality,
      Value<int?> maxDimension,
      Value<int?> sliceHeight,
      Value<bool> includeBorders,
      Value<bool> flattenAnnotations,
      Value<DateTime> createdAtUtc,
      Value<int> rowid,
    });

class $$ExportPresetsTableFilterComposer
    extends Composer<_$AppIndexDatabase, $ExportPresetsTable> {
  $$ExportPresetsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get format => $composableBuilder(
    column: $table.format,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get quality => $composableBuilder(
    column: $table.quality,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get maxDimension => $composableBuilder(
    column: $table.maxDimension,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get sliceHeight => $composableBuilder(
    column: $table.sliceHeight,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get includeBorders => $composableBuilder(
    column: $table.includeBorders,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get flattenAnnotations => $composableBuilder(
    column: $table.flattenAnnotations,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAtUtc => $composableBuilder(
    column: $table.createdAtUtc,
    builder: (column) => ColumnFilters(column),
  );
}

class $$ExportPresetsTableOrderingComposer
    extends Composer<_$AppIndexDatabase, $ExportPresetsTable> {
  $$ExportPresetsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get format => $composableBuilder(
    column: $table.format,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get quality => $composableBuilder(
    column: $table.quality,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get maxDimension => $composableBuilder(
    column: $table.maxDimension,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get sliceHeight => $composableBuilder(
    column: $table.sliceHeight,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get includeBorders => $composableBuilder(
    column: $table.includeBorders,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get flattenAnnotations => $composableBuilder(
    column: $table.flattenAnnotations,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAtUtc => $composableBuilder(
    column: $table.createdAtUtc,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$ExportPresetsTableAnnotationComposer
    extends Composer<_$AppIndexDatabase, $ExportPresetsTable> {
  $$ExportPresetsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get format =>
      $composableBuilder(column: $table.format, builder: (column) => column);

  GeneratedColumn<int> get quality =>
      $composableBuilder(column: $table.quality, builder: (column) => column);

  GeneratedColumn<int> get maxDimension => $composableBuilder(
    column: $table.maxDimension,
    builder: (column) => column,
  );

  GeneratedColumn<int> get sliceHeight => $composableBuilder(
    column: $table.sliceHeight,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get includeBorders => $composableBuilder(
    column: $table.includeBorders,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get flattenAnnotations => $composableBuilder(
    column: $table.flattenAnnotations,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get createdAtUtc => $composableBuilder(
    column: $table.createdAtUtc,
    builder: (column) => column,
  );
}

class $$ExportPresetsTableTableManager
    extends
        RootTableManager<
          _$AppIndexDatabase,
          $ExportPresetsTable,
          ExportPresetRow,
          $$ExportPresetsTableFilterComposer,
          $$ExportPresetsTableOrderingComposer,
          $$ExportPresetsTableAnnotationComposer,
          $$ExportPresetsTableCreateCompanionBuilder,
          $$ExportPresetsTableUpdateCompanionBuilder,
          (
            ExportPresetRow,
            BaseReferences<
              _$AppIndexDatabase,
              $ExportPresetsTable,
              ExportPresetRow
            >,
          ),
          ExportPresetRow,
          PrefetchHooks Function()
        > {
  $$ExportPresetsTableTableManager(
    _$AppIndexDatabase db,
    $ExportPresetsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ExportPresetsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ExportPresetsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ExportPresetsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> format = const Value.absent(),
                Value<int?> quality = const Value.absent(),
                Value<int?> maxDimension = const Value.absent(),
                Value<int?> sliceHeight = const Value.absent(),
                Value<bool> includeBorders = const Value.absent(),
                Value<bool> flattenAnnotations = const Value.absent(),
                Value<DateTime> createdAtUtc = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => ExportPresetsCompanion(
                id: id,
                name: name,
                format: format,
                quality: quality,
                maxDimension: maxDimension,
                sliceHeight: sliceHeight,
                includeBorders: includeBorders,
                flattenAnnotations: flattenAnnotations,
                createdAtUtc: createdAtUtc,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String name,
                required String format,
                Value<int?> quality = const Value.absent(),
                Value<int?> maxDimension = const Value.absent(),
                Value<int?> sliceHeight = const Value.absent(),
                required bool includeBorders,
                required bool flattenAnnotations,
                required DateTime createdAtUtc,
                Value<int> rowid = const Value.absent(),
              }) => ExportPresetsCompanion.insert(
                id: id,
                name: name,
                format: format,
                quality: quality,
                maxDimension: maxDimension,
                sliceHeight: sliceHeight,
                includeBorders: includeBorders,
                flattenAnnotations: flattenAnnotations,
                createdAtUtc: createdAtUtc,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$ExportPresetsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppIndexDatabase,
      $ExportPresetsTable,
      ExportPresetRow,
      $$ExportPresetsTableFilterComposer,
      $$ExportPresetsTableOrderingComposer,
      $$ExportPresetsTableAnnotationComposer,
      $$ExportPresetsTableCreateCompanionBuilder,
      $$ExportPresetsTableUpdateCompanionBuilder,
      (
        ExportPresetRow,
        BaseReferences<
          _$AppIndexDatabase,
          $ExportPresetsTable,
          ExportPresetRow
        >,
      ),
      ExportPresetRow,
      PrefetchHooks Function()
    >;

class $AppIndexDatabaseManager {
  final _$AppIndexDatabase _db;
  $AppIndexDatabaseManager(this._db);
  $$RecentProjectsTableTableManager get recentProjects =>
      $$RecentProjectsTableTableManager(_db, _db.recentProjects);
  $$StoredSettingsTableTableManager get storedSettings =>
      $$StoredSettingsTableTableManager(_db, _db.storedSettings);
  $$WatchedFoldersTableTableManager get watchedFolders =>
      $$WatchedFoldersTableTableManager(_db, _db.watchedFolders);
  $$ExportPresetsTableTableManager get exportPresets =>
      $$ExportPresetsTableTableManager(_db, _db.exportPresets);
}

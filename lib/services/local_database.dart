import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Offline-first SQLite storage for QSO logs, QSL cards, address-book data,
/// pending server mutations, and print jobs.
class LocalDatabase {
  LocalDatabase._(this._database);

  Database _database;
  static const _databaseName = 'qsl_manager_offline.db';

  static Future<LocalDatabase> open() async {
    final root = await getDatabasesPath();
    final database = await _openDatabaseAt(p.join(root, _databaseName));
    return LocalDatabase._(database);
  }

  static Future<Database> _openDatabaseAt(String databasePath) {
    return openDatabase(
      databasePath,
      version: 1,
      onCreate: (database, version) async {
        await database.execute('''
          CREATE TABLE records (
            entity TEXT NOT NULL,
            record_id TEXT NOT NULL,
            payload TEXT NOT NULL,
            updated_at TEXT NOT NULL DEFAULT '',
            PRIMARY KEY (entity, record_id)
          )
        ''');
        await database.execute('CREATE INDEX idx_records_entity ON records(entity)');
        await database.execute('''
          CREATE TABLE pending_changes (
            change_id TEXT PRIMARY KEY,
            entity TEXT NOT NULL,
            operation TEXT NOT NULL,
            payload TEXT NOT NULL,
            base_payload TEXT,
            created_at TEXT NOT NULL
          )
        ''');
        await database.execute('''
          CREATE TABLE print_jobs (
            client_job_id TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            created_at TEXT NOT NULL,
            synced INTEGER NOT NULL DEFAULT 0,
            server_id INTEGER
          )
        ''');
        await database.execute('''
          CREATE TABLE sync_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
      },
    );
  }

  static const List<String> _portableEntities = [
    'logs',
    'qsl_cards',
    'qsl_log_link',
    'callsigns',
    'notes',
    'addresses',
    'sender_default',
    'qsl_serial_counter',
    'print_queue',
  ];

  Map<String, dynamic> _encodePortableEntity(List<Map<String, dynamic>> rows) {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(rows)));
    return <String, dynamic>{
      'encoding': 'base64-json',
      'byte_length': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
      'record_count': rows.length,
      'data': base64Encode(bytes),
    };
  }

  List<Map<String, dynamic>> _decodePortableEntity(dynamic entry, String name) {
    if (entry is! Map || entry['encoding'] != 'base64-json' || entry['data'] is! String) {
      throw FormatException('备份缺少有效的 $name 数据段');
    }
    late final Uint8List bytes;
    try {
      bytes = Uint8List.fromList(base64Decode(entry['data'].toString()));
    } catch (_) {
      throw FormatException('$name 的 Base64 数据无效');
    }
    if (bytes.length != int.tryParse(entry['byte_length'].toString())) {
      throw FormatException('$name 的文件长度校验失败');
    }
    if (sha256.convert(bytes).toString() != entry['sha256'].toString().toLowerCase()) {
      throw FormatException('$name 的 SHA-256 校验失败');
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw FormatException('$name 不是有效的 JSON 数据');
    }
    if (decoded is! List || decoded.any((row) => row is! Map)) {
      throw FormatException('$name 必须是记录数组');
    }
    if (decoded.length != int.tryParse(entry['record_count'].toString())) {
      throw FormatException('$name 的记录数量与清单不一致');
    }
    return decoded.map((row) => Map<String, dynamic>.from(row as Map)).toList(growable: false);
  }

  /// Export the same platform-independent logical database format as the web server.
  /// A mobile export declares `scope=cache`, because offline caches may be partial.
  Future<Uint8List> exportPack({Map<String, dynamic> settings = const {}}) async {
    final data = <String, dynamic>{};
    for (final entity in _portableEntities.where((value) => value != 'print_queue')) {
      data[entity] = await listRecords(entity);
    }

    final printRows = await _database.query('print_jobs', orderBy: 'created_at ASC');
    data['print_queue'] = printRows.map((row) {
      final payload = _decodeMap(row['payload']);
      final preservedState = payload['_qsl_pack_delivery_state']?.toString();
      return <String, dynamic>{
        'client_job_id': row['client_job_id'],
        'payload': payload,
        'created_at': row['created_at'],
        'delivery_state': (row['synced'] == 1)
            ? (preservedState == 'server_pending' ? 'server_pending' : 'synced')
            : 'pending',
        if (row['server_id'] != null) 'server_id': row['server_id'],
      };
    }).toList(growable: false);

    final pendingRows = await _database.query('pending_changes', orderBy: 'created_at ASC, rowid ASC');
    final pendingChanges = pendingRows.map((row) => <String, dynamic>{
      'change_id': row['change_id'],
      'entity': row['entity'],
      'operation': row['operation'],
      'payload': _decodeMap(row['payload']),
      if (row['base_payload'] != null) 'base_payload': _decodeMap(row['base_payload']),
      'created_at': row['created_at'],
    }).toList(growable: false);
    final metaRows = await _database.query('sync_meta');
    final syncMeta = <String, String>{
      for (final row in metaRows) row['key'].toString(): row['value'].toString(),
    };

    final entities = <String, dynamic>{
      for (final name in _portableEntities)
        name: _encodePortableEntity((data[name] as List? ?? const []).cast<Map<String, dynamic>>()),
    };
    final recordCounts = <String, int>{
      for (final name in _portableEntities) name: (data[name] as List).length,
    };
    final document = <String, dynamic>{
      'format': 'qsl-manager-pack',
      'version': 2,
      'schema': 'qsl-manager-portable-database',
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'source': {
        'platform': 'mobile',
        'product': 'QSL_manager_mobile',
      },
      'scope': 'cache',
      'manifest': {
        'entities': _portableEntities,
        'record_counts': recordCounts,
      },
      'data': entities,
      'mobile_state': {
        'pending_changes': pendingChanges,
        'sync_meta': syncMeta,
      },
      // Device preferences travel with the database so a replacement phone can
      // restore its server endpoint, NFC configuration and UI preferences.
      'settings': {'mobile': settings},
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(document)));
  }

  /// Restore either a mobile cache backup or a complete web-server snapshot.
  /// Legacy mobile v1 SQLite packs remain importable for backward compatibility.
  Future<Map<String, dynamic>> importPack(Uint8List packBytes) async {
    final dynamic decoded;
    try {
      decoded = jsonDecode(utf8.decode(packBytes));
    } catch (_) {
      throw const FormatException('文件不是有效的 QSL Manager .pack 备份');
    }
    if (decoded is! Map || decoded['format'] != 'qsl-manager-pack') {
      throw const FormatException('文件不是有效的 QSL Manager .pack 备份');
    }
    if (decoded['version'] == 1) {
      await _importLegacyMobilePack(decoded);
      return const {};
    }
    if (decoded['version'] != 2 || decoded['schema'] != 'qsl-manager-portable-database') {
      throw const FormatException('不支持此 .pack 版本或数据库格式');
    }
    final source = decoded['source'];
    if (source is! Map || !['mobile', 'web'].contains(source['platform'])) {
      throw const FormatException('备份来源平台无效');
    }
    if (!['cache', 'complete'].contains(decoded['scope']) ||
        (decoded['scope'] == 'complete' && source['platform'] != 'web')) {
      throw const FormatException('备份数据范围无效');
    }

    final manifest = decoded['manifest'];
    final manifestEntities = manifest is Map && manifest['entities'] is List
        ? (manifest['entities'] as List).map((value) => value.toString()).toSet()
        : <String>{};
    if (manifest is! Map || manifest['record_counts'] is! Map ||
        _portableEntities.where((entity) => entity != 'notes').any((entity) => !manifestEntities.contains(entity))) {
      throw const FormatException('备份清单缺少必要的数据实体或记录数量');
    }
    final encodedEntities = decoded['data'];
    if (encodedEntities is! Map) throw const FormatException('备份缺少数据段');
    final data = <String, List<Map<String, dynamic>>>{};
    for (final entity in _portableEntities) {
      if (entity == 'notes' && !manifestEntities.contains('notes')) {
        data[entity] = <Map<String, dynamic>>[]; // Older v2 packs predate the notebook entity.
        continue;
      }
      final rows = _decodePortableEntity(encodedEntities[entity], entity);
      final manifestCounts = manifest['record_counts'] as Map;
      if (int.tryParse(manifestCounts[entity].toString()) != rows.length) {
        throw FormatException('$entity 的记录数量与备份清单不一致');
      }
      data[entity] = rows;
    }
    final mobileState = decoded['mobile_state'] is Map
        ? Map<String, dynamic>.from(decoded['mobile_state'] as Map)
        : <String, dynamic>{};
    final pending = mobileState['pending_changes'];
    final syncMeta = mobileState['sync_meta'];
    if (pending != null && pending is! List) throw const FormatException('待同步修改数据格式无效');
    if (syncMeta != null && syncMeta is! Map) throw const FormatException('同步状态数据格式无效');

    // Preserve local notebook data when restoring a legacy v2 pack that was
    // created before the notes entity existed. Such a backup cannot represent
    // whether notes were intentionally empty or simply unsupported.
    final preserveExistingNotes = !manifestEntities.contains('notes');
    final existingNotes = preserveExistingNotes ? await listRecords('notes') : const <Map<String, dynamic>>[];
    final existingNoteChanges = preserveExistingNotes
        ? await _database.query('pending_changes', where: 'entity = ?', whereArgs: ['notes'], orderBy: 'created_at ASC')
        : const <Map<String, Object?>>[];

    await _database.transaction((transaction) async {
      await transaction.delete('records');
      await transaction.delete('pending_changes');
      await transaction.delete('print_jobs');
      await transaction.delete('sync_meta');

      for (final entity in _portableEntities.where((value) => value != 'print_queue')) {
        for (final row in data[entity]!) {
          final record = Map<String, dynamic>.from(row);
          final id = _recordId(entity, record);
          if (id.isEmpty) continue;
          final updatedAt = (record['updated_at'] ?? record['created_at'] ?? '').toString();
          await transaction.insert('records', {
            'entity': entity,
            'record_id': id,
            'payload': jsonEncode(record),
            'updated_at': updatedAt,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }

      for (final value in (pending is List ? pending : const [])) {
        if (value is! Map) continue;
        final change = Map<String, dynamic>.from(value);
        final changeId = (change['change_id'] ?? newId()).toString();
        final payload = change['payload'] is Map ? Map<String, dynamic>.from(change['payload'] as Map) : <String, dynamic>{};
        final basePayload = change['base_payload'] is Map ? Map<String, dynamic>.from(change['base_payload'] as Map) : null;
        await transaction.insert('pending_changes', {
          'change_id': changeId,
          'entity': (change['entity'] ?? '').toString(),
          'operation': (change['operation'] ?? 'upsert').toString(),
          'payload': jsonEncode(payload),
          'base_payload': basePayload == null ? null : jsonEncode(basePayload),
          'created_at': (change['created_at'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }

      if (preserveExistingNotes) {
        for (final record in existingNotes) {
          final id = _recordId('notes', record);
          if (id.isEmpty) continue;
          await transaction.insert('records', {
            'entity': 'notes',
            'record_id': id,
            'payload': jsonEncode(record),
            'updated_at': (record['updated_at'] ?? record['created_at'] ?? '').toString(),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        for (final change in existingNoteChanges) {
          await transaction.insert('pending_changes', {
            'change_id': change['change_id'],
            'entity': 'notes',
            'operation': change['operation'],
            'payload': change['payload'],
            'base_payload': change['base_payload'],
            'created_at': change['created_at'],
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      }

      final fromWeb = source['platform'] == 'web';
      for (final row in data['print_queue']!) {
        final clientJobId = (row['client_job_id'] ?? newId()).toString();
        final payload = row['payload'] is Map ? Map<String, dynamic>.from(row['payload'] as Map) : <String, dynamic>{};
        payload['client_job_id'] = clientJobId;
        final createdAt = (row['created_at'] ?? payload['created_at'] ?? DateTime.now().toUtc().toIso8601String()).toString();
        payload['created_at'] = createdAt;
        final deliveryState = (row['delivery_state'] ?? (fromWeb ? 'server_pending' : 'pending')).toString();
        if (deliveryState == 'server_pending') payload['_qsl_pack_delivery_state'] = 'server_pending';
        final synced = (fromWeb || deliveryState != 'pending') ? 1 : 0;
        await transaction.insert('print_jobs', {
          'client_job_id': clientJobId,
          'payload': jsonEncode(payload),
          'created_at': createdAt,
          'synced': synced,
          'server_id': row['server_id'],
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }

      if (syncMeta is Map) {
        for (final entry in syncMeta.entries) {
          await transaction.insert('sync_meta', {
            'key': entry.key.toString(),
            'value': entry.value.toString(),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      // A backup may be restored against a different or newer server. Force a
      // fresh authoritative snapshot while retaining all queued offline edits.
      await transaction.insert('sync_meta', {'key': 'cursor_main', 'value': '0'}, conflictAlgorithm: ConflictAlgorithm.replace);
      await transaction.insert('sync_meta', {'key': 'cursor_address', 'value': '0'}, conflictAlgorithm: ConflictAlgorithm.replace);
      await transaction.insert('sync_meta', {'key': 'bootstrapped', 'value': 'false'}, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    final settings = decoded['settings'];
    if (settings is Map && settings['mobile'] is Map) {
      return Map<String, dynamic>.from(settings['mobile'] as Map);
    }
    return const {};
  }

  Future<void> _importLegacyMobilePack(Map decoded) async {
    if (decoded['platform'] != 'mobile') {
      throw const FormatException('旧版 .pack 文件仅支持在手机端恢复');
    }
    final databases = decoded['databases'];
    final entry = databases is Map ? databases['offline'] : null;
    if (entry is! Map || entry['name'] != _databaseName || entry['encoding'] != 'base64') {
      throw const FormatException('旧版备份中缺少手机端本地数据库');
    }

    late final Uint8List databaseBytes;
    try {
      databaseBytes = base64Decode(entry['data'].toString());
    } catch (_) {
      throw const FormatException('本地数据库数据不是有效的 Base64');
    }
    if (databaseBytes.isEmpty || databaseBytes.length != int.tryParse(entry['byte_length'].toString())) {
      throw const FormatException('本地数据库文件长度校验失败');
    }
    if (sha256.convert(databaseBytes).toString() != entry['sha256'].toString().toLowerCase()) {
      throw const FormatException('本地数据库 SHA-256 校验失败');
    }

    final databasePath = p.join(await getDatabasesPath(), _databaseName);
    final tempPath = '$databasePath.pack-importing';
    final backupPath = '$databasePath.pack-rollback';
    final tempFile = File(tempPath);
    final backupFile = File(backupPath);
    if (await tempFile.exists()) await tempFile.delete();
    if (await backupFile.exists()) await backupFile.delete();
    await tempFile.writeAsBytes(databaseBytes, flush: true);

    Database? probe;
    try {
      probe = await databaseFactory.openDatabase(
        tempPath,
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      final integrity = await probe.rawQuery('PRAGMA integrity_check');
      if (integrity.isEmpty || integrity.first.values.first.toString().toLowerCase() != 'ok') {
        throw const FormatException('SQLite integrity_check 未通过');
      }
      final tableRows = await probe.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'");
      final tables = tableRows.map((row) => row['name'].toString()).toSet();
      const requiredTables = {'records', 'pending_changes', 'print_jobs', 'sync_meta'};
      final missing = requiredTables.difference(tables);
      if (missing.isNotEmpty) throw FormatException('本地数据库缺少必要的数据表：${missing.join(', ')}');
    } finally {
      await probe?.close();
    }

    await _database.rawQuery('PRAGMA wal_checkpoint(FULL)');
    await _database.close();
    try {
      for (final suffix in ['-wal', '-shm']) {
        final sidecar = File('$databasePath$suffix');
        if (await sidecar.exists()) await sidecar.delete();
      }
      final currentFile = File(databasePath);
      if (await currentFile.exists()) await currentFile.rename(backupPath);
      await tempFile.rename(databasePath);
      _database = await _openDatabaseAt(databasePath);
    } catch (_) {
      final currentFile = File(databasePath);
      if (await currentFile.exists()) await currentFile.delete();
      if (await backupFile.exists()) await backupFile.rename(databasePath);
      _database = await _openDatabaseAt(databasePath);
      rethrow;
    } finally {
      if (await tempFile.exists()) await tempFile.delete();
    }
    try {
      if (await backupFile.exists()) await backupFile.delete();
    } catch (_) {
      // Keep a rollback file if the filesystem refuses cleanup.
    }
  }

  static String newId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  Future<Map<String, dynamic>?> getRecord(String entity, String recordId) async {
    final rows = await _database.query(
      'records',
      columns: ['payload'],
      where: 'entity = ? AND record_id = ?',
      whereArgs: [entity, recordId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _decodeMap(rows.first['payload']);
  }

  Future<List<Map<String, dynamic>>> listRecords(String entity) async {
    final rows = await _database.query('records', where: 'entity = ?', whereArgs: [entity]);
    return rows.map((row) => _decodeMap(row['payload'])).toList(growable: false);
  }

  Future<void> putRecord(
    String entity,
    String recordId,
    Map<String, dynamic> payload, {
    bool queueSync = false,
    Map<String, dynamic>? basePayload,
    Map<String, dynamic>? syncPayload,
  }) async {
    final normalized = Map<String, dynamic>.from(payload);
    final updatedAt = (normalized['updated_at'] ?? normalized['created_at'] ?? DateTime.now().toUtc().toIso8601String()).toString();
    if (queueSync) {
      await _database.transaction((transaction) async {
        await transaction.insert(
          'records',
          {
            'entity': entity,
            'record_id': recordId,
            'payload': jsonEncode(normalized),
            'updated_at': updatedAt,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await _insertPendingChange(transaction, entity, 'upsert', syncPayload ?? normalized, basePayload: basePayload);
      });
    } else {
      await _database.insert(
        'records',
        {
          'entity': entity,
          'record_id': recordId,
          'payload': jsonEncode(normalized),
          'updated_at': updatedAt,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  Future<void> deleteRecord(String entity, String recordId, {bool queueSync = false}) async {
    final existing = await getRecord(entity, recordId);
    if (queueSync) {
      final payload = <String, dynamic>{
        ...?existing,
        if (existing == null) 'id': recordId,
        'deleted_at': DateTime.now().toUtc().toIso8601String(),
      };
      await _database.transaction((transaction) async {
        await transaction.delete('records', where: 'entity = ? AND record_id = ?', whereArgs: [entity, recordId]);
        await _insertPendingChange(transaction, entity, 'delete', payload);
      });
    } else {
      await _database.delete('records', where: 'entity = ? AND record_id = ?', whereArgs: [entity, recordId]);
    }
  }

  Future<void> enqueueChange({
    required String entity,
    required String operation,
    required Map<String, dynamic> payload,
    Map<String, dynamic>? basePayload,
  }) async {
    await _insertPendingChange(_database, entity, operation, payload, basePayload: basePayload);
  }

  Future<void> _insertPendingChange(
    DatabaseExecutor executor,
    String entity,
    String operation,
    Map<String, dynamic> payload, {
    Map<String, dynamic>? basePayload,
  }) async {
    await executor.insert('pending_changes', {
      'change_id': newId(),
      'entity': entity,
      'operation': operation,
      'payload': jsonEncode(payload),
      'base_payload': basePayload == null ? null : jsonEncode(basePayload),
      'created_at': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<void> deleteCardLogLink(String qslId, int logId, {bool queueSync = false}) async {
    final recordId = '$qslId:$logId';
    if (queueSync) {
      await _database.transaction((transaction) async {
        await transaction.delete('records', where: 'entity = ? AND record_id = ?', whereArgs: ['qsl_log_link', recordId]);
        await _insertPendingChange(transaction, 'qsl_log_link', 'delete', {'qsl_id': qslId, 'log_id': logId});
      });
    } else {
      await _database.delete('records', where: 'entity = ? AND record_id = ?', whereArgs: ['qsl_log_link', recordId]);
    }
  }

  /// Atomically replaces selected QSL links with a newly allocated card and
  /// queues all corresponding upserts/deletes for offline synchronization.
  /// Existing source cards are retained when they still have unselected links.
  Future<void> applyOfflineQslReassignment({
    required Map<String, dynamic> newCard,
    required List<int> logIds,
    required String statusField,
    required String dateField,
    required String direction,
    required Map<String, Map<String, dynamic>> updatedLogs,
  }) async {
    if (!['qsl_sent', 'qsl_rcvd'].contains(statusField) ||
        !['qsl_sent_date', 'qsl_rcvd_date'].contains(dateField)) {
      throw ArgumentError('Invalid QSL status fields');
    }
    final newQslId = (newCard['qsl_id'] ?? '').toString();
    if (newQslId.isEmpty || logIds.isEmpty) throw ArgumentError('A new QSL ID and log IDs are required');
    final now = DateTime.now().toUtc().toIso8601String();

    await _database.transaction((transaction) async {
      final currentLinksRows = await transaction.query('records', columns: ['record_id', 'payload'], where: 'entity = ?', whereArgs: ['qsl_log_link']);
      final selected = logIds.map((id) => id.toString()).toSet();
      final oldQslIds = <String>{};

      await transaction.insert('records', {
        'entity': 'qsl_cards',
        'record_id': newQslId,
        'payload': jsonEncode(newCard),
        'updated_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await _insertPendingChange(transaction, 'qsl_cards', 'upsert', newCard);

      for (final row in currentLinksRows) {
        final link = _decodeMap(row['payload']);
        final logId = (link['log_id'] ?? '').toString();
        final oldQslId = (link['qsl_id'] ?? '').toString();
        if (!selected.contains(logId) || oldQslId.isEmpty || oldQslId == newQslId) continue;
        final oldCardRows = await transaction.query('records', columns: ['payload'], where: 'entity = ? AND record_id = ?', whereArgs: ['qsl_cards', oldQslId], limit: 1);
        final oldCard = oldCardRows.isEmpty ? <String, dynamic>{} : _decodeMap(oldCardRows.first['payload']);
        final idDirection = oldQslId.length >= 10 ? oldQslId.substring(8, 10).toUpperCase() : '';
        if (oldCard['direction']?.toString().toUpperCase() != direction && idDirection != direction) continue;
        oldQslIds.add(oldQslId);
        await transaction.delete('records', where: 'entity = ? AND record_id = ?', whereArgs: ['qsl_log_link', row['record_id']]);
        await _insertPendingChange(transaction, 'qsl_log_link', 'delete', link);
      }

      for (final id in logIds) {
        final link = <String, dynamic>{'qsl_id': newQslId, 'log_id': id};
        await transaction.insert('records', {
          'entity': 'qsl_log_link',
          'record_id': '$newQslId:$id',
          'payload': jsonEncode(link),
          'updated_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await _insertPendingChange(transaction, 'qsl_log_link', 'upsert', link);

        final updatedLog = updatedLogs[id.toString()];
        if (updatedLog == null) continue;
        final existingRows = await transaction.query('records', columns: ['payload'], where: 'entity = ? AND record_id = ?', whereArgs: ['logs', id.toString()], limit: 1);
        final baseLog = existingRows.isEmpty ? null : _decodeMap(existingRows.first['payload']);
        await transaction.insert('records', {
          'entity': 'logs',
          'record_id': id.toString(),
          'payload': jsonEncode(updatedLog),
          'updated_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await _insertPendingChange(transaction, 'logs', 'upsert', updatedLog, basePayload: baseLog);
      }

      for (final oldQslId in oldQslIds) {
        final remainingRows = await transaction.query('records', columns: ['payload'], where: 'entity = ?', whereArgs: ['qsl_log_link']);
        final hasRemaining = remainingRows.any((row) {
          final link = _decodeMap(row['payload']);
          return link['qsl_id']?.toString() == oldQslId;
        });
        if (!hasRemaining) {
          final cardRows = await transaction.query('records', columns: ['payload'], where: 'entity = ? AND record_id = ?', whereArgs: ['qsl_cards', oldQslId], limit: 1);
          if (cardRows.isNotEmpty) {
            final oldCard = _decodeMap(cardRows.first['payload']);
            await transaction.delete('records', where: 'entity = ? AND record_id = ?', whereArgs: ['qsl_cards', oldQslId]);
            await _insertPendingChange(transaction, 'qsl_cards', 'delete', {...oldCard, 'qsl_id': oldQslId, 'deleted_at': now});
          }
        }
      }
    });
  }

  /// Updates the local inventory records and queues the matching server scan
  /// mutation in one SQLite transaction so a process restart cannot split them.
  Future<void> applyOfflineScan({
    required String qslId,
    required List<int> logIds,
    required String dateField,
    required String date,
    required String status,
    required Map<String, dynamic> card,
    required String direction,
  }) async {
    if (dateField != 'qsl_sent_date' && dateField != 'qsl_rcvd_date') {
      throw ArgumentError.value(dateField, 'dateField');
    }
    final now = DateTime.now().toUtc().toIso8601String();
    await _database.transaction((transaction) async {
      for (final id in logIds) {
        final rows = await transaction.query(
          'records',
          columns: ['payload'],
          where: 'entity = ? AND record_id = ?',
          whereArgs: ['logs', id.toString()],
          limit: 1,
        );
        if (rows.isEmpty) continue;
        final log = _decodeMap(rows.first['payload']);
        log[dateField] = date;
        log['updated_at'] = now;
        await transaction.insert('records', {
          'entity': 'logs',
          'record_id': id.toString(),
          'payload': jsonEncode(log),
          'updated_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }

      final updatedCard = <String, dynamic>{
        ...card,
        'qsl_id': qslId,
        'direction': direction,
        'status': status,
        'updated_at': now,
      };
      await transaction.insert('records', {
        'entity': 'qsl_cards',
        'record_id': qslId,
        'payload': jsonEncode(updatedCard),
        'updated_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await _insertPendingChange(transaction, 'scan', 'scan', {
        'qsl_id': qslId,
        'direction': direction,
        'date': date,
        'status': status,
        'log_ids': logIds,
      });
    });
  }

  Future<List<Map<String, dynamic>>> pendingChanges({int limit = 20}) async {
    final rows = await _database.query('pending_changes', orderBy: 'created_at ASC, rowid ASC', limit: limit);
    return rows.map((row) => <String, dynamic>{
      'change_id': row['change_id'],
      'entity': row['entity'],
      'operation': row['operation'],
      'payload': _decodeMap(row['payload']),
      if (row['base_payload'] != null) 'base_payload': _decodeMap(row['base_payload']),
    }).toList(growable: false);
  }

  Future<void> acknowledgeChanges(List<dynamic> changeIds) async {
    if (changeIds.isEmpty) return;
    final batch = _database.batch();
    for (final id in changeIds) {
      batch.delete('pending_changes', where: 'change_id = ?', whereArgs: [id.toString()]);
    }
    await batch.commit(noResult: true);
  }

  Future<void> enqueuePrintJob(Map<String, dynamic> payload) async {
    final clientJobId = (payload['client_job_id'] ?? newId()).toString();
    final job = <String, dynamic>{
      ...payload,
      'client_job_id': clientJobId,
      'created_at': payload['created_at'] ?? DateTime.now().toUtc().toIso8601String(),
    };
    await _database.insert('print_jobs', {
      'client_job_id': clientJobId,
      'payload': jsonEncode(job),
      'created_at': job['created_at'],
      'synced': 0,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<List<Map<String, dynamic>>> pendingPrintJobs({int limit = 20}) async {
    final rows = await _database.query('print_jobs', where: 'synced = 0', orderBy: 'created_at ASC', limit: limit);
    return rows.map((row) => <String, dynamic>{
      'client_job_id': row['client_job_id'],
      'payload': _decodeMap(row['payload']),
    }).toList(growable: false);
  }

  Future<int> pendingPrintJobCount() async => Sqflite.firstIntValue(
        await _database.rawQuery('SELECT COUNT(*) FROM print_jobs WHERE synced = 0'),
      ) ?? 0;

  Future<int> pendingChangeCount() async => Sqflite.firstIntValue(
        await _database.rawQuery('SELECT COUNT(*) FROM pending_changes'),
      ) ?? 0;

  Future<void> acknowledgePrintJobs(List<dynamic> clientJobIds) async {
    if (clientJobIds.isEmpty) return;
    final batch = _database.batch();
    for (final id in clientJobIds) {
      batch.update('print_jobs', {'synced': 1}, where: 'client_job_id = ?', whereArgs: [id.toString()]);
    }
    await batch.commit(noResult: true);
  }

  Future<String?> getMeta(String key) async {
    final rows = await _database.query('sync_meta', columns: ['value'], where: 'key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : rows.first['value']?.toString();
  }

  Future<void> setMeta(String key, String value) async {
    await _database.insert('sync_meta', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<String, dynamic>> syncCursors() async => {
        'main': int.tryParse(await getMeta('cursor_main') ?? '0') ?? 0,
        'address': int.tryParse(await getMeta('cursor_address') ?? '0') ?? 0,
      };

  static const int snapshotSchemaVersion = 3;

  Future<bool> get hasBootstrapped async =>
      (await getMeta('bootstrapped')) == 'true' &&
      (await getMeta('bootstrap_schema_version')) == snapshotSchemaVersion.toString();

  Future<bool> get requiresFullBootstrap async => !await hasBootstrapped;

  /// Apply a complete server snapshot atomically. Older app versions marked
  /// bootstrap complete even when an entity was absent from the response; the
  /// schema marker forces those installations to perform one verified refresh.
  Future<void> applySnapshot(Map<String, dynamic> snapshot) async {
    const entities = [
      'logs',
      'qsl_cards',
      'qsl_log_link',
      'callsigns',
      'notes',
      'addresses',
      'qsl_serial_counter',
      'print_queue',
      'sender_default',
    ];

    final normalized = <String, List<Map<String, dynamic>>>{};
    for (final entity in entities) {
      final raw = snapshot[entity];
      if (entity == 'sender_default') {
        if (raw == null) {
          normalized[entity] = <Map<String, dynamic>>[];
        } else if (raw is Map) {
          normalized[entity] = [Map<String, dynamic>.from(raw)];
        } else {
          throw const FormatException('服务端完整快照中的 sender_default 格式无效');
        }
        continue;
      }
      if (raw == null && entity == 'notes' &&
          int.tryParse((snapshot['snapshot_meta'] is Map ? snapshot['snapshot_meta']['version'] : 2).toString()) == 2) {
        normalized[entity] = <Map<String, dynamic>>[];
        continue;
      }
      if (raw is! List) {
        throw FormatException('服务端完整快照缺少 $entity 数据，拒绝标记同步完成');
      }
      if (raw.any((value) => value is! Map)) {
        throw FormatException('服务端完整快照中的 $entity 包含无效记录');
      }
      normalized[entity] = raw.map((value) => Map<String, dynamic>.from(value as Map)).toList(growable: false);
    }

    final snapshotMeta = snapshot['snapshot_meta'];
    if (snapshotMeta is Map) {
      final serverVersion = int.tryParse(snapshotMeta['version'].toString());
      if (snapshotMeta['complete'] != true || (serverVersion != 2 && serverVersion != snapshotSchemaVersion)) {
        throw const FormatException('服务端快照未声明为受支持的完整快照');
      }
      final advertisedCounts = snapshotMeta['record_counts'];
      if (advertisedCounts is! Map) {
        throw const FormatException('服务端完整快照缺少记录数量清单');
      }
      for (final entity in entities) {
        if (entity == 'notes' && serverVersion == 2 && !advertisedCounts.containsKey(entity)) continue;
        final expected = int.tryParse(advertisedCounts[entity].toString());
        if (expected == null || expected != normalized[entity]!.length) {
          throw FormatException('$entity 完整快照记录数量校验失败');
        }
      }
    }

    final counts = <String, int>{
      for (final entity in entities) entity: normalized[entity]!.length,
    };
    final now = DateTime.now().toUtc().toIso8601String();

    await _database.transaction((transaction) async {
      final pendingRows = await transaction.query('pending_changes');
      final protectedKeys = <String>{};
      final protectedScans = <String>{};
      final protectedScanLogs = <String>{};
      for (final pendingRow in pendingRows) {
        final pendingEntity = pendingRow['entity']?.toString() ?? '';
        final payload = _decodeMap(pendingRow['payload']);
        if (pendingEntity == 'scan') {
          final qslId = payload['qsl_id']?.toString();
          if (qslId != null && qslId.isNotEmpty) protectedScans.add(qslId);
          final logIds = payload['log_ids'];
          if (logIds is List) protectedScanLogs.addAll(logIds.map((id) => id.toString()));
        } else {
          final id = _recordId(pendingEntity, payload);
          if (pendingEntity.isNotEmpty && id.isNotEmpty) protectedKeys.add('$pendingEntity|$id');
        }
      }

      bool isProtected(String entity, String id) {
        if (protectedKeys.contains('$entity|$id')) return true;
        if (entity == 'qsl_cards' && protectedScans.contains(id)) return true;
        if (entity == 'logs' && protectedScanLogs.contains(id)) return true;
        return false;
      }

      final batch = transaction.batch();
      for (final entity in entities) {
        final remoteRows = normalized[entity]!;
        final remoteIds = <String>{};
        for (final record in remoteRows) {
          final id = _recordId(entity, record);
          if (id.isEmpty) {
            throw FormatException('服务端完整快照中的 $entity 存在缺少主键的记录');
          }
          remoteIds.add(id);
        }

        final cachedRows = await transaction.query(
          'records',
          columns: ['record_id'],
          where: 'entity = ?',
          whereArgs: [entity],
        );
        for (final cached in cachedRows) {
          final id = cached['record_id']?.toString() ?? '';
          if (id.isNotEmpty && !remoteIds.contains(id) && !isProtected(entity, id)) {
            batch.delete('records', where: 'entity = ? AND record_id = ?', whereArgs: [entity, id]);
          }
        }

        for (final record in remoteRows) {
          final id = _recordId(entity, record);
          if (isProtected(entity, id)) continue;
          final updatedAt = (record['updated_at'] ?? record['created_at'] ?? '').toString();
          batch.insert('records', {
            'entity': entity,
            'record_id': id,
            'payload': jsonEncode(record),
            'updated_at': updatedAt,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      batch.insert('sync_meta', {'key': 'bootstrapped', 'value': 'true'}, conflictAlgorithm: ConflictAlgorithm.replace);
      batch.insert('sync_meta', {
        'key': 'bootstrap_schema_version',
        'value': snapshotSchemaVersion.toString(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      batch.insert('sync_meta', {'key': 'last_snapshot_at', 'value': now}, conflictAlgorithm: ConflictAlgorithm.replace);
      batch.insert('sync_meta', {
        'key': 'snapshot_record_counts',
        'value': jsonEncode(counts),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await batch.commit(noResult: true);
    });
  }

  Future<Map<String, int>> cacheCounts() async {
    const entities = [
      'logs', 'qsl_cards', 'qsl_log_link', 'callsigns', 'notes', 'addresses',
      'qsl_serial_counter', 'print_queue', 'sender_default',
    ];
    final result = <String, int>{};
    for (final entity in entities) {
      final rows = await _database.rawQuery(
        'SELECT COUNT(*) AS count FROM records WHERE entity = ?',
        [entity],
      );
      result[entity] = (rows.first['count'] as int?) ?? 0;
    }
    return result;
  }

  Future<void> applyServerChanges(List<dynamic> changes) async {
    for (final value in changes.whereType<Map>()) {
      final change = Map<String, dynamic>.from(value);
      final entity = (change['entity'] ?? '').toString();
      final recordId = (change['record_id'] ?? '').toString();
      if (entity.isEmpty || recordId.isEmpty) continue;
      final operation = (change['operation'] ?? 'upsert').toString();
      final data = change['data'];
      if (operation == 'delete' || data == null) {
        if (!await _hasPendingChange(entity, recordId)) {
          final local = await getRecord(entity, recordId);
          final localTime = DateTime.tryParse((local?['updated_at'] ?? local?['created_at'] ?? '').toString());
          final remoteTime = DateTime.tryParse((change['changed_at'] ?? '').toString());
          if (localTime == null || remoteTime == null || !localTime.isAfter(remoteTime)) {
            await _database.delete('records', where: 'entity = ? AND record_id = ?', whereArgs: [entity, recordId]);
          }
        }
      } else if (data is Map) {
        await applyServerRecord(entity, recordId, Map<String, dynamic>.from(data));
      }
    }
  }

  Future<void> applyServerRecord(String entity, String recordId, Map<String, dynamic> payload) async {
    if (await _hasPendingChange(entity, recordId)) return;
    final local = await getRecord(entity, recordId);
    if (local != null) {
      final localTime = DateTime.tryParse((local['updated_at'] ?? local['created_at'] ?? '').toString());
      final remoteTime = DateTime.tryParse((payload['updated_at'] ?? payload['created_at'] ?? '').toString());
      if (localTime != null && remoteTime != null && localTime.isAfter(remoteTime)) return;
    }
    await putRecord(entity, recordId, payload);
  }

  Future<bool> _hasPendingChange(String entity, String recordId) async {
    final rows = await _database.query('pending_changes', columns: ['entity', 'payload']);
    for (final row in rows) {
      final pendingEntity = row['entity']?.toString() ?? '';
      final payload = _decodeMap(row['payload']);
      if (pendingEntity == entity && _recordId(entity, payload) == recordId) return true;
      // An offline scan is one logical mutation touching its card and every
      // related log. Protect all those cached rows until the server accepts it.
      if (pendingEntity == 'scan') {
        if (entity == 'qsl_cards' && payload['qsl_id']?.toString() == recordId) return true;
        if (entity == 'logs') {
          final ids = payload['log_ids'];
          if (ids is List && ids.any((id) => id.toString() == recordId)) return true;
        }
      }
    }
    return false;
  }

  String _recordId(String entity, Map<String, dynamic> record) {
    switch (entity) {
      case 'logs':
        return (record['id'] ?? '').toString();
      case 'qsl_cards':
        return (record['qsl_id'] ?? '').toString();
      case 'qsl_log_link':
        return '${record['qsl_id'] ?? ''}:${record['log_id'] ?? ''}';
      case 'callsigns':
        return (record['callsign'] ?? '').toString();
      case 'notes':
        return (record['id'] ?? '').toString();
      case 'addresses':
        return (record['callsign'] ?? '').toString();
      case 'sender_default':
        return (record['id'] ?? 1).toString();
      case 'qsl_serial_counter':
        return '${record['year'] ?? ''}:${record['direction'] ?? ''}';
      case 'print_queue':
        return (record['client_job_id'] ?? record['id'] ?? record['created_at'] ?? '').toString();
      default:
        return (record['id'] ?? record['qsl_id'] ?? record['callsign'] ?? '').toString();
    }
  }

  Map<String, dynamic> _decodeMap(dynamic value) {
    if (value is Map<String, dynamic>) return Map<String, dynamic>.from(value);
    if (value is Map) return Map<String, dynamic>.from(value);
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Corrupt local rows are ignored by returning an empty object.
    }
    return <String, dynamic>{};
  }

  Future<void> close() => _database.close();
}

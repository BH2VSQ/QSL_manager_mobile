import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/address_entry.dart';
import '../models/models.dart';
import '../utils/qsl_qr_parser.dart';
import 'local_database.dart';
import '../utils/utc_time.dart';

String normalizeApiBaseUrl(String input) {
  var value = input.trim();
  if (value.isEmpty) throw const FormatException('服务器地址不能为空');
  if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(value)) {
    value = 'http://$value';
  }

  final parsed = Uri.tryParse(value);
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
    throw const FormatException('服务器地址格式无效，例如 192.168.1.20:7055');
  }

  var uri = parsed;
  if (uri.port == 7054 && (uri.path.isEmpty || uri.path == '/' || uri.path == '/api')) {
    uri = uri.replace(port: 7055);
  }

  var path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  if (path.endsWith('/api/health')) {
    path = path.substring(0, path.length - '/health'.length);
  } else if (path == '/health') {
    path = '/api';
  } else if (path.isEmpty || path == '/') {
    path = '/api';
  } else if (path != '/api' && !path.endsWith('/api')) {
    path = '$path/api';
  }

  return uri.replace(path: path, query: '', fragment: '').toString().replaceFirst(RegExp(r'[/?#]+$'), '');
}

class QslApiException implements Exception {
  const QslApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => statusCode == null ? message : '$statusCode: $message';
}

class QslApi {
  QslApi({required String baseUrl, required this.localDb}) : _baseUrl = normalizeApiBaseUrl(baseUrl);

  String _baseUrl;
  final LocalDatabase localDb;
  final http.Client _client = http.Client();
  bool _syncing = false;
  bool offlineMode = true;
  String? lastSyncError;

  /// Called when an ordinary API request loses transport connectivity.
  /// Heartbeat probes are handled by AppController and do not use this hook.
  void Function(Object error)? onTransportFailure;

  String get baseUrl => _baseUrl;
  Uri get healthUrl => _uri('/heartbeat');

  void setBaseUrl(String value) {
    _baseUrl = normalizeApiBaseUrl(value);
  }

  bool _canUseOffline(Object error) {
    if (error is QslApiException && error.statusCode != null && error.statusCode! < 500) return false;
    return true;
  }

  bool _shouldProbeAfterSyncFailure(Object error) {
    if (error is TimeoutException || error is http.ClientException) return true;
    if (error is QslApiException) {
      return error.statusCode == 502 || error.statusCode == 503 || error.statusCode == 504;
    }
    return false;
  }

  Uri _uri(String path, [Map<String, dynamic>? query]) {
    final root = Uri.parse(_baseUrl).replace(query: '', fragment: '');
    final cleanPath = path.replaceFirst(RegExp(r'^/+'), '');
    final rootPath = root.path.replaceFirst(RegExp(r'/+$'), '');
    final joinedPath = cleanPath.isEmpty
        ? (rootPath.isEmpty ? '/' : rootPath)
        : '${rootPath.isEmpty ? '' : rootPath}/$cleanPath';

    final filtered = <String, String>{};
    if (query != null) {
      for (final entry in query.entries) {
        if (entry.value == null || entry.value.toString().isEmpty) continue;
        filtered[entry.key] = entry.value.toString();
      }
    }

    return root.replace(
      path: joinedPath,
      queryParameters: filtered.isEmpty ? null : filtered,
      query: filtered.isEmpty ? '' : null,
      fragment: '',
    );
  }

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
    Uint8List? fileBytes,
    String? fileName,
    Duration timeout = const Duration(seconds: 8),
    bool allowOfflineProbe = false,
    bool reportTransportFailure = true,
  }) async {
    if (offlineMode && !allowOfflineProbe) {
      throw const QslApiException('当前处于离线模式');
    }
    final uri = _uri(path, query);
    late http.Response response;

    try {
      if (fileBytes != null) {
        final request = http.MultipartRequest('POST', uri);
        request.files.add(http.MultipartFile.fromBytes('file', fileBytes, filename: fileName ?? 'import.adi'));
        final streamed = await request.send().timeout(timeout);
        response = await http.Response.fromStream(streamed).timeout(timeout);
      } else {
        final headers = <String, String>{'Accept': 'application/json'};
        if (body != null) headers['Content-Type'] = 'application/json';
        switch (method) {
          case 'GET':
            response = await _client.get(uri, headers: headers).timeout(timeout);
          case 'POST':
            response = await _client.post(uri, headers: headers, body: body == null ? null : jsonEncode(body)).timeout(timeout);
          case 'PUT':
            response = await _client.put(uri, headers: headers, body: body == null ? null : jsonEncode(body)).timeout(timeout);
          case 'DELETE':
            response = await _client.delete(uri, headers: headers, body: body == null ? null : jsonEncode(body)).timeout(timeout);
          default:
            throw UnsupportedError('HTTP method: $method');
        }
      }
    } catch (error) {
      // A transport failure means the current online mode is stale. Switch to
      // the SQLite path immediately instead of waiting for app restart.
      if (!allowOfflineProbe && reportTransportFailure &&
          (error is TimeoutException || error is http.ClientException)) {
        offlineMode = true;
        onTransportFailure?.call(error);
      }
      rethrow;
    }

    dynamic decoded;
    if (response.body.isNotEmpty) {
      try {
        decoded = jsonDecode(response.body);
      } catch (_) {
        decoded = response.body;
      }
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = decoded is Map<String, dynamic>
          ? '${(decoded['error'] ?? decoded['message'] ?? '请求失败')}\n${uri.toString()}'
          : '请求失败：HTTP ${response.statusCode}\n${uri.toString()}';
      final exception = QslApiException(message, statusCode: response.statusCode);
      if (!allowOfflineProbe && reportTransportFailure &&
          (response.statusCode == 502 || response.statusCode == 503 || response.statusCode == 504)) {
        offlineMode = true;
        onTransportFailure?.call(exception);
      }
      throw exception;
    }
    if (decoded is Map<String, dynamic> && decoded['success'] == false) {
      throw QslApiException((decoded['error'] ?? decoded['message'] ?? '操作失败').toString(), statusCode: response.statusCode);
    }
    return decoded;
  }

  Map<String, dynamic> _map(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  dynamic _data(dynamic value) {
    final map = _map(value);
    return map.containsKey('data') ? map['data'] : value;
  }

  bool _isHealthyResponse(Map<String, dynamic> response) {
    final status = response['status']?.toString().toLowerCase();
    return status == 'ok' || response['success'] == true || response['healthy'] == true;
  }

  /// Prefer the current heartbeat endpoint. Fall back to the historical
  /// /api/health endpoint when the server has not yet been upgraded. A 200
  /// response containing an SPA HTML page is not accepted as a healthy API.
  Future<Map<String, dynamic>> health() async {
    try {
      final value = await _request(
        'GET',
        '/heartbeat',
        timeout: const Duration(milliseconds: 1000),
        allowOfflineProbe: true,
      );
      final response = _map(value);
      if (_isHealthyResponse(response)) return response;
    } on QslApiException catch (error) {
      if (error.statusCode != 404) rethrow;
    }

    final legacyValue = await _request(
      'GET',
      '/health',
      timeout: const Duration(milliseconds: 1000),
      allowOfflineProbe: true,
    );
    final legacyResponse = _map(legacyValue);
    if (_isHealthyResponse(legacyResponse)) return legacyResponse;

    throw const FormatException(
      '服务器心跳接口返回了无法识别的响应；请确认服务端 API 已正确部署。',
    );
  }

  /// Download the canonical full server snapshot using the shared .pack format.
  Future<Uint8List> exportServerPack() async {
    final uri = _uri('/backup/export');
    final response = await _client.get(uri, headers: const {
      'Accept': 'application/vnd.qsl-manager.pack+json, application/json',
    }).timeout(const Duration(seconds: 90));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      var detail = 'HTTP ${response.statusCode}';
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) detail = (decoded['error'] ?? decoded['message'] ?? detail).toString();
      } catch (_) {
        if (response.body.isNotEmpty) detail = response.body;
      }
      throw QslApiException('导出服务端备份失败：$detail', statusCode: response.statusCode);
    }
    if (response.bodyBytes.isEmpty) throw const FormatException('服务端返回了空的 .pack 备份文件');
    return Uint8List.fromList(response.bodyBytes);
  }

  /// Push pending phone edits and print jobs, then merge server changes.
  /// Server acknowledgements and stable client IDs make retrying this method safe.
  Future<bool> syncNow({Duration? maxDuration}) async {
    if (_syncing) return false;
    _syncing = true;
    lastSyncError = null;
    try {
      final deviceId = await localDb.getMeta('device_id') ?? LocalDatabase.newId();
      await localDb.setMeta('device_id', deviceId);
      var bootstrapRequired = await localDb.requiresFullBootstrap;
      var completed = false;
      final syncClock = Stopwatch()..start();

      Duration nextRequestTimeout() {
        // Keep first full snapshots generous, but don't let a manual refresh
        // hold the UI indefinitely. Incremental requests fail faster.
        final normalLimit = bootstrapRequired
            ? const Duration(seconds: 90)
            : const Duration(seconds: 8);
        if (maxDuration == null) return normalLimit;
        final remaining = maxDuration - syncClock.elapsed;
        if (remaining <= Duration.zero) {
          throw TimeoutException('同步超过本次刷新允许的时间，未完成的修改会保留并在下次重试');
        }
        return remaining < normalLimit ? remaining : normalLimit;
      }

      // The server returns at most 500 changes per database and each request
      // uploads at most 20 local mutations/print jobs. Drain all pages instead
      // of silently leaving an incomplete cache or a permanently queued tail.
      for (var page = 0; page < 100; page++) {
        final beforeCursors = await localDb.syncCursors();
        final response = _map(await _request('POST', '/sync', body: {
          'device_id': deviceId,
          'bootstrap': bootstrapRequired,
          'cursors': beforeCursors,
          'changes': await localDb.pendingChanges(limit: 20),
          'print_jobs': await localDb.pendingPrintJobs(limit: 20),
        }, timeout: nextRequestTimeout(), reportTransportFailure: false));

        final snapshot = response['snapshot'];
        if (bootstrapRequired && snapshot is! Map) {
          throw const FormatException('服务器没有返回完整数据库快照；本地缓存仍未完成初始化');
        }
        if (snapshot is Map) {
          await localDb.applySnapshot(Map<String, dynamic>.from(snapshot));
          bootstrapRequired = false;
        }

        await localDb.acknowledgeChanges((response['acknowledged'] as List? ?? const []).toList());
        await localDb.acknowledgePrintJobs((response['print_jobs_acknowledged'] as List? ?? const []).toList());
        final changes = response['changes'];
        if (changes is List) await localDb.applyServerChanges(changes);

        final cursors = _map(response['cursors']);
        await localDb.setMeta('cursor_main', (cursors['main'] ?? beforeCursors['main'] ?? 0).toString());
        await localDb.setMeta('cursor_address', (cursors['address'] ?? beforeCursors['address'] ?? 0).toString());

        final errors = response['errors'];
        if (errors is List && errors.isNotEmpty) {
          lastSyncError = errors.map((value) => value.toString()).join('; ');
          return false;
        }

        final hasMore = _map(response['has_more']);
        final hasMoreMain = hasMore['main'] == true;
        final hasMoreAddress = hasMore['address'] == true;
        final pendingCount = await localDb.pendingChangeCount();
        final printCount = await localDb.pendingPrintJobCount();
        final afterCursors = await localDb.syncCursors();
        final cursorAdvanced = afterCursors['main'] != beforeCursors['main'] ||
            afterCursors['address'] != beforeCursors['address'];

        if (!hasMoreMain && !hasMoreAddress && pendingCount == 0 && printCount == 0) {
          completed = true;
          break;
        }
        if (!cursorAdvanced && pendingCount == 0 && printCount == 0) {
          throw const FormatException('增量同步未推进游标，已停止重复请求以避免循环');
        }
      }

      if (!completed) {
        throw const FormatException('同步分页超过安全上限，部分数据尚未完成同步');
      }
      if (await localDb.requiresFullBootstrap) {
        throw const FormatException('完整快照未通过本地持久化验证');
      }
      return true;
    } catch (error) {
      lastSyncError = error.toString();
      // A sync request can time out because a snapshot is large or the server
      // is busy. Confirm the lightweight heartbeat before switching modes.
      if (_shouldProbeAfterSyncFailure(error)) {
        try {
          await health().timeout(const Duration(milliseconds: 1200));
        } catch (_) {
          offlineMode = true;
          onTransportFailure?.call(error);
        }
      }
      return false;
    } finally {
      _syncing = false;
    }
  }

  Future<DashboardStats> dashboard() async {
    try {
      final data = _map(_data(await _request(
        'GET',
        '/stats/dashboard',
        timeout: const Duration(seconds: 4),
      )));
      return DashboardStats.fromJson(data);
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final logs = await localDb.listRecords('logs');
      final cards = await localDb.listRecords('qsl_cards');
      return DashboardStats(
        totalLogs: logs.length,
        sentCards: cards.where((card) => card['direction'] == 'TC').length,
        receivedCards: cards.where((card) => card['direction'] == 'RC').length,
        pendingOut: cards.where((card) => card['direction'] == 'TC' && card['status'] == 'pending').length,
        pendingIn: cards.where((card) => card['direction'] == 'RC' && card['status'] == 'pending').length,
        outStock: cards.where((card) => card['direction'] == 'TC' && card['status'] == 'out_stock').length,
        inStock: cards.where((card) => card['direction'] == 'RC' && card['status'] == 'in_stock').length,
      );
    }
  }

  Future<List<Map<String, dynamic>>> recentActivity({int limit = 10}) async {
    try {
      final raw = _data(await _request(
        'GET',
        '/stats/recent-activity',
        query: {'limit': limit},
        timeout: const Duration(seconds: 4),
      ));
      if (raw is List) return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      final map = _map(raw);
      final list = map['activities'] ?? map['items'] ?? [];
      if (list is! List) return const [];
      return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final cards = await localDb.listRecords('qsl_cards');
      final links = await localDb.listRecords('qsl_log_link');
      final logs = await localDb.listRecords('logs');
      final logById = {for (final log in logs) (log['id'] ?? '').toString(): log};
      final activity = <Map<String, dynamic>>[];

      for (final card in cards) {
        final qslId = card['qsl_id']?.toString() ?? '';
        if (qslId.isEmpty) continue;

        final linkedIds = links
            .where((link) => link['qsl_id']?.toString() == qslId)
            .map((link) => (link['log_id'] ?? '').toString())
            .where((id) => id.isNotEmpty)
            .toSet();
        if (linkedIds.isEmpty && card['log_ids'] is List) {
          linkedIds.addAll((card['log_ids'] as List).map((id) => id.toString()));
        }

        final linkedLogs = linkedIds
            .map((id) => logById[id])
            .whereType<Map<String, dynamic>>()
            .toList(growable: false);
        // Match the server query: cards without linked QSO logs are not
        // included in the recent-activity list.
        if (linkedLogs.isEmpty) continue;

        final callsigns = linkedLogs
            .map((log) => (log['station_callsign'] ?? '').toString().trim().toUpperCase())
            .where((callsign) => callsign.isNotEmpty)
            .toSet()
            .toList()
          ..sort((left, right) => left.compareTo(right));
        final dates = linkedLogs
            .map((log) => (log['qso_date'] ?? '').toString())
            .where((date) => date.isNotEmpty)
            .toList()
          ..sort();

        activity.add({
          ...card,
          'qsl_id': qslId,
          'station_callsigns': callsigns.join(','),
          'log_count': linkedLogs.length,
          'qso_date': dates.isEmpty ? '' : dates.last,
        });
      }

      activity.sort((a, b) {
        final createdAt = (b['created_at'] ?? '').toString().compareTo((a['created_at'] ?? '').toString());
        if (createdAt != 0) return createdAt;
        return (b['qsl_id'] ?? '').toString().compareTo((a['qsl_id'] ?? '').toString());
      });
      return activity.take(limit).toList(growable: false);
    }
  }

  Future<({List<QsoLog> logs, int total, int pages})> logs({
    int page = 1,
    int limit = 30,
    String myCallsign = '',
    String myGrid = '',
    String stationCallsign = '',
    String mode = '',
    String band = '',
    String qslId = '',
  }) async {
    try {
      final raw = _map(await _request('GET', '/logs', query: {
        'page': page,
        'limit': limit,
        'my_callsign': myCallsign,
        'my_gridsquare': myGrid,
        'station_callsign': stationCallsign,
        'mode': mode,
        'band': band,
        'qsl_id': qslId,
      }));
      final data = _map(_data(raw));
      final list = data['logs'] is List ? data['logs'] as List : const [];
      for (final item in list.whereType<Map>()) {
        final record = Map<String, dynamic>.from(item);
        await localDb.putRecord('logs', (record['id'] ?? '').toString(), record);
      }
      final pagination = _map(raw['pagination']);
      return (
        logs: list.whereType<Map>().map((e) => QsoLog.fromJson(Map<String, dynamic>.from(e))).toList(),
        total: (pagination['total'] ?? data['total'] ?? list.length) is num
            ? ((pagination['total'] ?? data['total'] ?? list.length) as num).toInt()
            : 0,
        pages: (pagination['pages'] ?? 1) is num ? ((pagination['pages'] ?? 1) as num).toInt() : 1,
      );
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final all = await localDb.listRecords('logs');
      var filtered = all.where((log) {
        if (myCallsign.isNotEmpty && !(log['my_callsign']?.toString().toUpperCase().contains(myCallsign.toUpperCase()) ?? false)) return false;
        if (stationCallsign.isNotEmpty && !(log['station_callsign']?.toString().toUpperCase().contains(stationCallsign.toUpperCase()) ?? false)) return false;
        if (myGrid.isNotEmpty && !(log['my_gridsquare']?.toString().toUpperCase().contains(myGrid.toUpperCase()) ?? false)) return false;
        if (mode.isNotEmpty && mode != '全部模式' && log['mode']?.toString() != mode) return false;
        if (band.isNotEmpty && log['band']?.toString() != band) return false;
        return true;
      }).toList();
      filtered.sort((a, b) {
        final left = int.tryParse((a['sort_id'] ?? a['id'] ?? 0).toString()) ?? 0;
        final right = int.tryParse((b['sort_id'] ?? b['id'] ?? 0).toString()) ?? 0;
        return right.compareTo(left);
      });
      if (qslId.isNotEmpty) {
        final links = await localDb.listRecords('qsl_log_link');
        final allowedIds = links.where((link) => link['qsl_id']?.toString().toUpperCase().startsWith(qslId.toUpperCase()) ?? false)
            .map((link) => (link['log_id'] ?? '').toString()).toSet();
        filtered = filtered.where((log) => allowedIds.contains((log['id'] ?? '').toString())).toList();
      }
      final total = filtered.length;
      final start = ((page - 1) * limit).clamp(0, total).toInt();
      final end = (start + limit).clamp(start, total).toInt();
      return (
        logs: filtered.sublist(start, end).map(QsoLog.fromJson).toList(growable: false),
        total: total,
        pages: total == 0 ? 1 : (total / limit).ceil(),
      );
    }
  }

  Future<QsoLog> getLog(int id) async {
    try {
      final data = _map(_data(await _request('GET', '/logs/$id')));
      await localDb.putRecord('logs', id.toString(), data);
      final cards = data['qsl_cards'];
      if (cards is List) {
        for (final item in cards.whereType<Map>()) {
          final card = Map<String, dynamic>.from(item);
          await localDb.putRecord('qsl_cards', (card['qsl_id'] ?? '').toString(), card);
        }
      }
      return QsoLog.fromJson(data);
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final data = await localDb.getRecord('logs', id.toString());
      if (data == null) throw const QslApiException('本地没有这条 QSO 记录，请连接服务端完成首次同步');
      final links = await localDb.listRecords('qsl_log_link');
      final cardRecords = await localDb.listRecords('qsl_cards');
      final cardIds = links.where((link) => (link['log_id'] ?? '').toString() == id.toString()).map((link) => link['qsl_id']?.toString()).whereType<String>().toSet();
      data['qsl_cards'] = cardRecords.where((card) => cardIds.contains(card['qsl_id']?.toString())).toList();
      return QsoLog.fromJson(data);
    }
  }

  Future<Map<String, dynamic>> createLog(Map<String, dynamic> payload) async {
    // Only create a new local record when the app already knows it is offline.
    // A request that times out after reaching the server may already have been
    // committed; retrying it locally would create a duplicate QSO on sync.
    final offlineAtStart = offlineMode;
    final now = DateTime.now().toUtc().toIso8601String();
    final normalized = <String, dynamic>{
      ...payload,
      if (payload['time_on'] != null) 'time_on': normalizeUtcTime(payload['time_on'].toString()),
      'qsl_sent': payload['qsl_sent'] ?? 'N',
      'qsl_rcvd': payload['qsl_rcvd'] ?? 'N',
      'created_at': payload['created_at'] ?? now,
      'updated_at': payload['updated_at'] ?? now,
    };
    try {
      final response = _map(await _request('POST', '/logs', body: normalized));
      final data = _map(response['data']);
      final id = int.tryParse((data['id'] ?? '').toString());
      if (id == null) throw const FormatException('服务器没有返回新日志 ID');
      await localDb.putRecord('logs', id.toString(), data);
      await syncNow();
      return {'success': true, 'data': data, 'offline_pending': false};
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      if (!offlineAtStart) {
        throw QslApiException('服务器连接在保存过程中中断。为避免重复日志，请确认服务器状态后重试。原始错误：$error');
      }
      final id = -DateTime.now().microsecondsSinceEpoch;
      final localNow = DateTime.now().toUtc();
      final local = <String, dynamic>{
        ...normalized,
        'id': id,
        'sort_id': localNow.millisecondsSinceEpoch,
        'created_at': localNow.toIso8601String(),
        'updated_at': localNow.toIso8601String(),
      };
      local['adif_blob'] = jsonEncode(local);
      await localDb.putRecord(
        'logs',
        id.toString(),
        local,
        queueSync: true,
        basePayload: const {},
        syncPayload: local,
      );
      return {'success': true, 'data': local, 'offline_pending': true};
    }
  }

  Future<void> updateLog(int id, Map<String, dynamic> payload) async {
    final old = await localDb.getRecord('logs', id.toString()) ?? <String, dynamic>{'id': id};
    final updatedAt = DateTime.now().toUtc().toIso8601String();
    final normalizedPayload = <String, dynamic>{
      ...payload,
      if (payload['time_on'] != null) 'time_on': normalizeUtcTime(payload['time_on'].toString()),
    };
    final merged = <String, dynamic>{...old, ...normalizedPayload, 'id': id, 'updated_at': updatedAt};
    final syncPayload = <String, dynamic>{...normalizedPayload, 'id': id, 'updated_at': updatedAt};
    final basePayload = <String, dynamic>{for (final key in syncPayload.keys) if (old.containsKey(key)) key: old[key]};
    try {
      await _request('PUT', '/logs/$id', body: normalizedPayload);
      try {
        final authoritative = _map(_data(await _request('GET', '/logs/$id')));
        await localDb.putRecord('logs', id.toString(), authoritative);
      } catch (_) {
        final fallback = <String, dynamic>{...merged};
        if (old['updated_at'] != null) {
          fallback['updated_at'] = old['updated_at'];
        } else {
          fallback.remove('updated_at');
        }
        await localDb.putRecord('logs', id.toString(), fallback);
      }
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      await localDb.putRecord('logs', id.toString(), merged, queueSync: true, basePayload: basePayload, syncPayload: syncPayload);
    }
  }

  Future<void> deleteLog(int id) async {
    try {
      await _request('DELETE', '/logs/$id');
      await localDb.deleteRecord('logs', id.toString());
      final links = await localDb.listRecords('qsl_log_link');
      for (final link in links.where((item) => (item['log_id'] ?? '').toString() == id.toString())) {
        await localDb.deleteCardLogLink((link['qsl_id'] ?? '').toString(), id);
      }
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      await localDb.deleteRecord('logs', id.toString(), queueSync: true);
    }
  }

  Future<List<QslCard>> cardsForLog(int logId) async {
    try {
      final raw = _data(await _request('GET', '/qsl/by-log/$logId'));
      if (raw is! List) return const [];
      final cards = raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      for (final card in cards) {
        await localDb.putRecord('qsl_cards', (card['qsl_id'] ?? '').toString(), card);
        await localDb.putRecord('qsl_log_link', '${card['qsl_id']}:$logId', {'qsl_id': card['qsl_id'], 'log_id': logId});
      }
      return cards.map(QslCard.fromJson).toList(growable: false);
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final links = await localDb.listRecords('qsl_log_link');
      final ids = links.where((link) => (link['log_id'] ?? '').toString() == logId.toString()).map((link) => link['qsl_id']?.toString()).whereType<String>().toSet();
      final cards = await localDb.listRecords('qsl_cards');
      return cards.where((card) => ids.contains(card['qsl_id']?.toString())).map(QslCard.fromJson).toList(growable: false);
    }
  }

  Future<List<QsoLog>> logsForCard(String qslId) async {
    try {
      final raw = _data(await _request('GET', '/qsl/${Uri.encodeComponent(qslId)}/logs'));
      if (raw is! List) return const [];
      final logs = raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      for (final log in logs) {
        await localDb.putRecord('logs', (log['id'] ?? '').toString(), log);
        await localDb.putRecord('qsl_log_link', '$qslId:${log['id']}', {'qsl_id': qslId, 'log_id': log['id']});
      }
      return logs.map(QsoLog.fromJson).toList(growable: false);
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final links = await localDb.listRecords('qsl_log_link');
      final ids = links.where((link) => link['qsl_id']?.toString() == qslId).map((link) => (link['log_id'] ?? '').toString()).toSet();
      final logs = await localDb.listRecords('logs');
      return logs.where((log) => ids.contains((log['id'] ?? '').toString())).map(QsoLog.fromJson).toList(growable: false);
    }
  }

  Future<void> importAdifFromBytes(Uint8List bytes, String fileName) async {
    await _request('POST', '/logs/import', fileBytes: bytes, fileName: fileName);
    await syncNow();
  }

  bool _matchesCardSearchValue(String value, String search) {
    final candidate = value.trim().toUpperCase();
    final query = search.trim().toUpperCase();
    if (query.isEmpty) return true;
    if (query.contains('*')) {
      final expression = RegExp('^${RegExp.escape(query).replaceAll(r'\*', '.*')}\$');
      return expression.hasMatch(candidate);
    }
    return candidate.contains(query);
  }

  Future<List<QslCard>> searchCards({String prefix = '', String status = '', String search = '', String direction = ''}) async {
    try {
      final raw = _data(await _request('GET', '/qsl/search', query: {
        'prefix': prefix,
        'status': status,
        'search': search,
        'direction': direction,
      }));
      final list = raw is List ? raw : _map(raw)['cards'] ?? [];
      if (list is! List) return const [];
      final cards = list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      for (final card in cards) {
        await localDb.putRecord('qsl_cards', (card['qsl_id'] ?? '').toString(), card);
        final logIds = card['log_ids'];
        if (logIds is List) {
          for (final id in logIds) {
            await localDb.putRecord('qsl_log_link', '${card['qsl_id']}:$id', {'qsl_id': card['qsl_id'], 'log_id': id});
          }
        }
      }
      return cards.map(QslCard.fromJson).toList(growable: false);
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final list = await localDb.listRecords('qsl_cards');
      final links = await localDb.listRecords('qsl_log_link');
      final logs = await localDb.listRecords('logs');
      final logsById = <String, Map<String, dynamic>>{
        for (final log in logs) (log['id'] ?? '').toString(): log,
      };
      final statuses = status.split(',').map((value) => value.trim()).where((value) => value.isNotEmpty).toSet();
      final filtered = list.where((card) {
        final id = card['qsl_id']?.toString().toUpperCase() ?? '';
        if (prefix.isNotEmpty && !id.startsWith(prefix.toUpperCase())) return false;
        if (statuses.isNotEmpty && !statuses.contains(card['status']?.toString())) return false;
        if (direction.isNotEmpty && card['direction']?.toString().toUpperCase() != direction.toUpperCase()) return false;
        if (search.trim().isNotEmpty) {
          final linkedIds = links
              .where((link) => link['qsl_id']?.toString() == card['qsl_id']?.toString())
              .map((link) => (link['log_id'] ?? '').toString());
          final relatedLogs = linkedIds.map((logId) => logsById[logId]).whereType<Map<String, dynamic>>();
          final cachedCallsigns = card['callsigns'] is List ? (card['callsigns'] as List).map((value) => value.toString()) : const <String>[];
          final callMatch = relatedLogs.any((log) =>
            _matchesCardSearchValue(log['station_callsign']?.toString() ?? '', search) ||
            _matchesCardSearchValue(log['my_callsign']?.toString() ?? '', search)
          ) || cachedCallsigns.any((value) => _matchesCardSearchValue(value, search));
          if (!_matchesCardSearchValue(id, search) && !callMatch) return false;
        }
        return true;
      }).map((card) {
        final id = card['qsl_id']?.toString();
        final cardLinks = links.where((link) => link['qsl_id']?.toString() == id).toList(growable: false);
        final relatedLogs = cardLinks
            .map((link) => logsById[(link['log_id'] ?? '').toString()])
            .whereType<Map<String, dynamic>>()
            .toList(growable: false);
        final derivedCallsigns = relatedLogs
            .map((log) => (log['station_callsign'] ?? '').toString().trim().toUpperCase())
            .where((value) => value.isNotEmpty)
            .toSet()
            .toList(growable: false);
        return <String, dynamic>{
          ...card,
          'log_ids': cardLinks.map((link) => link['log_id']).toList(),
          'callsigns': derivedCallsigns.isNotEmpty
              ? derivedCallsigns
              : (card['callsigns'] is List ? card['callsigns'] : const []),
        };
      }).toList()
        ..sort((a, b) => (b['created_at']?.toString() ?? '').compareTo(a['created_at']?.toString() ?? ''));
      return filtered.map(QslCard.fromJson).toList(growable: false);
    }
  }

  Future<QslCard> getCard(String qslId) async {
    try {
      final data = _map(_data(await _request('GET', '/qsl/${Uri.encodeComponent(qslId)}')));
      final rawLogs = data['logs'];
      final logIds = <dynamic>[];
      if (rawLogs is List) {
        for (final value in rawLogs.whereType<Map>()) {
          final log = Map<String, dynamic>.from(value);
          final id = log['id'];
          if (id == null) continue;
          logIds.add(id);
          await localDb.putRecord('logs', id.toString(), log);
          await localDb.putRecord('qsl_log_link', '$qslId:$id', {'qsl_id': qslId, 'log_id': id});
        }
      }
      if (data['log_ids'] is List) logIds.addAll(data['log_ids'] as List);
      data['log_ids'] = logIds.toSet().toList();
      await localDb.putRecord('qsl_cards', qslId, data);
      return QslCard.fromJson(data);
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final data = await localDb.getRecord('qsl_cards', qslId);
      if (data == null) throw QslApiException('本地缓存中没有卡片 $qslId，请连接服务端同步后再查询');
      final links = await localDb.listRecords('qsl_log_link');
      data['log_ids'] = links.where((link) => link['qsl_id']?.toString() == qslId).map((link) => link['log_id']).toList();
      return QslCard.fromJson(data);
    }
  }

  Future<Map<String, dynamic>> generateCards({
    required List<int> logIds,
    required String direction,
    required String mode,
    int? year,
    String initialStatus = 'pending',
    String? processedAt,
    bool allowOfflineNumbering = false,
  }) async {
    if (!['RC', 'TC'].contains(direction)) throw const QslApiException('编号方向无效');
    // If an online allocation request times out after the server committed it,
    // automatically issuing a second offline number could link the same log to
    // two cards. Offline numbering is therefore used only when offline mode was
    // already active before the user initiated the operation.
    final offlineAtStart = offlineMode;
    final allocationYear = year ?? DateTime.now().toUtc().year;
    if (allocationYear < 2000 || allocationYear > 2099) {
      throw const QslApiException('QSL 编号年份必须在 2000 至 2099 之间');
    }
    try {
      final response = _map(await _request('POST', '/qsl/generate', body: {
        'log_ids': logIds,
        'direction': direction,
        'mode': mode,
        'year': allocationYear,
        'initial_status': initialStatus,
        if (initialStatus != 'pending' && processedAt != null) 'processed_at': processedAt,
        'enqueue_print': false,
      }));
      await syncNow();
      return response;
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      if (!allowOfflineNumbering) {
        throw const QslApiException('当前离线编号分配已关闭，请在设置中启用后重试');
      }
      if (!offlineAtStart) {
        throw QslApiException('服务器连接在编号分配过程中中断。为避免重复颁发编号，请确认服务器状态后重试。原始错误：$error');
      }
      return _generateCardsOffline(logIds: logIds, direction: direction, mode: mode, year: allocationYear, initialStatus: initialStatus, processedAt: processedAt);
    }
  }

  /// Reassigns one existing QSL card or repairs selected logs whose ADIF
  /// sent/received flag says assigned but whose card/link can no longer be found.
  /// The online request is never retried offline after an ambiguous timeout.
  Future<Map<String, dynamic>> reassignCards({
    String? qslId,
    List<int> logIds = const [],
    required String direction,
    int? year,
    String initialStatus = 'pending',
  }) async {
    if (!['RC', 'TC'].contains(direction)) throw const QslApiException('编号方向无效');
    final offlineAtStart = offlineMode;
    final allocationYear = year ?? DateTime.now().toUtc().year;
    if (allocationYear < 2000 || allocationYear > 2099) throw const QslApiException('QSL 编号年份必须在 2000 至 2099 之间');
    final completedStatus = direction == 'TC' ? 'out_stock' : 'in_stock';
    if (initialStatus != 'pending' && initialStatus != completedStatus) {
      throw const QslApiException('所选出入库状态与卡片方向不匹配');
    }

    try {
      final response = _map(await _request('POST', '/qsl/reassign', body: {
        if (qslId != null && qslId.trim().isNotEmpty) 'qsl_id': qslId.trim(),
        if (logIds.isNotEmpty) 'log_ids': logIds,
        'direction': direction,
        'year': allocationYear,
        'initial_status': initialStatus,
      }));
      try {
        await syncNow();
      } catch (_) {
        // Server commit succeeded; the next regular delta sync will refresh cache.
      }
      return response;
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      if (!offlineAtStart) {
        throw QslApiException('服务器连接在重新分配过程中中断。为避免重复颁发编号，请先刷新卡片状态后重试。原始错误：$error');
      }
    }

    final allLinks = await localDb.listRecords('qsl_log_link');
    final allCards = await localDb.listRecords('qsl_cards');
    final cardsById = <String, Map<String, dynamic>>{
      for (final item in allCards) (item['qsl_id'] ?? '').toString(): item,
    };
    final effectiveLogIds = <int>{...logIds};
    final requestedId = qslId?.trim() ?? '';
    if (effectiveLogIds.isEmpty && requestedId.isNotEmpty) {
      effectiveLogIds.addAll(allLinks
          .where((link) => link['qsl_id']?.toString() == requestedId)
          .map((link) => int.tryParse((link['log_id'] ?? '').toString()))
          .whereType<int>());
    }
    if (effectiveLogIds.isEmpty) {
      throw const QslApiException('离线缓存中没有该卡片的关联日志；请先连接服务端刷新，或从日志列表选择需要修复的记录');
    }

    final groups = <String, List<int>>{};
    final sourceCards = <String, Map<String, dynamic>>{};
    for (final id in effectiveLogIds) {
      final log = await localDb.getRecord('logs', id.toString());
      if (log == null) throw QslApiException('本地缓存中缺少日志 $id，无法重新分配');
      final matchingLinks = allLinks.where((link) {
        if ((link['log_id'] ?? '').toString() != id.toString()) return false;
        final linkedId = (link['qsl_id'] ?? '').toString();
        final linkedCard = cardsById[linkedId];
        final idDirection = linkedId.length >= 10 ? linkedId.substring(8, 10).toUpperCase() : '';
        return linkedCard?['direction']?.toString().toUpperCase() == direction || idDirection == direction;
      }).toList(growable: false);
      if (matchingLinks.length > 1) throw QslApiException('日志 $id 存在多个同方向 QSL 关联，请先在线检查数据');
      final oldId = matchingLinks.isEmpty ? '' : (matchingLinks.single['qsl_id'] ?? '').toString();
      final source = oldId.isEmpty ? null : cardsById[oldId];
      final orphanCallsign = (log['station_callsign'] ?? '').toString().trim().toUpperCase();
      final groupKey = source == null ? 'orphan:$direction:${orphanCallsign.isEmpty ? 'LOG-$id' : orphanCallsign}' : oldId;
      groups.putIfAbsent(groupKey, () => <int>[]).add(id);
      if (source != null) sourceCards[groupKey] = source;
    }

    final yearCode = (allocationYear % 100).toString().padLeft(2, '0');
    final counterKey = '$yearCode:$direction';
    final counter = await localDb.getRecord('qsl_serial_counter', counterKey);
    var serial = int.tryParse((counter?['last_serial'] ?? '0').toString()) ?? 0;
    final pattern = RegExp('^$yearCode(\\d{6})$direction[0-9A-F]{16}\$', caseSensitive: false);
    for (final item in allCards) {
      final match = pattern.firstMatch((item['qsl_id'] ?? '').toString().toUpperCase());
      if (match != null) serial = max(serial, int.tryParse(match.group(1)!) ?? 0);
    }

    final now = DateTime.now().toUtc();
    final nowText = '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    final nowIso = now.toIso8601String();
    final statusField = direction == 'TC' ? 'qsl_sent' : 'qsl_rcvd';
    final dateField = direction == 'TC' ? 'qsl_sent_date' : 'qsl_rcvd_date';
    final generated = <Map<String, dynamic>>[];

    for (final entry in groups.entries) {
      final source = sourceCards[entry.key];
      final status = source?['status']?.toString() ?? initialStatus;
      if (status != 'pending' && status != completedStatus) {
        throw QslApiException('源卡片状态 $status 与方向不匹配');
      }
      final processedAt = status == 'pending' ? null : (source?['processed_at']?.toString().isNotEmpty == true ? source!['processed_at'].toString() : nowText);
      final processedDate = status == 'pending' ? null : processedAt!.substring(0, 10).replaceAll('-', '');
      serial++;
      final randomHex = LocalDatabase.newId().replaceAll('-', '').toUpperCase().substring(0, 16);
      final newQslId = '$yearCode${serial.toString().padLeft(6, '0')}$direction$randomHex';
      final ids = entry.value;
      final newCard = <String, dynamic>{
        'qsl_id': newQslId,
        'direction': direction,
        'status': status,
        'processed_at': processedAt,
        'created_at': nowIso,
        'updated_at': nowIso,
        'log_ids': ids,
      };
      final updatedLogs = <String, Map<String, dynamic>>{};
      for (final id in ids) {
        final log = await localDb.getRecord('logs', id.toString());
        if (log == null) throw QslApiException('本地缓存中缺少日志 $id，无法重新分配');
        updatedLogs[id.toString()] = <String, dynamic>{
          ...log,
          statusField: 'Y',
          dateField: processedDate,
          'updated_at': nowIso,
        };
      }
      await localDb.applyOfflineQslReassignment(
        newCard: newCard,
        logIds: ids,
        statusField: statusField,
        dateField: dateField,
        direction: direction,
        updatedLogs: updatedLogs,
      );
      generated.add({
        'qsl_id': newQslId,
        'old_qsl_id': source?['qsl_id'],
        'direction': direction,
        'status': status,
        'processed_at': processedAt,
        'log_ids': ids,
      });
    }

    await localDb.putRecord('qsl_serial_counter', counterKey, {
      'year': yearCode,
      'direction': direction,
      'last_serial': serial,
    });
    return {
      'success': true,
      'data': generated,
      'offline_pending': true,
      'message': '已在本机重新分配编号，联网后自动同步服务器',
    };
  }

  Future<Map<String, dynamic>> _generateCardsOffline({
    required List<int> logIds,
    required String direction,
    required String mode,
    required int year,
    String initialStatus = 'pending',
    String? processedAt,
  }) async {
    if (logIds.isEmpty) throw const QslApiException('请选择要分配编号的日志');
    final logs = <Map<String, dynamic>>[];
    final links = await localDb.listRecords('qsl_log_link');
    final cards = await localDb.listRecords('qsl_cards');
    for (final id in logIds.toSet()) {
      final log = await localDb.getRecord('logs', id.toString());
      if (log == null) throw QslApiException('本地缓存中缺少日志 $id，无法离线分配编号');
      final alreadyLinked = links.any((link) =>
        (link['log_id'] ?? '').toString() == id.toString() &&
        cards.any((card) => card['qsl_id']?.toString() == link['qsl_id']?.toString() && card['direction']?.toString() == direction));
      final flag = direction == 'TC' ? log['qsl_sent'] : log['qsl_rcvd'];
      if (alreadyLinked || flag?.toString().toUpperCase() == 'Y') {
        throw QslApiException('日志 $id 已有对应方向的 QSL 编号，请先刷新日志列表');
      }
      logs.add(log);
    }

    if (year < 2000 || year > 2099) throw const QslApiException('QSL 编号年份必须在 2000 至 2099 之间');
    final yearCode = (year % 100).toString().padLeft(2, '0');
    final counterKey = '$yearCode:$direction';
    final counter = await localDb.getRecord('qsl_serial_counter', counterKey);
    var serial = int.tryParse((counter?['last_serial'] ?? '0').toString()) ?? 0;
    final pattern = RegExp('^$yearCode(\\d{6})$direction[0-9A-F]{16}\$', caseSensitive: false);
    for (final card in cards) {
      final id = card['qsl_id']?.toString().toUpperCase() ?? '';
      final match = pattern.firstMatch(id);
      if (match != null) serial = max(serial, int.tryParse(match.group(1)!) ?? 0);
    }

    final groups = <List<Map<String, dynamic>>>[];
    if (mode == 'single') {
      final callsigns = logs.map((log) => log['station_callsign']?.toString().trim().toUpperCase() ?? '').toSet();
      if (callsigns.length > 1) throw const QslApiException('合并为一张卡要求所有日志属于同一对方呼号');
      groups.add(logs);
    } else {
      groups.addAll(logs.map((log) => [log]));
    }

    final now = DateTime.now().toUtc().toIso8601String();
    final completedStatus = direction == 'TC' ? 'out_stock' : 'in_stock';
    if (initialStatus != 'pending' && initialStatus != completedStatus) throw const QslApiException('补录状态与卡片方向不匹配');
    final backfillAt = initialStatus == 'pending' ? null : (processedAt ?? '$year-12-31 08:00:00');
    final backfillDate = backfillAt?.substring(0, 10).replaceAll('-', '');
    final generated = <Map<String, dynamic>>[];
    for (final group in groups) {
      serial++;
      final randomHex = LocalDatabase.newId().replaceAll('-', '').toUpperCase().substring(0, 16);
      final qslId = '$yearCode${serial.toString().padLeft(6, '0')}$direction$randomHex';
      final card = <String, dynamic>{
        'qsl_id': qslId,
        'direction': direction,
        'status': initialStatus,
        'processed_at': backfillAt,
        'created_at': now,
        'updated_at': now,
        'log_ids': group.map((log) => log['id']).toList(),
      };
      await localDb.putRecord('qsl_cards', qslId, card, queueSync: true, basePayload: const {}, syncPayload: card);
      final assignedIds = <int>[];
      for (final log in group) {
        final id = int.tryParse((log['id'] ?? '').toString());
        if (id == null) continue;
        assignedIds.add(id);
        final link = {'qsl_id': qslId, 'log_id': id};
        await localDb.putRecord('qsl_log_link', '$qslId:$id', link, queueSync: true, basePayload: const {}, syncPayload: link);
        final statusField = direction == 'TC' ? 'qsl_sent' : 'qsl_rcvd';
        final dateField = direction == 'TC' ? 'qsl_sent_date' : 'qsl_rcvd_date';
        final backfillDateFields = backfillDate == null ? null : <String, dynamic>{dateField: backfillDate};
        final updatedLog = <String, dynamic>{...log, statusField: 'Y', ...?backfillDateFields, 'updated_at': now};
        await localDb.putRecord('logs', id.toString(), updatedLog, queueSync: true, basePayload: log, syncPayload: updatedLog);
      }
      generated.add({'qsl_id': qslId, 'log_ids': assignedIds});
    }
    await localDb.putRecord('qsl_serial_counter', counterKey, {
      'year': yearCode, 'direction': direction, 'last_serial': serial,
    });
    return {
      'success': true,
      'data': generated,
      'print_queue_items': const [],
      'offline_pending': true,
      'message': '已在本机离线分配编号，重新连接服务端后自动同步。打印任务需单独加入队列。',
    };
  }

  Future<List<QslCard>> mergeCandidatesForLogs({
    required List<int> logIds,
    required String direction,
  }) async {
    try {
      final raw = _data(await _request('POST', '/qsl/merge-candidates', body: {
        'log_ids': logIds,
        'direction': direction,
      }));
      if (raw is! List) return const [];
      final cards = raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
      for (final card in cards) {
        final qslId = card['qsl_id']?.toString() ?? '';
        if (qslId.isEmpty) continue;
        await localDb.putRecord('qsl_cards', qslId, card);
        final linkedLogIds = card['log_ids'];
        if (linkedLogIds is List) {
          for (final id in linkedLogIds) {
            final link = {'qsl_id': qslId, 'log_id': id};
            await localDb.putRecord('qsl_log_link', '$qslId:$id', link);
          }
        }
      }
      return cards.map(QslCard.fromJson).toList(growable: false);
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;

      final selectedIds = logIds.map((id) => id.toString()).toSet();
      final links = await localDb.listRecords('qsl_log_link');
      final cardRecords = await localDb.listRecords('qsl_cards');
      final logs = await localDb.listRecords('logs');
      final cardsById = <String, Map<String, dynamic>>{
        for (final card in cardRecords) (card['qsl_id'] ?? '').toString(): card,
      };
      final logsById = <String, Map<String, dynamic>>{
        for (final log in logs) (log['id'] ?? '').toString(): log,
      };
      final candidateIds = links
          .where((link) => selectedIds.contains((link['log_id'] ?? '').toString()))
          .map((link) => (link['qsl_id'] ?? '').toString())
          .where((id) => id.isNotEmpty)
          .toSet();

      final candidates = <QslCard>[];
      for (final qslId in candidateIds) {
        final card = cardsById[qslId];
        if (card == null || card['direction']?.toString().toUpperCase() != direction.toUpperCase()) continue;
        final cardLinks = links.where((link) => (link['qsl_id'] ?? '').toString() == qslId).toList();
        final linkedLogs = cardLinks
            .map((link) => logsById[(link['log_id'] ?? '').toString()])
            .whereType<Map<String, dynamic>>()
            .toList();
        final matchedIds = cardLinks
            .where((link) => selectedIds.contains((link['log_id'] ?? '').toString()))
            .map((link) => (link['log_id'] ?? '').toString())
            .toList();
        final callsigns = linkedLogs
            .map((log) => log['station_callsign']?.toString().trim().toUpperCase() ?? '')
            .where((callsign) => callsign.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
        candidates.add(QslCard.fromJson({
          ...card,
          'log_ids': cardLinks.map((link) => link['log_id']).toList(),
          'callsigns': callsigns,
          'matched_log_ids': matchedIds,
          'matched_log_count': matchedIds.length,
        }));
      }
      candidates.sort((a, b) => a.qslId.compareTo(b.qslId));
      return candidates;
    }
  }

  Future<Map<String, dynamic>> mergeLogsIntoCard({
    required String qslId,
    required List<int> logIds,
    required String direction,
  }) async {
    try {
      final response = _map(await _request('POST', '/qsl/merge', body: {
        'qsl_id': qslId,
        'log_ids': logIds,
        'direction': direction,
      }));
      await syncNow();
      return response;
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;

      final targetCard = await localDb.getRecord('qsl_cards', qslId);
      if (targetCard == null || targetCard['direction']?.toString() != direction) {
        throw QslApiException('本地没有方向匹配的 QSL 编号 $qslId');
      }

      final cards = await localDb.listRecords('qsl_cards');
      final cardsById = <String, Map<String, dynamic>>{
        for (final item in cards) (item['qsl_id'] ?? '').toString(): item,
      };
      final links = await localDb.listRecords('qsl_log_link');
      final statusField = direction == 'TC' ? 'qsl_sent' : 'qsl_rcvd';
      final dateField = direction == 'TC' ? 'qsl_sent_date' : 'qsl_rcvd_date';
      final targetDates = <String>[];
      for (final link in links.where((link) => link['qsl_id']?.toString() == qslId)) {
        final linkedLog = await localDb.getRecord('logs', (link['log_id'] ?? '').toString());
        final value = linkedLog?[dateField]?.toString() ?? '';
        if (value.isNotEmpty) targetDates.add(value);
      }
      targetDates.sort();
      final latestTargetDate = targetDates.isEmpty ? '' : targetDates.last;
      final now = DateTime.now().toUtc().toIso8601String();
      final merged = <int>[];
      final skipped = <int>[];
      final movePlan = <Map<String, dynamic>>[];

      // Validate the entire selection before mutating local records. This keeps
      // a failed offline merge from leaving only part of the selected logs moved.
      for (final id in logIds.toSet()) {
        final log = await localDb.getRecord('logs', id.toString());
        if (log == null) throw QslApiException('本地缓存中缺少日志 $id');

        final linkedCards = <Map<String, dynamic>>[];
        for (final link in links.where((link) => (link['log_id'] ?? '').toString() == id.toString())) {
          final linkedCard = cardsById[(link['qsl_id'] ?? '').toString()];
          if (linkedCard != null && linkedCard['direction']?.toString() == direction) {
            linkedCards.add(linkedCard);
          }
        }
        final targetAlreadyLinked = linkedCards.any((item) => item['qsl_id']?.toString() == qslId);
        final sourceCards = linkedCards.where((item) => item['qsl_id']?.toString() != qslId).toList(growable: false);

        if (targetAlreadyLinked) {
          if (sourceCards.isNotEmpty) {
            throw QslApiException('日志 $id 同时关联目标编号和其他编号，请先检查数据');
          }
          skipped.add(id);
          continue;
        }
        if (sourceCards.length > 1) {
          throw QslApiException('日志 $id 同时关联多个${direction == 'TC' ? '发卡' : '收卡'}编号，请先检查数据');
        }

        final sourceCard = sourceCards.isEmpty ? null : sourceCards.first;
        if (sourceCard != null && (sourceCard['status']?.toString() ?? 'pending') != (targetCard['status']?.toString() ?? 'pending')) {
          throw QslApiException('日志 $id 所属编号 ${sourceCard['qsl_id']} 与目标编号状态不同，无法合并');
        }
        if (sourceCard == null && log[statusField]?.toString().toUpperCase() == 'Y') {
          throw QslApiException('日志 $id 的${direction == 'TC' ? '发卡' : '收卡'}状态已标记，但没有找到对应编号关联，无法安全合并');
        }

        final updatedLog = <String, dynamic>{
          ...log,
          statusField: 'Y',
          if (sourceCard == null && (targetCard['status']?.toString() ?? 'pending') != 'pending')
            dateField: latestTargetDate.isNotEmpty ? latestTargetDate : (log[dateField]?.toString().isNotEmpty == true ? log[dateField] : DateTime.now().toUtc().toIso8601String().substring(0, 10).replaceAll('-', '')),
          'updated_at': now,
        };
        movePlan.add({
          'id': id,
          'source_qsl_id': sourceCard?['qsl_id']?.toString(),
          'log': log,
          'updated_log': updatedLog,
        });
      }

      final sourceCardIds = <String>{};
      for (final move in movePlan) {
        final id = move['id'] as int;
        final sourceQslId = move['source_qsl_id']?.toString();
        if (sourceQslId != null && sourceQslId.isNotEmpty) {
          await localDb.deleteCardLogLink(sourceQslId, id, queueSync: true);
          sourceCardIds.add(sourceQslId);
        }
        final newLink = {'qsl_id': qslId, 'log_id': id};
        await localDb.putRecord(
          'qsl_log_link',
          '$qslId:$id',
          newLink,
          queueSync: true,
          basePayload: const {},
          syncPayload: newLink,
        );
        final log = move['log'] as Map<String, dynamic>;
        final updatedLog = move['updated_log'] as Map<String, dynamic>;
        await localDb.putRecord('logs', id.toString(), updatedLog, queueSync: true, basePayload: log, syncPayload: updatedLog);
        merged.add(id);
      }

      final emptiedSources = <String>[];
      for (final sourceQslId in sourceCardIds) {
        final remaining = await localDb.listRecords('qsl_log_link');
        if (!remaining.any((link) => link['qsl_id']?.toString() == sourceQslId)) {
          await localDb.deleteRecord('qsl_cards', sourceQslId, queueSync: true);
          emptiedSources.add(sourceQslId);
        }
      }

      if (merged.isNotEmpty) {
        final updatedTarget = <String, dynamic>{...targetCard, 'updated_at': now};
        await localDb.putRecord('qsl_cards', qslId, updatedTarget, queueSync: true, basePayload: targetCard, syncPayload: updatedTarget);
      }

      return {
        'success': true,
        'data': {
          'qsl_id': qslId,
          'direction': direction,
          'merged_count': merged.length,
          'merged_log_ids': merged,
          'skipped_log_ids': skipped,
          'emptied_source_qsl_ids': emptiedSources,
        },
        'offline_pending': true,
      };
    }
  }

  Future<Map<String, dynamic>> addPrintQueue({
    required String qslId,
    required String direction,
    required List<int> logIds,
    String qslMessage = 'PSE',
  }) async {
    final job = <String, dynamic>{
      'client_job_id': LocalDatabase.newId(),
      'type': 'qsl_label',
      'qsl_id': qslId,
      'layout': direction == 'TC' ? 1 : 2,
      'log_ids': logIds,
      'qsl_message': qslMessage,
      'status': 'ready',
      'created_at': DateTime.now().toUtc().toIso8601String(),
    };
    await localDb.enqueuePrintJob(job);
    final synced = await syncNow();
    return {
      'success': true,
      'data': job,
      'offline_pending': !synced,
      'message': synced ? '已加入服务器打印队列' : '已缓存到本机打印队列，连接服务端后自动推送',
    };
  }

  Future<Map<String, dynamic>> scanCard(String qslId) async {
    final normalizedQslId = extractQslIdFromQrPayload(qslId);
    if (normalizedQslId == null || normalizedQslId.isEmpty) {
      throw const QslApiException('二维码中没有找到有效的 QSL 编号');
    }

    try {
      final response = _map(await _request('POST', '/qsl/scan', body: {'qsl_id': normalizedQslId}));
      final data = _map(response['data']);
      await _cacheScanResult(normalizedQslId, data);
      try {
        await getCard(normalizedQslId);
        await logsForCard(normalizedQslId);
      } catch (_) {
        // The scan itself succeeded. A later delta sync can hydrate card details.
      }
      return response;
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final card = await localDb.getRecord('qsl_cards', normalizedQslId);
      if (card == null) throw QslApiException('本地没有卡片 $normalizedQslId 的缓存，请先连接服务端同步卡片数据');
      final links = await localDb.listRecords('qsl_log_link');
      final logIds = links.where((link) => link['qsl_id']?.toString() == normalizedQslId).map((link) => int.tryParse((link['log_id'] ?? '').toString())).whereType<int>().toList();
      if (logIds.isEmpty) throw QslApiException('卡片 $normalizedQslId 没有关联 QSO 缓存，暂时无法离线出入库');
      final direction = card['direction']?.toString() ?? '';
      if (direction != 'TC' && direction != 'RC') throw const QslApiException('卡片方向无效，无法执行出入库');
      final date = DateTime.now().toUtc().toIso8601String().substring(0, 10).replaceAll('-', '');
      final dateField = direction == 'TC' ? 'qsl_sent_date' : 'qsl_rcvd_date';
      if (logIds.isNotEmpty) {
        final first = await localDb.getRecord('logs', logIds.first.toString());
        if (first?[dateField]?.toString() == date) {
          return {'success': true, 'message': '今日已处理（$date）', 'already_processed': true, 'offline_pending': false};
        }
      }
      final status = direction == 'TC' ? 'out_stock' : 'in_stock';
      await localDb.applyOfflineScan(
        qslId: normalizedQslId,
        logIds: logIds,
        dateField: dateField,
        date: date,
        status: status,
        card: card,
        direction: direction,
      );
      final firstLog = await localDb.getRecord('logs', logIds.first.toString()) ?? <String, dynamic>{};
      final outbound = direction == 'TC';
      return {
        'success': true,
        'message': outbound ? '已离线出库，等待同步（日期：$date）' : '已离线入库，等待同步（日期：$date）',
        'offline_pending': true,
        'data': {
          'qsl_id': normalizedQslId,
          'direction': direction,
          'status': status,
          'date': date,
          'updated_logs': logIds.length,
          'callsign': firstLog['station_callsign'],
          'station_callsign': firstLog['my_callsign'],
          'log_count': logIds.length,
        },
      };
    }
  }

  Future<void> _cacheScanResult(String qslId, Map<String, dynamic> data) async {
    if (data.isEmpty) return;
    final card = await localDb.getRecord('qsl_cards', qslId) ?? <String, dynamic>{'qsl_id': qslId};
    if (data['status'] != null) card['status'] = data['status'];
    if (data['direction'] != null) card['direction'] = data['direction'];
    // Keep the previous server timestamp so the next delta can supersede this
    // lightweight cache update with the server's authoritative version.
    await localDb.putRecord('qsl_cards', qslId, card);
    final direction = data['direction']?.toString();
    final date = data['date']?.toString();
    if (direction != 'TC' && direction != 'RC') return;
    final links = await localDb.listRecords('qsl_log_link');
    final ids = links.where((link) => link['qsl_id']?.toString() == qslId).map((link) => (link['log_id'] ?? '').toString());
    final dateField = direction == 'TC' ? 'qsl_sent_date' : 'qsl_rcvd_date';
    for (final id in ids) {
      final log = await localDb.getRecord('logs', id);
      if (log == null) continue;
      log[dateField] = date;
      await localDb.putRecord('logs', id, log);
    }
  }

  Future<void> removeCardLog(String qslId, int logId) async {
    try {
      await _request('DELETE', '/qsl/$qslId/log/$logId');
      await localDb.deleteCardLogLink(qslId, logId);
      await syncNow();
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      await localDb.deleteCardLogLink(qslId, logId, queueSync: true);
    }
  }

  Future<({List<AddressEntry> entries, int total, int pages})> addresses({int page = 1, int limit = 30, String search = ''}) async {
    try {
      final raw = await _request('GET', '/address', query: {'page': page, 'limit': limit, 'search': search});
      final unwrapped = _data(raw);
      final rawMap = _map(raw);
      final dataMap = _map(unwrapped);
      final rows = unwrapped is List ? unwrapped : (dataMap['addresses'] ?? dataMap['items'] ?? []);
      final pagination = _map(rawMap['pagination'] ?? dataMap['pagination']);
      final list = rows is List ? rows : const [];
      final values = list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      for (final record in values) {
        await localDb.putRecord('addresses', (record['callsign'] ?? '').toString(), record);
      }
      final totalValue = pagination['total'] ?? dataMap['total'] ?? rawMap['total'] ?? list.length;
      final pagesValue = pagination['pages'] ?? dataMap['pages'] ?? rawMap['pages'] ?? 1;
      return (
        entries: values.map(AddressEntry.fromJson).toList(),
        total: totalValue is num ? totalValue.toInt() : int.tryParse(totalValue.toString()) ?? list.length,
        pages: pagesValue is num ? pagesValue.toInt() : int.tryParse(pagesValue.toString()) ?? 1,
      );
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final records = await localDb.listRecords('addresses');
      final filtered = records.where((item) => search.isEmpty || (item['callsign']?.toString().toUpperCase().contains(search.toUpperCase()) ?? false) || (item['name']?.toString().toUpperCase().contains(search.toUpperCase()) ?? false)).toList()
        ..sort((a, b) => (a['callsign']?.toString() ?? '').compareTo(b['callsign']?.toString() ?? ''));
      final start = ((page - 1) * limit).clamp(0, filtered.length).toInt();
      final end = (start + limit).clamp(start, filtered.length).toInt();
      final total = filtered.length;
      return (entries: filtered.sublist(start, end).map(AddressEntry.fromJson).toList(), total: total, pages: total == 0 ? 1 : (total / limit).ceil());
    }
  }

  Future<AddressEntry> address(String callsign) async {
    final key = callsign.toUpperCase();
    try {
      final data = _map(_data(await _request('GET', '/address/callsign/${Uri.encodeComponent(key)}')));
      await localDb.putRecord('addresses', key, data);
      return AddressEntry.fromJson(data);
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final data = await localDb.getRecord('addresses', key);
      if (data == null) throw QslApiException('本地地址簿中没有 $key');
      return AddressEntry.fromJson(data);
    }
  }

  Future<void> createAddress(Map<String, dynamic> payload) async => _saveAddress(payload);

  Future<void> updateAddress(String callsign, Map<String, dynamic> payload) async => _saveAddress({'callsign': callsign, ...payload});

  Future<void> _saveAddress(Map<String, dynamic> payload) async {
    final callsign = (payload['callsign'] ?? '').toString().trim().toUpperCase();
    if (callsign.isEmpty) throw const QslApiException('呼号不能为空');
    final existing = await localDb.getRecord('addresses', callsign);
    final merged = <String, dynamic>{
      ...?existing,
      ...payload,
      'callsign': callsign,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    final syncPayload = <String, dynamic>{...payload, 'callsign': callsign, 'updated_at': merged['updated_at']};
    final basePayload = <String, dynamic>{for (final key in syncPayload.keys) if (existing?.containsKey(key) == true) key: existing![key]};
    try {
      await _request('POST', '/address', body: merged);
      try {
        final authoritative = _map(_data(await _request('GET', '/address/callsign/${Uri.encodeComponent(callsign)}')));
        await localDb.putRecord('addresses', callsign, authoritative);
      } catch (_) {
        final fallback = <String, dynamic>{...merged};
        if (existing?['updated_at'] != null) {
          fallback['updated_at'] = existing!['updated_at'];
        } else {
          fallback.remove('updated_at');
        }
        await localDb.putRecord('addresses', callsign, fallback);
      }
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      await localDb.putRecord('addresses', callsign, merged, queueSync: true, basePayload: existing == null ? null : basePayload, syncPayload: syncPayload);
    }
  }

  Future<void> deleteAddress(String callsign) async {
    final key = callsign.toUpperCase();
    try {
      await _request('DELETE', '/address/$key');
      await localDb.deleteRecord('addresses', key);
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      await localDb.deleteRecord('addresses', key, queueSync: true);
    }
  }

  Future<AddressEntry?> defaultSender() async {
    try {
      final map = _map(_data(await _request('GET', '/address/sender/default')));
      if (map.isEmpty) return null;
      await localDb.putRecord('sender_default', '1', map);
      return AddressEntry.fromJson(map);
    } catch (error) {
      if (!_canUseOffline(error)) return null;
      final map = await localDb.getRecord('sender_default', '1');
      return map == null ? null : AddressEntry.fromJson(map);
    }
  }

  Future<void> setDefaultSender(Map<String, dynamic> payload) async {
    final old = await localDb.getRecord('sender_default', '1');
    final updatedAt = DateTime.now().toUtc().toIso8601String();
    final merged = <String, dynamic>{'id': 1, ...?old, ...payload, 'updated_at': updatedAt};
    final syncPayload = <String, dynamic>{'id': 1, ...payload, 'updated_at': updatedAt};
    final basePayload = <String, dynamic>{for (final key in syncPayload.keys) if (old?.containsKey(key) == true) key: old![key]};
    try {
      await _request('PUT', '/address/sender/default', body: payload);
      try {
        final authoritative = _map(_data(await _request('GET', '/address/sender/default')));
        await localDb.putRecord('sender_default', '1', authoritative);
      } catch (_) {
        final fallback = <String, dynamic>{...merged};
        if (old?['updated_at'] != null) {
          fallback['updated_at'] = old!['updated_at'];
        } else {
          fallback.remove('updated_at');
        }
        await localDb.putRecord('sender_default', '1', fallback);
      }
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      await localDb.putRecord('sender_default', '1', merged, queueSync: true, basePayload: old == null ? null : basePayload, syncPayload: syncPayload);
    }
  }

  Future<Map<String, dynamic>> printAddressLabel(AddressEntry entry, {required String direction}) async {
    if (direction != 'FROM' && direction != 'TO') {
      throw ArgumentError.value(direction, 'direction', '必须为 FROM 或 TO');
    }

    // The mobile client never derives one from the other. Keep country as an
    // independent optional field so label payloads preserve the user's entry.
    final address = <String, dynamic>{
      'name': entry.name.trim(),
      'address': entry.address.trim(),
      'zip': entry.postalCode.trim(),
      'phone': entry.phone.trim(),
      'type': direction == 'FROM' ? 'sender' : 'receiver',
      'direction': direction,
    };
    final country = entry.country.trim();
    if (country.isNotEmpty) address['country'] = country;
    final job = <String, dynamic>{
      'client_job_id': LocalDatabase.newId(),
      'type': 'address_label',
      'direction': direction,
      if (direction == 'FROM') 'sender': address,
      if (direction == 'TO') 'receiver': address,
      'status': 'ready',
      'created_at': DateTime.now().toUtc().toIso8601String(),
    };
    await localDb.enqueuePrintJob(job);
    final synced = await syncNow();
    return {
      'success': true,
      'data': job,
      'offline_pending': !synced,
      'message': synced ? '已加入服务器打印队列' : '已缓存到本机打印队列，连接服务端后自动推送',
    };
  }

  Future<Map<String, dynamic>> config() async => _map(_data(await _request('GET', '/config')));
  Future<void> updateConfig(Map<String, dynamic> payload) async => _request('PUT', '/config', body: payload);

  Future<List<String>> callsigns() async {
    try {
      final raw = _data(await _request('GET', '/config/callsigns'));
      final list = raw is List ? raw : _map(raw)['callsigns'] ?? [];
      if (list is! List) return const [];
      final values = list
          .map((value) => value.toString().trim().toUpperCase())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList()
        ..sort();

      // Treat the server response as the authoritative callsign snapshot.
      // Remove stale cached entries as well as adding new ones, so a callsign
      // deleted on the web is not offered by the mobile app while offline.
      final cached = await localDb.listRecords('callsigns');
      final current = values.toSet();
      for (final record in cached) {
        final cachedCallsign = (record['callsign'] ?? '').toString().trim().toUpperCase();
        if (cachedCallsign.isNotEmpty && !current.contains(cachedCallsign)) {
          await localDb.deleteRecord('callsigns', cachedCallsign);
        }
      }
      for (final callsign in values) {
        await localDb.putRecord('callsigns', callsign, {'callsign': callsign});
      }
      return values;
    } catch (error) {
      if (!_canUseOffline(error)) rethrow;
      final records = await localDb.listRecords('callsigns');
      return records.map((record) => record['callsign']?.toString() ?? '').where((value) => value.isNotEmpty).toList()..sort();
    }
  }
}

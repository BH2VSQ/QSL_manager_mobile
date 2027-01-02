import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/qsl_api.dart';
import '../services/local_database.dart';

class AppController extends ChangeNotifier {
  AppController({required this.preferences, required this.api, required this.localDb}) {
    api.onTransportFailure = _handleTransportFailure;
    _lifecycleListener = AppLifecycleListener(onResume: () {
      if (!_checkingHealth) unawaited(checkHealth());
    });
  }

  static const _baseUrlKey = 'api_base_url';
  static const _darkModeKey = 'dark_mode';
  static const _nfcEnabledKey = 'nfc_enabled';
  static const _queryBaseUrlKey = 'nfc_query_base_url';
  static const _nfcPasswordKey = 'nfc_password';
  static const _offlineQslNumberingKey = 'offline_qsl_numbering_enabled';

  final SharedPreferencesAsync preferences;
  final QslApi api;
  final LocalDatabase localDb;

  String baseUrl = 'http://10.0.2.2:7055/api';
  String? lastHealthUrl;
  bool online = false;
  String? lastError;
  bool darkMode = true;
  int connectionRevision = 0;
  bool nfcEnabled = false;
  bool offlineQslNumberingEnabled = false;
  String queryBaseUrl = '';
  String nfcPassword = '';
  int pendingChanges = 0;
  int pendingPrintJobs = 0;
  DateTime? lastSyncAt;
  bool syncing = false;
  int cacheRevision = 0;
  Map<String, int> localCacheCounts = const {};
  late final AppLifecycleListener _lifecycleListener;
  bool _checkingHealth = false;
  int _failedHeartbeats = 0;
  static const int heartbeatFailureLimit = 3;
  bool _hasCompletedStartupCheck = false;

  void _handleTransportFailure(Object error) {
    if (!online) return;
    online = false;
    api.offlineMode = true;
    _failedHeartbeats = heartbeatFailureLimit;
    final reason = error is TimeoutException
        ? '请求超时'
        : error is QslApiException
            ? 'HTTP ${error.statusCode ?? '连接错误'}'
            : '网络连接失败';
    lastError = '服务器连接中断（$reason），已自动切换到离线模式';
    notifyListeners();
  }

  static Future<AppController> create() async {
    final prefs = SharedPreferencesAsync();
    final saved = await prefs.getString(_baseUrlKey);
    final baseUrl = normalizeApiBaseUrl(saved ?? 'http://10.0.2.2:7055/api');
    final darkMode = await prefs.getBool(_darkModeKey) ?? true;
    final nfcEnabled = await prefs.getBool(_nfcEnabledKey) ?? false;
    final queryBaseUrl = await prefs.getString(_queryBaseUrlKey) ?? '';
    final nfcPassword = await prefs.getString(_nfcPasswordKey) ?? '';
    final offlineQslNumberingEnabled = await prefs.getBool(_offlineQslNumberingKey) ?? false;
    final localDb = await LocalDatabase.open();
    return AppController(
      preferences: prefs,
      localDb: localDb,
      api: QslApi(baseUrl: baseUrl, localDb: localDb),
    )
      ..baseUrl = baseUrl
      ..darkMode = darkMode
      ..nfcEnabled = nfcEnabled
      ..queryBaseUrl = queryBaseUrl
      ..nfcPassword = nfcPassword
      ..offlineQslNumberingEnabled = offlineQslNumberingEnabled;
  }

  Future<void> setBaseUrl(String value) async {
    final normalized = value.trim().replaceFirst(RegExp(r'/+$'), '');
    if (normalized.isEmpty) {
      throw const FormatException('服务器地址不能为空');
    }
    baseUrl = normalizeApiBaseUrl(normalized);
    api.setBaseUrl(baseUrl);
    api.offlineMode = true;
    online = false;
    lastError = null;
    connectionRevision++;
    await preferences.setString(_baseUrlKey, baseUrl);
    notifyListeners();
  }


  Future<void> setDarkMode(bool value) async {
    darkMode = value;
    await preferences.setBool(_darkModeKey, value);
    notifyListeners();
  }

  Future<void> setNfcEnabled(bool value) async {
    nfcEnabled = value;
    await preferences.setBool(_nfcEnabledKey, value);
    notifyListeners();
  }

  Future<void> setOfflineQslNumberingEnabled(bool value) async {
    offlineQslNumberingEnabled = value;
    await preferences.setBool(_offlineQslNumberingKey, value);
    notifyListeners();
  }

  Future<void> setQueryBaseUrl(String value) async {
    queryBaseUrl = value.trim().replaceFirst(RegExp(r'/+$'), '');
    await preferences.setString(_queryBaseUrlKey, queryBaseUrl);
    notifyListeners();
  }

  Future<void> setNfcPassword(String value) async {
    nfcPassword = value.trim();
    await preferences.setString(_nfcPasswordKey, nfcPassword);
    notifyListeners();
  }


  /// One explicit connection attempt. Startup performs at most three short
  /// heartbeat attempts; after that the app remains offline until user refresh.
  Future<bool> checkHealth({
    bool retry = false,
    bool synchronizeOnSuccess = true,
    bool forceSync = false,
    Duration? syncBudget,
  }) async {
    if (_checkingHealth) {
      // Startup/resume synchronization may already be running. An explicit
      // pull-to-refresh must still be able to detect a disconnect immediately
      // instead of inheriting the long-running sync's stale online state.
      if (!retry) return online;
      try {
        await api.health().timeout(const Duration(milliseconds: 2200));
        return online;
      } catch (error) {
        _failedHeartbeats++;
        if (online) {
          _handleTransportFailure(error);
        } else {
          api.offlineMode = true;
        }
        return false;
      }
    }
    if (!retry && _hasCompletedStartupCheck && !online) return false;
    final wasOnlineBeforeCheck = online;
    _checkingHealth = true;
    lastHealthUrl = api.healthUrl.toString();
    try {
      await api.health().timeout(const Duration(milliseconds: 2200));
      _failedHeartbeats = 0;
      final wasOffline = !online;
      online = true;
      api.offlineMode = false;
      lastError = null;
      final bootstrapRequired = await localDb.requiresFullBootstrap;
      if (synchronizeOnSuccess &&
          (forceSync || wasOffline || bootstrapRequired || pendingChanges > 0 || pendingPrintJobs > 0)) {
        syncing = true;
        notifyListeners();
        final synced = await api.syncNow(maxDuration: syncBudget);
        if (synced) {
          lastSyncAt = DateTime.now();
        } else if (online) {
          lastError = '服务器仍可连接，但本次同步未完成：${api.lastSyncError ?? '未知同步错误'}';
        }
        if (!await localDb.requiresFullBootstrap) cacheRevision++;
      }
    } catch (error) {
      _failedHeartbeats++;
      lastError = error.toString();
      // Once a previously-online session loses its heartbeat, switch to the
      // local database immediately. The three-failure tolerance is for the
      // initial connection attempt, not for an established session.
      if (retry || wasOnlineBeforeCheck || _failedHeartbeats >= heartbeatFailureLimit) {
        online = false;
        api.offlineMode = true;
      }
    } finally {
      syncing = false;
      pendingChanges = await localDb.pendingChangeCount();
      pendingPrintJobs = await localDb.pendingPrintJobCount();
      localCacheCounts = await localDb.cacheCounts();
      _checkingHealth = false;
      _hasCompletedStartupCheck = true;
    }
    notifyListeners();
    return online;
  }

  Future<bool> startupHeartbeat() async {
    for (var attempt = 0; attempt < heartbeatFailureLimit; attempt++) {
      final result = await checkHealth(retry: true, synchronizeOnSuccess: true);
      if (result) {
        if (!await localDb.requiresFullBootstrap) return true;
        // Heartbeat succeeded but data transfer failed. Do not repeat a large
        // database download three times during startup; leave an explicit
        // retry path on pull-to-refresh / Settings instead.
        break;
      }
      if (attempt + 1 < heartbeatFailureLimit) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    }
    if (!online) {
      api.offlineMode = true;
    } else if (await localDb.requiresFullBootstrap) {
      lastError = '服务器可连接，但完整数据库尚未成功缓存。请在主页面下拉刷新或在设置中重试同步。';
    }
    notifyListeners();
    return online;
  }

  Map<String, dynamic> get portableSettings => {
    'api_base_url': baseUrl,
    'dark_mode': darkMode,
    'nfc_enabled': nfcEnabled,
    'nfc_query_base_url': queryBaseUrl,
    'nfc_password': nfcPassword,
    'offline_qsl_numbering_enabled': offlineQslNumberingEnabled,
  };

  Future<Uint8List> exportPack() => localDb.exportPack(settings: portableSettings);

  Uint8List attachDeviceSettings(Uint8List packBytes) {
    final document = Map<String, dynamic>.from(jsonDecode(utf8.decode(packBytes)) as Map);
    final settings = document['settings'] is Map
        ? Map<String, dynamic>.from(document['settings'] as Map)
        : <String, dynamic>{};
    settings['mobile'] = portableSettings;
    document['settings'] = settings;
    return Uint8List.fromList(utf8.encode(jsonEncode(document)));
  }

  Future<void> importPack(Uint8List bytes) async {
    final settings = await localDb.importPack(bytes);
    if (settings.isNotEmpty) {
      final restoredUrl = settings['api_base_url']?.toString();
      if (restoredUrl != null && restoredUrl.trim().isNotEmpty) {
        baseUrl = normalizeApiBaseUrl(restoredUrl);
        api.setBaseUrl(baseUrl);
        await preferences.setString(_baseUrlKey, baseUrl);
      }
      if (settings['dark_mode'] is bool) {
        darkMode = settings['dark_mode'] as bool;
        await preferences.setBool(_darkModeKey, darkMode);
      }
      if (settings['nfc_enabled'] is bool) {
        nfcEnabled = settings['nfc_enabled'] as bool;
        await preferences.setBool(_nfcEnabledKey, nfcEnabled);
      }
      if (settings['nfc_query_base_url'] is String) {
        queryBaseUrl = settings['nfc_query_base_url'] as String;
        await preferences.setString(_queryBaseUrlKey, queryBaseUrl);
      }
      if (settings['nfc_password'] is String) {
        nfcPassword = settings['nfc_password'] as String;
        await preferences.setString(_nfcPasswordKey, nfcPassword);
      }
      if (settings['offline_qsl_numbering_enabled'] is bool) {
        offlineQslNumberingEnabled = settings['offline_qsl_numbering_enabled'] as bool;
        await preferences.setBool(_offlineQslNumberingKey, offlineQslNumberingEnabled);
      }
      online = false;
      api.offlineMode = true;
      _hasCompletedStartupCheck = false;
      connectionRevision++;
      notifyListeners();
    }
  }

  Future<bool> synchronize() async {
    syncing = true;
    notifyListeners();
    final healthy = await checkHealth(
      retry: true,
      forceSync: true,
      syncBudget: const Duration(seconds: 20),
    );
    syncing = false;
    notifyListeners();
    return healthy &&
        !await localDb.requiresFullBootstrap &&
        pendingChanges == 0 &&
        pendingPrintJobs == 0;
  }

  @override
  void dispose() {
    api.onTransportFailure = null;
    _lifecycleListener.dispose();
    unawaited(localDb.close());
    super.dispose();
  }
}

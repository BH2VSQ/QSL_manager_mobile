import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/app_theme.dart';
import '../models/models.dart';
import '../widgets/console_widgets.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  DashboardStats? stats;
  List<Map<String, dynamic>> activity = const [];
  bool loading = false;
  bool _loadingData = false;
  bool _refreshAfterCurrentLoad = false;
  bool _explicitRefreshInProgress = false;
  String? error;
  int _observedCacheRevision = 0;

  @override
  void initState() {
    super.initState();
    _observedCacheRevision = widget.controller.cacheRevision;
    widget.controller.addListener(_onControllerChanged);
    _load();
  }

  void _onControllerChanged() {
    final revision = widget.controller.cacheRevision;
    if (!mounted || revision == _observedCacheRevision) return;
    _observedCacheRevision = revision;
    if (_loadingData) {
      if (!_explicitRefreshInProgress) _refreshAfterCurrentLoad = true;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  Future<void> _load({bool retryConnection = false}) async {
    if (_loadingData) return;
    _loadingData = true;
    _explicitRefreshInProgress = retryConnection;
    setState(() {
      // Preserve already-loaded local/server content while pull-to-refresh runs.
      loading = stats == null && activity.isEmpty && widget.controller.online;
      error = null;
    });
    try {
      if (retryConnection) {
        await widget.controller.checkHealth(
          retry: true,
          forceSync: true,
          syncBudget: const Duration(seconds: 12),
        );
      }
      // Page entry never probes the server. Use the selected online/offline
      // data path; only pull-to-refresh explicitly retries connectivity.
      final loadedStats = await widget.controller.api.dashboard();
      final loadedActivity = await widget.controller.api.recentActivity(limit: 10);
      if (mounted) {
        stats = loadedStats;
        activity = loadedActivity;
      }
    } catch (e) {
      if (mounted) {
        error = e.toString();
      }
    } finally {
      _loadingData = false;
      _explicitRefreshInProgress = false;
      if (mounted) setState(() => loading = false);
    }
    if (_refreshAfterCurrentLoad && mounted) {
      _refreshAfterCurrentLoad = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
  }

  String _statusText(String status, String direction) {
    switch (status) {
      case 'pending':
        return direction == 'TC' ? '待出库' : '待入库';
      case 'out_stock':
        return '已寄出';
      case 'in_stock':
        return '已收到';
      default:
        return status.isEmpty ? '-' : status;
    }
  }

  String _dateText(Map<String, dynamic> item) {
    final qsoDate = item['qso_date']?.toString() ?? '';
    if (qsoDate.isNotEmpty) return qsoDate;
    final createdAt = item['created_at']?.toString() ?? '';
    return createdAt.length >= 10 ? createdAt.substring(0, 10) : '-';
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () => _load(retryConnection: true),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 18),
        children: [
          const ConsoleTitle(kicker: '系统 / 总览', title: '运行总览'),
          const SizedBox(height: 14),
          if (error != null)
            ConsolePanel(
              child: Row(children: [
                const Icon(Icons.warning_amber_rounded, color: AppPalette.pink),
                const SizedBox(width: 10),
                Expanded(child: Text(error!, style: const TextStyle(fontSize: 11))),
                IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
              ]),
            ),
          if (error != null) const SizedBox(height: 14),
          if (loading && error == null) consoleProgress(),
          if (!loading) ...[
            const SizedBox(height: 2),
            MetricTile(label: 'QSO 数量', value: stats?.totalLogs),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: MetricTile(label: '已发 QSL', value: stats?.sentCards, accent: AppPalette.pink)),
                const SizedBox(width: 8),
                Expanded(child: MetricTile(label: '已收 QSL', value: stats?.receivedCards)),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: MetricTile(label: '待出库', value: stats?.pendingOut, accent: AppPalette.pink)),
                const SizedBox(width: 8),
                Expanded(child: MetricTile(label: '待入库', value: stats?.pendingIn)),
              ],
            ),
          ],
          const SizedBox(height: 16),
          ConsolePanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(label: '最近活动'),
                const SizedBox(height: 10),
                if (activity.isEmpty)
                  const Text('暂无活动记录', style: TextStyle(fontSize: 10, color: AppPalette.textDim))
                else
                  ...activity.take(8).map((item) {
                    final direction = item['direction']?.toString().toUpperCase() == 'RC' ? 'RC' : 'TC';
                    final callsigns = (item['station_callsigns'] ?? item['station_callsign'] ?? '')
                        .toString()
                        .split(',')
                        .map((callsign) => callsign.trim().toUpperCase())
                        .where((callsign) => callsign.isNotEmpty)
                        .toSet()
                        .toList()
                      ..sort((left, right) => left.compareTo(right));
                    final callsignText = callsigns.isEmpty ? '未知呼号' : callsigns.join(',');
                    final qslId = item['qsl_id']?.toString() ?? '';
                    final status = item['status']?.toString() ?? '';
                    final logCountValue = item['log_count'];
                    final logCount = logCountValue is num
                        ? logCountValue.toInt()
                        : int.tryParse(logCountValue?.toString() ?? '') ?? 0;
                    final date = _dateText(item);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            margin: const EdgeInsets.only(top: 5),
                            decoration: BoxDecoration(
                              color: direction == 'RC' ? AppPalette.pink : AppPalette.cyan,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${direction == 'RC' ? '收到' : '寄出'}${callsignText}的卡片，共${logCount}条日志',
                                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'QSL ID: ${qslId.isEmpty ? '-' : qslId} | 日期: $date | 状态: ${_statusText(status, direction)}',
                                  style: const TextStyle(fontSize: 8.5, color: AppPalette.textDim, height: 1.4),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

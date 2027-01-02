import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/app_theme.dart';
import '../models/models.dart';
import '../widgets/console_widgets.dart';
import '../utils/utc_time.dart';
import 'log_detail_screen.dart';

class LogsScreen extends StatefulWidget {
  const LogsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  final searchController = TextEditingController();
  List<QsoLog> logs = const [];
  final Set<int> selectedIds = <int>{};
  bool loading = false;
  bool generating = false;
  int page = 1;
  int pages = 1;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      loading = widget.controller.online;
      error = null;
      selectedIds.clear();
    });
    try {
      final result = await widget.controller.api.logs(
        page: page,
        limit: 30,
        stationCallsign: searchController.text.trim().toUpperCase(),
      );
      logs = result.logs;
      pages = result.pages < 1 ? 1 : result.pages;
    } catch (e) {
      error = e.toString();
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _showAddLogMenu() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('添加日志'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_note_outlined),
              title: const Text('手动输入'),
              
              onTap: () => Navigator.pop(dialogContext, 'manual'),
            ),
            ListTile(
              leading: const Icon(Icons.file_upload_outlined),
              title: const Text('导入 ADI 文件'),
              
              onTap: () => Navigator.pop(dialogContext, 'adif'),
            ),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消'))],
      ),
    );
    if (!mounted) return;
    if (choice == 'manual') await _addManualLog();
    if (choice == 'adif') await _importAdif();
  }

  Future<void> _addManualLog() async {
    final now = DateTime.now().toUtc();
    final dateText = TextEditingController(
      text: '${now.year.toString().padLeft(4, '0')}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}',
    );
    final timeText = TextEditingController(
      text: '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}',
    );
    final stationCallsign = TextEditingController();
    final myGrid = TextEditingController();
    final comment = TextEditingController();
    final formKey = GlobalKey<FormState>();

    // Match the website editor: use the configured primary callsign when it
    // belongs to the callsign list, otherwise use the sole saved callsign.
    var myCallsign = '';
    var availableCallsigns = <String>[];
    try {
      final savedCallsigns = await widget.controller.api.callsigns();
      String primaryCallsign = '';
      if (widget.controller.online) {
        try {
          final config = await widget.controller.api.config();
          primaryCallsign = (config['primary_callsign'] ?? '').toString().trim().toUpperCase();
        } catch (_) {
          // The cached callsign list is still useful while the server is offline.
        }
      }
      final normalizedCallsigns = savedCallsigns
          .map((value) => value.trim().toUpperCase())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
      availableCallsigns = normalizedCallsigns;
      if (primaryCallsign.isNotEmpty && normalizedCallsigns.contains(primaryCallsign)) {
        myCallsign = primaryCallsign;
      } else if (normalizedCallsigns.length == 1) {
        myCallsign = normalizedCallsigns.single;
      }
    } catch (_) {
      // A missing local callsign list should not block an EYEBALL log.
    }

    try {
      final payload = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (dialogContext) {
          var eyeballType = 'EYEBALL';
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) => AlertDialog(
              
              content: SizedBox(
                width: 440,
                child: Form(
                  key: formKey,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DropdownButtonFormField<String>(
                          initialValue: availableCallsigns.contains(myCallsign) ? myCallsign : null,
                          decoration: const InputDecoration(labelText: '我方呼号 *'),
                          hint: const Text('选择我方呼号'),
                          items: availableCallsigns
                              .map((callsign) => DropdownMenuItem<String>(
                                    value: callsign,
                                    child: Text(callsign),
                                  ))
                              .toList(growable: false),
                          validator: (value) {
                            if (availableCallsigns.isNotEmpty && (value == null || value.isEmpty)) {
                              return '请选择我方呼号';
                            }
                            return null;
                          },
                          onChanged: (value) => setDialogState(() => myCallsign = value ?? ''),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: stationCallsign,
                          autofocus: true,
                          textCapitalization: TextCapitalization.characters,
                          decoration: const InputDecoration(labelText: '对方呼号 *'),
                          validator: (value) => (value == null || value.trim().isEmpty) ? '请输入对方呼号' : null,
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: dateText,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '日期 UTC (YYYYMMDD) *'),
                                validator: (value) {
                                  final text = value?.trim() ?? '';
                                  if (!RegExp(r'^\d{8}$').hasMatch(text)) return '日期格式错误';
                                  final parsed = DateTime.tryParse('${text.substring(0, 4)}-${text.substring(4, 6)}-${text.substring(6, 8)}');
                                  if (parsed == null ||
                                      parsed.year.toString().padLeft(4, '0') != text.substring(0, 4) ||
                                      parsed.month.toString().padLeft(2, '0') != text.substring(4, 6) ||
                                      parsed.day.toString().padLeft(2, '0') != text.substring(6, 8)) {
                                    return '日期无效';
                                  }
                                  return null;
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextFormField(
                                controller: timeText,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(labelText: '时间 UTC *'),
                                validator: (value) {
                                  final text = value?.trim() ?? '';
                                  if (!RegExp(r'^\d{4}(\d{2})?$').hasMatch(text)) return '时间格式错误';
                                  return isValidUtcTime(text) ? null : '时间超出范围';
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: eyeballType,
                          decoration: const InputDecoration(labelText: 'EYEBALL 类型 *'),
                          items: const [
                            DropdownMenuItem(value: 'EYEBALL', child: Text('EYEBALL')),
                            DropdownMenuItem(value: 'Online EYEBALL', child: Text('Online EYEBALL')),
                            DropdownMenuItem(value: 'Club activity', child: Text('Club activity')),
                            DropdownMenuItem(value: 'Other', child: Text('Other')),
                          ],
                          onChanged: (value) => setDialogState(() => eyeballType = value ?? 'EYEBALL'),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: myGrid,
                          textCapitalization: TextCapitalization.characters,
                          decoration: const InputDecoration(labelText: '我方网格 (MY_GRIDSQUARE)'),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: comment,
                          decoration: const InputDecoration(labelText: '备注 (COMMENT)'),
                          minLines: 2,
                          maxLines: 4,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消')),
                FilledButton(
                  onPressed: () {
                    if (!formKey.currentState!.validate()) return;
                    Navigator.pop(dialogContext, <String, dynamic>{
                      'my_callsign': myCallsign.isNotEmpty ? myCallsign : null,
                      'station_callsign': stationCallsign.text.trim().toUpperCase(),
                      'qso_date': dateText.text.trim(),
                      'time_on': normalizeUtcTime(timeText.text),
                      'mode': 'EYEBALL',
                      'submode': eyeballType,
                      'band': 'N/A',
                      'band_rx': 'N/A',
                      'rst_sent': '59+',
                      'rst_rcvd': '59+',
                      'my_gridsquare': myGrid.text.trim().isEmpty ? null : myGrid.text.trim().toUpperCase(),
                      'comment': comment.text.trim(),
                      'qsl_sent': 'N',
                      'qsl_rcvd': 'N',
                    });
                  },
                  child: const Text('保存日志'),
                ),
              ],
            ),
          );
        },
      );
      if (payload == null || !mounted) return;
      final result = await widget.controller.api.createLog(payload);
      final offline = result['offline_pending'] == true;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(offline ? 'EYEBALL 日志已保存到本地，联网后自动同步' : 'EYEBALL 日志已添加')),
      );
      page = 1;
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('添加 EYEBALL 日志失败：$e')));
    } finally {
      dateText.dispose();
      timeText.dispose();
      stationCallsign.dispose();
      myGrid.dispose();
      comment.dispose();
    }
  }

  Future<void> _importAdif() async {
    try {
      final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['adi', 'adif']);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      await widget.controller.api.importAdifFromBytes(bytes, file.name);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ADIF 导入完成')));
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导入失败：$e')));
    }
  }

  void _toggleSelected(QsoLog log) {
    setState(() {
      if (selectedIds.contains(log.id)) {
        selectedIds.remove(log.id);
      } else {
        selectedIds.add(log.id);
      }
    });
  }

  Future<void> _deleteLog(QsoLog log) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除日志'),
        content: Text('确定删除 ${log.stationCallsign} 的 QSO 日志 #${log.id} 吗？此操作会同步删除服务端记录。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('删除')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.controller.api.deleteLog(log.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('日志已删除；离线删除将在联网后同步')));
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }

  Future<void> _openDetail(QsoLog log) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LogDetailScreen(controller: widget.controller, logId: log.id),
      ),
    );
    await _load();
  }

  Future<void> _generateQsl(String initialDirection) async {
    if (selectedIds.isEmpty || generating) return;
    final selected = logs.where((log) => selectedIds.contains(log.id)).toList(growable: false);
    if (selected.isEmpty) return;

    final direction = initialDirection;
    final operation = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(direction == 'TC' ? '发卡方式' : '收卡方式'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.inventory_2_outlined),
              title: const Text('正常出入库'),
              subtitle: const Text('按当前时间和最新年份分配编号'),
              onTap: () => Navigator.pop(dialogContext, 'normal'),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('补录卡片'),
              subtitle: const Text('指定历史年份和收／发卡状态'),
              onTap: () => Navigator.pop(dialogContext, 'backfill'),
            ),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消'))],
      ),
    );
    if (operation == null || !mounted) return;
    final fresh = selected.where((log) => !_hasCardInDirection(log, direction)).toList(growable: false);
    final existing = selected.where((log) => _hasCardInDirection(log, direction)).toList(growable: false);

    // A flag can remain set even when the original QSL card/link is missing.
    // Offer repair explicitly instead of silently treating the log as printable.
    if (existing.isNotEmpty) {
      final action = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(direction == 'TC' ? '发现已有发卡记录' : '发现已有收卡记录'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.print_outlined),
                title: const Text('使用现有编号'),
                subtitle: const Text('查找并打印已有 QSL 标签'),
                onTap: () => Navigator.pop(dialogContext, 'print'),
              ),
              ListTile(
                leading: const Icon(Icons.autorenew_outlined),
                title: const Text('重新分配 QSL 编号'),
                subtitle: const Text('编号缺失或数据库关联异常时使用；保留可识别的卡片状态'),
                onTap: () => Navigator.pop(dialogContext, 'reassign'),
              ),
            ],
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消'))],
        ),
      );
      if (action == null) return;
      if (action == 'print') {
        await _reprintExisting(existing, direction);
      } else if (action == 'reassign') {
        try {
          final completedStatus = direction == 'TC' ? 'out_stock' : 'in_stock';
          final result = await widget.controller.api.reassignCards(
            logIds: existing.map((log) => log.id).toList(growable: false),
            direction: direction,
            initialStatus: completedStatus,
          );
          if (!mounted) return;
          final generated = result['data'] is List ? (result['data'] as List).length : 0;
          final offline = result['offline_pending'] == true;
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(offline ? '已离线重新分配 $generated 个编号，联网后自动同步' : '已重新分配 $generated 个 QSL 编号'),
          ));
          await _load();
        } catch (error) {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('重新分配失败：$error')));
        }
      }
    }

    // The rest get a freshly issued number.
    if (fresh.isNotEmpty) {
      await _generateNewCards(fresh, direction, backfill: operation == 'backfill');
    }
  }

  /// A log "has a card" in [direction] when it carries a QSL card of that
  /// direction, or its ADIF sent/rcvd flag is already 'Y'. The list endpoint
  /// does not always attach `qsl_cards`, so both signals are consulted.
  bool _hasCardInDirection(QsoLog log, String direction) {
    final flagged = direction == 'TC' ? log.qslSent.toUpperCase() == 'Y' : log.qslRcvd.toUpperCase() == 'Y';
    if (flagged) return true;
    return log.qslCards.any((c) => c.qslId.isNotEmpty && (c.direction.isEmpty || c.direction == direction));
  }

  int? _qsoYear(QsoLog log) {
    final match = RegExp(r'^(\d{4})').firstMatch(log.qsoDate.trim());
    final year = match == null ? null : int.tryParse(match.group(1)!);
    return year != null && year >= 2000 && year <= 2099 ? year : null;
  }

  int _defaultAllocationYear(List<QsoLog> logs) {
    final years = logs.map(_qsoYear).whereType<int>().toSet();
    return years.length == 1 ? years.first : DateTime.now().toUtc().year;
  }

  Future<void> _generateNewCards(List<QsoLog> fresh, String direction, {required bool backfill}) async {
    final sameCallsign = fresh.every((e) => e.stationCallsign.trim().toUpperCase() == fresh.first.stationCallsign.trim().toUpperCase());
    String mode = fresh.length > 1 ? (sameCallsign ? 'single' : 'multi') : 'multi';
    int allocationYear = _defaultAllocationYear(fresh);
    String initialStatus = backfill ? 'pending' : (direction == 'TC' ? 'out_stock' : 'in_stock');
    DateTime processedAt = DateTime.now().toUtc();
    if (!backfill) allocationYear = DateTime.now().toUtc().year;
    String formatDateTime(DateTime value) {
      final utc = value.toUtc();
      return '${utc.year.toString().padLeft(4, '0')}-${utc.month.toString().padLeft(2, '0')}-${utc.day.toString().padLeft(2, '0')} ${utc.hour.toString().padLeft(2, '0')}:${utc.minute.toString().padLeft(2, '0')}:00';
    }

    final result = await showDialog<Map<String, Object>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          return AlertDialog(
            title: const Text('颁发 QSL 编号'),
            content: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('将为 ${fresh.length} 条日志颁发编号', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Text(
                    fresh.length > 1
                        ? (sameCallsign ? '对方呼号：${fresh.first.stationCallsign}' : '已选择多个不同呼号')
                        : '对方呼号：${fresh.first.stationCallsign}',
                    style: const TextStyle(fontSize: 9, color: AppPalette.textDim),
                  ),
                  const SizedBox(height: 14),
                  ConsolePanel(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                    child: Row(children: [
                      Icon(direction == 'TC' ? Icons.outbox_outlined : Icons.inbox_outlined, size: 17, color: direction == 'TC' ? AppPalette.cyan : AppPalette.pink),
                      const SizedBox(width: 8),
                      Text(direction == 'TC' ? '发卡（TC）' : '收卡（RC）', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                    ]),
                  ),
                  const SizedBox(height: 10),
                  if (backfill) DropdownButtonFormField<int>(
                    initialValue: allocationYear,
                    decoration: const InputDecoration(labelText: '编号年份'),
                    items: [
                      for (var year = DateTime.now().toUtc().year; year >= 2000; year--)
                        DropdownMenuItem(value: year, child: Text('$year 年')),
                    ],
                    onChanged: (value) => setDialogState(() { allocationYear = value ?? DateTime.now().toUtc().year; processedAt = DateTime.utc(allocationYear, 12, 31, 8); }),
                  ),
                  if (backfill) const SizedBox(height: 6),
                  if (backfill) const Text('将使用所选年份的独立序号继续分配，卡号仍保留两位年份前缀。', style: TextStyle(fontSize: 9, color: AppPalette.textDim)),
                  if (!backfill) DropdownButtonFormField<String>(
                    initialValue: initialStatus,
                    decoration: InputDecoration(labelText: direction == 'TC' ? '本次发卡状态' : '本次收卡状态'),
                    items: [
                      DropdownMenuItem(value: 'pending', child: Text(direction == 'TC' ? '待出库' : '待入库')),
                      DropdownMenuItem(value: direction == 'TC' ? 'out_stock' : 'in_stock', child: Text(direction == 'TC' ? '直接标记已出库' : '直接标记已入库')),
                    ],
                    onChanged: (value) => setDialogState(() => initialStatus = value ?? 'pending'),
                  ),
                  if (!backfill) const SizedBox(height: 8),
                  if (backfill) const SizedBox(height: 12),
                  if (backfill) DropdownButtonFormField<String>(
                    initialValue: initialStatus,
                    decoration: InputDecoration(labelText: direction == 'TC' ? '补录发卡状态' : '补录收卡状态'),
                    items: [
                      DropdownMenuItem(value: 'pending', child: Text(direction == 'TC' ? '待出库' : '待入库')),
                      DropdownMenuItem(value: direction == 'TC' ? 'out_stock' : 'in_stock', child: Text(direction == 'TC' ? '直接标记已出库' : '直接标记已入库')),
                    ],
                    onChanged: (value) => setDialogState(() => initialStatus = value ?? 'pending'),
                  ),
                  if (!backfill && initialStatus != 'pending') Text('将按当前 UTC 时间 ${formatDateTime(processedAt)} 直接${direction == 'TC' ? '出库' : '入库'}，无需再次扫码。', style: const TextStyle(fontSize: 9, color: AppPalette.textDim)),
                  if (!backfill && initialStatus == 'pending') Text('将创建待${direction == 'TC' ? '出库' : '入库'}卡片，可稍后扫码处理。', style: const TextStyle(fontSize: 9, color: AppPalette.textDim)),
                  if (backfill && initialStatus != 'pending') ...[
                    const SizedBox(height: 8),
                    const Text('出/入库时间（UTC，24 小时制；默认所选年份 12 月 31 日 08:00:00）', style: TextStyle(fontSize: 9, color: AppPalette.textDim)),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.calendar_month, size: 16),
                      label: Text(formatDateTime(processedAt)),
                      onPressed: () async {
                        final pickedDate = await showDatePicker(
                          context: dialogContext,
                          initialDate: processedAt,
                          firstDate: DateTime(2000),
                          lastDate: DateTime(2099, 12, 31),
                        );
                        if (pickedDate == null || !dialogContext.mounted) return;
                        final pickedTime = await showTimePicker(context: dialogContext, initialTime: TimeOfDay.fromDateTime(processedAt));
                        if (pickedTime == null) return;
                        setDialogState(() => processedAt = DateTime.utc(pickedDate.year, pickedDate.month, pickedDate.day, pickedTime.hour, pickedTime.minute));
                      },
                    ),
                    const Text('卡片创建时间自动记录实际创建时的当前 UTC 时间；此处仅设置出/入库时间。', style: TextStyle(fontSize: 9, color: AppPalette.textDim)),
                  ],
                  if (fresh.length > 1) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue: mode,
                      decoration: const InputDecoration(labelText: '编号方式'),
                      items: const [
                        DropdownMenuItem(value: 'single', child: Text('合并为一张卡（一个 QSL 编号）')),
                        DropdownMenuItem(value: 'multi', child: Text('每条日志一张卡（多个 QSL 编号）')),
                      ],
                      onChanged: (value) => setDialogState(() => mode = value ?? 'single'),
                    ),
                    if (mode == 'single' && !sameCallsign)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text('合并为一张卡要求所有选中日志为同一对方呼号。', style: TextStyle(fontSize: 9, color: AppPalette.pink)),
                      ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消')),
              FilledButton(
                onPressed: fresh.length > 1 && mode == 'single' && !sameCallsign
                    ? null
                    : () => Navigator.pop(dialogContext, {'mode': mode, 'year': allocationYear, 'initialStatus': initialStatus, 'processedAt': formatDateTime(processedAt)}),
                child: Text(backfill ? '补录并颁发编号' : '确认出入库并颁发编号'),
              ),
            ],
          );
        },
      ),
    );
    if (result == null) return;
    final selectedMode = result['mode']?.toString() ?? 'multi';
    final selectedYear = backfill ? (int.tryParse(result['year']?.toString() ?? '') ?? DateTime.now().toUtc().year) : DateTime.now().toUtc().year;
    final selectedStatus = result['initialStatus']?.toString() ?? 'pending';
    final selectedProcessedAt = result['processedAt']?.toString();

    setState(() => generating = true);
    try {
      final response = await widget.controller.api.generateCards(
        logIds: fresh.map((e) => e.id).toList(growable: false),
        direction: direction,
        mode: selectedMode,
        year: selectedYear,
        initialStatus: selectedStatus,
        processedAt: selectedStatus == 'pending' ? null : (backfill ? selectedProcessedAt : formatDateTime(DateTime.now().toUtc())),
        allowOfflineNumbering: widget.controller.offlineQslNumberingEnabled,
      );
      final data = response['data'];
      final cards = data is List ? data.whereType<Map>().toList() : const [];
      final ids = cards.map((e) => e['qsl_id']?.toString()).whereType<String>().where((e) => e.isNotEmpty).toList();
      final message = StringBuffer(response['offline_pending'] == true
          ? '已离线分配并缓存 ${ids.length} 个 QSL 编号，联网后自动同步。打印任务需单独加入队列。'
          : '已分配 ${ids.length} 个 QSL 编号。打印任务需在卡片管理中单独加入队列。');
      if (ids.isNotEmpty) message.write('\n${ids.join('、')}');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message.toString()), duration: const Duration(seconds: 4)));
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('颁发失败：$e')));
    } finally {
      if (mounted) setState(() => generating = false);
    }
  }

  Future<void> _showMergeDirection() async {
    final direction = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('选择合并方向'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(leading: const Icon(Icons.outbox_outlined), title: const Text('合并至发卡编号（TC）'), onTap: () => Navigator.pop(dialogContext, 'TC')),
            ListTile(leading: const Icon(Icons.inbox_outlined), title: const Text('合并至收卡编号（RC）'), onTap: () => Navigator.pop(dialogContext, 'RC')),
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消'))],
      ),
    );
    if (direction != null) await _mergeSelectedIntoExisting(direction);
  }

  Future<void> _mergeSelectedIntoExisting(String direction) async {
    if (selectedIds.isEmpty || generating) return;
    final selected = logs.where((log) => selectedIds.contains(log.id)).toList(growable: false);
    if (selected.isEmpty) return;

    setState(() => generating = true);
    final queryController = TextEditingController();
    try {
      final detectedCandidates = await widget.controller.api.mergeCandidatesForLogs(
        logIds: selected.map((log) => log.id).toList(growable: false),
        direction: direction,
      );
      final detectedById = <String, QslCard>{
        for (final card in detectedCandidates) card.qslId: card,
      };
      var searchedCandidates = <QslCard>[];
      String? selectedQslId = detectedCandidates.length == 1 ? detectedCandidates.single.qslId : null;
      bool searching = false;
      bool dialogOpen = true;
      String? searchError;

      Future<void> searchCandidates(void Function(void Function()) setDialogState) async {
        if (searching) return;
        setDialogState(() {
          searching = true;
          searchError = null;
        });
        try {
          final results = await widget.controller.api.searchCards(
            search: queryController.text.trim(),
            direction: direction,
          );
          if (!dialogOpen) return;
          setDialogState(() {
            searchedCandidates = results;
            final detectedIds = detectedById.keys.toSet();
            final availableIds = <String>{
              ...detectedIds,
              ...results.map((card) => card.qslId),
            };
            if (selectedQslId != null && !availableIds.contains(selectedQslId)) {
              selectedQslId = null;
            }
            if (selectedQslId == null && results.length == 1) selectedQslId = results.single.qslId;
          });
        } catch (error) {
          if (dialogOpen) setDialogState(() => searchError = error.toString());
        } finally {
          if (dialogOpen) setDialogState(() => searching = false);
        }
      }

      final target = await showDialog<String>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final detectedIds = detectedById.keys.toSet();
            final displayedCandidates = <QslCard>[
              ...detectedCandidates,
              ...searchedCandidates.where((card) => !detectedIds.contains(card.qslId)),
            ];
            return AlertDialog(
              title: const Text('合并到已有编号'),
              content: SizedBox(
                width: 520,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('将 ${selected.length} 条所选日志合并至目标编号。可包含未分配日志和其他同方向编号中的日志。'),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: queryController,
                            decoration: const InputDecoration(
                              labelText: '搜索呼号或 QSL 编号',
                              hintText: '支持 * 通配符',
                              isDense: true,
                            ),
                            onSubmitted: (_) => searchCandidates(setDialogState),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: '搜索',
                          onPressed: searching ? null : () => searchCandidates(setDialogState),
                          icon: searching
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.search),
                        ),
                      ],
                    ),
                    if (searchError != null) ...[
                      const SizedBox(height: 6),
                      Text(searchError!, style: const TextStyle(color: Colors.red, fontSize: 11)),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      detectedCandidates.isEmpty
                          ? '所选日志中没有识别到已有编号，可搜索其他目标编号。'
                          : '自动识别到 ${detectedCandidates.length} 个所选日志已有编号，可直接选择。',
                      style: const TextStyle(fontSize: 11, color: AppPalette.textDim),
                    ),
                    const SizedBox(height: 4),
                    Text('选择目标${direction == 'TC' ? '发卡' : '收卡'}编号', style: const TextStyle(fontSize: 11, color: AppPalette.textDim)),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 260,
                      child: displayedCandidates.isEmpty
                          ? Center(child: Text(searching ? '正在搜索…' : '没有可选编号，请搜索呼号或编号'))
                          : RadioGroup<String>(
                              groupValue: selectedQslId,
                              onChanged: (value) => setDialogState(() => selectedQslId = value),
                              child: ListView.builder(
                                itemCount: displayedCandidates.length,
                                itemBuilder: (context, index) {
                                  final card = displayedCandidates[index];
                                  final isDetected = detectedIds.contains(card.qslId);
                                  final sourceLabel = isDetected ? '已关联所选日志' : '搜索结果';
                                  final details = <String>[
                                    sourceLabel,
                                    if (card.callsigns.isNotEmpty) card.callsigns.join(' / '),
                                    if (card.status.isNotEmpty) card.status,
                                    if (card.logCount > 0) '${card.logCount} 条日志',
                                  ].join('  ·  ');
                                  return RadioListTile<String>(
                                    dense: true,
                                    value: card.qslId,
                                    title: Text(card.qslId, style: const TextStyle(fontWeight: FontWeight.w600)),
                                    subtitle: Text(details, maxLines: 2, overflow: TextOverflow.ellipsis),
                                  );
                                },
                              ),
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(onPressed: searching ? null : () => Navigator.pop(dialogContext), child: const Text('取消')),
                FilledButton(
                  onPressed: selectedQslId == null || searching ? null : () => Navigator.pop(dialogContext, selectedQslId),
                  child: const Text('合并'),
                ),
              ],
            );
          },
        ),
      );
      dialogOpen = false;
      if (target == null) return;
      final response = await widget.controller.api.mergeLogsIntoCard(
        qslId: target,
        logIds: selected.map((log) => log.id).toList(growable: false),
        direction: direction,
      );
      if (!mounted) return;
      final offline = response['offline_pending'] == true;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(offline ? '已离线合并到 $target，联网后自动同步' : '已合并到 $target')));
      await _load();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('合并失败：$error')));
    } finally {
      queryController.dispose();
      if (mounted) setState(() => generating = false);
    }
  }

  Future<void> _reprintExisting(List<QsoLog> existing, String direction) async {
    // Resolve the card id(s) carried by each selected log. The list endpoint
    // does not always include `qsl_cards`, so fall back to the by-log endpoint
    // when a log is flagged but has no card data attached.
    final qslIds = <String>{};
    for (final log in existing) {
      final cards = await _cardsForLogInDirection(log, direction);
      for (final card in cards) {
        if (card.qslId.isNotEmpty) qslIds.add(card.qslId);
      }
    }
    if (qslIds.isEmpty) {
      if (mounted) {
        final label = direction == 'TC' ? '发卡' : '收卡';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('所选日志已有$label编号，但未读取到编号信息，请在卡片管理中打印')));
      }
      return;
    }

    // Fetch every QSO on each card so the dialog can show them (including the
    // other QSOs on a multi-QSO card) and we send the correct log ids to the
    // print queue.
    final entries = <({String qslId, List<int> logIds, List<QsoLog> logs})>[];
    for (final qslId in qslIds) {
      List<QsoLog> cardLogs = const [];
      List<int> cardLogIds = const [];
      try {
        final card = await widget.controller.api.getCard(qslId);
        cardLogIds = card.logIds;
        cardLogs = card.logs.map((e) => QsoLog.fromJson(e)).toList(growable: false);
      } catch (_) {
        // Fall through to the selected logs below.
      }
      if (cardLogs.isEmpty) {
        cardLogs = existing.where((l) => l.qslCards.any((c) => c.qslId == qslId)).toList(growable: false);
        cardLogIds = cardLogs.map((l) => l.id).toList(growable: false);
      }
      entries.add((qslId: qslId, logIds: cardLogIds, logs: cardLogs));
    }

    final confirm = await _showReprintDialog(entries, direction);
    if (confirm != true || !mounted) return;

    var count = 0;
    var cachedCount = 0;
    for (final entry in entries) {
      final logIds = entry.logIds;
      if (logIds.isEmpty) continue;
      try {
        final result = await widget.controller.api.addPrintQueue(
          qslId: entry.qslId,
          direction: direction,
          logIds: logIds,
        );
        count++;
        if (result['offline_pending'] == true) cachedCount++;
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('打印 ${entry.qslId} 失败：$e')));
      }
    }
    if (mounted && count > 0) {
      final message = cachedCount == 0
          ? '已将 $count 个标签推送到服务器打印队列'
          : '$count 个标签已加入本机队列，其中 $cachedCount 个等待联网推送';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<List<QslCard>> _cardsForLogInDirection(QsoLog log, String direction) async {
    final local = log.qslCards
        .where((c) => c.qslId.isNotEmpty && (c.direction.isEmpty || c.direction == direction))
        .toList(growable: false);
    if (local.isNotEmpty) return local;
    try {
      final fetched = await widget.controller.api.cardsForLog(log.id);
      return fetched
          .where((c) => c.qslId.isNotEmpty && (c.direction.isEmpty || c.direction == direction))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  String _logTime(String value) {
    if (value.isEmpty) return '—';
    final normalized = normalizeUtcTime(value).padLeft(6, '0');
    if (normalized.length == 6) return '${normalized.substring(0, 2)}:${normalized.substring(2, 4)}:${normalized.substring(4, 6)}';
    return value;
  }

  Future<bool> _showReprintDialog(List<({String qslId, List<int> logIds, List<QsoLog> logs})> entries, String direction) async {
    final label = direction == 'TC' ? '发卡' : '收卡';
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('已存在 QSL 编号'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('以下 $label 编号已存在，是否需要打印标签？', style: const TextStyle(fontSize: 10, color: AppPalette.textDim)),
              const SizedBox(height: 10),
              for (final entry in entries) ...[
                Text(entry.qslId, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppPalette.cyan)),
                const SizedBox(height: 4),
                if (entry.logs.isEmpty)
                  const Text('（无关联 QSO 信息）', style: TextStyle(fontSize: 9, color: AppPalette.textDim))
                else
                  for (final log in entry.logs)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3, left: 8),
                      child: Text(
                        '· ${log.stationCallsign}  ${cleanDate(log.qsoDate)} ${_logTime(log.timeOn)}  ${log.mode}${log.satName.isNotEmpty ? ' · ${log.satName}' : ''}',
                        style: const TextStyle(fontSize: 9, color: AppPalette.textDim),
                      ),
                    ),
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('暂不')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('打印标签')),
        ],
      ),
    );
    return yes == true;
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selectedCount = selectedIds.length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
          child: Row(children: [
            const Expanded(child: ConsoleTitle(kicker: '数据 / 日志本', title: 'QSO 记录')),
            IconButton(onPressed: _showAddLogMenu, tooltip: '添加日志', icon: const Icon(Icons.add_circle_outline)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: TextField(
            controller: searchController,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) { page = 1; _load(); },
            decoration: InputDecoration(
              hintText: '搜索：对方呼号',
              prefixIcon: const Icon(Icons.search, size: 18),
              suffixIcon: IconButton(onPressed: () { searchController.clear(); page = 1; _load(); }, icon: const Icon(Icons.clear, size: 16)),
            ),
          ),
        ),
        if (selectedCount > 0) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: ConsolePanel(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                runSpacing: 4,
                children: [
                  Text('已选 $selectedCount 条', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                  ConsoleAction(icon: Icons.outbox_outlined, label: '发卡', onPressed: generating ? null : () => _generateQsl('TC')),
                  ConsoleAction(icon: Icons.inbox_outlined, label: '收卡', secondary: true, onPressed: generating ? null : () => _generateQsl('RC')),
                  ConsoleAction(icon: Icons.merge_type, label: '合并编号', secondary: true, onPressed: generating ? null : () => _showMergeDirection()),
                  IconButton(onPressed: () => setState(() => selectedIds.clear()), icon: const Icon(Icons.clear, size: 18), tooltip: '取消选择'),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        if (error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: ConsolePanel(child: Text(error!, style: const TextStyle(fontSize: 10, color: AppPalette.pink))),
          ),
        Expanded(
          child: loading
              ? ListView(children: [consoleProgress()])
              : RefreshIndicator(
                  onRefresh: _load,
                  child: logs.isEmpty
                      ? ListView(children: const [SizedBox(height: 80), Center(child: Text('暂无日志', style: TextStyle(fontSize: 10, color: AppPalette.textDim)))])
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
                          itemCount: logs.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final log = logs[index];
                            return _LogCard(
                              log: log,
                              selected: selectedIds.contains(log.id),
                              onSelected: () => _toggleSelected(log),
                              onOpen: () => _openDetail(log),
                              onDelete: () => _deleteLog(log),
                            );
                          },
                        ),
                ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: Theme.of(context).dividerColor))),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('第 ${page.toString().padLeft(2, '0')} / ${pages.toString().padLeft(2, '0')} 页', style: const TextStyle(fontSize: 9, color: AppPalette.textDim)),
              Row(children: [
                IconButton(onPressed: page > 1 ? () { page--; _load(); } : null, icon: const Icon(Icons.chevron_left)),
                IconButton(onPressed: page < pages ? () { page++; _load(); } : null, icon: const Icon(Icons.chevron_right)),
              ]),
            ],
          ),
        ),
      ],
    );
  }
}

class _LogCard extends StatelessWidget {
  const _LogCard({required this.log, required this.selected, required this.onSelected, required this.onOpen, required this.onDelete});

  final QsoLog log;
  final bool selected;
  final VoidCallback onSelected;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return ConsolePanel(
      padding: EdgeInsets.zero,
      child: InkWell(
        onTap: onOpen,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(7, 9, 8, 9),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 36,
                child: Checkbox(value: selected, onChanged: (_) => onSelected(), visualDensity: VisualDensity.compact),
              ),
              Container(width: 3, height: 60, color: AppPalette.cyan),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(log.stationCallsign.isEmpty ? '未知台站' : log.stationCallsign, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: 1.1))),
                    if (log.qslCards.isNotEmpty)
                      StatusTag(log.qslCards.first.qslId, accent: AppPalette.pink),
                  ]),
                  const SizedBox(height: 7),
                  Wrap(spacing: 9, runSpacing: 5, children: [
                    Text('${cleanDate(log.qsoDate)} ${_formatTime(log.timeOn)}', style: const TextStyle(fontSize: 9, color: AppPalette.textDim)),
                    Text(log.freq == null ? '— MHz' : '${log.freq!.toStringAsFixed(3)} MHz', style: const TextStyle(fontSize: 9, color: AppPalette.cyan)),
                    Text(log.band.isEmpty ? '—' : log.band, style: const TextStyle(fontSize: 9)),
                    Text(log.mode.isEmpty ? '—' : log.mode, style: const TextStyle(fontSize: 9)),
                    Text('${log.rstSent.isEmpty ? '—' : log.rstSent}/${log.rstRcvd.isEmpty ? '—' : log.rstRcvd}', style: const TextStyle(fontSize: 9)),
                  ]),
                  if (log.satName.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Text('SAT: ${log.satName}', style: const TextStyle(fontSize: 9, color: AppPalette.cyan, fontWeight: FontWeight.w700)),
                    ),
                ]),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 45,
                child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  _QslState(label: '发', ok: log.qslSent.toUpperCase() == 'Y', accent: AppPalette.cyan),
                  const SizedBox(height: 6),
                  _QslState(label: '收', ok: log.qslRcvd.toUpperCase() == 'Y', accent: AppPalette.pink),
                ]),
              ),
              IconButton(
                tooltip: '删除日志',
                visualDensity: VisualDensity.compact,
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline, size: 18, color: AppPalette.pink),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _formatTime(String value) {
    if (value.isEmpty) return '—';
    final normalized = normalizeUtcTime(value).padLeft(6, '0');
    if (normalized.length == 6) return '${normalized.substring(0, 2)}:${normalized.substring(2, 4)}:${normalized.substring(4, 6)}';
    return value;
  }
}

class _QslState extends StatelessWidget {
  const _QslState({required this.label, required this.ok, required this.accent});

  final String label;
  final bool ok;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final color = ok ? accent : Theme.of(context).colorScheme.onSurface.withValues(alpha: .35);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text(label, style: TextStyle(fontSize: 9, color: color, fontWeight: FontWeight.w700)),
      const SizedBox(width: 3),
      Icon(ok ? Icons.check_circle_outline : Icons.cancel_outlined, size: 15, color: color),
    ]);
  }
}

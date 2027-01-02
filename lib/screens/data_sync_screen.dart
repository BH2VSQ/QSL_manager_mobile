import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/app_theme.dart';
import '../widgets/console_widgets.dart';

class DataSyncScreen extends StatefulWidget {
  const DataSyncScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<DataSyncScreen> createState() => _DataSyncScreenState();
}

class _DataSyncScreenState extends State<DataSyncScreen> {
  bool processingPack = false;

  Future<void> _exportPack() async {
    setState(() => processingPack = true);
    try {
      var usedServerSnapshot = false;
      late final Uint8List bytes;
      final connected = await widget.controller.checkHealth(retry: true);
      if (connected) {
        var fullySynchronized = false;
        for (var batch = 0; batch < 50; batch++) {
          final success = await widget.controller.api.syncNow();
          if (!success) break;
          final pendingChanges = await widget.controller.localDb.pendingChangeCount();
          final pendingJobs = await widget.controller.localDb.pendingPrintJobCount();
          if (pendingChanges == 0 && pendingJobs == 0) {
            fullySynchronized = true;
            break;
          }
        }
        if (fullySynchronized) {
          try {
            bytes = widget.controller.attachDeviceSettings(await widget.controller.api.exportServerPack());
            usedServerSnapshot = true;
          } catch (_) {
            bytes = await widget.controller.exportPack();
          }
        } else {
          bytes = await widget.controller.exportPack();
        }
      } else {
        bytes = await widget.controller.exportPack();
      }

      final timestamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-').replaceAll('.', '-');
      final savedUri = await FilePicker.saveFile(
        dialogTitle: '导出 QSL Manager 完整数据库备份',
        fileName: 'qsl-manager-$timestamp.pack',
        bytes: bytes,
      );
      if (!mounted) return;
      final description = usedServerSnapshot ? '服务端完整快照' : '手机本地缓存快照（含待同步数据）';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(savedUri == null ? '已取消导出' : '已导出$description .pack 备份')),
      );
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('备份导出失败：$error')));
    } finally {
      if (mounted) setState(() => processingPack = false);
    }
  }

  Future<void> _importPack() async {
    try {
      final selectedFile = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['pack'],
      );
      if (selectedFile == null || !mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('导入跨平台数据库备份'),
          content: Text(
            '即将导入「${selectedFile.name}」中的 QSL Manager 数据。\n\n'
            '网页端 .pack 包含完整业务快照，导入后会替换本机缓存；手机端 .pack 包含本地缓存与待同步修改，导入后会恢复离线队列。\n\n'
            '平台设置按来源分别保存：恢复手机备份会还原手机设置，恢复网页备份不会覆盖本机服务器地址、显示模式和 NFC 配置。\n\n'
            '导入完成后会重置同步游标；下次连接服务端时先拉取完整快照，同时保留尚未确认的离线修改。',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('取消')),
            FilledButton.tonal(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('确认恢复')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      setState(() => processingPack = true);
      final bytes = await selectedFile.readAsBytes();
      await widget.controller.importPack(bytes);
      final online = await widget.controller.checkHealth(retry: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(online ? '本地数据库恢复成功，已连接服务端并执行同步' : '本地数据库恢复成功，当前离线；待同步数据将在重连后自动处理')),
      );
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('备份恢复失败：$error')));
    } finally {
      if (mounted) setState(() => processingPack = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('数据与同步 // 控制台')),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          const ConsoleTitle(kicker: '系统 / 数据', title: '离线数据与同步队列'),
          const SizedBox(height: 14),
          AnimatedBuilder(
            animation: widget.controller,
            builder: (context, _) => ConsolePanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionHeader(label: '本地数据状态'),
                  const SizedBox(height: 8),
                  Row(children: [
                    const Icon(Icons.storage_outlined, size: 16, color: AppPalette.cyan),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('本地 SQLite 数据库', style: TextStyle(fontSize: 10))),
                    Text(widget.controller.online ? '已连接' : '离线可用', style: const TextStyle(fontSize: 9, color: AppPalette.textDim)),
                  ]),
                  const SizedBox(height: 5),
                  Text(
                    '本地缓存：QSO ${widget.controller.localCacheCounts['logs'] ?? 0} 条 · '
                    'QSL ${widget.controller.localCacheCounts['qsl_cards'] ?? 0} 张 · '
                    '关联 ${widget.controller.localCacheCounts['qsl_log_link'] ?? 0} 条 · '
                    '记事 ${widget.controller.localCacheCounts['notes'] ?? 0} 条 · '
                    '地址 ${widget.controller.localCacheCounts['addresses'] ?? 0} 条',
                    style: const TextStyle(fontSize: 8, color: AppPalette.textDim, height: 1.5),
                  ),
                  const SizedBox(height: 7),
                  Row(children: [
                    const Icon(Icons.sync_problem_outlined, size: 16, color: AppPalette.textDim),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('待同步数据修改', style: TextStyle(fontSize: 10))),
                    Text('${widget.controller.pendingChanges}', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                  ]),
                  const SizedBox(height: 7),
                  Row(children: [
                    const Icon(Icons.print_outlined, size: 16, color: AppPalette.textDim),
                    const SizedBox(width: 8),
                    const Expanded(child: Text('待推送标签任务', style: TextStyle(fontSize: 10))),
                    Text('${widget.controller.pendingPrintJobs}', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                  ]),
                  if (widget.controller.lastSyncAt != null) ...[
                    const SizedBox(height: 7),
                    Text('最近同步：${widget.controller.lastSyncAt}', style: const TextStyle(fontSize: 8, color: AppPalette.textDim)),
                  ],
                  const SizedBox(height: 8),
                  ConsoleAction(
                    icon: Icons.cloud_sync_outlined,
                    label: widget.controller.syncing ? '正在同步…' : '立即同步数据与打印队列',
                    onPressed: widget.controller.syncing ? null : widget.controller.synchronize,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          AnimatedBuilder(
            animation: widget.controller,
            builder: (context, _) => ConsolePanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionHeader(label: '编号分配策略'),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('允许离线分配 QSL 编号', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                    subtitle: const Text(
                      '默认关闭。启用后可在无服务器连接时为日志分配编号，待恢复连接后自动同步。',
                      style: TextStyle(fontSize: 8, color: AppPalette.textDim, height: 1.4),
                    ),
                    value: widget.controller.offlineQslNumberingEnabled,
                    onChanged: widget.controller.setOfflineQslNumberingEnabled,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          ConsolePanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(label: '完整数据库备份 / 恢复'),
                const SizedBox(height: 8),
                const Text(
                  '网页端和手机端使用相同的跨平台 .pack 格式，可相互导入迁移。备份包含业务数据、卡片状态与出入库时间、年份序号、打印队列、待同步修改，以及对应平台的功能设置。手机端联网且同步完成时优先导出服务端完整快照；离线或仍有待同步内容时导出本地缓存、离线修改和打印任务。',
                  style: TextStyle(fontSize: 9, color: AppPalette.textDim, height: 1.5),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: processingPack ? null : _exportPack,
                      icon: const Icon(Icons.file_download_outlined),
                      label: Text(processingPack ? '处理中…' : '导出 .pack'),
                    ),
                    OutlinedButton.icon(
                      onPressed: processingPack ? null : _importPack,
                      icon: const Icon(Icons.restore_outlined),
                      label: const Text('导入 / 恢复 .pack'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

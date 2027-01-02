import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/app_theme.dart';
import '../services/nfc_service.dart';
import '../services/lan_discovery.dart';
import '../widgets/console_widgets.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController baseUrl;
  late final TextEditingController queryUrl;
  late final TextEditingController nfcPassword;
  bool saving = false;
  bool savingQuery = false;
  bool scanningServers = false;
  bool processingPack = false;
  NfcAvailability _nfcAvailability = NfcAvailability.notSupported;

  @override
  void initState() {
    super.initState();
    baseUrl = TextEditingController(text: widget.controller.baseUrl);
    queryUrl = TextEditingController(text: widget.controller.queryBaseUrl);
    nfcPassword = TextEditingController(text: widget.controller.nfcPassword);
    _checkNfc();
  }

  Future<void> _checkNfc() async {
    final availability = await NfcService.availability();
    if (mounted) setState(() => _nfcAvailability = availability);
  }

  Future<void> _save() async {
    setState(() => saving = true);
    try {
      await widget.controller.setBaseUrl(baseUrl.text);
      baseUrl.text = widget.controller.baseUrl;
      final online = await widget.controller.checkHealth(retry: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(online ? '服务器地址已保存，连接正常' : '服务器地址已保存，但当前无法连接')),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存失败：$e')));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _discoverServers() async {
    setState(() => scanningServers = true);
    try {
      final servers = await LanDiscoveryService.scan();
      if (!mounted) return;
      if (servers.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未发现局域网内的 QSLCard-Manager 服务端，请确认服务已启动且 UDP 7056 端口可达')),
        );
        return;
      }
      final selected = await showDialog<DiscoveredServer>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('发现 ${servers.length} 个服务端'),
          content: SizedBox(
            width: 420,
            child: ListView(
              shrinkWrap: true,
              children: servers.map((server) => ListTile(
                leading: const Icon(Icons.dns_outlined, color: AppPalette.cyan),
                title: Text(server.name),
                subtitle: Text(server.endpointLabel),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(dialogContext).pop(server),
              )).toList(),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('取消'))],
        ),
      );
      if (selected == null || !mounted) return;
      await widget.controller.setBaseUrl(selected.apiBaseUrl);
      baseUrl.text = widget.controller.baseUrl;
      final connected = await widget.controller.checkHealth(retry: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(connected ? '已连接 ${selected.name}' : '已保存 ${selected.name}，但 API 暂时无法连接')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('局域网扫描失败：$error')));
      }
    } finally {
      if (mounted) setState(() => scanningServers = false);
    }
  }

  Future<void> _exportPack() async {
    setState(() => processingPack = true);
    try {
      var usedServerSnapshot = false;
      late final Uint8List bytes;
      final connected = await widget.controller.checkHealth(retry: true);
      if (connected) {
        var fullySynchronized = false;
        // Each sync request processes a bounded batch. Drain a reasonable
        // number of batches before requesting a full authoritative snapshot.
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

      final timestamp = DateTime.now().toIso8601String().replaceAll(':', '-').replaceAll('.', '-');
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

  Future<void> _saveQueryUrl() async {
    setState(() => savingQuery = true);
    try {
      await widget.controller.setQueryBaseUrl(queryUrl.text);
      queryUrl.text = widget.controller.queryBaseUrl;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('查询地址已保存')));
    } finally {
      if (mounted) setState(() => savingQuery = false);
    }
  }

  Future<void> _saveNfcPassword() async {
    await widget.controller.setNfcPassword(nfcPassword.text);
    nfcPassword.text = widget.controller.nfcPassword;
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('标签密码已保存')));
  }

  @override
  void dispose() {
    baseUrl.dispose();
    queryUrl.dispose();
    nfcPassword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final online = widget.controller.online;
    return Scaffold(
      appBar: AppBar(title: const Text('设置 // 控制台')),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          const ConsoleTitle(kicker: '系统 / 设置', title: '服务器连接'),
          const SizedBox(height: 14),
          ConsolePanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(label: '服务器地址'),
                const SizedBox(height: 11),
                TextField(
                  controller: baseUrl,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'API 地址',
                    hintText: '例如 192.168.1.20:7055',
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  '可填写 IP:端口、完整 API 地址或浏览器地址。未填写协议时默认使用 HTTP；本项目 Web 为 7054、API 为 7055。',
                  style: TextStyle(fontSize: 9, color: AppPalette.textDim, height: 1.5),
                ),
                const SizedBox(height: 10),
                Text(
                  '当前生效：${widget.controller.baseUrl}',
                  style: const TextStyle(fontSize: 9, color: AppPalette.cyan, height: 1.5),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: scanningServers ? null : _discoverServers,
                  icon: scanningServers
                      ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.wifi_find),
                  label: Text(scanningServers ? '正在扫描局域网…' : '扫描局域网服务端'),
                ),
                const SizedBox(height: 4),
                const Text(
                  '自动发现同一局域网内已启用 UDP 7056 发现服务的 QSLCard-Manager 实例，并选择要连接的服务端。',
                  style: TextStyle(fontSize: 9, color: AppPalette.textDim, height: 1.5),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: saving ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: Text(saving ? '保存中…' : '保存并连接服务器'),
            ),
          ),
          const SizedBox(height: 16),
          ConsolePanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(label: '连接诊断'),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: online ? AppPalette.cyan : AppPalette.pink),
                    ),
                    const SizedBox(width: 7),
                    Text(online ? 'API 已连接' : 'API 未连接', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    Flexible(
                      child: Text(widget.controller.api.baseUrl, textAlign: TextAlign.end, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 8, color: AppPalette.textDim)),
                    ),
                  ],
                ),
                if (widget.controller.lastError != null) ...[
                  const SizedBox(height: 8),
                  Text(widget.controller.lastError!, style: const TextStyle(fontSize: 9, color: AppPalette.pink, height: 1.4)),
                ],
                if (widget.controller.lastHealthUrl != null) ...[
                  const SizedBox(height: 6),
                  Text('最近检测：${widget.controller.lastHealthUrl}', style: const TextStyle(fontSize: 8, color: AppPalette.textDim, height: 1.4)),
                ],
                const SizedBox(height: 10),
                ConsoleAction(icon: Icons.sync, label: '测试连接', onPressed: () => widget.controller.checkHealth(retry: true)),
              ],
            ),
          ),
          const SizedBox(height: 10),
          AnimatedBuilder(
            animation: widget.controller,
            builder: (context, _) => ConsolePanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionHeader(label: '离线数据与同步队列'),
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
                    subtitle: const Text('默认关闭。启用后可在无服务器连接时为日志分配编号，待恢复连接后自动同步。', style: TextStyle(fontSize: 8, color: AppPalette.textDim, height: 1.4)),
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
                  '网页端和手机端使用相同的跨平台 .pack 格式，可相互导入迁移。手机端联网且同步完成时优先导出服务端完整快照；离线或仍有待同步内容时导出本地缓存、离线修改和打印任务。手机端缓存包导入网页端时执行增量合并，不会删除手机未缓存的服务器记录。',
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
          const SizedBox(height: 16),
          ConsolePanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(label: '显示模式'),
                const SizedBox(height: 6),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: widget.controller.darkMode,
                  onChanged: (value) => widget.controller.setDarkMode(value),
                  title: Text(widget.controller.darkMode ? '夜间模式' : '白天模式'),
                  subtitle: Text(widget.controller.darkMode ? '深色控制台配色，适合低光环境' : '浅色控制台配色，适合白天使用'),
                  secondary: Icon(widget.controller.darkMode ? Icons.dark_mode_outlined : Icons.light_mode_outlined, color: AppPalette.cyan),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          ConsolePanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(label: 'NFC 标签'),
                const SizedBox(height: 6),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: widget.controller.nfcEnabled,
                  onChanged: _nfcAvailability == NfcAvailability.notSupported
                      ? null
                      : (value) => widget.controller.setNfcEnabled(value),
                  title: const Text('启用 NFC 写入'),
                  subtitle: Text(
                    _nfcAvailability == NfcAvailability.notSupported
                        ? '此设备不支持 NFC'
                        : _nfcAvailability == NfcAvailability.disabled
                            ? 'NFC 已在系统设置中关闭'
                            : '将 QSL 查询链接写入 NFC 标签',
                  ),
                  secondary: Icon(
                    Icons.nfc,
                    color: _nfcAvailability == NfcAvailability.notSupported ? AppPalette.textDim : AppPalette.cyan,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: queryUrl,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '查询地址（主网址）',
                    hintText: '例如 https://qsl.example.com',
                  ),
                  onSubmitted: (_) => _saveQueryUrl(),
                ),
                const SizedBox(height: 6),
                const Text(
                  '写入 NFC 标签时会将卡片编号拼接到此网址（网址/?q=卡片编号）。收卡人未安装本客户端时将跳转该网页查询。',
                  style: TextStyle(fontSize: 9, color: AppPalette.textDim, height: 1.5),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      onPressed: savingQuery ? null : _saveQueryUrl,
                      icon: const Icon(Icons.save_outlined, size: 16),
                      label: Text(savingQuery ? '保存中…' : '保存查询地址'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const SectionHeader(label: '标签密码'),
                const SizedBox(height: 11),
                TextField(
                  controller: nfcPassword,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '标签密码（可留空）',
                    hintText: '任意长度，例如 123456',
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  '写入后自动设密码防篡改（不影响读取）；格式化时自动解除。NTAG 取前 4 字节、MIFARE Classic 取前 6 字节；留空表示不设密码。',
                  style: TextStyle(fontSize: 9, color: AppPalette.textDim, height: 1.5),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      onPressed: _saveNfcPassword,
                      icon: const Icon(Icons.save_outlined, size: 16),
                      label: const Text('保存密码'),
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

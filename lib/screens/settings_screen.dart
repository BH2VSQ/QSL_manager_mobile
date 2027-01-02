import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/app_theme.dart';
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
  bool saving = false;
  bool scanningServers = false;

  @override
  void initState() {
    super.initState();
    baseUrl = TextEditingController(text: widget.controller.baseUrl);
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
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存失败：$error')));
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
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('局域网扫描失败：$error')));
    } finally {
      if (mounted) setState(() => scanningServers = false);
    }
  }

  @override
  void dispose() {
    baseUrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('设置 // 服务器')),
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
          AnimatedBuilder(
            animation: widget.controller,
            builder: (context, _) => ConsolePanel(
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
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: widget.controller.online ? AppPalette.cyan : AppPalette.pink,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        widget.controller.online ? 'API 已连接' : 'API 未连接',
                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
                      ),
                      const Spacer(),
                      Flexible(
                        child: Text(
                          widget.controller.api.baseUrl,
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 8, color: AppPalette.textDim),
                        ),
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
                  ConsoleAction(
                    icon: Icons.sync,
                    label: '测试连接',
                    onPressed: () => widget.controller.checkHealth(retry: true),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

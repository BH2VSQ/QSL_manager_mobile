import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/app_theme.dart';
import '../services/nfc_service.dart';
import '../widgets/console_widgets.dart';
import 'nfc_tag_screen.dart';

class NfcSettingsScreen extends StatefulWidget {
  const NfcSettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<NfcSettingsScreen> createState() => _NfcSettingsScreenState();
}

class _NfcSettingsScreenState extends State<NfcSettingsScreen> {
  late final TextEditingController queryUrl;
  late final TextEditingController nfcPassword;
  bool savingQuery = false;
  bool savingPassword = false;
  NfcAvailability _nfcAvailability = NfcAvailability.notSupported;

  @override
  void initState() {
    super.initState();
    queryUrl = TextEditingController(text: widget.controller.queryBaseUrl);
    nfcPassword = TextEditingController(text: widget.controller.nfcPassword);
    _checkNfc();
  }

  Future<void> _checkNfc() async {
    final availability = await NfcService.availability();
    if (mounted) setState(() => _nfcAvailability = availability);
  }

  Future<void> _saveQueryUrl() async {
    setState(() => savingQuery = true);
    try {
      await widget.controller.setQueryBaseUrl(queryUrl.text);
      queryUrl.text = widget.controller.queryBaseUrl;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('查询地址已保存')));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存查询地址失败：$error')));
    } finally {
      if (mounted) setState(() => savingQuery = false);
    }
  }

  Future<void> _saveNfcPassword() async {
    setState(() => savingPassword = true);
    try {
      await widget.controller.setNfcPassword(nfcPassword.text);
      nfcPassword.text = widget.controller.nfcPassword;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('标签密码已保存')));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存标签密码失败：$error')));
    } finally {
      if (mounted) setState(() => savingPassword = false);
    }
  }

  Future<void> _formatTag() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => NfcTagScreen(
          mode: NfcTagMode.format,
          title: 'Tag 格式化',
          instruction: '将已写入数据的 Tag 贴至手机线圈处\n检测到标签后将自动清空',
          successMessage: '格式化完毕',
          password: widget.controller.nfcPassword,
        ),
      ),
    );
  }

  @override
  void dispose() {
    queryUrl.dispose();
    nfcPassword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('NFC 设置 // 标签')),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          const ConsoleTitle(kicker: '系统 / NFC', title: 'NFC 标签设置'),
          const SizedBox(height: 14),
          AnimatedBuilder(
            animation: widget.controller,
            builder: (context, _) => ConsolePanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionHeader(label: 'NFC 功能'),
                  const SizedBox(height: 6),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: widget.controller.nfcEnabled,
                    onChanged: _nfcAvailability == NfcAvailability.notSupported
                        ? null
                        : widget.controller.setNfcEnabled,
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
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          ConsolePanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(label: 'QSL 查询地址'),
                const SizedBox(height: 11),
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
              ],
            ),
          ),
          const SizedBox(height: 10),
          ConsolePanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SectionHeader(label: '标签密码'),
                const SizedBox(height: 11),
                TextField(
                  controller: nfcPassword,
                  autocorrect: false,
                  obscureText: true,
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
                      onPressed: savingPassword ? null : _saveNfcPassword,
                      icon: const Icon(Icons.save_outlined, size: 16),
                      label: Text(savingPassword ? '保存中…' : '保存密码'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (widget.controller.nfcEnabled) ...[
            const SizedBox(height: 10),
            ConsolePanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionHeader(label: '标签维护'),
                  const SizedBox(height: 8),
                  const Text(
                    '清除标签内已有的 QSL 查询数据及安全密码。请勿对仍需保留内容的标签执行格式化。',
                    style: TextStyle(fontSize: 9, color: AppPalette.textDim, height: 1.5),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _nfcAvailability == NfcAvailability.available ? _formatTag : null,
                    icon: const Icon(Icons.cleaning_services_outlined),
                    label: const Text('Tag 格式化'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

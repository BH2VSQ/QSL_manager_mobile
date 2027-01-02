import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/app_theme.dart';
import '../services/local_database.dart';
import '../widgets/console_widgets.dart';

class NotebookScreen extends StatefulWidget {
  const NotebookScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<NotebookScreen> createState() => _NotebookScreenState();
}

class _NotebookScreenState extends State<NotebookScreen> {
  List<Map<String, dynamic>> entries = const [];
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = (await widget.controller.localDb.listRecords('notes')).toList();
    rows.sort((a, b) => _dateValue(b['updated_at']).compareTo(_dateValue(a['updated_at'])));
    if (!mounted) return;
    setState(() {
      entries = rows;
      loading = false;
    });
  }

  DateTime? _parseUtcDate(dynamic value) {
    final raw = value?.toString().trim() ?? '';
    if (raw.isEmpty) return null;
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2}):(\d{2})$').firstMatch(raw);
    if (match != null) {
      final parts = List<int>.generate(6, (index) => int.parse(match.group(index + 1)!));
      return DateTime.utc(parts[0], parts[1], parts[2], parts[3], parts[4], parts[5]);
    }
    return DateTime.tryParse(raw)?.toUtc();
  }

  DateTime _dateValue(dynamic value) => _parseUtcDate(value) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  String _formatDate(dynamic value) {
    final parsed = _parseUtcDate(value);
    if (parsed == null) return '—';
    final utc = parsed.toUtc();
    String two(int number) => number.toString().padLeft(2, '0');
    return '${utc.year}-${two(utc.month)}-${two(utc.day)} ${two(utc.hour)}:${two(utc.minute)}';
  }

  Future<Map<String, String>?> _editDialog({Map<String, dynamic>? entry}) async {
    final title = TextEditingController(text: (entry?['title'] ?? '').toString());
    final content = TextEditingController(text: (entry?['content'] ?? '').toString());
    final formKey = GlobalKey<FormState>();
    try {
      return await showDialog<Map<String, String>>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(entry == null ? '新建记事' : '编辑记事'),
          content: SizedBox(
            width: 440,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      controller: title,
                      decoration: const InputDecoration(labelText: '标题'),
                      maxLength: 80,
                    ),
                    TextFormField(
                      controller: content,
                      decoration: const InputDecoration(labelText: '通联信息 / 记事内容 *', alignLabelWithHint: true),
                      minLines: 5,
                      maxLines: 12,
                      validator: (value) => (value == null || value.trim().isEmpty) ? '请输入记事内容' : null,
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
                Navigator.pop(dialogContext, {
                  'title': title.text.trim().isEmpty ? '临时记录' : title.text.trim(),
                  'content': content.text.trim(),
                });
              },
              child: const Text('保存'),
            ),
          ],
        ),
      );
    } finally {
      title.dispose();
      content.dispose();
    }
  }

  Future<void> _save({Map<String, dynamic>? existing}) async {
    final values = await _editDialog(entry: existing);
    if (values == null || !mounted) return;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = (existing?['id'] ?? LocalDatabase.newId()).toString();
    final record = <String, dynamic>{
      'id': id,
      'title': values['title'],
      'content': values['content'],
      'created_at': existing?['created_at'] ?? now,
      'updated_at': now,
    };
    try {
      await widget.controller.localDb.putRecord(
        'notes',
        id,
        record,
        queueSync: true,
        basePayload: existing,
        syncPayload: record,
      );
      if (widget.controller.online) {
        try {
          await widget.controller.synchronize();
        } catch (_) {
          // The change remains in the durable local sync queue for the next retry.
        }
      }
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(widget.controller.online ? '记事已保存' : '记事已保存在本机，联网后自动同步')),
      );
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存记事失败：$error')));
    }
  }

  Future<void> _delete(Map<String, dynamic> entry) async {
    final id = (entry['id'] ?? '').toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除记事'),
        content: Text('确定删除「${entry['title'] ?? '临时记录'}」吗？删除操作将在联网后同步。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('删除')),
        ],
      ),
    );
    if (confirmed != true || !mounted || id.isEmpty) return;
    try {
      await widget.controller.localDb.deleteRecord('notes', id, queueSync: true);
      if (widget.controller.online) {
        try {
          await widget.controller.synchronize();
        } catch (_) {
          // Keep the queued delete for the next synchronization attempt.
        }
      }
      await _load();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('记事已删除；离线删除将在联网后同步')));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除记事失败：$error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('记事本 // 本地记录')),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _save(),
        child: const Icon(Icons.add),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 90),
          children: [
            const ConsoleTitle(kicker: '控制 / 记录', title: '通联记事本'),
            const SizedBox(height: 8),
            Text(
              widget.controller.online ? '在线：保存后自动同步至服务端' : '离线：记事保存在本机，连接服务端后自动同步',
              style: const TextStyle(fontSize: 9, color: AppPalette.textDim),
            ),
            const SizedBox(height: 12),
            if (loading)
              consoleProgress()
            else if (entries.isEmpty)
              const ConsolePanel(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 22),
                  child: Center(child: Text('暂无记事，点击右下角 + 新建记录。', style: TextStyle(fontSize: 10, color: AppPalette.textDim))),
                ),
              )
            else
              for (final entry in entries) ...[
                ConsolePanel(
                  padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () => _save(existing: entry),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text((entry['title'] ?? '临时记录').toString(), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                              const SizedBox(height: 5),
                              Text((entry['content'] ?? '').toString(), maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, height: 1.45)),
                              const SizedBox(height: 8),
                              Text('创建 UTC：${_formatDate(entry['created_at'])}', style: const TextStyle(fontSize: 8, color: AppPalette.textDim)),
                              const SizedBox(height: 2),
                              Text('修改 UTC：${_formatDate(entry['updated_at'])}', style: const TextStyle(fontSize: 8, color: AppPalette.textDim)),
                            ],
                          ),
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: '记事操作',
                        onSelected: (value) {
                          if (value == 'edit') _save(existing: entry);
                          if (value == 'delete') _delete(entry);
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'edit', child: Text('编辑')),
                          PopupMenuItem(value: 'delete', child: Text('删除')),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
          ],
        ),
      ),
    );
  }
}

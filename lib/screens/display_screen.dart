import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/app_theme.dart';
import '../widgets/console_widgets.dart';

class DisplayScreen extends StatelessWidget {
  const DisplayScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('显示 // 外观')),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          const ConsoleTitle(kicker: '系统 / 显示', title: '显示模式'),
          const SizedBox(height: 14),
          AnimatedBuilder(
            animation: controller,
            builder: (context, _) => ConsolePanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionHeader(label: '界面主题'),
                  const SizedBox(height: 6),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: controller.darkMode,
                    onChanged: controller.setDarkMode,
                    title: Text(controller.darkMode ? '夜间模式' : '白天模式'),
                    subtitle: Text(controller.darkMode ? '深色控制台配色，适合低光环境' : '浅色控制台配色，适合白天使用'),
                    secondary: Icon(
                      controller.darkMode ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
                      color: AppPalette.cyan,
                    ),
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

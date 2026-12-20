import 'package:material_ui/material_ui.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'services/app_controller.dart';
import 'ui/history_page.dart';
import 'ui/monitor_page.dart';
import 'ui/settings_page.dart';
import 'ui/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterForegroundTask.initCommunicationPort();
  runApp(const BambuGuardApp());
}

class BambuGuardApp extends StatefulWidget {
  const BambuGuardApp({super.key, this.controller});

  final AppController? controller;

  @override
  State<BambuGuardApp> createState() => _BambuGuardAppState();
}

class _BambuGuardAppState extends State<BambuGuardApp> {
  late final AppController _controller;
  late final bool _ownsController;
  int _tabIndex = 0;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AppController();
    _controller.init();
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'BambuGuard',
      debugShowCheckedModeBanner: false,
      theme: buildBambuTheme(),
      home: WithForegroundTask(
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            if (!_controller.initialized) {
              return const Scaffold(
                body: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: AppColors.accent),
                      SizedBox(height: 14),
                      Text(
                        '正在初始化 BambuGuard...',
                        style: TextStyle(color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              );
            }

            final pages = [
              MonitorPage(
                controller: _controller,
                onOpenSettings: () => setState(() => _tabIndex = 2),
                onOpenHistory: () => setState(() => _tabIndex = 1),
              ),
              HistoryPage(controller: _controller),
              SettingsPage(controller: _controller),
            ];

            return Scaffold(
              body: IndexedStack(index: _tabIndex, children: pages),
              bottomNavigationBar: NavigationBar(
                selectedIndex: _tabIndex,
                onDestinationSelected: (i) => setState(() => _tabIndex = i),
                destinations: [
                  NavigationDestination(
                    icon: Badge(
                      isLabelVisible: _controller.alertActive,
                      backgroundColor: AppColors.danger,
                      child: const Icon(Icons.videocam_outlined),
                    ),
                    selectedIcon: Badge(
                      isLabelVisible: _controller.alertActive,
                      backgroundColor: AppColors.danger,
                      child: const Icon(Icons.videocam),
                    ),
                    label: '监控',
                  ),
                  const NavigationDestination(
                    icon: Icon(Icons.history_outlined),
                    selectedIcon: Icon(Icons.history),
                    label: '历史',
                  ),
                  NavigationDestination(
                    icon: Badge(
                      isLabelVisible: !_controller.isCurrentLinkConfigured,
                      backgroundColor: AppColors.warn,
                      child: const Icon(Icons.tune_outlined),
                    ),
                    selectedIcon: const Icon(Icons.tune),
                    label: '配置',
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

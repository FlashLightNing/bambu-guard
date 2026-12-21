import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../models/printer_status.dart';
import '../services/app_controller.dart';
import 'guard_overlay_page.dart';
import 'theme.dart';
import 'top_toast.dart';

class MonitorPage extends StatefulWidget {
  const MonitorPage({
    super.key,
    required this.controller,
    required this.onOpenSettings,
    required this.onOpenHistory,
  });

  final AppController controller;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenHistory;

  @override
  State<MonitorPage> createState() => _MonitorPageState();
}

class _MonitorPageState extends State<MonitorPage> {
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.controller.nextCheckMs > 0) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    showTopToast(context, msg);
  }

  Future<void> _confirmStop() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('确认停止打印？'),
        content: const Text('停止指令不可恢复，当前打印任务将立即终止。确定发送停止指令吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认停止'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final (_, msg) = await widget.controller.sendControl('stop');
      _toast(msg);
    }
  }

  Future<void> _openStorageModal() async {
    final ctrl = widget.controller;
    var stats = await ctrl.getStorageStats();
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final isRemote = stats['is_remote'] == true;
          final recDir = (stats['recording_dir'] ?? '--').toString();
          final histDir = (stats['history_dir'] ?? '--').toString();
          final recCount = stats['record_count'] ?? 0;
          final imgCount = stats['image_count'] ?? 0;
          final sizeMb = stats['size_mb'] ?? 0.0;

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        isRemote ? '存储与清理（桌面端）' : '存储与清理',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _storageInfoTile('抓拍 / 录屏位置', recDir),
                  const SizedBox(height: 10),
                  _storageInfoTile('AI 巡检截图目录', histDir),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.surface2,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'AI 巡检记录与截图',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '$recCount 条记录 · $imgCount 张截图 · $sizeMb MB',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.danger,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          onPressed: () async {
                            final confirmed = await showDialog<bool>(
                              context: ctx,
                              builder: (dCtx) => AlertDialog(
                                backgroundColor: AppColors.surface,
                                title: const Text('确认清理 AI 巡检截图？'),
                                content: Text(
                                  '将删除全部 $recCount 条记录与 $imgCount 张截图（共 $sizeMb MB），清理后不可恢复。',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(dCtx, false),
                                    child: const Text('取消'),
                                  ),
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: AppColors.danger,
                                    ),
                                    onPressed: () => Navigator.pop(dCtx, true),
                                    child: const Text('确认清理'),
                                  ),
                                ],
                              ),
                            );
                            if (confirmed == true) {
                              final (_, msg) =
                                  await ctrl.clearHistoryWithStats();
                              final nextStats = await ctrl.getStorageStats();
                              if (ctx.mounted) {
                                setSheetState(() => stats = nextStats);
                              }
                              _toast(msg);
                            }
                          },
                          icon: const Icon(Icons.delete_outline, size: 16),
                          label: const Text('清理'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _storageInfoTile(String label, String path) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 11.5, color: AppColors.muted),
          ),
          const SizedBox(height: 3),
          Text(
            path,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5, color: AppColors.text),
          ),
        ],
      ),
    );
  }

  Future<void> _showModeSwitcher() async {
    final ctrl = widget.controller;
    final current = ctrl.config.remote.mode;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '切换连接通道',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              _modeTile(ctx, 'auto', '智能自动切换（推荐）', '在家走局域网直连，离家自动切远程隧道', current),
              _modeTile(ctx, 'lan', '仅局域网直连', '只直连家里 Wi-Fi 打印机 6000 / 8883 端口', current),
              _modeTile(
                ctx,
                'remote',
                '强制远程隧道',
                ctrl.config.remote.isConfigured
                    ? '通过桌面端隧道远程查看与控制'
                    : '请先在「配置 → 离家远程访问」扫码配对',
                current,
                enabled: ctrl.config.remote.isConfigured,
              ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && picked != current) {
      await ctrl.switchConnectionMode(picked);
      _toast(
        picked == 'remote'
            ? '已切换为远程隧道模式'
            : (picked == 'lan' ? '已切换为局域网直连模式' : '已切换为智能自动模式'),
      );
    }
  }

  Widget _modeTile(
    BuildContext ctx,
    String value,
    String title,
    String subtitle,
    String current, {
    bool enabled = true,
  }) {
    final selected = value == current;
    return ListTile(
      enabled: enabled,
      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
      title: Text(
        title,
        style: TextStyle(
          color: selected ? AppColors.accent : null,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      trailing:
          selected ? const Icon(Icons.check, color: AppColors.accent) : null,
      onTap: () => Navigator.pop(ctx, value),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final cfg = ctrl.config;
        final cam = ctrl.cameraStatus;
        final printer = ctrl.printerStatus;
        final frame = ctrl.latestFrame;
        final last = ctrl.lastRecord;

        String aiPillText;
        Color aiPillColor;
        if (!cfg.ai.enabled) {
          aiPillText = 'AI 巡检: 已暂停';
          aiPillColor = AppColors.muted;
        } else if (ctrl.isChecking) {
          aiPillText = 'AI 巡检: 检测中';
          aiPillColor = AppColors.blue;
        } else if (ctrl.alertActive) {
          aiPillText = 'AI 巡检: 警报中';
          aiPillColor = AppColors.danger;
        } else if (cfg.ai.onlyWhenPrinting && !printer.isPrinting) {
          aiPillText = 'AI 巡检: 空闲休眠';
          aiPillColor = AppColors.muted;
        } else {
          final leftSec = ctrl.nextCheckMs > 0
              ? ((ctrl.nextCheckMs - DateTime.now().millisecondsSinceEpoch) /
                      1000)
                  .ceil()
              : 0;
          aiPillText = leftSec > 0 ? 'AI 巡检: ${leftSec}s' : 'AI 巡检: 运行中';
          aiPillColor = AppColors.accent;
        }

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: const BoxDecoration(
                    color: AppColors.accent,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(color: AppColors.accent, blurRadius: 8),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    ctrl.displayPrinterName,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: '桌边极暗守望模式（防熄屏）',
                icon: const Icon(Icons.nightlight_round),
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => GuardOverlayPage(controller: ctrl),
                    ),
                  );
                },
              ),
              IconButton(
                tooltip: '重新连接打印机',
                icon: const Icon(Icons.refresh),
                onPressed: () {
                  ctrl.reconnectAll();
                  _toast('正在重新建立局域网连接...');
                },
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
            children: [
              // Status pills
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  GestureDetector(
                    onTap: _showModeSwitcher,
                    child: StatusPill(
                      label: ctrl.isUsingRemote
                          ? (ctrl.remoteConnected ? '远程隧道: 在线' : '远程隧道: 连接中')
                          : '局域网直连',
                      color: ctrl.isUsingRemote
                          ? (ctrl.remoteConnected
                              ? AppColors.blue
                              : AppColors.warn)
                          : AppColors.accent,
                    ),
                  ),
                  GestureDetector(
                    onTap: () {
                      if (ctrl.isUsingRemote && ctrl.remoteLastError.isNotEmpty) {
                        _toast(ctrl.remoteLastError);
                      } else if (cam.lastError.isNotEmpty) {
                        _toast('摄像头状态：${cam.lastError}');
                      } else if (cam.connected) {
                        _toast(
                          ctrl.isUsingRemote
                              ? '正在通过远程桌面端获取画面'
                              : '摄像头已连接 (${cfg.printer.ip}:${cfg.printer.cameraPort})',
                        );
                      }
                    },
                    child: StatusPill(
                      label: cam.connected ? '摄像头: 在线' : '摄像头: 离线',
                      color: cam.connected ? AppColors.accent : AppColors.danger,
                    ),
                  ),
                  GestureDetector(
                    onTap: () {
                      if (ctrl.isUsingRemote && ctrl.remoteLastError.isNotEmpty) {
                        _toast(ctrl.remoteLastError);
                      } else if (printer.lastError.isNotEmpty) {
                        _toast('MQTT 状态：${printer.lastError}');
                      } else if (printer.connected) {
                        _toast(
                          ctrl.isUsingRemote
                              ? '远程桌面端 MQTT 在线'
                              : 'MQTT 已连接 (${cfg.printer.ip}:${cfg.printer.mqttPort})',
                        );
                      }
                    },
                    child: StatusPill(
                      label: printer.connected ? 'MQTT: 在线' : 'MQTT: 离线',
                      color:
                          printer.connected ? AppColors.accent : AppColors.warn,
                    ),
                  ),
                  StatusPill(label: aiPillText, color: aiPillColor),
                  if (Platform.isAndroid)
                    GestureDetector(
                      onTap: () =>
                          ctrl.toggleAndroidGuard(!cfg.mobile.androidForegroundGuard),
                      child: StatusPill(
                        label: ctrl.isAndroidGuardActive
                            ? '后台守护: 已开'
                            : '后台守护: 未开',
                        color: ctrl.isAndroidGuardActive
                            ? AppColors.blue
                            : AppColors.muted,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),

              // Alert banner
              if (ctrl.alertActive) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.danger.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: AppColors.danger.withValues(alpha: 0.55),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '🚨 检测到疑似炒面！请立即检查热床画面！',
                        style: TextStyle(
                          color: Color(0xFFFECACA),
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                      ),
                      if (last != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          '${last.reason}（置信度 ${(last.confidence * 100).round()}%）',
                          style: const TextStyle(
                            color: Color(0xFFFCA5A5),
                            fontSize: 13,
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.danger,
                              foregroundColor: Colors.white,
                            ),
                            onPressed: () async {
                              final (_, msg) = await ctrl.sendControl('pause');
                              _toast(msg);
                            },
                            icon: const Icon(Icons.pause, size: 18),
                            label: const Text('立即暂停打印'),
                          ),
                          const SizedBox(width: 10),
                          OutlinedButton(
                            onPressed: ctrl.clearAlert,
                            child: const Text('忽略警报'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Bambu Cloud token expired banner
              if (printer.cloudAuthExpired) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.warn.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: AppColors.warn.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.vpn_key_outlined,
                        color: AppColors.warn,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          printer.lastError.isNotEmpty
                              ? printer.lastError
                              : '拓竹账号登录已过期，当前无法自动暂停或读取状态',
                          style: const TextStyle(
                            color: Color(0xFFFDE68A),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.warn,
                          foregroundColor: const Color(0xFF111418),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: widget.onOpenSettings,
                        child: const Text(
                          '重新登录',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Printer hardware / HMS / filament runout error banner
              if (printer.activeErrors.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.warn.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: AppColors.warn.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        color: AppColors.warn,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '打印机异常：${printer.activeErrors.take(2).map((e) => e.title).join(' · ')}',
                              style: const TextStyle(
                                color: Color(0xFFFDE68A),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '错误码：${printer.activeErrors.take(2).map((e) => e.code).join(', ')}',
                              style: const TextStyle(
                                color: Color(0xFFFCD34D),
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Live camera card
              Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    AspectRatio(
                      aspectRatio: 16 / 9,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Container(color: const Color(0xFF080A0D)),
                          if (frame != null)
                            Image.memory(
                              frame,
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                            )
                          else
                            _buildCameraPlaceholder(
                              ctrl.isCurrentLinkConfigured,
                              ctrl.isUsingRemote && ctrl.remoteLastError.isNotEmpty
                                  ? ctrl.remoteLastError
                                  : cam.lastError,
                            ),
                          // Top-left LIVE badge
                          Positioned(
                            top: 10,
                            left: 10,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.65),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: cam.connected && frame != null
                                          ? AppColors.accent
                                          : AppColors.muted,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    cam.connected && frame != null
                                        ? 'LIVE'
                                        : '等待画面',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.6,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          // Top-right last AI status badge
                          if (last != null)
                            Positioned(
                              top: 10,
                              right: 10,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: statusColor(last.status)
                                        .withValues(alpha: 0.6),
                                  ),
                                ),
                                child: Text(
                                  '${last.statusLabel} ${(last.confidence * 100).round()}%',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: statusColor(last.status),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    // Rounded progress section (progress + layers + remaining ETA)
                    _buildProgressSection(printer),
                    // Task name & quick controls
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                      child: SizedBox(
                        width: double.infinity,
                        child: Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            // Left group: compact icon-only utility tools
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _iconToolBtn(
                                  tooltip: printer.chamberLight == 'on'
                                      ? '关闭箱体灯'
                                      : '打开箱体灯',
                                  icon: printer.chamberLight == 'on'
                                      ? Icons.lightbulb
                                      : Icons.lightbulb_outline,
                                  active: printer.chamberLight == 'on',
                                  activeColor: AppColors.warn,
                                  onTap: () async {
                                    final nextOn =
                                        printer.chamberLight != 'on';
                                    final (_, msg) = await ctrl.sendControl(
                                      nextOn ? 'light_on' : 'light_off',
                                    );
                                    _toast(msg);
                                  },
                                ),
                                const SizedBox(width: 6),
                                _iconToolBtn(
                                  tooltip: '抓拍保存',
                                  icon: Icons.camera_alt_outlined,
                                  onTap: () async {
                                    final (_, msg) =
                                        await ctrl.shareLatestSnapshot();
                                    _toast(msg);
                                  },
                                ),
                                const SizedBox(width: 6),
                                _iconToolBtn(
                                  tooltip: '重连画面',
                                  icon: Icons.refresh,
                                  onTap: () async {
                                    await ctrl.reconnectCamera();
                                    _toast('已重新建立摄像头连接');
                                  },
                                ),
                                const SizedBox(width: 6),
                                _iconToolBtn(
                                  tooltip: '存储与清理设置',
                                  icon: Icons.settings_outlined,
                                  onTap: _openStorageModal,
                                ),
                              ],
                            ),
                            // Right group: AI detect placed left of Pause / Resume / Stop
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                FilledButton.icon(
                                  onPressed: ctrl.isChecking
                                      ? null
                                      : () async {
                                          final (ok, msg, _) =
                                              await ctrl.inspectNow(
                                            trigger: 'manual',
                                          );
                                          _toast(ok ? '检测完成：$msg' : msg);
                                        },
                                  icon: ctrl.isChecking
                                      ? const SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.black,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.auto_awesome,
                                          size: 17,
                                        ),
                                  label: Text(
                                    ctrl.isChecking ? '检测中...' : '立即 AI 检测',
                                  ),
                                ),
                                if (printer.connected &&
                                    (printer.gcodeState.toUpperCase() ==
                                            'RUNNING' ||
                                        printer.gcodeState.toUpperCase() ==
                                            'PREPARE' ||
                                        printer.gcodeState.toUpperCase() ==
                                            'PAUSE')) ...[
                                  if (printer.gcodeState.toUpperCase() ==
                                          'RUNNING' ||
                                      printer.gcodeState.toUpperCase() ==
                                          'PREPARE')
                                    _smallActionBtn(
                                      icon: Icons.pause,
                                      label: '暂停',
                                      color: AppColors.warn,
                                      onTap: () async {
                                        final (_, msg) =
                                            await ctrl.sendControl('pause');
                                        _toast(msg);
                                      },
                                    ),
                                  if (printer.gcodeState.toUpperCase() ==
                                      'PAUSE')
                                    _smallActionBtn(
                                      icon: Icons.play_arrow,
                                      label: '继续',
                                      color: AppColors.text,
                                      onTap: () async {
                                        final (_, msg) =
                                            await ctrl.sendControl('resume');
                                        _toast(msg);
                                      },
                                    ),
                                  _smallActionBtn(
                                    icon: Icons.stop,
                                    label: '停止',
                                    color: AppColors.danger,
                                    onTap: _confirmStop,
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Two rich temperature cards (Nozzle & Bed with material guidance)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _tempSensorCard(
                      isNozzle: true,
                      printer: printer,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _tempSensorCard(
                      isNozzle: false,
                      printer: printer,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _tempTrendCard(ctrl),
              const SizedBox(height: 14),

              // Recent inspections preview
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            '最近 AI 巡检',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          TextButton(
                            onPressed: widget.onOpenHistory,
                            child: Text('查看全部 (${ctrl.history.length})'),
                          ),
                        ],
                      ),
                      if (ctrl.history.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 14),
                          child: Center(
                            child: Text(
                              '暂无巡检记录，配置好打印机与 API Key 后点击「立即 AI 检测」即可试跑',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: AppColors.muted,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        )
                      else
                        ...ctrl.history.take(3).map(
                              (item) => Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: AppColors.surface2,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: AppColors.border),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: statusColor(item.status)
                                              .withValues(alpha: 0.16),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          item.statusLabel,
                                          style: TextStyle(
                                            color: statusColor(item.status),
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              item.reason,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style:
                                                  const TextStyle(fontSize: 13),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              '${item.timeStr} · ${(item.confidence * 100).round()}% · ${item.latencyMs}ms',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: AppColors.muted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCameraPlaceholder(bool isConfigured, String lastError) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.videocam_off_outlined,
              color: AppColors.muted,
              size: 36,
            ),
            const SizedBox(height: 8),
            Text(
              isConfigured
                  ? (lastError.isNotEmpty ? lastError : '正在连接打印机视频流...')
                  : '尚未配置拓竹打印机',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.muted, fontSize: 13),
            ),
            if (!isConfigured) ...[
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: widget.onOpenSettings,
                icon: const Icon(Icons.settings, size: 16),
                label: const Text('前往配置打印机'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _smallActionBtn({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: AppColors.surface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 3),
            Text(label, style: TextStyle(fontSize: 12, color: color)),
          ],
        ),
      ),
    );
  }

  Widget _iconToolBtn({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
    Color activeColor = AppColors.accent,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: active
                ? activeColor.withValues(alpha: 0.16)
                : AppColors.surface2,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: active
                  ? activeColor.withValues(alpha: 0.5)
                  : AppColors.border,
            ),
          ),
          child: Icon(
            icon,
            size: 18,
            color: active ? activeColor : AppColors.muted,
          ),
        ),
      ),
    );
  }

  static const Map<String, ({int nMin, int nMax, int bMin, int bMax})>
      _materialTempHints = {
    'PLA': (nMin: 190, nMax: 230, bMin: 55, bMax: 65),
    'PLA-CF': (nMin: 210, nMax: 240, bMin: 55, bMax: 65),
    'PETG': (nMin: 230, nMax: 260, bMin: 70, bMax: 80),
    'PETG-HF': (nMin: 230, nMax: 260, bMin: 70, bMax: 80),
    'ABS': (nMin: 240, nMax: 270, bMin: 90, bMax: 100),
    'ASA': (nMin: 240, nMax: 270, bMin: 90, bMax: 100),
    'TPU': (nMin: 210, nMax: 240, bMin: 35, bMax: 50),
    'PA': (nMin: 260, nMax: 290, bMin: 80, bMax: 100),
  };

  Widget _buildProgressSection(PrinterStatus printer) {
    final gState = printer.gcodeState.toUpperCase();
    final isActive =
        gState == 'RUNNING' || gState == 'PREPARE' || gState == 'PAUSE';
    final pct = (isActive || gState == 'FINISH')
        ? printer.mcPercent.clamp(0, 100)
        : 0;

    String leftMain;
    String leftSub;
    String rightText = '';
    if (isActive) {
      leftMain = gState == 'PAUSE' ? '已暂停 · $pct%' : '$pct%';
      leftSub = printer.totalLayerNum > 0
          ? '第 ${printer.layerNum}/${printer.totalLayerNum} 层'
          : (printer.subtaskName.isNotEmpty ? printer.subtaskName : '准备中');
      if (printer.mcRemainingTime > 0) {
        final eta =
            DateTime.now().add(Duration(minutes: printer.mcRemainingTime));
        final hh = eta.hour.toString().padLeft(2, '0');
        final mm = eta.minute.toString().padLeft(2, '0');
        rightText = '剩余 ${printer.remainingTimeLabel} · 预计 $hh:$mm';
      } else {
        rightText = '计算剩余时间…';
      }
    } else if (gState == 'FINISH') {
      leftMain = '100%';
      leftSub = printer.totalLayerNum > 0
          ? '共 ${printer.totalLayerNum} 层 · 已完成'
          : '打印已完成';
      rightText = '待降温后取件';
    } else {
      leftMain = printer.stateLabel;
      leftSub = printer.subtaskName.isNotEmpty
          ? '上次：${printer.subtaskName}'
          : '当前无打印任务';
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                leftMain,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  leftSub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: AppColors.muted),
                ),
              ),
              if (rightText.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  rightText,
                  style: const TextStyle(fontSize: 11.5, color: AppColors.muted),
                ),
              ],
            ],
          ),
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 8,
              width: double.infinity,
              color: Colors.white.withValues(alpha: 0.08),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: pct / 100.0,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    gradient: const LinearGradient(
                      colors: [Color(0xFF00B862), Color(0xFF22E58B)],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tempSensorCard({
    required bool isNozzle,
    required PrinterStatus printer,
  }) {
    final cur =
        (isNozzle ? printer.nozzleTemper : printer.bedTemper).round();
    final target =
        (isNozzle ? printer.nozzleTargetTemper : printer.bedTargetTemper)
            .round();
    final ftype = printer.filamentType.toUpperCase().trim();
    final preset = _materialTempHints[ftype];

    int minRec = 0;
    int maxRec = 0;
    if (isNozzle) {
      minRec = printer.filamentNozzleMin > 0
          ? printer.filamentNozzleMin
          : (preset?.nMin ?? 0);
      maxRec = printer.filamentNozzleMax > 0
          ? printer.filamentNozzleMax
          : (preset?.nMax ?? 0);
    } else {
      if (printer.filamentBedTemp > 0) {
        minRec = (printer.filamentBedTemp - 10).clamp(25, 120);
        maxRec = printer.filamentBedTemp + 10;
      } else if (preset != null) {
        minRec = preset.bMin;
        maxRec = preset.bMax;
      }
    }

    final rangeText = (minRec > 0 && maxRec > 0)
        ? '${ftype.isNotEmpty ? '$ftype ' : ''}适温 $minRec–$maxRec°'
        : '';

    String badgeText = '常温安全';
    Color badgeColor = const Color(0xFF94A3B8);
    double barRatio =
        (cur / (isNozzle ? 260.0 : 100.0)).clamp(0.0, 1.0);
    Color barColor = const Color(0xFF64748B);
    String subText = isNozzle ? '常温待机，可安全维护' : '常温待机，可安全取件';

    if (target <= 0) {
      if (cur >= 45) {
        badgeText = '余温烫手';
        badgeColor = const Color(0xFFFB923C);
        barColor = const Color(0xFFFB923C);
        subText = isNozzle ? '喷嘴仍在降温，注意防烫' : '热床余温较高，待降温取件';
      }
    } else {
      final diff = cur - target;
      barRatio = (cur / target).clamp(0.06, 1.0);
      final outOfRange = minRec > 0 &&
          maxRec > 0 &&
          (target < minRec - 15 || target > maxRec + 15);
      if (diff > 10 ||
          (diff < -15 &&
              cur > 60 &&
              printer.gcodeState.toUpperCase() == 'RUNNING' &&
              printer.layerNum > 0)) {
        badgeText = '温度异常';
        badgeColor = AppColors.danger;
        barColor = AppColors.danger;
        subText =
            '偏离目标 ${diff > 0 ? '+' : ''}$diff°${rangeText.isNotEmpty ? ' · $rangeText' : ''}';
      } else if (diff < -5) {
        badgeText = '升温中';
        badgeColor = AppColors.warn;
        barColor = AppColors.warn;
        subText =
            '距目标差 ${diff.abs()}°${rangeText.isNotEmpty ? ' · $rangeText' : ''}';
      } else if (outOfRange) {
        badgeText = '偏离适温';
        badgeColor = const Color(0xFFFB923C);
        barColor = const Color(0xFFFB923C);
        subText = '与 $rangeText 差异较大';
      } else {
        badgeText = '恒温正常';
        badgeColor = AppColors.accent;
        barColor = AppColors.accent;
        subText = rangeText.isNotEmpty ? '$rangeText · 稳定' : '已达设定温度 · 稳定';
      }
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                isNozzle ? '喷嘴温度' : '热床温度',
                style: const TextStyle(fontSize: 11.5, color: AppColors.muted),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  badgeText,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                '$cur°C',
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  target > 0 ? '/ $target°' : '/ 未加热',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, color: AppColors.muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 4,
              width: double.infinity,
              color: Colors.white.withValues(alpha: 0.08),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: barRatio,
                child: Container(
                  decoration: BoxDecoration(
                    color: barColor,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  String _fmtClockMs(int tsMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(tsMs);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  Widget _tempTrendCard(AppController ctrl) {
    final pts = ctrl.tempHistory;
    final taskName = ctrl.tempTaskName;
    String title = taskName.isNotEmpty ? '温度趋势 · $taskName' : '温度趋势 · 任务全程';
    if (pts.length >= 2) {
      final spanMin =
          ((pts.last.tsMs - pts.first.tsMs) / 60000).round().clamp(1, 9999);
      final spanLabel = spanMin >= 60
          ? '${spanMin ~/ 60}h ${spanMin % 60}m'
          : '${spanMin}m';
      title = taskName.isNotEmpty
          ? '温度趋势 · $taskName（$spanLabel）'
          : '温度趋势 · 任务全程（$spanLabel）';
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, color: AppColors.muted),
                ),
              ),
              const SizedBox(width: 8),
              _legendDot(const Color(0xFFF97316), '喷嘴'),
              const SizedBox(width: 8),
              _legendDot(const Color(0xFF38BDF8), '热床'),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 96,
            width: double.infinity,
            child: pts.length < 2
                ? const Center(
                    child: Text(
                      '已开始记录任务温度，稍后自动绘制曲线…',
                      style: TextStyle(fontSize: 11.5, color: AppColors.muted),
                    ),
                  )
                : CustomPaint(
                    painter: _TempTrendPainter(points: pts),
                  ),
          ),
          if (pts.length >= 2) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _fmtClockMs(pts.first.tsMs),
                  style: const TextStyle(fontSize: 10, color: AppColors.muted),
                ),
                Text(
                  _fmtClockMs(pts[pts.length ~/ 2].tsMs),
                  style: const TextStyle(fontSize: 10, color: AppColors.muted),
                ),
                Text(
                  _fmtClockMs(pts.last.tsMs),
                  style: const TextStyle(fontSize: 10, color: AppColors.muted),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _legendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(fontSize: 11, color: AppColors.muted),
        ),
      ],
    );
  }
}

class _TempTrendPainter extends CustomPainter {
  _TempTrendPainter({required this.points});

  final List<TempSample> points;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    // Downsample to at most 180 points for smooth painting
    final List<TempSample> pts;
    if (points.length > 180) {
      final step = (points.length - 1) / 179.0;
      pts = [
        for (var i = 0; i < 179; i++) points[(i * step).round()],
        points.last,
      ];
    } else {
      pts = points;
    }

    const padL = 28.0;
    const padR = 4.0;
    const padT = 6.0;
    const padB = 4.0;
    final plotW = size.width - padL - padR;
    final plotH = size.height - padT - padB;
    if (plotW <= 10 || plotH <= 10) return;

    double maxVal = 100.0;
    for (final p in pts) {
      if (p.nozzle > maxVal) maxVal = p.nozzle;
      if (p.nozzleTarget > maxVal) maxVal = p.nozzleTarget;
      if (p.bed > maxVal) maxVal = p.bed;
      if (p.bedTarget > maxVal) maxVal = p.bedTarget;
    }
    final yMax = ((maxVal / 20.0).ceil() * 20).toDouble();
    final t0 = pts.first.tsMs;
    final tSpan = (pts.last.tsMs - t0).clamp(1, 1 << 30);

    double xOf(int ts) => padL + ((ts - t0) / tSpan) * plotW;
    double yOf(double v) =>
        padT + plotH - (v.clamp(0.0, yMax) / yMax) * plotH;

    final gridPaint = Paint()
      ..color = const Color(0xFF94A3B8).withValues(alpha: 0.16)
      ..strokeWidth = 1;
    for (final v in [0.0, yMax / 2, yMax]) {
      final y = yOf(v);
      canvas.drawLine(Offset(padL, y), Offset(size.width - padR, y), gridPaint);
      final tp = TextPainter(
        text: TextSpan(
          text: '${v.round()}°',
          style: const TextStyle(fontSize: 9.5, color: Color(0xFF8B949E)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(padL - tp.width - 4, y - tp.height / 2));
    }

    void drawSeries(
      double Function(TempSample) selector,
      Color color, {
      double strokeWidth = 1.8,
      bool fill = false,
      bool dashed = false,
    }) {
      final path = Path();
      for (var i = 0; i < pts.length; i++) {
        final x = xOf(pts[i].tsMs);
        final y = yOf(selector(pts[i]));
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      if (fill) {
        final area = Path.from(path)
          ..lineTo(xOf(pts.last.tsMs), padT + plotH)
          ..lineTo(xOf(pts.first.tsMs), padT + plotH)
          ..close();
        final fillPaint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: 0.22),
              color.withValues(alpha: 0.0),
            ],
          ).createShader(Rect.fromLTWH(padL, padT, plotW, plotH));
        canvas.drawPath(area, fillPaint);
      }

      final linePaint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      if (!dashed) {
        canvas.drawPath(path, linePaint);
      } else {
        for (final metric in path.computeMetrics()) {
          double dist = 0;
          while (dist < metric.length) {
            final next = (dist + 4.0).clamp(0.0, metric.length);
            canvas.drawPath(metric.extractPath(dist, next), linePaint);
            dist += 8.0;
          }
        }
      }
    }

    drawSeries(
      (p) => p.bedTarget,
      const Color(0xFF38BDF8).withValues(alpha: 0.45),
      strokeWidth: 1.0,
      dashed: true,
    );
    drawSeries(
      (p) => p.nozzleTarget,
      const Color(0xFFF97316).withValues(alpha: 0.45),
      strokeWidth: 1.0,
      dashed: true,
    );
    drawSeries((p) => p.bed, const Color(0xFF38BDF8), fill: true);
    drawSeries((p) => p.nozzle, const Color(0xFFF97316), fill: true);
  }

  @override
  bool shouldRepaint(covariant _TempTrendPainter oldDelegate) =>
      oldDelegate.points.length != points.length ||
      (points.isNotEmpty &&
          oldDelegate.points.isNotEmpty &&
          oldDelegate.points.last.tsMs != points.last.tsMs);
}

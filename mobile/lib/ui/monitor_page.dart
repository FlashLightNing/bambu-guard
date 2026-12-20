import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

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
                    // Progress bar
                    LinearProgressIndicator(
                      value: (printer.mcPercent.clamp(0, 100)) / 100.0,
                      minHeight: 4,
                      backgroundColor: AppColors.surface2,
                      valueColor: const AlwaysStoppedAnimation<Color>(
                        AppColors.accent,
                      ),
                    ),
                    // Task name & quick controls
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (printer.subtaskName.isNotEmpty) ...[
                            Row(
                              children: [
                                const Icon(
                                  Icons.layers_outlined,
                                  size: 15,
                                  color: AppColors.muted,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    printer.subtaskName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      color: AppColors.muted,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                          ],
                          // Left: AI Inspect + compact icon tools | Right: Print controls (Pause / Resume / Stop)
                          SizedBox(
                            width: double.infinity,
                            child: Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                              // Left group: AI detect + icon-only utility tools
                              Row(
                                mainAxisSize: MainAxisSize.min,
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
                                  const SizedBox(width: 8),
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
                              // Right group: Printer motion controls (only shown when actively printing or paused)
                              if (printer.connected &&
                                  (printer.gcodeState.toUpperCase() == 'RUNNING' ||
                                      printer.gcodeState.toUpperCase() == 'PREPARE' ||
                                      printer.gcodeState.toUpperCase() == 'PAUSE'))
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (printer.gcodeState.toUpperCase() ==
                                            'RUNNING' ||
                                        printer.gcodeState.toUpperCase() ==
                                            'PREPARE') ...[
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
                                      const SizedBox(width: 6),
                                    ],
                                    if (printer.gcodeState.toUpperCase() ==
                                        'PAUSE') ...[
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
                                      const SizedBox(width: 6),
                                    ],
                                    _smallActionBtn(
                                      icon: Icons.stop,
                                      label: '停止',
                                      color: AppColors.danger,
                                      onTap: _confirmStop,
                                    ),
                                  ],
                                ),
                            ],
                          ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Telemetry grid
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: 2.35,
                children: [
                  _metricCard('打印状态', printer.stateLabel),
                  _metricCard(
                    '进度 / 层数',
                    '${printer.mcPercent}% · ${printer.layerNum}/${printer.totalLayerNum}',
                  ),
                  _metricCard(
                    '喷嘴温度',
                    '${printer.nozzleTemper.toStringAsFixed(1)}° / ${printer.nozzleTargetTemper.toStringAsFixed(0)}°C',
                  ),
                  _metricCard(
                    '热床温度',
                    '${printer.bedTemper.toStringAsFixed(1)}° / ${printer.bedTargetTemper.toStringAsFixed(0)}°C',
                  ),
                  _metricCard('剩余时间', printer.remainingTimeLabel),
                  _metricCard(
                    '连续异常计数',
                    '${ctrl.consecutiveFailures} / ${cfg.ai.consecutiveFailuresToTrigger} 次',
                  ),
                ],
              ),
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

  Widget _metricCard(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 11, color: AppColors.muted),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.text,
            ),
          ),
        ],
      ),
    );
  }
}

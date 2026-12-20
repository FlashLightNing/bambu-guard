import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../services/app_controller.dart';
import 'theme.dart';
import 'top_toast.dart';

/// Low-brightness OLED Desk Guard mode:
/// Keeps screen awake without draining battery so iOS / Android users can leave
/// the phone plugged in on a desk for overnight monitoring without OS suspension.
class GuardOverlayPage extends StatefulWidget {
  const GuardOverlayPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<GuardOverlayPage> createState() => _GuardOverlayPageState();
}

class _GuardOverlayPageState extends State<GuardOverlayPage> {
  Timer? _clockTimer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    widget.controller.setDeskGuardWakeLock(true);
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    widget.controller.setDeskGuardWakeLock(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final printer = ctrl.printerStatus;
        final cam = ctrl.cameraStatus;
        final alert = ctrl.alertActive;
        final last = ctrl.lastRecord;

        String nextText = '自动巡检待机';
        if (ctrl.isChecking) {
          nextText = 'AI 正在分析画面...';
        } else if (ctrl.nextCheckMs > 0) {
          final left =
              ((ctrl.nextCheckMs - _now.millisecondsSinceEpoch) / 1000).ceil();
          nextText = left > 0 ? '下次 AI 巡检：${left}s 后' : '即将执行 AI 巡检...';
        } else if (ctrl.config.ai.enabled && ctrl.config.ai.onlyWhenPrinting) {
          nextText = '空闲休眠中（打印开始自动巡检）';
        }

        return Scaffold(
          backgroundColor: alert ? const Color(0xFF280608) : Colors.black,
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  // Top minimal status row
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        ctrl.displayPrinterName,
                        style: TextStyle(
                          color: alert
                              ? const Color(0xFFFECACA)
                              : Colors.white.withValues(alpha: 0.45),
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Row(
                        children: [
                          _tinyDot(cam.connected ? AppColors.accent : AppColors.danger),
                          const SizedBox(width: 6),
                          Text(
                            cam.connected ? '画面正常' : '画面断开',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.45),
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(width: 12),
                          _tinyDot(printer.connected ? AppColors.accent : AppColors.warn),
                          const SizedBox(width: 6),
                          Text(
                            printer.connected ? 'MQTT 在线' : 'MQTT 离线',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.45),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),

                  // Center OLED low-power display
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        DateFormat('HH:mm').format(_now),
                        style: TextStyle(
                          color: alert
                              ? const Color(0xFFFCA5A5)
                              : Colors.white.withValues(alpha: 0.25),
                          fontSize: 28,
                          fontWeight: FontWeight.w300,
                          letterSpacing: 2,
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (alert) ...[
                        const Icon(
                          Icons.warning_amber_rounded,
                          color: AppColors.danger,
                          size: 64,
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          '🚨 检测到疑似炒面！',
                          style: TextStyle(
                            color: Color(0xFFFECACA),
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (last != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            last.reason,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFFFCA5A5),
                              fontSize: 14,
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: AppColors.danger,
                                foregroundColor: Colors.white,
                              ),
                              onPressed: () async {
                                final (_, msg) =
                                    await ctrl.sendControl('pause');
                                if (context.mounted) {
                                  showTopToast(context, msg);
                                }
                              },
                              icon: const Icon(Icons.pause),
                              label: const Text('立即暂停打印'),
                            ),
                            const SizedBox(width: 12),
                            OutlinedButton(
                              onPressed: ctrl.clearAlert,
                              child: const Text('忽略警报'),
                            ),
                          ],
                        ),
                      ] else ...[
                        Text(
                          '${printer.mcPercent}%',
                          style: TextStyle(
                            color: AppColors.accent.withValues(alpha: 0.72),
                            fontSize: 72,
                            fontWeight: FontWeight.w700,
                            height: 1.0,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '${printer.stateLabel}  ·  第 ${printer.layerNum}/${printer.totalLayerNum} 层  ·  剩余 ${printer.remainingTimeLabel}',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.55),
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '喷嘴 ${printer.nozzleTemper.toStringAsFixed(0)}°C   |   热床 ${printer.bedTemper.toStringAsFixed(0)}°C',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.4),
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 22),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.08),
                            ),
                          ),
                          child: Column(
                            children: [
                              Text(
                                nextText,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.55),
                                  fontSize: 12,
                                ),
                              ),
                              if (last != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  '上次判定 (${last.timeStr})：${last.statusLabel} - ${last.reason}',
                                  textAlign: TextAlign.center,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: statusColor(last.status)
                                        .withValues(alpha: 0.75),
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),

                  // Bottom exit control
                  Column(
                    children: [
                      Text(
                        '桌边极暗守望模式已开启（屏幕保持常亮不休眠）',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.28),
                          fontSize: 11,
                        ),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white.withValues(alpha: 0.75),
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.2),
                          ),
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close, size: 18),
                        label: const Text('退出守望模式'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _tinyDot(Color color) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

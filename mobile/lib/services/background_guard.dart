import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

@pragma('vm:entry-point')
void bambuGuardForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAliveTaskHandler());
}

class _KeepAliveTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {
    // Heartbeat keeps the Android process alive while LAN camera/MQTT/AI loop
    // continues running in the main engine.
    FlutterForegroundTask.sendDataToMain({'heartbeat': timestamp.millisecondsSinceEpoch});
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

/// Manages mobile keep-alive:
/// - Android: Foreground Service notification so LAN sockets and AI timer keep running when screen is locked.
/// - iOS & Android: Optional WakeLock for Desk Guard mode.
class BackgroundGuardService {
  bool _androidServiceRunning = false;
  bool get isAndroidServiceRunning => _androidServiceRunning;

  void init() {
    if (!Platform.isAndroid) return;
    try {
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'bambuguard_fg_channel',
          channelName: 'BambuGuard 后台守护',
          channelDescription: '保持局域网连接与 AI 炒面定时检测运行',
          channelImportance: NotificationChannelImportance.LOW,
          priority: NotificationPriority.LOW,
        ),
        iosNotificationOptions: const IOSNotificationOptions(
          showNotification: false,
          playSound: false,
        ),
        foregroundTaskOptions: ForegroundTaskOptions(
          eventAction: ForegroundTaskEventAction.repeat(15000),
          autoRunOnBoot: false,
          autoRunOnMyPackageReplaced: false,
          allowWakeLock: true,
          allowWifiLock: true,
        ),
      );
    } catch (e) {
      debugPrint('ForegroundTask init warning: $e');
    }
  }

  Future<bool> startAndroidGuard({
    required String title,
    required String text,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      final perm = await FlutterForegroundTask.checkNotificationPermission();
      if (perm != NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: title,
          notificationText: text,
        );
        _androidServiceRunning = true;
        return true;
      }
      final res = await FlutterForegroundTask.startService(
        serviceId: 8765,
        serviceTypes: [ForegroundServiceTypes.dataSync],
        notificationTitle: title,
        notificationText: text,
        callback: bambuGuardForegroundCallback,
      );
      _androidServiceRunning = res is ServiceRequestSuccess;
      return _androidServiceRunning;
    } catch (e) {
      debugPrint('Start Android foreground guard failed: $e');
      return false;
    }
  }

  Future<void> updateAndroidNotification({
    required String title,
    required String text,
  }) async {
    if (!Platform.isAndroid || !_androidServiceRunning) return;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: title,
          notificationText: text,
        );
      }
    } catch (_) {}
  }

  Future<void> stopAndroidGuard() async {
    if (!Platform.isAndroid) return;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {}
    _androidServiceRunning = false;
  }

  Future<void> setWakeLock(bool enabled) async {
    try {
      if (enabled) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (e) {
      debugPrint('WakeLock toggle warning: $e');
    }
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;

import '../models/app_config.dart';

/// Handles both native mobile high-priority local alarm notifications
/// and external webhook channels (Bark / Feishu / DingTalk / WeCom / Custom).
class NotifierService {
  final FlutterLocalNotificationsPlugin _localPlugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  int _notifIdCounter = 100;

  Future<void> init() async {
    if (_initialized) return;
    try {
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const darwinInit = DarwinInitializationSettings(
        requestAlertPermission: true,
        requestBadgePermission: true,
        requestSoundPermission: true,
      );
      const settings = InitializationSettings(
        android: androidInit,
        iOS: darwinInit,
      );
      await _localPlugin.initialize(settings: settings);

      if (Platform.isAndroid) {
        final androidImpl = _localPlugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        await androidImpl?.requestNotificationsPermission();
      }
      _initialized = true;
    } catch (e) {
      debugPrint('Local notifications init warning: $e');
    }
  }

  Future<void> showLocalAlarm({
    required String title,
    required String body,
    bool critical = true,
  }) async {
    await init();
    try {
      if (critical) {
        HapticFeedback.heavyImpact();
      } else {
        HapticFeedback.mediumImpact();
      }

      final androidDetails = AndroidNotificationDetails(
        critical ? 'bambuguard_alarm_critical' : 'bambuguard_alarm_warning',
        critical ? '炒面紧急警报' : '打印预警提示',
        channelDescription: 'BambuGuard 3D 打印异常 AI 检测实时警报',
        importance: critical ? Importance.max : Importance.high,
        priority: critical ? Priority.max : Priority.high,
        playSound: true,
        enableVibration: true,
        category: critical
            ? AndroidNotificationCategory.alarm
            : AndroidNotificationCategory.status,
      );
      final iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentSound: true,
        presentBadge: true,
        interruptionLevel: critical
            ? InterruptionLevel.timeSensitive
            : InterruptionLevel.active,
      );

      _notifIdCounter++;
      await _localPlugin.show(
        id: _notifIdCounter,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: androidDetails,
          iOS: iosDetails,
        ),
      );
    } catch (e) {
      debugPrint('Show local alarm error: $e');
    }
  }

  /// Sends external Webhook notification (Bark / Feishu / DingTalk / WeCom / Custom).
  Future<(bool, String)> sendWebhook(
    NotifyConfig cfg, {
    required String title,
    required String body,
    bool force = false,
  }) async {
    if (!force && !cfg.enabled) {
      return (false, '外部通知未开启');
    }
    final url = cfg.url.trim();
    if (url.isEmpty) {
      return (false, '未填写推送 URL');
    }

    final client = http.Client();
    try {
      http.Response resp;
      if (cfg.channel == 'bark') {
        final base = url.replaceAll(RegExp(r'/+$'), '');
        final pushUrl =
            '$base/${Uri.encodeComponent(title)}/${Uri.encodeComponent(body)}?group=BambuGuard&level=timeSensitive';
        resp = await client
            .get(Uri.parse(pushUrl))
            .timeout(const Duration(seconds: 15));
      } else if (cfg.channel == 'feishu') {
        resp = await client
            .post(
              Uri.parse(url),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'msg_type': 'text',
                'content': {'text': '【$title】\n$body'},
              }),
            )
            .timeout(const Duration(seconds: 15));
      } else if (cfg.channel == 'dingtalk' || cfg.channel == 'wecom') {
        resp = await client
            .post(
              Uri.parse(url),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'msgtype': 'text',
                'text': {'content': '【$title】\n$body'},
              }),
            )
            .timeout(const Duration(seconds: 15));
      } else {
        resp = await client
            .post(
              Uri.parse(url),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'title': title,
                'body': body,
                'source': 'BambuGuard-Mobile',
              }),
            )
            .timeout(const Duration(seconds: 15));
      }

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return (true, '推送发送成功');
      }
      return (false, 'HTTP ${resp.statusCode}: ${resp.body}');
    } catch (e) {
      return (false, '推送失败: $e');
    } finally {
      client.close();
    }
  }
}

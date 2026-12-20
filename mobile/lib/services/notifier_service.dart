import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/app_config.dart';
import 'bambu_error_codes.dart';

/// Handles both native mobile high-priority local alarm notifications (with snapshot preview)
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

  Future<String?> _prepareAttachmentPath({
    String? imagePath,
    Uint8List? imageBytes,
  }) async {
    try {
      if (imagePath != null && imagePath.isNotEmpty && File(imagePath).existsSync()) {
        // iOS moves attachment files into notification center storage; copy to temp so history file stays intact.
        final tempDir = await getTemporaryDirectory();
        final copyPath =
            '${tempDir.path}/bg_notif_${DateTime.now().millisecondsSinceEpoch}.jpg';
        await File(imagePath).copy(copyPath);
        _pruneTempAttachments(tempDir);
        return copyPath;
      }
      if (imageBytes != null && imageBytes.isNotEmpty) {
        final tempDir = await getTemporaryDirectory();
        final filePath =
            '${tempDir.path}/bg_notif_${DateTime.now().millisecondsSinceEpoch}.jpg';
        await File(filePath).writeAsBytes(imageBytes, flush: true);
        _pruneTempAttachments(tempDir);
        return filePath;
      }
    } catch (e) {
      debugPrint('Prepare notification attachment error: $e');
    }
    return null;
  }

  void _pruneTempAttachments(Directory tempDir) {
    try {
      final files = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('bg_notif_') && f.path.endsWith('.jpg'))
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      for (final stale in files.skip(10)) {
        try {
          stale.deleteSync();
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> showLocalAlarm({
    required String title,
    required String body,
    bool critical = true,
    String? imagePath,
    Uint8List? imageBytes,
  }) async {
    await init();
    try {
      if (critical) {
        HapticFeedback.heavyImpact();
      } else {
        HapticFeedback.mediumImpact();
      }

      final attachPath = await _prepareAttachmentPath(
        imagePath: imagePath,
        imageBytes: imageBytes,
      );

      final androidDetails = AndroidNotificationDetails(
        critical ? 'bambuguard_alarm_critical' : 'bambuguard_alarm_warning',
        critical ? '炒面紧急警报' : '打印预警与状态通知',
        channelDescription: 'BambuGuard 3D 打印异常 AI 检测与状态通知',
        importance: critical ? Importance.max : Importance.high,
        priority: critical ? Priority.max : Priority.high,
        playSound: true,
        enableVibration: true,
        category: critical
            ? AndroidNotificationCategory.alarm
            : AndroidNotificationCategory.status,
        styleInformation: attachPath != null
            ? BigPictureStyleInformation(
                FilePathAndroidBitmap(attachPath),
                contentTitle: title,
                summaryText: body,
              )
            : BigTextStyleInformation(body, contentTitle: title),
      );
      final iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentSound: true,
        presentBadge: true,
        interruptionLevel: critical
            ? InterruptionLevel.timeSensitive
            : InterruptionLevel.active,
        attachments: attachPath != null
            ? [DarwinNotificationAttachment(attachPath)]
            : null,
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

  String _feishuTemplate(String title) {
    if (title.contains('🚨') ||
        title.contains('❌') ||
        title.contains('炒面') ||
        title.contains('失败')) {
      return 'red';
    }
    if (title.contains('⚠️') ||
        title.contains('🔑') ||
        title.contains('异常') ||
        title.contains('过期')) {
      return 'orange';
    }
    if (title.contains('✅') || title.contains('完成')) {
      return 'green';
    }
    return 'blue';
  }

  /// Sends external Webhook notification (Bark / Feishu / DingTalk / WeCom / Custom).
  Future<(bool, String)> sendWebhook(
    NotifyConfig cfg, {
    required String title,
    required String body,
    bool force = false,
    Uint8List? imageBytes,
    String imageUrl = '',
  }) async {
    if (!force && !cfg.enabled) {
      return (false, '外部通知未开启');
    }
    final url = cfg.url.trim();
    if (url.isEmpty) {
      return (false, '未填写推送 URL');
    }

    final cleanImgUrl = imageUrl.trim();
    final hasImgUrl =
        cleanImgUrl.startsWith('http://') || cleanImgUrl.startsWith('https://');
    final hasImgBytes = imageBytes != null && imageBytes.isNotEmpty;

    final client = http.Client();
    try {
      http.Response resp;
      if (cfg.channel == 'bark') {
        final base = url.replaceAll(RegExp(r'/+$'), '');
        final payload = <String, dynamic>{
          'title': title,
          'body': body,
          'group': 'BambuGuard',
          'level': 'timeSensitive',
        };
        if (hasImgUrl) {
          payload['image'] = cleanImgUrl;
          payload['url'] = cleanImgUrl;
        }
        resp = await client
            .post(
              Uri.parse(base),
              headers: {'Content-Type': 'application/json; charset=utf-8'},
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 15));
      } else if (cfg.channel == 'feishu') {
        final payload = hasImgUrl
            ? {
                'msg_type': 'interactive',
                'card': {
                  'config': {'wide_screen_mode': true},
                  'header': {
                    'title': {'tag': 'plain_text', 'content': title},
                    'template': _feishuTemplate(title),
                  },
                  'elements': [
                    {
                      'tag': 'div',
                      'text': {'tag': 'lark_md', 'content': body},
                    },
                    {
                      'tag': 'action',
                      'actions': [
                        {
                          'tag': 'button',
                          'text': {'tag': 'plain_text', 'content': '查看现场截图'},
                          'type': 'primary',
                          'url': cleanImgUrl,
                        },
                      ],
                    },
                  ],
                },
              }
            : {
                'msg_type': 'text',
                'content': {'text': '【$title】\n$body'},
              };
        resp = await client
            .post(
              Uri.parse(url),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 15));
      } else if (cfg.channel == 'dingtalk') {
        final payload = hasImgUrl
            ? {
                'msgtype': 'markdown',
                'markdown': {
                  'title': title,
                  'text':
                      '### $title\n\n${body.replaceAll('\n', '  \n')}\n\n![现场画面]($cleanImgUrl)',
                },
              }
            : {
                'msgtype': 'text',
                'text': {'content': '【$title】\n$body'},
              };
        resp = await client
            .post(
              Uri.parse(url),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 15));
      } else if (cfg.channel == 'wecom') {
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
        if (resp.statusCode >= 200 &&
            resp.statusCode < 300 &&
            hasImgBytes &&
            imageBytes.length <= 2 * 1024 * 1024) {
          try {
            await client
                .post(
                  Uri.parse(url),
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'msgtype': 'image',
                    'image': {
                      'base64': base64Encode(imageBytes),
                      'md5': md5Hex(imageBytes),
                    },
                  }),
                )
                .timeout(const Duration(seconds: 15));
          } catch (e) {
            debugPrint('WeCom image follow-up failed: $e');
          }
        }
      } else {
        final payload = <String, dynamic>{
          'title': title,
          'body': body,
          'source': 'BambuGuard-Mobile',
        };
        if (hasImgUrl) payload['image_url'] = cleanImgUrl;
        if (hasImgBytes) payload['image_base64'] = base64Encode(imageBytes);
        resp = await client
            .post(
              Uri.parse(url),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 15));
      }

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final withImg = (cfg.channel == 'wecom' && hasImgBytes) ||
            (cfg.channel == 'webhook' && (hasImgBytes || hasImgUrl)) ||
            ((cfg.channel == 'bark' ||
                    cfg.channel == 'dingtalk' ||
                    cfg.channel == 'feishu') &&
                hasImgUrl);
        return (true, withImg ? '推送发送成功（已附现场图）' : '推送发送成功');
      }
      return (false, 'HTTP ${resp.statusCode}: ${resp.body}');
    } catch (e) {
      return (false, '推送失败: $e');
    } finally {
      client.close();
    }
  }
}

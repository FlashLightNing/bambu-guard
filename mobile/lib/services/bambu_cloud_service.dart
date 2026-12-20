import 'dart:convert';

import 'package:http/http.dart' as http;

class BambuCloudDevice {
  const BambuCloudDevice({
    required this.serialNumber,
    required this.name,
    required this.modelKey,
    required this.productName,
    required this.accessCode,
    required this.online,
    required this.printStatus,
  });

  final String serialNumber;
  final String name;
  final String modelKey;
  final String productName;
  final String accessCode;
  final bool online;
  final String printStatus;
}

class BambuCloudLoginResult {
  const BambuCloudLoginResult({
    required this.accessToken,
    required this.uid,
    required this.account,
    required this.region,
    required this.devices,
  });

  final String accessToken;
  final String uid;
  final String account;
  final String region;
  final List<BambuCloudDevice> devices;
}

/// Bambu Lab Cloud account authentication (SMS/Email `codeLogin`) & device catalog.
/// 1:1 port of app/bambu_cloud.py. Tokens are stored strictly on-device.
class BambuCloudService {
  static const Map<String, String> _defaultHeaders = {
    'User-Agent': 'bambu_network_agent/01.09.05.01',
    'Accept': 'application/json',
    'Content-Type': 'application/json',
  };

  static String apiBase(String region) => region == 'global'
      ? 'https://api.bambulab.com'
      : 'https://api.bambulab.cn';

  static String mqttHost(String region) => region == 'global'
      ? 'us.mqtt.bambulab.com'
      : 'cn.mqtt.bambulab.com';

  static String mapModel(String productName, String modelCode) {
    final combined = '${productName.toUpperCase()} ${modelCode.toUpperCase()}';
    if (combined.contains('A1 MINI') || combined.contains('N1')) {
      return 'a1_mini';
    }
    if (combined.contains('A1') || combined.contains('N2S')) {
      return 'a1';
    }
    if (combined.contains('P1S') || combined.contains('C12')) {
      return 'p1s';
    }
    if (combined.contains('P1P') || combined.contains('C11')) {
      return 'p1p';
    }
    if (combined.contains('X1E') || combined.contains('C13')) {
      return 'x1e';
    }
    if (combined.contains('X1') || combined.contains('BL-P001')) {
      return 'x1c';
    }
    if (combined.contains('H2D') || combined.contains('O1D')) {
      return 'h2d';
    }
    return 'a1';
  }

  static String _extractError(http.Response resp, String fallback) {
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map) {
        final code = decoded['code'];
        if (resp.statusCode == 400 && code == 1) {
          return '验证码已过期，请重新获取';
        }
        if (resp.statusCode == 400 && code == 2) {
          return '验证码错误，请重新输入';
        }
        final msg = decoded['error'] ?? decoded['message'] ?? decoded['msg'];
        if (msg != null && msg.toString().trim().isNotEmpty) {
          return msg.toString().trim();
        }
      }
    } catch (_) {}
    return '$fallback (HTTP ${resp.statusCode})';
  }

  static Future<(bool, String)> sendLoginCode({
    required String region,
    required String account,
  }) async {
    final acc = account.trim();
    if (acc.isEmpty) return (false, '请输入绑定的手机号或邮箱');

    final isEmail = acc.contains('@');
    final path = isEmail
        ? '/v1/user-service/user/sendemail/code'
        : '/v1/user-service/user/sendsmscode';
    final body = {
      isEmail ? 'email' : 'phone': acc,
      'type': 'codeLogin',
    };

    final client = http.Client();
    try {
      final resp = await client
          .post(
            Uri.parse('${apiBase(region)}$path'),
            headers: _defaultHeaders,
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode == 200 || resp.statusCode == 204) {
        try {
          if (resp.body.isNotEmpty) {
            final data = jsonDecode(resp.body);
            if (data is Map && data['code'] != null && data['code'] != 0) {
              return (false, _extractError(resp, '发送验证码失败'));
            }
          }
        } catch (_) {}
        return (
          true,
          isEmail ? '验证码已发送至邮箱，请查收' : '短信验证码已发送，请查收手机',
        );
      }
      return (false, _extractError(resp, '发送验证码失败'));
    } catch (e) {
      return (false, '请求拓竹云失败: $e');
    } finally {
      client.close();
    }
  }

  static Future<(bool, BambuCloudLoginResult?, String)> verifyLoginCode({
    required String region,
    required String account,
    required String code,
  }) async {
    final acc = account.trim();
    final c = code.trim();
    if (acc.isEmpty || c.isEmpty) return (false, null, '请填写账号与验证码');

    final base = apiBase(region);
    final client = http.Client();
    try {
      final resp = await client
          .post(
            Uri.parse('$base/v1/user-service/user/login'),
            headers: _defaultHeaders,
            body: jsonEncode({'account': acc, 'code': c}),
          )
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) {
        return (false, null, _extractError(resp, '验证码登录失败'));
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final token = (data['accessToken'] ?? '').toString().trim();
      if (token.isEmpty) {
        return (false, null, _extractError(resp, '登录成功但未返回 accessToken'));
      }

      final uid = await _fetchUid(client, base, token);
      final devices = await _fetchDevices(client, base, token);
      return (
        true,
        BambuCloudLoginResult(
          accessToken: token,
          uid: uid,
          account: acc,
          region: region,
          devices: devices,
        ),
        '登录成功，发现 ${devices.length} 台绑定打印机',
      );
    } catch (e) {
      return (false, null, '登录失败: $e');
    } finally {
      client.close();
    }
  }

  static Future<(bool, String, List<BambuCloudDevice>, String)> fetchDevices({
    required String region,
    required String token,
  }) async {
    final tk = token.trim();
    if (tk.isEmpty) return (false, '', <BambuCloudDevice>[], '尚未登录拓竹账号');

    final base = apiBase(region);
    final client = http.Client();
    try {
      final uid = await _fetchUid(client, base, tk);
      final devices = await _fetchDevices(client, base, tk);
      return (true, uid, devices, '已同步 ${devices.length} 台绑定打印机');
    } catch (e) {
      return (false, '', <BambuCloudDevice>[], '获取绑定打印机失败: $e');
    } finally {
      client.close();
    }
  }

  static Future<String> _fetchUid(
    http.Client client,
    String base,
    String token,
  ) async {
    final resp = await client
        .get(
          Uri.parse('$base/v1/design-user-service/my/preference'),
          headers: {..._defaultHeaders, 'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) {
      throw FormatException('获取账号 UID 失败 (HTTP ${resp.statusCode})');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final uid = data['uid'];
    if (uid == null) return '';
    if (uid is num) return uid.toInt().toString();
    return uid.toString().trim();
  }

  static Future<List<BambuCloudDevice>> _fetchDevices(
    http.Client client,
    String base,
    String token,
  ) async {
    final resp = await client
        .get(
          Uri.parse('$base/v1/iot-service/api/user/bind'),
          headers: {..._defaultHeaders, 'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) {
      throw FormatException('获取设备列表失败 (HTTP ${resp.statusCode})');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final rawList = data['devices'] as List? ?? const [];
    final out = <BambuCloudDevice>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final sn = (item['dev_id'] ?? '').toString().trim();
      if (sn.isEmpty) continue;
      final name = (item['name'] ?? '').toString().trim();
      final product = (item['dev_product_name'] ?? '').toString().trim();
      final modelCode =
          (item['dev_model_name'] ?? item['dev_model'] ?? '').toString().trim();
      final accessCode = (item['dev_access_code'] ?? '').toString().trim();
      out.add(
        BambuCloudDevice(
          serialNumber: sn,
          name: name.isNotEmpty
              ? name
              : 'Bambu (${sn.length > 6 ? sn.substring(sn.length - 6) : sn})',
          modelKey: mapModel(product, modelCode),
          productName: product.isNotEmpty ? product : modelCode,
          accessCode: accessCode,
          online: item['online'] == true,
          printStatus: (item['print_status'] ?? '').toString(),
        ),
      );
    }
    return out;
  }
}

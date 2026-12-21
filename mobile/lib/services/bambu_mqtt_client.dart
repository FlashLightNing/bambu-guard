import 'dart:async';
import 'dart:convert';

import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import '../models/app_config.dart';
import '../models/printer_status.dart';
import 'bambu_cloud_service.dart';
import 'bambu_error_codes.dart';

/// Unified Bambu Lab MQTT client supporting both:
/// - LAN Developer Mode (direct TLS to printer IP:8883, user `bblp` + access_code)
/// - Bambu Cloud Account Mode (TLS to cn/us.mqtt.bambulab.com:8883, user `u_{uid}` + cloud_token)
class BambuMqttClient {
  MqttServerClient? _client;
  PrinterConfig? _cfg;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? _updatesSub;
  Timer? _reconnectTimer;

  bool _running = false;
  int _generation = 0;
  int _seqId = 1;
  int _lastPrintError = 0;
  List<dynamic> _lastHmsList = const [];

  PrinterStatus _status = const PrinterStatus();
  final StreamController<PrinterStatus> _statusController =
      StreamController<PrinterStatus>.broadcast();

  Stream<PrinterStatus> get statusStream => _statusController.stream;
  PrinterStatus get status => _status;

  void markCloudAuthExpired([
    String message = '拓竹账号登录已过期，请重新验证码登录',
  ]) {
    _running = false;
    _generation++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cleanupClient();
    _emit(
      _status.copyWith(
        connected: false,
        cloudAuthExpired: true,
        lastError: message,
      ),
    );
  }

  bool _isAuthReturnCode(MqttConnectReturnCode? code) {
    return code == MqttConnectReturnCode.notAuthorized ||
        code == MqttConnectReturnCode.badUsernameOrPassword;
  }

  bool _isAuthErrorText(String text) {
    final lower = text.toLowerCase();
    return lower.contains('notauthorized') ||
        lower.contains('not authorized') ||
        lower.contains('badusername') ||
        lower.contains('bad user name') ||
        lower.contains('unauthorized');
  }

  void start(PrinterConfig cfg) {
    stop();
    _cfg = cfg;
    _lastPrintError = 0;
    _lastHmsList = const [];
    _status = _status.copyWith(
      cloudAuthExpired: false,
      printError: 0,
      activeErrors: const [],
    );
    if (!cfg.isMqttConfigured) {
      _emit(
        PrinterStatus(
          connected: false,
          lastError: cfg.isCloudMode
              ? '请先登录拓竹账号并选择绑定打印机'
              : '未配置打印机 IP / 序列号(SN) / 访问码',
        ),
      );
      return;
    }

    _running = true;
    _generation++;
    _connect(_generation);
  }

  void stop() {
    _running = false;
    _generation++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cleanupClient();
    _emit(_status.copyWith(connected: false));
  }

  void dispose() {
    stop();
    _statusController.close();
  }

  void _cleanupClient() {
    _updatesSub?.cancel();
    _updatesSub = null;
    try {
      _client?.disconnect();
    } catch (_) {}
    _client = null;
  }

  void _emit(PrinterStatus next) {
    _status = next;
    if (!_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  Future<void> _connect(int gen) async {
    if (!_running || gen != _generation || _cfg == null) return;
    _cleanupClient();

    final useCloud = _cfg!.isCloudMode;
    final host = useCloud
        ? BambuCloudService.mqttHost(_cfg!.cloudRegion)
        : _cfg!.ip.trim();
    final port = useCloud ? 8883 : (_cfg!.mqttPort > 0 ? _cfg!.mqttPort : 8883);
    final sn = _cfg!.serialNumber.trim();
    final username = useCloud ? 'u_${_cfg!.cloudUid.trim()}' : 'bblp';
    final password =
        useCloud ? _cfg!.cloudToken.trim() : _cfg!.accessCode.trim();

    final clientId =
        'bambuguard-mobile-${DateTime.now().millisecondsSinceEpoch}';
    final client = MqttServerClient.withPort(host, clientId, port)
      ..logging(on: false)
      ..secure = true
      ..keepAlivePeriod = 45
      ..connectTimeoutPeriod = 10000
      ..autoReconnect = false
      ..setProtocolV311();
    // Explicit `Object` parameter avoids mqtt_client's internal cast
    // `onBadCertificate as bool Function(Object)?` throwing a runtime TypeError.
    if (!useCloud) {
      client.onBadCertificate = (Object _) => true;
    }

    client.onDisconnected = () {
      if (!_running || gen != _generation) return;
      _emit(_status.copyWith(connected: false, lastError: 'MQTT 连接断开，准备重连'));
      _scheduleReconnect(gen);
    };

    client.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(clientId)
        .authenticateAs(username, password)
        .startClean();

    _client = client;

    try {
      await client.connect(username, password);
      if (!_running || gen != _generation) {
        client.disconnect();
        return;
      }

      if (client.connectionStatus?.state != MqttConnectionState.connected) {
        final code = client.connectionStatus?.returnCode;
        if (useCloud && _isAuthReturnCode(code)) {
          markCloudAuthExpired();
          return;
        }
        _emit(_status.copyWith(
          connected: false,
          lastError: 'MQTT 连接被拒绝 ($code)',
        ));
        _scheduleReconnect(gen);
        return;
      }

      final reportTopic = 'device/$sn/report';
      client.subscribe(reportTopic, MqttQos.atMostOnce);

      _updatesSub = client.updates?.listen((events) {
        if (!_running || gen != _generation) return;
        for (final event in events) {
          final payloadMsg = event.payload;
          if (payloadMsg is! MqttPublishMessage) continue;
          final raw = MqttPublishPayload.bytesToStringAsString(
            payloadMsg.payload.message,
          );
          _handleMessage(raw);
        }
      });

      _emit(_status.copyWith(
        connected: true,
        cloudAuthExpired: false,
        lastError: '',
      ));
      // Only request pushall in LAN mode; on newer firmware cloud MQTT
      // pushall commands can trigger HMS 0500-0500-0001-0007 verification errors.
      if (!useCloud) {
        requestPushall();
      }
    } catch (e) {
      if (!_running || gen != _generation) return;
      final code = client.connectionStatus?.returnCode;
      if (useCloud && (_isAuthReturnCode(code) || _isAuthErrorText('$e'))) {
        markCloudAuthExpired();
        return;
      }
      _emit(_status.copyWith(
        connected: false,
        lastError: 'MQTT 连接失败: $e',
      ));
      _scheduleReconnect(gen);
    }
  }

  void _scheduleReconnect(int gen) {
    if (!_running || gen != _generation) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      _connect(gen);
    });
  }

  void _handleMessage(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final p = decoded['print'];
      if (p is! Map<String, dynamic>) return;

      String? chamberLight;
      final lights = p['lights_report'];
      if (lights is List) {
        for (final item in lights) {
          if (item is Map && item['node'] == 'chamber_light') {
            chamberLight = item['mode']?.toString();
          }
        }
      }

      String? filamentType;
      int? filamentNozzleMin;
      int? filamentNozzleMax;
      int? filamentBedTemp;
      final tray = _extractActiveTray(p);
      if (tray != null) {
        final ftype = (tray['tray_type'] ?? '').toString().trim();
        if (ftype.isNotEmpty) {
          filamentType = ftype;
          filamentNozzleMin = _parseIntVal(tray['nozzle_temp_min']);
          filamentNozzleMax = _parseIntVal(tray['nozzle_temp_max']);
          filamentBedTemp = _parseIntVal(tray['bed_temp']);
        }
      }

      var errorsChanged = false;
      if (p.containsKey('print_error') && p['print_error'] != null) {
        _lastPrintError = (p['print_error'] as num?)?.toInt() ?? 0;
        errorsChanged = true;
      }
      if (p.containsKey('hms') && p['hms'] is List) {
        _lastHmsList = p['hms'] as List<dynamic>;
        errorsChanged = true;
      }

      _emit(
        _status.copyWith(
          connected: true,
          cloudAuthExpired: false,
          lastError: '',
          lastUpdateMs: DateTime.now().millisecondsSinceEpoch,
          gcodeState: p['gcode_state']?.toString(),
          mcPercent: (p['mc_percent'] as num?)?.toInt(),
          mcRemainingTime: (p['mc_remaining_time'] as num?)?.toInt(),
          layerNum: (p['layer_num'] as num?)?.toInt(),
          totalLayerNum: (p['total_layer_num'] as num?)?.toInt(),
          nozzleTemper: (p['nozzle_temper'] as num?)?.toDouble(),
          nozzleTargetTemper: (p['nozzle_target_temper'] as num?)?.toDouble(),
          bedTemper: (p['bed_temper'] as num?)?.toDouble(),
          bedTargetTemper: (p['bed_target_temper'] as num?)?.toDouble(),
          subtaskName: p['subtask_name']?.toString(),
          chamberLight: chamberLight,
          filamentType: filamentType,
          filamentNozzleMin: filamentNozzleMin,
          filamentNozzleMax: filamentNozzleMax,
          filamentBedTemp: filamentBedTemp,
          printError: errorsChanged ? _lastPrintError : null,
          activeErrors: errorsChanged
              ? parsePrinterErrors(_lastPrintError, _lastHmsList)
              : null,
        ),
      );
    } catch (_) {
      // Ignore partial or non-JSON payloads
    }
  }

  static int _parseIntVal(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return double.tryParse(v)?.toInt() ?? 0;
    return 0;
  }

  static Map<String, dynamic>? _extractActiveTray(Map<String, dynamic> p) {
    final amsObj = p['ams'];
    if (amsObj is Map) {
      final trayNowRaw = amsObj['tray_now'];
      final trayNow = trayNowRaw != null && '$trayNowRaw'.isNotEmpty
          ? _parseIntVal(trayNowRaw)
          : -1;
      if (trayNow >= 0 && trayNow < 16) {
        final units = amsObj['ams'];
        if (units is List) {
          final unitIdx = trayNow ~/ 4;
          final slotIdx = trayNow % 4;
          for (final u in units) {
            if (u is! Map || _parseIntVal(u['id']) != unitIdx) continue;
            final trays = u['tray'];
            if (trays is List) {
              for (final t in trays) {
                if (t is Map && _parseIntVal(t['id']) == slotIdx) {
                  return Map<String, dynamic>.from(t);
                }
              }
            }
          }
        }
      }
    }
    final vt = p['vt_tray'];
    if (vt is Map) return Map<String, dynamic>.from(vt);
    return null;
  }

  String _nextSeq() {
    _seqId += 1;
    return _seqId.toString();
  }

  (bool, String) _publish(Map<String, dynamic> payload) {
    final client = _client;
    final cfg = _cfg;
    if (client == null ||
        cfg == null ||
        client.connectionStatus?.state != MqttConnectionState.connected) {
      return (false, '打印机 MQTT 未连接');
    }
    try {
      final topic = 'device/${cfg.serialNumber.trim()}/request';
      final builder = MqttClientPayloadBuilder();
      builder.addUTF8String(jsonEncode(payload));
      client.publishMessage(topic, MqttQos.atMostOnce, builder.payload!);
      return (true, '指令已发送');
    } catch (e) {
      return (false, '指令发送失败: $e');
    }
  }

  (bool, String) requestPushall() {
    return _publish({
      'pushing': {
        'sequence_id': _nextSeq(),
        'command': 'pushall',
        'version': 1,
        'push_target': 1,
      }
    });
  }

  (bool, String) sendPrintCommand(String cmd) {
    if (cmd != 'pause' && cmd != 'resume' && cmd != 'stop') {
      return (false, '不支持的指令: $cmd');
    }
    return _publish({
      'print': {
        'sequence_id': _nextSeq(),
        'command': cmd,
        'param': '',
      }
    });
  }

  (bool, String) setLight(bool on) {
    return _publish({
      'system': {
        'sequence_id': _nextSeq(),
        'command': 'ledctrl',
        'led_node': 'chamber_light',
        'led_mode': on ? 'on' : 'off',
        'led_on_time': 500,
        'led_off_time': 500,
        'loop_times': 0,
        'interval_time': 0,
      }
    });
  }
}

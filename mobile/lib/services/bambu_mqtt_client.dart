import 'dart:async';
import 'dart:convert';

import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import '../models/app_config.dart';
import '../models/printer_status.dart';

/// Direct LAN MQTT client for Bambu Lab printers (TLS port 8883).
/// 1:1 port of app/bambu_mqtt.py.
class BambuMqttClient {
  MqttServerClient? _client;
  PrinterConfig? _cfg;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? _updatesSub;
  Timer? _reconnectTimer;

  bool _running = false;
  int _generation = 0;
  int _seqId = 1;

  PrinterStatus _status = const PrinterStatus();
  final StreamController<PrinterStatus> _statusController =
      StreamController<PrinterStatus>.broadcast();

  Stream<PrinterStatus> get statusStream => _statusController.stream;
  PrinterStatus get status => _status;

  void start(PrinterConfig cfg) {
    stop();
    _cfg = cfg;
    if (!cfg.isMqttConfigured) {
      _emit(
        const PrinterStatus(
          connected: false,
          lastError: '未配置打印机 IP / 序列号(SN) / 访问码',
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

    final ip = _cfg!.ip.trim();
    final port = _cfg!.mqttPort > 0 ? _cfg!.mqttPort : 8883;
    final sn = _cfg!.serialNumber.trim();
    final accessCode = _cfg!.accessCode.trim();

    final clientId =
        'bambuguard-mobile-${DateTime.now().millisecondsSinceEpoch}';
    final client = MqttServerClient.withPort(ip, clientId, port)
      ..logging(on: false)
      ..secure = true
      ..keepAlivePeriod = 30
      ..connectTimeoutPeriod = 8000
      ..autoReconnect = false
      ..setProtocolV311();
    // Explicit `Object` parameter avoids mqtt_client's internal cast
    // `onBadCertificate as bool Function(Object)?` throwing a runtime TypeError.
    client.onBadCertificate = (Object _) => true;

    client.onDisconnected = () {
      if (!_running || gen != _generation) return;
      _emit(_status.copyWith(connected: false, lastError: 'MQTT 连接断开，准备重连'));
      _scheduleReconnect(gen);
    };

    client.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(clientId)
        .authenticateAs('bblp', accessCode)
        .startClean();

    _client = client;

    try {
      await client.connect('bblp', accessCode);
      if (!_running || gen != _generation) {
        client.disconnect();
        return;
      }

      if (client.connectionStatus?.state != MqttConnectionState.connected) {
        final code = client.connectionStatus?.returnCode;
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

      _emit(_status.copyWith(connected: true, lastError: ''));
      requestPushall();
    } catch (e) {
      if (!_running || gen != _generation) return;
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

      _emit(
        _status.copyWith(
          connected: true,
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
        ),
      );
    } catch (_) {
      // Ignore partial or non-JSON payloads
    }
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

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/app_config.dart';
import '../models/inspection_record.dart';
import '../models/printer_status.dart';
import 'bambu_error_codes.dart';

class RemoteSnapshotState {
  const RemoteSnapshotState({
    this.connected = false,
    this.lastError = '',
    this.printerName = '',
    this.printer = const PrinterStatus(),
    this.camera = const CameraStatus(),
    this.aiEnabled = false,
    this.isChecking = false,
    this.alertActive = false,
    this.consecutiveFailures = 0,
    this.nextCheckMs = 0,
  });

  final bool connected;
  final String lastError;
  final String printerName;
  final PrinterStatus printer;
  final CameraStatus camera;
  final bool aiEnabled;
  final bool isChecking;
  final bool alertActive;
  final int consecutiveFailures;
  final int nextCheckMs;

  RemoteSnapshotState copyWith({
    bool? connected,
    String? lastError,
    String? printerName,
    PrinterStatus? printer,
    CameraStatus? camera,
    bool? aiEnabled,
    bool? isChecking,
    bool? alertActive,
    int? consecutiveFailures,
    int? nextCheckMs,
  }) {
    return RemoteSnapshotState(
      connected: connected ?? this.connected,
      lastError: lastError ?? this.lastError,
      printerName: printerName ?? this.printerName,
      printer: printer ?? this.printer,
      camera: camera ?? this.camera,
      aiEnabled: aiEnabled ?? this.aiEnabled,
      isChecking: isChecking ?? this.isChecking,
      alertActive: alertActive ?? this.alertActive,
      consecutiveFailures: consecutiveFailures ?? this.consecutiveFailures,
      nextCheckMs: nextCheckMs ?? this.nextCheckMs,
    );
  }
}

/// Connects to the home desktop BambuGuard instance via an outbound HTTPS tunnel
/// (Cloudflare Quick Tunnel / FRP / Tailscale Funnel / Reverse Proxy) with Token auth.
class RemoteDesktopClient {
  RemoteAccessConfig? _cfg;
  http.Client? _http;
  Timer? _statusTimer;
  Timer? _frameTimer;
  Timer? _historyTimer;

  bool _running = false;
  bool _fetchingStatus = false;
  bool _fetchingFrame = false;
  bool _fetchingHistory = false;

  RemoteSnapshotState _state = const RemoteSnapshotState();
  Uint8List? _latestFrame;
  List<InspectionRecord> _history = [];

  final StreamController<RemoteSnapshotState> _stateCtrl =
      StreamController<RemoteSnapshotState>.broadcast();
  final StreamController<Uint8List> _frameCtrl =
      StreamController<Uint8List>.broadcast();
  final StreamController<List<InspectionRecord>> _historyCtrl =
      StreamController<List<InspectionRecord>>.broadcast();

  Stream<RemoteSnapshotState> get stateStream => _stateCtrl.stream;
  Stream<Uint8List> get frameStream => _frameCtrl.stream;
  Stream<List<InspectionRecord>> get historyStream => _historyCtrl.stream;

  RemoteSnapshotState get state => _state;
  Uint8List? get latestFrame => _latestFrame;
  List<InspectionRecord> get history => List.unmodifiable(_history);
  bool get isRunning => _running;

  Map<String, String> get authHeaders {
    final token = _cfg?.accessToken.trim() ?? '';
    return {
      if (token.isNotEmpty) 'X-BambuGuard-Token': token,
    };
  }

  static Future<(bool, String)> testConnection(
    String url,
    String token,
  ) async {
    final base = url.trim().replaceAll(RegExp(r'/+$'), '');
    final tk = token.trim();
    if (base.isEmpty) return (false, '请填写远程访问地址');
    if (tk.isEmpty) return (false, '请填写安全访问密钥');

    final client = http.Client();
    try {
      final resp = await client
          .get(
            Uri.parse('$base/api/status'),
            headers: {'X-BambuGuard-Token': tk},
          )
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode == 401) {
        return (false, '访问密钥无效 (401)，请核对或重新扫码');
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return (false, '连接失败 (HTTP ${resp.statusCode})');
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final name = (data['printer_name'] ?? '桌面端').toString();
      final p = data['printer'] as Map<String, dynamic>? ?? const {};
      final st = (p['gcode_state'] ?? 'UNKNOWN').toString();
      final pct = (p['mc_percent'] ?? 0).toString();
      return (true, '远程连接成功：$name（$st $pct%）');
    } catch (e) {
      return (false, '无法访问远程地址: $e');
    } finally {
      client.close();
    }
  }

  void start(RemoteAccessConfig cfg) {
    stop();
    _cfg = cfg;
    if (!cfg.isConfigured) {
      _emitState(
        const RemoteSnapshotState(
          connected: false,
          lastError: '未配置远程隧道地址或访问密钥',
        ),
      );
      return;
    }

    _running = true;
    _http = http.Client();

    _pollStatus();
    _pollFrame();
    _pollHistory();

    _statusTimer = Timer.periodic(
      const Duration(milliseconds: 2500),
      (_) => _pollStatus(),
    );
    _frameTimer = Timer.periodic(
      const Duration(milliseconds: 1300),
      (_) => _pollFrame(),
    );
    _historyTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _pollHistory(),
    );
  }

  void stop() {
    _running = false;
    _statusTimer?.cancel();
    _statusTimer = null;
    _frameTimer?.cancel();
    _frameTimer = null;
    _historyTimer?.cancel();
    _historyTimer = null;
    _http?.close();
    _http = null;
  }

  void dispose() {
    stop();
    _stateCtrl.close();
    _frameCtrl.close();
    _historyCtrl.close();
  }

  void _emitState(RemoteSnapshotState next) {
    _state = next;
    if (!_stateCtrl.isClosed) {
      _stateCtrl.add(next);
    }
  }

  Future<void> _pollStatus() async {
    if (!_running || _fetchingStatus || _cfg == null || _http == null) return;
    _fetchingStatus = true;
    try {
      final base = _cfg!.normalizedUrl;
      final resp = await _http!
          .get(Uri.parse('$base/api/status'), headers: authHeaders)
          .timeout(const Duration(seconds: 8));
      if (!_running) return;

      if (resp.statusCode == 401) {
        _emitState(
          _state.copyWith(
            connected: false,
            lastError: '远程访问密钥无效 (401)，请重新扫码配对',
          ),
        );
        return;
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        _emitState(
          _state.copyWith(
            connected: false,
            lastError: '远程状态异常 (HTTP ${resp.statusCode})',
          ),
        );
        return;
      }

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final p = data['printer'] as Map<String, dynamic>? ?? const {};
      final c = data['camera'] as Map<String, dynamic>? ?? const {};
      final m = data['monitor'] as Map<String, dynamic>? ?? const {};

      final rawActiveErrors = p['active_errors'];
      final activeErrors = rawActiveErrors is List
          ? rawActiveErrors
              .whereType<Map<String, dynamic>>()
              .map(PrinterErrorInfo.fromJson)
              .toList()
          : const <PrinterErrorInfo>[];

      final printer = PrinterStatus(
        connected: (p['connected'] as bool?) ?? false,
        cloudAuthExpired: (p['cloud_auth_expired'] as bool?) ?? false,
        lastError: (p['last_error'] ?? '').toString(),
        lastUpdateMs: ((p['last_update_ts'] as num?)?.toDouble() ?? 0) > 0
            ? (((p['last_update_ts'] as num).toDouble()) * 1000).round()
            : DateTime.now().millisecondsSinceEpoch,
        gcodeState: (p['gcode_state'] ?? 'UNKNOWN').toString(),
        mcPercent: (p['mc_percent'] as num?)?.toInt() ?? 0,
        mcRemainingTime: (p['mc_remaining_time'] as num?)?.toInt() ?? 0,
        layerNum: (p['layer_num'] as num?)?.toInt() ?? 0,
        totalLayerNum: (p['total_layer_num'] as num?)?.toInt() ?? 0,
        nozzleTemper: (p['nozzle_temper'] as num?)?.toDouble() ?? 0.0,
        nozzleTargetTemper:
            (p['nozzle_target_temper'] as num?)?.toDouble() ?? 0.0,
        bedTemper: (p['bed_temper'] as num?)?.toDouble() ?? 0.0,
        bedTargetTemper: (p['bed_target_temper'] as num?)?.toDouble() ?? 0.0,
        subtaskName: (p['subtask_name'] ?? '').toString(),
        chamberLight: (p['chamber_light'] ?? 'unknown').toString(),
        filamentType: (p['filament_type'] ?? '').toString(),
        filamentNozzleMin: (p['filament_nozzle_min'] as num?)?.toInt() ?? 0,
        filamentNozzleMax: (p['filament_nozzle_max'] as num?)?.toInt() ?? 0,
        filamentBedTemp: (p['filament_bed_temp'] as num?)?.toInt() ?? 0,
        printError: (p['print_error'] as num?)?.toInt() ?? 0,
        activeErrors: activeErrors,
      );

      final camera = CameraStatus(
        connected: (c['connected'] as bool?) ?? false,
        protocol: (c['protocol'] ?? 'remote').toString(),
        hasFrame: (c['has_frame'] as bool?) ?? (_latestFrame != null),
        frameSeq: (c['frame_seq'] as num?)?.toInt() ?? 0,
        lastFrameMs: DateTime.now().millisecondsSinceEpoch,
        lastError: (c['last_error'] ?? '').toString(),
      );

      final nextCheckTs = (m['next_check_ts'] as num?)?.toDouble() ?? 0.0;
      _emitState(
        RemoteSnapshotState(
          connected: true,
          lastError: '',
          printerName: (data['printer_name'] ?? '').toString(),
          printer: printer,
          camera: camera,
          aiEnabled: (m['ai_enabled'] as bool?) ?? false,
          isChecking: (m['is_checking'] as bool?) ?? false,
          alertActive: (m['alert_active'] as bool?) ?? false,
          consecutiveFailures: (m['consecutive_failures'] as num?)?.toInt() ?? 0,
          nextCheckMs: nextCheckTs > 0 ? (nextCheckTs * 1000).round() : 0,
        ),
      );
    } catch (e) {
      if (!_running) return;
      _emitState(
        _state.copyWith(
          connected: false,
          lastError: '远程隧道连接失败: $e',
        ),
      );
    } finally {
      _fetchingStatus = false;
    }
  }

  Future<void> _pollFrame() async {
    if (!_running || _fetchingFrame || _cfg == null || _http == null) return;
    _fetchingFrame = true;
    try {
      final base = _cfg!.normalizedUrl;
      final resp = await _http!
          .get(Uri.parse('$base/api/camera/snapshot'), headers: authHeaders)
          .timeout(const Duration(seconds: 8));
      if (!_running) return;
      if (resp.statusCode == 200 && resp.bodyBytes.length > 4) {
        final bytes = resp.bodyBytes;
        if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
          _latestFrame = bytes;
          if (!_frameCtrl.isClosed) {
            _frameCtrl.add(bytes);
          }
        }
      }
    } catch (_) {
      // Transient snapshot failure is handled silently; next poll retries.
    } finally {
      _fetchingFrame = false;
    }
  }

  Future<void> _pollHistory() async {
    if (!_running || _fetchingHistory || _cfg == null || _http == null) return;
    _fetchingHistory = true;
    try {
      final base = _cfg!.normalizedUrl;
      final resp = await _http!
          .get(Uri.parse('$base/api/history'), headers: authHeaders)
          .timeout(const Duration(seconds: 10));
      if (!_running || resp.statusCode != 200) return;

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final items = data['items'] as List? ?? const [];
      final parsed = items.whereType<Map<String, dynamic>>().map((item) {
        final relUrl = (item['image_url'] ?? '').toString();
        final fullUrl = relUrl.startsWith('http')
            ? relUrl
            : (relUrl.isNotEmpty ? '$base$relUrl' : '');
        final tsSec = (item['timestamp'] as num?)?.toDouble() ?? 0.0;
        return InspectionRecord(
          id: (item['id'] ?? '').toString(),
          timestampMs: (tsSec * 1000).round(),
          timeStr: (item['time_str'] ?? '--:--:--').toString(),
          trigger: (item['trigger'] ?? 'auto').toString(),
          status: (item['status'] ?? 'error').toString(),
          confidence: (item['confidence'] as num?)?.toDouble() ?? 0.0,
          issueType: (item['issue_type'] ?? 'none').toString(),
          reason: (item['reason'] ?? '').toString(),
          model: (item['model'] ?? '').toString(),
          provider: (item['provider'] ?? '').toString(),
          latencyMs: (item['latency_ms'] as num?)?.toInt() ?? 0,
          imageUrl: fullUrl,
          consecutiveFailures:
              (item['consecutive_failures'] as num?)?.toInt() ?? 0,
          triggeredAlert: (item['triggered_alert'] as bool?) ?? false,
          actionTaken: (item['action_taken'] ?? '').toString(),
          layerNum: (item['layer_num'] as num?)?.toInt() ?? 0,
          mcPercent: (item['mc_percent'] as num?)?.toInt() ?? 0,
        );
      }).toList();

      _history = parsed;
      if (!_historyCtrl.isClosed) {
        _historyCtrl.add(_history);
      }
    } catch (_) {
    } finally {
      _fetchingHistory = false;
    }
  }

  Future<(bool, String)> sendControl(String action) async {
    if (_cfg == null || _http == null) return (false, '远程通道未启动');
    try {
      final resp = await _http!
          .post(
            Uri.parse('${_cfg!.normalizedUrl}/api/printer/control'),
            headers: {...authHeaders, 'Content-Type': 'application/json'},
            body: jsonEncode({'action': action}),
          )
          .timeout(const Duration(seconds: 12));
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      _pollStatus();
      return (
        (data['ok'] as bool?) ?? false,
        (data['message'] ?? data['detail'] ?? action).toString(),
      );
    } catch (e) {
      return (false, '远程指令发送失败: $e');
    }
  }

  Future<(bool, String)> reconnectCamera() async {
    if (_cfg == null || _http == null) return (false, '远程通道未启动');
    try {
      await _http!
          .post(
            Uri.parse('${_cfg!.normalizedUrl}/api/camera/reconnect'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 10));
      _pollFrame();
      return (true, '已请求桌面端重连摄像头');
    } catch (e) {
      return (false, '重连请求失败: $e');
    }
  }

  Future<(bool, String)> inspectNow() async {
    if (_cfg == null || _http == null) return (false, '远程通道未启动');
    try {
      final resp = await _http!
          .post(
            Uri.parse('${_cfg!.normalizedUrl}/api/inspect/now'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 50));
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      await _pollHistory();
      await _pollStatus();
      if ((data['ok'] as bool?) == true) {
        final rec = data['record'] as Map<String, dynamic>? ?? const {};
        return (true, (rec['reason'] ?? '检测完成').toString());
      }
      return (false, (data['error'] ?? data['detail'] ?? '检测失败').toString());
    } catch (e) {
      return (false, '远程 AI 检测失败: $e');
    }
  }

  Future<void> clearAlert() async {
    if (_cfg == null || _http == null) return;
    try {
      await _http!
          .post(
            Uri.parse('${_cfg!.normalizedUrl}/api/alert/clear'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 10));
      await _pollStatus();
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> fetchStorageStats() async {
    if (_cfg == null || _http == null) return null;
    try {
      final resp = await _http!
          .get(
            Uri.parse('${_cfg!.normalizedUrl}/api/storage/stats'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body);
        if (data is Map<String, dynamic>) return data;
      }
    } catch (_) {}
    return null;
  }

  Future<(bool, int, double, String)> clearHistory() async {
    if (_cfg == null || _http == null) return (false, 0, 0.0, '远程通道未启动');
    try {
      final resp = await _http!
          .post(
            Uri.parse('${_cfg!.normalizedUrl}/api/history/clear'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) {
        return (false, 0, 0.0, '清理失败 (HTTP ${resp.statusCode})');
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final removed = (data['removed_files'] as num?)?.toInt() ?? 0;
      final freed = (data['freed_mb'] as num?)?.toDouble() ?? 0.0;
      await _pollHistory();
      await _pollStatus();
      return (true, removed, freed, '已清理桌面端 $removed 张截图（释放 $freed MB）');
    } catch (e) {
      return (false, 0, 0.0, '远程清理失败: $e');
    }
  }
}

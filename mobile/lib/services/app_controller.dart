import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/app_config.dart';
import '../models/inspection_record.dart';
import '../models/printer_status.dart';
import '../storage/local_store.dart';
import 'ai_detector.dart';
import 'background_guard.dart';
import 'bambu_camera_client.dart';
import 'bambu_discovery.dart';
import 'bambu_mqtt_client.dart';
import 'notifier_service.dart';
import 'remote_desktop_client.dart';

class AppController extends ChangeNotifier {
  AppController({
    LocalStore? store,
    BambuCameraClient? camera,
    BambuMqttClient? mqtt,
    RemoteDesktopClient? remote,
    NotifierService? notifier,
    BackgroundGuardService? backgroundGuard,
    BambuDiscoveryService? discovery,
  })  : _store = store ?? LocalStore(),
        _camera = camera ?? BambuCameraClient(),
        _mqtt = mqtt ?? BambuMqttClient(),
        _remote = remote ?? RemoteDesktopClient(),
        _notifier = notifier ?? NotifierService(),
        _backgroundGuard = backgroundGuard ?? BackgroundGuardService(),
        _discovery = discovery ?? BambuDiscoveryService();

  final LocalStore _store;
  final BambuCameraClient _camera;
  final BambuMqttClient _mqtt;
  final RemoteDesktopClient _remote;
  final NotifierService _notifier;
  final BackgroundGuardService _backgroundGuard;
  final BambuDiscoveryService _discovery;

  AppConfig _config = const AppConfig();

  // LAN state
  PrinterStatus _lanPrinterStatus = const PrinterStatus();
  CameraStatus _lanCameraStatus = const CameraStatus();
  Uint8List? _lanLatestFrame;
  List<InspectionRecord> _lanHistory = [];

  // Remote tunnel state
  RemoteSnapshotState _remoteState = const RemoteSnapshotState();
  Uint8List? _remoteLatestFrame;
  List<InspectionRecord> _remoteHistory = [];

  bool _usingRemote = false;
  int _lanDisconnectedSinceMs = 0;

  bool _initialized = false;
  bool _lanIsChecking = false;
  bool _remoteManualChecking = false;
  bool _lanAlertActive = false;
  int _lanConsecutiveFailures = 0;
  int _lanLastCheckMs = 0;
  int _lanNextCheckMs = 0;
  int _lastFgUpdateMs = 0;

  // Printer lifecycle, fault & cloud auth expiry event tracking
  String _prevGcodeState = '';
  bool _wasActivelyPrinting = false;
  int _jobStartMs = 0;
  String _jobName = '';
  bool _errorBaselineReady = false;
  final Set<String> _notifiedErrorCodes = <String>{};
  bool _cloudExpiredNotified = false;

  // Full-task temperature history (from task start until next task starts)
  final List<TempSample> _tempHistory = <TempSample>[];
  String _tempTaskName = '';
  int _lastTempSampleMs = 0;
  int _lastTempSaveMs = 0;
  String _tempPrevState = '';

  Timer? _monitorTicker;
  StreamSubscription<Uint8List>? _frameSub;
  StreamSubscription<CameraStatus>? _camStatusSub;
  StreamSubscription<PrinterStatus>? _mqttStatusSub;
  StreamSubscription<RemoteSnapshotState>? _remoteStateSub;
  StreamSubscription<Uint8List>? _remoteFrameSub;
  StreamSubscription<List<InspectionRecord>>? _remoteHistorySub;

  AppConfig get config => _config;
  bool get initialized => _initialized;
  bool get isUsingRemote => _usingRemote;
  bool get remoteConnected => _remoteState.connected;
  String get remoteLastError => _remoteState.lastError;
  Map<String, String> get remoteAuthHeaders => _remote.authHeaders;

  String get displayPrinterName {
    if (_usingRemote && _remoteState.printerName.isNotEmpty) {
      return _remoteState.printerName;
    }
    return _config.printer.name.isEmpty ? 'BambuGuard' : _config.printer.name;
  }

  PrinterStatus get printerStatus =>
      _usingRemote ? _remoteState.printer : _lanPrinterStatus;

  CameraStatus get cameraStatus =>
      _usingRemote ? _remoteState.camera : _lanCameraStatus;

  Uint8List? get latestFrame =>
      _usingRemote ? _remoteLatestFrame : _lanLatestFrame;

  List<InspectionRecord> get history =>
      List.unmodifiable(_usingRemote ? _remoteHistory : _lanHistory);

  List<TempSample> get tempHistory => List.unmodifiable(_tempHistory);
  String get tempTaskName => _tempTaskName;

  bool get isChecking => _usingRemote
      ? (_remoteState.isChecking || _remoteManualChecking)
      : _lanIsChecking;

  bool get alertActive =>
      _usingRemote ? _remoteState.alertActive : _lanAlertActive;

  int get consecutiveFailures => _usingRemote
      ? _remoteState.consecutiveFailures
      : _lanConsecutiveFailures;

  int get lastCheckMs => _lanLastCheckMs;

  int get nextCheckMs =>
      _usingRemote ? _remoteState.nextCheckMs : _lanNextCheckMs;

  bool get isAndroidGuardActive => _backgroundGuard.isAndroidServiceRunning;

  InspectionRecord? get lastRecord => history.isNotEmpty ? history.first : null;

  bool get isCurrentLinkConfigured =>
      _config.printer.isCameraConfigured ||
      _config.printer.isMqttConfigured ||
      _config.remote.isConfigured;

  Future<void> init() async {
    if (_initialized) return;
    _backgroundGuard.init();
    await _notifier.init();

    _config = await _store.loadConfig();
    _lanHistory = await _store.loadHistory();
    final (savedTaskName, savedTempPts) = await _store.loadTempHistory();
    _tempTaskName = savedTaskName;
    _tempHistory
      ..clear()
      ..addAll(savedTempPts);

    _frameSub = _camera.frameStream.listen((frame) {
      _lanLatestFrame = frame;
      _onLanConnectedActivity();
      notifyListeners();
    });
    _camStatusSub = _camera.statusStream.listen((st) {
      _lanCameraStatus = st;
      if (st.connected) _onLanConnectedActivity();
      notifyListeners();
    });
    _mqttStatusSub = _mqtt.statusStream.listen((st) {
      _lanPrinterStatus = st;
      if (st.connected) _onLanConnectedActivity();
      _maybeUpdateAndroidNotification();
      if (!_usingRemote) {
        _recordTempSample(st);
        unawaited(_handlePrinterEvents(st, fromRemote: false));
      }
      notifyListeners();
    });

    _remoteStateSub = _remote.stateStream.listen((st) {
      _remoteState = st;
      if (_usingRemote) {
        _recordTempSample(st.printer);
        unawaited(_handlePrinterEvents(st.printer, fromRemote: true));
      }
      notifyListeners();
    });
    _remoteFrameSub = _remote.frameStream.listen((frame) {
      _remoteLatestFrame = frame;
      notifyListeners();
    });
    _remoteHistorySub = _remote.historyStream.listen((items) {
      _remoteHistory = items;
      notifyListeners();
    });

    _applyConnectionMode(restartLan: true, restartRemote: true);
    await _syncBackgroundServices();

    _monitorTicker = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _onTick(),
    );

    _initialized = true;
    notifyListeners();
  }

  void _onLanConnectedActivity() {
    _lanDisconnectedSinceMs = 0;
    // In auto mode, seamlessly switch back to direct LAN once home Wi-Fi is reachable again.
    if (_config.remote.mode == 'auto' && _usingRemote) {
      _usingRemote = false;
      _remote.stop();
    }
  }

  void _applyConnectionMode({
    required bool restartLan,
    required bool restartRemote,
  }) {
    final mode = _config.remote.mode;
    final hasRemote = _config.remote.isConfigured;
    final hasLan = _config.printer.isCameraConfigured;

    if (mode == 'remote' && hasRemote) {
      _usingRemote = true;
      _camera.stop();
      _mqtt.stop();
      if (restartRemote || !_remote.isRunning) {
        _remoteLatestFrame = null;
        _remote.start(_config.remote);
      }
      return;
    }

    if (mode == 'lan' || !hasRemote) {
      _usingRemote = false;
      _remote.stop();
      if (restartLan) {
        _lanLatestFrame = null;
        _camera.start(_config.printer);
        _mqtt.start(_config.printer);
      }
      return;
    }

    // mode == 'auto' && hasRemote
    if (!hasLan) {
      _usingRemote = true;
      _camera.stop();
      _mqtt.stop();
      if (restartRemote || !_remote.isRunning) {
        _remoteLatestFrame = null;
        _remote.start(_config.remote);
      }
      return;
    }

    // Both LAN and Remote are configured: start LAN first and fallback automatically if offline.
    _lanDisconnectedSinceMs = DateTime.now().millisecondsSinceEpoch;
    if (restartLan) {
      _lanLatestFrame = null;
      _camera.start(_config.printer);
      _mqtt.start(_config.printer);
    }
    if (_usingRemote && restartRemote) {
      _remoteLatestFrame = null;
      _remote.start(_config.remote);
    }
  }

  Future<void> updateConfig(AppConfig next) async {
    final printerChanged = next.printer != _config.printer;
    final remoteChanged = next.remote != _config.remote;
    _config = next;
    await _store.saveConfig(next);

    if (printerChanged || remoteChanged) {
      _applyConnectionMode(
        restartLan: printerChanged || remoteChanged,
        restartRemote: remoteChanged,
      );
    }

    await _syncBackgroundServices();
    notifyListeners();
  }

  Future<void> switchConnectionMode(String mode) async {
    if (mode != 'auto' && mode != 'lan' && mode != 'remote') return;
    final next = _config.copyWith(
      remote: _config.remote.copyWith(mode: mode),
    );
    await updateConfig(next);
  }

  Future<void> _syncBackgroundServices() async {
    await _backgroundGuard.setWakeLock(_config.mobile.keepScreenAwakeOnMonitor);
    if (Platform.isAndroid) {
      if (_config.mobile.androidForegroundGuard &&
          _config.printer.isCameraConfigured &&
          !_usingRemote) {
        await _backgroundGuard.startAndroidGuard(
          title: '${_config.printer.name} · 守护中',
          text: _buildForegroundSummary(),
        );
      } else {
        await _backgroundGuard.stopAndroidGuard();
      }
    }
  }

  String _buildForegroundSummary() {
    final p = printerStatus;
    if (!p.connected) {
      return _config.ai.enabled ? '等待打印机连接 · AI 巡检已就绪' : '局域网连接中...';
    }
    return '${p.stateLabel} ${p.mcPercent}% · 喷嘴 ${p.nozzleTemper.toStringAsFixed(0)}°C / 热床 ${p.bedTemper.toStringAsFixed(0)}°C';
  }

  void _maybeUpdateAndroidNotification() {
    if (!Platform.isAndroid || !_backgroundGuard.isAndroidServiceRunning) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastFgUpdateMs < 10000) return;
    _lastFgUpdateMs = now;
    _backgroundGuard.updateAndroidNotification(
      title: '$displayPrinterName · ${printerStatus.stateLabel}',
      text: _buildForegroundSummary(),
    );
  }

  Future<void> toggleAndroidGuard(bool enabled) async {
    final next = _config.copyWith(
      mobile: _config.mobile.copyWith(androidForegroundGuard: enabled),
    );
    await updateConfig(next);
  }

  Future<void> setDeskGuardWakeLock(bool enabled) async {
    await _backgroundGuard.setWakeLock(
      enabled || _config.mobile.keepScreenAwakeOnMonitor,
    );
  }

  Future<void> reconnectCamera() async {
    if (_usingRemote) {
      await _remote.reconnectCamera();
    } else {
      _camera.start(_config.printer);
    }
    notifyListeners();
  }

  void reconnectAll() {
    if (_usingRemote) {
      _remote.start(_config.remote);
    } else {
      _camera.start(_config.printer);
      _mqtt.start(_config.printer);
    }
    notifyListeners();
  }

  Future<(bool, String)> sendControl(String action) async {
    if (_usingRemote) {
      return _remote.sendControl(action);
    }
    switch (action) {
      case 'pause':
      case 'resume':
      case 'stop':
        return _mqtt.sendPrintCommand(action);
      case 'light_on':
        return _mqtt.setLight(true);
      case 'light_off':
        return _mqtt.setLight(false);
      case 'refresh':
        return _mqtt.requestPushall();
      default:
        return (false, '未知操作: $action');
    }
  }

  Future<void> clearAlert() async {
    if (_usingRemote) {
      await _remote.clearAlert();
    } else {
      _lanAlertActive = false;
      _lanConsecutiveFailures = 0;
    }
    notifyListeners();
  }

  Future<Map<String, dynamic>> getStorageStats() async {
    if (_usingRemote) {
      final remoteStats = await _remote.fetchStorageStats();
      if (remoteStats != null) {
        return {
          'is_remote': true,
          'recording_dir': remoteStats['recording_dir_resolved'] ?? '~/Downloads',
          'history_dir': remoteStats['history_dir_resolved'] ?? '桌面端默认目录',
          'record_count': remoteStats['record_count'] ?? _remoteHistory.length,
          'image_count': remoteStats['image_count'] ?? 0,
          'size_mb': remoteStats['size_mb'] ?? 0.0,
        };
      }
    }
    final local = await _store.getHistoryStats(_lanHistory.length);
    return {
      'is_remote': false,
      'recording_dir': '通过系统分享保存到相册 / 文件',
      ...local,
    };
  }

  Future<(bool, String)> clearHistoryWithStats() async {
    if (_usingRemote) {
      final (ok, _, _, msg) = await _remote.clearHistory();
      notifyListeners();
      return (ok, msg);
    }
    final (removed, freedMb) = await _store.clearHistory();
    _lanHistory = [];
    notifyListeners();
    return (true, '已清理 $removed 张截图（释放 $freedMb MB）');
  }

  Future<void> clearHistory() async {
    await clearHistoryWithStats();
  }

  Future<List<DiscoveredPrinter>> scanPrinters() {
    return _discovery.scan();
  }

  Future<(bool, String)> testRemoteConnection(String url, String token) {
    return RemoteDesktopClient.testConnection(url, token);
  }

  Future<(bool, String)> testNotification() async {
    final results = <String>[];
    var anyOk = false;
    final frame = latestFrame;

    if (_config.notify.localAlertEnabled) {
      await _notifier.showLocalAlarm(
        title: '✅ $displayPrinterName 本地警报测试',
        body: '手机本地高优先级报警通道正常！检测到炒面、打印完成或断料故障时会附现场图提醒。',
        critical: false,
        imageBytes: frame,
      );
      results.add(frame != null ? '本机通知已触发（已附现场图）' : '本机通知已触发');
      anyOk = true;
    }

    if (_config.notify.enabled && _config.notify.url.trim().isNotEmpty) {
      final (ok, msg) = await _notifier.sendWebhook(
        _config.notify,
        title: '✅ $displayPrinterName 测试通知',
        body: 'BambuGuard 手机端外部推送通道连接正常！',
        force: true,
        imageBytes: frame,
      );
      results.add('外部推送: $msg');
      anyOk = anyOk || ok;
    }

    if (results.isEmpty) {
      return (false, '请先开启「本机警报」或填写外部推送 URL');
    }
    return (anyOk, results.join('；'));
  }

  String _formatDurationMs(int ms) {
    final secs = (ms / 1000).round().clamp(0, 1 << 30);
    final hours = secs ~/ 3600;
    final mins = (secs % 3600) ~/ 60;
    if (hours > 0) return '$hours 小时 $mins 分钟';
    if (mins > 0) return '$mins 分钟';
    return '$secs 秒';
  }

  Future<void> _dispatchEventAlert({
    required String title,
    required String body,
    required bool critical,
    required bool fromRemote,
    Uint8List? imageBytes,
  }) async {
    if (_config.notify.localAlertEnabled) {
      await _notifier.showLocalAlarm(
        title: title,
        body: body,
        critical: critical,
        imageBytes: imageBytes,
      );
    }
    // When connected to home desktop tunnel, desktop handles external webhooks to avoid duplicate pushes.
    if (!fromRemote && _config.notify.enabled) {
      await _notifier.sendWebhook(
        _config.notify,
        title: title,
        body: body,
        imageBytes: imageBytes,
      );
    }
  }

  Future<void> _handlePrinterEvents(
    PrinterStatus st, {
    required bool fromRemote,
  }) async {
    // 1) Bambu Cloud token expiry reminder
    if (st.cloudAuthExpired && !_cloudExpiredNotified) {
      _cloudExpiredNotified = true;
      await _dispatchEventAlert(
        title: '🔑 $displayPrinterName 拓竹账号登录已过期',
        body: '云端 MQTT 鉴权被拒绝，当前无法自动暂停或读取状态，请打开设置页重新验证码登录。',
        critical: true,
        fromRemote: fromRemote,
      );
    } else if (!st.cloudAuthExpired && _cloudExpiredNotified) {
      _cloudExpiredNotified = false;
    }

    if (!st.connected || st.lastUpdateMs == 0) return;

    // 2) Hardware / HMS / filament runout / clog errors
    final currentCodes = st.activeErrors.map((e) => e.code).toSet();
    if (!_errorBaselineReady) {
      _notifiedErrorCodes
        ..clear()
        ..addAll(currentCodes);
      _errorBaselineReady = true;
    } else {
      _notifiedErrorCodes.removeWhere((c) => !currentCodes.contains(c));
      final newErrors = st.activeErrors
          .where((e) => !_notifiedErrorCodes.contains(e.code))
          .toList();
      if (newErrors.isNotEmpty) {
        for (final e in newErrors) {
          _notifiedErrorCodes.add(e.code);
        }
        if (_config.notify.notifyOnPrinterError) {
          final first = newErrors.first;
          final lines = <String>[
            if (st.subtaskName.trim().isNotEmpty) '任务：${st.subtaskName.trim()}',
            ...newErrors.take(3).map((e) => '• ${e.title}（${e.code}）'),
            '状态：${st.stateLabel} · 进度 ${st.mcPercent}%（第 ${st.layerNum} 层）',
            '温度：喷嘴 ${st.nozzleTemper.round()}°C / 热床 ${st.bedTemper.round()}°C',
          ];
          await _dispatchEventAlert(
            title: '⚠️ $displayPrinterName ${first.title}',
            body: lines.join('\n'),
            critical: true,
            fromRemote: fromRemote,
            imageBytes: latestFrame,
          );
        }
      }
    }

    // 3) Print finish / failed transition notifications (skip cold-start state)
    final curr = st.gcodeState.toUpperCase();
    if (curr == 'UNKNOWN' || curr.isEmpty) return;

    if (st.subtaskName.trim().isNotEmpty) {
      _jobName = st.subtaskName.trim();
    }

    if (curr == 'RUNNING' || curr == 'PREPARE') {
      if (!_wasActivelyPrinting) {
        _wasActivelyPrinting = true;
        _jobStartMs = DateTime.now().millisecondsSinceEpoch;
      }
    } else if (curr == 'FINISH') {
      if ((_prevGcodeState == 'RUNNING' ||
              _prevGcodeState == 'PREPARE' ||
              _prevGcodeState == 'PAUSE') &&
          _wasActivelyPrinting) {
        final elapsedMs = _jobStartMs > 0
            ? DateTime.now().millisecondsSinceEpoch - _jobStartMs
            : 0;
        if (_config.notify.notifyOnFinish) {
          final lines = <String>[
            if (_jobName.isNotEmpty) '任务：$_jobName',
            '总层数：${st.layerNum}/${st.totalLayerNum} · 进度 100%',
            if (elapsedMs >= 60000) '本次监测耗时：${_formatDurationMs(elapsedMs)}',
            '热床降温后即可取件。',
          ];
          await _dispatchEventAlert(
            title: '✅ $displayPrinterName 打印完成',
            body: lines.join('\n'),
            critical: false,
            fromRemote: fromRemote,
            imageBytes: latestFrame,
          );
        }
      }
      _wasActivelyPrinting = false;
      _jobStartMs = 0;
    } else if (curr == 'FAILED') {
      if ((_prevGcodeState == 'RUNNING' ||
              _prevGcodeState == 'PREPARE' ||
              _prevGcodeState == 'PAUSE') &&
          _wasActivelyPrinting) {
        if (_config.notify.notifyOnFinish) {
          final lines = <String>[
            if (_jobName.isNotEmpty) '任务：$_jobName',
            '中止进度：${st.mcPercent}%（第 ${st.layerNum}/${st.totalLayerNum} 层）',
            '请查看现场画面确认是否已手动取消或发生异常。',
          ];
          await _dispatchEventAlert(
            title: '❌ $displayPrinterName 打印已中止',
            body: lines.join('\n'),
            critical: true,
            fromRemote: fromRemote,
            imageBytes: latestFrame,
          );
        }
      }
      _wasActivelyPrinting = false;
      _jobStartMs = 0;
    } else if (curr == 'IDLE') {
      _wasActivelyPrinting = false;
      _jobStartMs = 0;
    }

    _prevGcodeState = curr;
  }

  Future<(bool, String)> shareLatestSnapshot() async {
    final frame = latestFrame;
    if (frame == null) return (false, '当前暂无可保存的摄像头画面');
    try {
      final tempDir = await getTemporaryDirectory();
      final ts = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final file = File('${tempDir.path}/bambu_snap_$ts.jpg');
      await file.writeAsBytes(frame, flush: true);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          text: '$displayPrinterName 实时抓拍 (${printerStatus.mcPercent}%)',
        ),
      );
      return (true, '已打开系统分享/保存面板');
    } catch (e) {
      return (false, '保存/分享失败: $e');
    }
  }

  Future<void> _onTick() async {
    // 1. Auto fallback from LAN to Remote when away from home Wi-Fi
    if (_config.remote.mode == 'auto' && _config.remote.isConfigured) {
      final lanOnline = _lanCameraStatus.connected || _lanPrinterStatus.connected;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (lanOnline) {
        _lanDisconnectedSinceMs = 0;
        if (_usingRemote) {
          _usingRemote = false;
          _remote.stop();
          notifyListeners();
        }
      } else {
        if (_lanDisconnectedSinceMs == 0) {
          _lanDisconnectedSinceMs = now;
        } else if (!_usingRemote && (now - _lanDisconnectedSinceMs) >= 6000) {
          _usingRemote = true;
          _remote.start(_config.remote);
          notifyListeners();
        }
      }
    }

    // 2. When using remote desktop tunnel, the home desktop runs scheduled AI checks.
    if (_usingRemote) return;

    await _onLanMonitorTick();
  }

  Future<void> _onLanMonitorTick() async {
    if (_lanIsChecking) return;
    final ai = _config.ai;
    if (!ai.enabled) {
      if (_lanNextCheckMs != 0) {
        _lanNextCheckMs = 0;
        notifyListeners();
      }
      return;
    }

    if (ai.onlyWhenPrinting && !_lanPrinterStatus.isPrinting) {
      if (_lanNextCheckMs != 0) {
        _lanNextCheckMs = 0;
        notifyListeners();
      }
      return;
    }

    final intervalMs = ai.intervalSeconds.clamp(15, 3600) * 1000;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_lanLastCheckMs == 0 || (now - _lanLastCheckMs) >= intervalMs) {
      await inspectNow(trigger: 'auto');
    } else {
      final next = _lanLastCheckMs + intervalMs;
      if (_lanNextCheckMs != next) {
        _lanNextCheckMs = next;
        notifyListeners();
      }
    }
  }

  Future<(bool, String, InspectionRecord?)> inspectNow({
    String trigger = 'manual',
  }) async {
    if (_usingRemote) {
      if (_remoteManualChecking) {
        return (false, '桌面端正在执行 AI 检测，请稍候...', null);
      }
      _remoteManualChecking = true;
      notifyListeners();
      try {
        final (ok, msg) = await _remote.inspectNow();
        return (ok, msg, _remoteHistory.isNotEmpty ? _remoteHistory.first : null);
      } finally {
        _remoteManualChecking = false;
        notifyListeners();
      }
    }

    if (_lanIsChecking) {
      return (false, '正在执行 AI 检测，请稍候...', null);
    }

    final frame = _lanLatestFrame;
    if (frame == null) {
      return (
        false,
        '尚未获取到打印机摄像头画面，请确认手机与打印机在同一 Wi-Fi 且 IP/访问码正确',
        null,
      );
    }

    _lanIsChecking = true;
    notifyListeners();

    try {
      final res = await AiDetector.analyzeFrame(
        frame,
        _config.ai,
        contextNote: _lanPrinterStatus.contextNote,
      );

      final now = DateTime.now();
      final nowMs = now.millisecondsSinceEpoch;
      _lanLastCheckMs = nowMs;
      _lanNextCheckMs = _config.ai.enabled
          ? nowMs + (_config.ai.intervalSeconds.clamp(15, 3600) * 1000)
          : 0;

      final imagePath = await _store.saveSnapshot(frame, trigger: trigger);

      final isSevere =
          res.status == 'spaghetti' && res.confidence >= _config.ai.minConfidence;
      if (isSevere) {
        _lanConsecutiveFailures += 1;
      } else if (res.status == 'ok') {
        _lanConsecutiveFailures = 0;
        _lanAlertActive = false;
      }

      var triggeredAlert = false;
      final actions = <String>[];

      if (isSevere &&
          _lanConsecutiveFailures >= _config.ai.consecutiveFailuresToTrigger) {
        _lanAlertActive = true;
        triggeredAlert = true;

        if (_config.ai.autoPauseOnFailure) {
          final (okPause, pauseMsg) = _mqtt.sendPrintCommand('pause');
          actions.add('自动暂停(${okPause ? '成功' : pauseMsg})');
        }

        final title = '🚨 ${_config.printer.name} 疑似炒面！';
        final bodyBuffer = StringBuffer()
          ..writeln('AI 判定：${res.reason}')
          ..writeln(
            '置信度：${(res.confidence * 100).round()}%（连续 $_lanConsecutiveFailures 次异常）',
          )
          ..write(
            '当前进度：${_lanPrinterStatus.mcPercent}%（第 ${_lanPrinterStatus.layerNum} 层）',
          );
        if (actions.isNotEmpty) {
          bodyBuffer.write('\n已执行：${actions.join(' / ')}');
        }
        final body = bodyBuffer.toString();

        if (_config.notify.localAlertEnabled) {
          await _notifier.showLocalAlarm(
            title: title,
            body: body,
            critical: true,
            imagePath: imagePath,
            imageBytes: frame,
          );
          actions.add('本机警报');
        }
        if (_config.notify.enabled) {
          final (okWebhook, wMsg) = await _notifier.sendWebhook(
            _config.notify,
            title: title,
            body: body,
            imageBytes: frame,
          );
          actions.add('推送(${okWebhook ? '已发' : wMsg})');
        }
      } else if (res.status == 'warning' && _config.notify.notifyOnWarning) {
        final title = '⚠️ ${_config.printer.name} 打印预警';
        final body =
            'AI 提示：${res.reason}（置信度 ${(res.confidence * 100).round()}%）';
        if (_config.notify.localAlertEnabled) {
          await _notifier.showLocalAlarm(
            title: title,
            body: body,
            critical: false,
            imagePath: imagePath,
            imageBytes: frame,
          );
          actions.add('本机预警');
        }
        if (_config.notify.enabled) {
          await _notifier.sendWebhook(
            _config.notify,
            title: title,
            body: body,
            imageBytes: frame,
          );
          actions.add('外部预警');
        }
      }

      final record = InspectionRecord(
        id: '$nowMs',
        timestampMs: nowMs,
        timeStr: DateFormat('HH:mm:ss').format(now),
        trigger: trigger,
        status: res.status,
        confidence: res.confidence,
        issueType: res.issueType,
        reason: res.reason,
        model: res.model,
        provider: res.provider,
        latencyMs: res.latencyMs,
        imagePath: imagePath,
        consecutiveFailures: _lanConsecutiveFailures,
        triggeredAlert: triggeredAlert,
        actionTaken: actions.join('；'),
        layerNum: _lanPrinterStatus.layerNum,
        mcPercent: _lanPrinterStatus.mcPercent,
      );

      _lanHistory =
          [record, ..._lanHistory].take(LocalStore.maxHistoryItems).toList();
      await _store.saveHistory(_lanHistory);

      return (true, res.reason, record);
    } finally {
      _lanIsChecking = false;
      notifyListeners();
    }
  }

  void _recordTempSample(PrinterStatus st) {
    if (!st.connected || st.lastUpdateMs <= 0) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final curState = st.gcodeState.toUpperCase();
    final curTask = st.subtaskName.trim();
    final wasActive = _tempPrevState == 'RUNNING' ||
        _tempPrevState == 'PREPARE' ||
        _tempPrevState == 'PAUSE';
    final isActive = curState == 'RUNNING' || curState == 'PREPARE';

    var resetTemp = false;
    if (isActive &&
        (!wasActive ||
            (curTask.isNotEmpty &&
                _tempTaskName.isNotEmpty &&
                curTask != _tempTaskName))) {
      _tempHistory.clear();
      _tempTaskName = curTask;
      _lastTempSampleMs = 0;
      resetTemp = true;
    } else if (curTask.isNotEmpty && _tempTaskName.isEmpty && isActive) {
      _tempTaskName = curTask;
    }
    if (curState.isNotEmpty) {
      _tempPrevState = curState;
    }

    if ((nowMs - _lastTempSampleMs) >= 10000 || _tempHistory.isEmpty) {
      _lastTempSampleMs = nowMs;
      if (_tempHistory.length >= 4000) {
        _tempHistory.removeAt(0);
      }
      _tempHistory.add(
        TempSample(
          tsMs: nowMs,
          nozzle: st.nozzleTemper,
          nozzleTarget: st.nozzleTargetTemper,
          bed: st.bedTemper,
          bedTarget: st.bedTargetTemper,
        ),
      );
      if (resetTemp || (nowMs - _lastTempSaveMs) >= 30000) {
        _lastTempSaveMs = nowMs;
        unawaited(_store.saveTempHistory(_tempTaskName, List.of(_tempHistory)));
      }
    }
  }

  @override
  void dispose() {
    _monitorTicker?.cancel();
    _frameSub?.cancel();
    _camStatusSub?.cancel();
    _mqttStatusSub?.cancel();
    _remoteStateSub?.cancel();
    _remoteFrameSub?.cancel();
    _remoteHistorySub?.cancel();
    _camera.dispose();
    _mqtt.dispose();
    _remote.dispose();
    _backgroundGuard.setWakeLock(false);
    super.dispose();
  }
}

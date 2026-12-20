import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../models/app_config.dart';
import '../models/printer_status.dart';
import '../services/ai_detector.dart';
import '../services/app_controller.dart';
import '../services/bambu_cloud_service.dart';
import 'qr_scanner_page.dart';
import 'theme.dart';
import 'top_toast.dart';

/// Complete mobile configuration screen covering 100% of desktop config options:
/// 1. Printer LAN settings (+ one-tap LAN SSDP discovery & setup guide)
/// 2. Vision LLM provider / API key / thresholds / auto-pause / custom prompt
/// 3. Local mobile alarm + external Webhook channels + one-tap test
/// 4. Mobile background guard + desktop JSON config import/export
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  // Printer fields
  late String _connectionMode; // '' | 'lan' | 'cloud'
  late String _printerModel;
  late TextEditingController _printerNameCtrl;
  late TextEditingController _printerIpCtrl;
  late TextEditingController _printerSnCtrl;
  late TextEditingController _printerCodeCtrl;
  late TextEditingController _cameraPortCtrl;
  late TextEditingController _mqttPortCtrl;

  // Bambu Cloud fields
  late String _cloudRegion;
  late TextEditingController _cloudAccountCtrl;
  late TextEditingController _cloudCodeCtrl;
  late String _cloudUid;
  late String _cloudToken;
  List<BambuCloudDevice> _cloudDevices = [];
  bool _sendingCloudCode = false;
  bool _verifyingCloud = false;
  bool _refreshingCloudDevices = false;
  int _cloudCountdown = 0;
  Timer? _cloudCountdownTimer;

  // AI fields
  late bool _aiEnabled;
  late String _aiProvider;
  late Map<String, ProviderProfile> _providerProfiles;
  late TextEditingController _aiModelCtrl;
  late TextEditingController _aiKeyCtrl;
  late TextEditingController _aiBaseUrlCtrl;
  late TextEditingController _aiIntervalCtrl;
  late int _aiConsecutive;
  late double _aiMinConfidence;
  late bool _aiOnlyWhenPrinting;
  late bool _aiAutoPause;
  late TextEditingController _aiPromptCtrl;

  // Notify fields
  late bool _localAlertEnabled;
  late bool _notifyEnabled;
  late String _notifyChannel;
  late TextEditingController _notifyUrlCtrl;
  late bool _notifyOnWarning;

  // Mobile guard fields
  late bool _keepScreenAwake;
  late bool _androidGuard;

  // Remote tunnel fields
  late String _remoteMode;
  late TextEditingController _remoteUrlCtrl;
  late TextEditingController _remoteTokenCtrl;
  bool _hideRemoteToken = true;
  bool _testingRemote = false;

  bool _hideAccessCode = true;
  bool _hideApiKey = true;
  bool _scanning = false;
  bool _saving = false;
  bool _testingNotify = false;
  bool _fetchingModels = false;
  final Map<String, List<String>> _fetchedModelsByProvider = {};

  @override
  void initState() {
    super.initState();
    _loadFromConfig(widget.controller.config);
  }

  void _loadFromConfig(AppConfig cfg) {
    _connectionMode = cfg.printer.connectionMode;
    _printerModel = cfg.printer.model;
    _printerNameCtrl = TextEditingController(text: cfg.printer.name);
    _printerIpCtrl = TextEditingController(text: cfg.printer.ip);
    _printerSnCtrl = TextEditingController(text: cfg.printer.serialNumber);
    _printerCodeCtrl = TextEditingController(text: cfg.printer.accessCode);
    _cameraPortCtrl =
        TextEditingController(text: cfg.printer.cameraPort.toString());
    _mqttPortCtrl =
        TextEditingController(text: cfg.printer.mqttPort.toString());

    _cloudRegion = cfg.printer.cloudRegion;
    _cloudAccountCtrl = TextEditingController(text: cfg.printer.cloudAccount);
    _cloudCodeCtrl = TextEditingController();
    _cloudUid = cfg.printer.cloudUid;
    _cloudToken = cfg.printer.cloudToken;

    if (_connectionMode == 'cloud' &&
        _cloudToken.isNotEmpty &&
        _cloudUid.isNotEmpty) {
      Future.microtask(_refreshCloudDevices);
    }

    _aiEnabled = cfg.ai.enabled;
    _aiProvider = cfg.ai.provider;
    _providerProfiles = Map<String, ProviderProfile>.from(cfg.ai.providerProfiles);
    _providerProfiles[_aiProvider] = ProviderProfile(
      apiKey: cfg.ai.apiKey,
      baseUrl: cfg.ai.baseUrl,
      model: cfg.ai.model,
    );
    _aiModelCtrl = TextEditingController(text: cfg.ai.model);
    _aiKeyCtrl = TextEditingController(text: cfg.ai.apiKey);
    _aiBaseUrlCtrl = TextEditingController(text: cfg.ai.baseUrl);
    _aiIntervalCtrl =
        TextEditingController(text: cfg.ai.intervalSeconds.toString());
    _aiConsecutive = cfg.ai.consecutiveFailuresToTrigger;
    _aiMinConfidence = cfg.ai.minConfidence;
    _aiOnlyWhenPrinting = cfg.ai.onlyWhenPrinting;
    _aiAutoPause = cfg.ai.autoPauseOnFailure;
    _aiPromptCtrl = TextEditingController(text: cfg.ai.systemPrompt);

    _localAlertEnabled = cfg.notify.localAlertEnabled;
    _notifyEnabled = cfg.notify.enabled;
    _notifyChannel = cfg.notify.channel;
    _notifyUrlCtrl = TextEditingController(text: cfg.notify.url);
    _notifyOnWarning = cfg.notify.notifyOnWarning;

    _keepScreenAwake = cfg.mobile.keepScreenAwakeOnMonitor;
    _androidGuard = cfg.mobile.androidForegroundGuard;

    _remoteMode = cfg.remote.mode;
    _remoteUrlCtrl = TextEditingController(text: cfg.remote.url);
    _remoteTokenCtrl = TextEditingController(text: cfg.remote.accessToken);
  }

  void _applyConfigToControllers(AppConfig cfg) {
    setState(() {
      _connectionMode = cfg.printer.connectionMode;
      _printerModel = cfg.printer.model;
      _printerNameCtrl.text = cfg.printer.name;
      _printerIpCtrl.text = cfg.printer.ip;
      _printerSnCtrl.text = cfg.printer.serialNumber;
      _printerCodeCtrl.text = cfg.printer.accessCode;
      _cameraPortCtrl.text = cfg.printer.cameraPort.toString();
      _mqttPortCtrl.text = cfg.printer.mqttPort.toString();
      _cloudRegion = cfg.printer.cloudRegion;
      _cloudAccountCtrl.text = cfg.printer.cloudAccount;
      _cloudUid = cfg.printer.cloudUid;
      _cloudToken = cfg.printer.cloudToken;

      _aiEnabled = cfg.ai.enabled;
      _aiProvider = cfg.ai.provider;
      _providerProfiles =
          Map<String, ProviderProfile>.from(cfg.ai.providerProfiles);
      _providerProfiles[_aiProvider] = ProviderProfile(
        apiKey: cfg.ai.apiKey,
        baseUrl: cfg.ai.baseUrl,
        model: cfg.ai.model,
      );
      _aiModelCtrl.text = cfg.ai.model;
      _aiKeyCtrl.text = cfg.ai.apiKey;
      _aiBaseUrlCtrl.text = cfg.ai.baseUrl;
      _aiIntervalCtrl.text = cfg.ai.intervalSeconds.toString();
      _aiConsecutive = cfg.ai.consecutiveFailuresToTrigger;
      _aiMinConfidence = cfg.ai.minConfidence;
      _aiOnlyWhenPrinting = cfg.ai.onlyWhenPrinting;
      _aiAutoPause = cfg.ai.autoPauseOnFailure;
      _aiPromptCtrl.text = cfg.ai.systemPrompt;

      _localAlertEnabled = cfg.notify.localAlertEnabled;
      _notifyEnabled = cfg.notify.enabled;
      _notifyChannel = cfg.notify.channel;
      _notifyUrlCtrl.text = cfg.notify.url;
      _notifyOnWarning = cfg.notify.notifyOnWarning;

      _keepScreenAwake = cfg.mobile.keepScreenAwakeOnMonitor;
      _androidGuard = cfg.mobile.androidForegroundGuard;

      _remoteMode = cfg.remote.mode;
      _remoteUrlCtrl.text = cfg.remote.url;
      _remoteTokenCtrl.text = cfg.remote.accessToken;
    });
  }

  @override
  void dispose() {
    _printerNameCtrl.dispose();
    _printerIpCtrl.dispose();
    _printerSnCtrl.dispose();
    _printerCodeCtrl.dispose();
    _cameraPortCtrl.dispose();
    _mqttPortCtrl.dispose();
    _cloudAccountCtrl.dispose();
    _cloudCodeCtrl.dispose();
    _cloudCountdownTimer?.cancel();
    _aiModelCtrl.dispose();
    _aiKeyCtrl.dispose();
    _aiBaseUrlCtrl.dispose();
    _aiIntervalCtrl.dispose();
    _aiPromptCtrl.dispose();
    _notifyUrlCtrl.dispose();
    _remoteUrlCtrl.dispose();
    _remoteTokenCtrl.dispose();
    super.dispose();
  }

  void _stashCurrentProviderFields() {
    _providerProfiles[_aiProvider] = ProviderProfile(
      apiKey: _aiKeyCtrl.text.trim(),
      baseUrl: _aiBaseUrlCtrl.text.trim(),
      model: _aiModelCtrl.text.trim(),
    );
  }

  void _onProviderChanged(String nextProvider) {
    if (nextProvider == _aiProvider) return;
    // 1. Save current provider's entered API Key / Model / Base URL before switching
    _stashCurrentProviderFields();

    // 2. Restore the target provider's saved profile (or preset defaults if first time)
    final saved = _providerProfiles[nextProvider];
    final nextPreset =
        kProviderPresets[nextProvider] ?? kProviderPresets['custom']!;

    setState(() {
      _aiProvider = nextProvider;
      _aiKeyCtrl.text = saved?.apiKey ?? '';
      _aiModelCtrl.text = (saved != null && saved.model.isNotEmpty)
          ? saved.model
          : nextPreset.defaultModel;
      if (saved != null && saved.baseUrl.isNotEmpty) {
        _aiBaseUrlCtrl.text = saved.baseUrl;
      } else if (nextProvider == 'ollama') {
        _aiBaseUrlCtrl.text = nextPreset.baseUrl;
      } else {
        _aiBaseUrlCtrl.clear();
      }
    });
  }

  AppConfig _collectConfig() {
    _stashCurrentProviderFields();
    final interval = (int.tryParse(_aiIntervalCtrl.text.trim()) ?? 120)
        .clamp(15, 3600);
    final camPort = int.tryParse(_cameraPortCtrl.text.trim()) ?? 6000;
    final mqttPort = int.tryParse(_mqttPortCtrl.text.trim()) ?? 8883;

    return AppConfig(
      printer: PrinterConfig(
        connectionMode: _connectionMode.isEmpty ? 'lan' : _connectionMode,
        name: _printerNameCtrl.text.trim().isEmpty
            ? 'Bambu Lab A1'
            : _printerNameCtrl.text.trim(),
        model: _printerModel,
        ip: _printerIpCtrl.text.trim(),
        serialNumber: _printerSnCtrl.text.trim(),
        accessCode: _printerCodeCtrl.text.trim(),
        cameraPort: camPort,
        mqttPort: mqttPort,
        cloudRegion: _cloudRegion,
        cloudAccount: _cloudAccountCtrl.text.trim(),
        cloudUid: _cloudUid,
        cloudToken: _cloudToken,
      ),
      ai: AIConfig(
        enabled: _aiEnabled,
        provider: _aiProvider,
        apiKey: _aiKeyCtrl.text.trim(),
        baseUrl: _aiBaseUrlCtrl.text.trim(),
        model: _aiModelCtrl.text.trim(),
        intervalSeconds: interval,
        onlyWhenPrinting: _aiOnlyWhenPrinting,
        consecutiveFailuresToTrigger: _aiConsecutive,
        minConfidence: _aiMinConfidence,
        autoPauseOnFailure: _aiAutoPause,
        systemPrompt: _aiPromptCtrl.text.trim().isEmpty
            ? kDefaultSystemPrompt
            : _aiPromptCtrl.text.trim(),
        providerProfiles: Map<String, ProviderProfile>.from(_providerProfiles),
      ),
      notify: NotifyConfig(
        localAlertEnabled: _localAlertEnabled,
        enabled: _notifyEnabled,
        channel: _notifyChannel,
        url: _notifyUrlCtrl.text.trim(),
        notifyOnWarning: _notifyOnWarning,
      ),
      mobile: MobileGuardConfig(
        keepScreenAwakeOnMonitor: _keepScreenAwake,
        androidForegroundGuard: _androidGuard,
      ),
      remote: RemoteAccessConfig(
        mode: _remoteMode,
        url: _remoteUrlCtrl.text.trim(),
        accessToken: _remoteTokenCtrl.text.trim(),
      ),
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    showTopToast(context, msg);
  }

  List<String> _availableModelsFor(String provider) {
    final preset = kProviderPresets[provider] ?? kProviderPresets['custom']!;
    final cached = _fetchedModelsByProvider[provider] ?? const <String>[];
    final current = _aiModelCtrl.text.trim();
    final seen = <String>{};
    final out = <String>[];
    for (final m in [current, ...cached, ...preset.suggestedModels]) {
      final s = m.trim();
      if (s.isNotEmpty && seen.add(s)) out.add(s);
    }
    return out;
  }

  Future<void> _fetchModelsFromProvider() async {
    setState(() => _fetchingModels = true);
    try {
      final (ok, models, msg) = await AiDetector.fetchModels(
        provider: _aiProvider,
        apiKey: _aiKeyCtrl.text.trim(),
        baseUrl: _aiBaseUrlCtrl.text.trim(),
      );
      if (!mounted) return;
      if (models.isNotEmpty) {
        setState(() {
          _fetchedModelsByProvider[_aiProvider] = models;
        });
      }
      _toast(msg);
      if (ok && models.isNotEmpty) {
        await _openModelPicker();
      }
    } finally {
      if (mounted) setState(() => _fetchingModels = false);
    }
  }

  Future<void> _openModelPicker() async {
    final allModels = _availableModelsFor(_aiProvider);
    if (allModels.isEmpty) {
      _toast('暂无可选模型，请先点「拉取列表」或直接手动输入');
      return;
    }
    var query = '';
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final filtered = query.isEmpty
              ? allModels
              : allModels
                  .where((m) => m.toLowerCase().contains(query.toLowerCase()))
                  .toList();
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.62,
            maxChildSize: 0.88,
            builder: (_, scrollCtrl) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '选择模型 (${allModels.length} 个可用)',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        decoration: const InputDecoration(
                          hintText: '搜索模型名（如 flash / vl / 4o）...',
                          prefixIcon: Icon(Icons.search, size: 18),
                          isDense: true,
                        ),
                        onChanged: (v) => setModalState(() => query = v.trim()),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: scrollCtrl,
                    itemCount: filtered.length,
                    itemBuilder: (_, idx) {
                      final m = filtered[idx];
                      final selected = m == _aiModelCtrl.text.trim();
                      return ListTile(
                        dense: true,
                        title: Text(
                          m,
                          style: TextStyle(
                            color: selected ? AppColors.accent : AppColors.text,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w400,
                          ),
                        ),
                        trailing: selected
                            ? const Icon(
                                Icons.check,
                                color: AppColors.accent,
                                size: 18,
                              )
                            : null,
                        onTap: () => Navigator.pop(ctx, m),
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (picked != null && picked.isNotEmpty) {
      setState(() {
        _aiModelCtrl.text = picked;
        _stashCurrentProviderFields();
      });
    }
  }

  bool get _isCloudLoggedIn =>
      _cloudToken.trim().isNotEmpty && _cloudUid.trim().isNotEmpty;

  Future<void> _sendCloudCode() async {
    final acc = _cloudAccountCtrl.text.trim();
    if (acc.isEmpty) {
      _toast('请输入绑定的手机号或邮箱');
      return;
    }
    setState(() => _sendingCloudCode = true);
    try {
      final (ok, msg) = await BambuCloudService.sendLoginCode(
        region: _cloudRegion,
        account: acc,
      );
      if (!mounted) return;
      _toast(msg);
      if (ok) {
        _cloudCountdownTimer?.cancel();
        setState(() => _cloudCountdown = 60);
        _cloudCountdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
          if (!mounted) {
            t.cancel();
            return;
          }
          if (_cloudCountdown <= 1) {
            t.cancel();
            setState(() => _cloudCountdown = 0);
          } else {
            setState(() => _cloudCountdown -= 1);
          }
        });
      }
    } finally {
      if (mounted) setState(() => _sendingCloudCode = false);
    }
  }

  Future<void> _verifyCloudLogin() async {
    final acc = _cloudAccountCtrl.text.trim();
    final code = _cloudCodeCtrl.text.trim();
    if (acc.isEmpty || code.isEmpty) {
      _toast('请填写账号和验证码');
      return;
    }
    setState(() => _verifyingCloud = true);
    try {
      final (ok, res, msg) = await BambuCloudService.verifyLoginCode(
        region: _cloudRegion,
        account: acc,
        code: code,
      );
      if (!mounted) return;
      _toast(msg);
      if (ok && res != null) {
        setState(() {
          _connectionMode = 'cloud';
          _cloudToken = res.accessToken;
          _cloudUid = res.uid;
          _cloudDevices = res.devices;
          _cloudCodeCtrl.clear();
          if (res.devices.isNotEmpty) {
            final first = res.devices.first;
            _printerSnCtrl.text = first.serialNumber;
            _printerNameCtrl.text = first.name;
            _printerModel = first.modelKey;
            if (first.accessCode.isNotEmpty) {
              _printerCodeCtrl.text = first.accessCode;
            }
          }
        });
        await widget.controller.updateConfig(_collectConfig());
      }
    } finally {
      if (mounted) setState(() => _verifyingCloud = false);
    }
  }

  Future<void> _refreshCloudDevices() async {
    if (!_isCloudLoggedIn) return;
    setState(() => _refreshingCloudDevices = true);
    try {
      final (ok, uid, list, msg) = await BambuCloudService.fetchDevices(
        region: _cloudRegion,
        token: _cloudToken,
      );
      if (!mounted) return;
      if (ok) {
        setState(() {
          if (uid.isNotEmpty) _cloudUid = uid;
          _cloudDevices = list;
        });
      }
      _toast(msg);
    } finally {
      if (mounted) setState(() => _refreshingCloudDevices = false);
    }
  }

  Future<void> _logoutCloud() async {
    setState(() {
      _cloudToken = '';
      _cloudUid = '';
      _cloudDevices = [];
    });
    await widget.controller.updateConfig(_collectConfig());
    _toast('已退出拓竹账号');
  }

  void _onCloudDevicePicked(String sn) {
    final idx = _cloudDevices.indexWhere((d) => d.serialNumber == sn);
    if (idx < 0) return;
    final d = _cloudDevices[idx];
    setState(() {
      _printerSnCtrl.text = d.serialNumber;
      _printerNameCtrl.text = d.name;
      _printerModel = d.modelKey;
      if (d.accessCode.isNotEmpty) {
        _printerCodeCtrl.text = d.accessCode;
      }
    });
    _toast('已选 ${d.name}（自动带出 SN${d.accessCode.isNotEmpty ? '与 8 位访问码' : ''}）');
  }

  Future<void> _scanRemotePairQr() async {
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(builder: (_) => const QrScannerPage()),
    );
    if (raw == null || raw.isEmpty) return;
    _applyPairString(raw);
  }

  Future<void> _pasteRemotePairPayload() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _toast('剪贴板为空，请先在桌面端复制配对口令');
      return;
    }
    _applyPairString(text);
  }

  Future<void> _applyPairString(String raw) async {
    final parsed = RemoteAccessConfig.parsePairPayload(raw);
    if (parsed == null) {
      _toast('无法识别该配对内容，请扫描或粘贴桌面端生成的配对二维码/口令');
      return;
    }
    final (url, token) = parsed;
    setState(() {
      _remoteUrlCtrl.text = url;
      _remoteTokenCtrl.text = token;
      if (_remoteMode == 'lan') _remoteMode = 'auto';
    });
    await widget.controller.updateConfig(_collectConfig());
    _toast('配对信息已填入并保存！离家时将自动切换远程隧道');
  }

  Future<void> _testRemoteLink() async {
    setState(() => _testingRemote = true);
    try {
      final (_, msg) = await widget.controller.testRemoteConnection(
        _remoteUrlCtrl.text.trim(),
        _remoteTokenCtrl.text.trim(),
      );
      _toast(msg);
    } finally {
      if (mounted) setState(() => _testingRemote = false);
    }
  }

  Future<void> _saveAll() async {
    setState(() => _saving = true);
    try {
      final next = _collectConfig();
      await widget.controller.updateConfig(next);
      _toast('配置已保存并应用');
    } catch (e) {
      _toast('保存失败: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _scanLanPrinters() async {
    setState(() => _scanning = true);
    try {
      final list = await widget.controller.scanPrinters();
      if (!mounted) return;
      if (list.isEmpty) {
        _toast('未扫描到局域网拓竹打印机，请确认手机与打印机在同一 Wi-Fi，或手动输入 IP');
        return;
      }
      final picked = await showModalBottomSheet<DiscoveredPrinter>(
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
                Text(
                  '发现 ${list.length} 台拓竹打印机（点击填入）',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                ...list.map(
                  (p) => ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                    leading: const Icon(
                      Icons.precision_manufacturing,
                      color: AppColors.accent,
                    ),
                    title: Text(p.devName),
                    subtitle: Text(
                      'IP: ${p.ip}  ·  SN: ${p.serialNumber.isEmpty ? "未广播" : p.serialNumber}',
                      style: const TextStyle(fontSize: 12),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.pop(ctx, p),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      if (picked != null) {
        setState(() {
          _printerIpCtrl.text = picked.ip;
          if (picked.serialNumber.isNotEmpty) {
            _printerSnCtrl.text = picked.serialNumber;
          }
          _printerModel = picked.modelKey;
          if (picked.devName.isNotEmpty) {
            _printerNameCtrl.text = picked.devName;
          }
        });
        _toast('已填入 ${picked.devName} (${picked.ip})，请补填 8 位访问码后保存');
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  void _openSetupGuide() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.72,
        maxChildSize: 0.9,
        builder: (_, scrollCtrl) => ListView(
          controller: scrollCtrl,
          padding: const EdgeInsets.all(20),
          children: const [
            Text(
              '📖 拓竹打印机局域网接入指南',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            SizedBox(height: 14),
            _GuideStepCard(
              title: '① 获取局域网 IP 地址',
              lines: [
                '• A1 / A1 mini / X1 / H2D（触摸屏）：打印机屏幕 → 设置 → 网络 → 查看 IP 地址（如 192.168.31.56）。',
                '• P1P / P1S（旋钮屏）：设置 → 无线网络 → 查看 IP 地址。',
                '• 也可直接点击本页「自动扫描」，与打印机同 Wi-Fi 时一键填入。',
              ],
            ),
            _GuideStepCard(
              title: '② 获取局域网访问码（8 位 Access Code）',
              lines: [
                '• A1 / A1 mini：设置 → 仅局域网模式页面（不用打开开关，页面下方即可直接看到 8 位访问码）。',
                '• P1 / X1 / H2D：设置 → 网络 / 仅局域网模式 → 查看 8 位访问码。',
              ],
            ),
            _GuideStepCard(
              title: '③ 获取设备序列号（SN）',
              lines: [
                '• 打印机屏幕：设置 → 设备 → 设备信息（15 位字母数字，如 03900D...）。',
                '• 用于局域网 MQTT 读取打印进度、温度、层数与下发暂停指令。',
              ],
            ),
            _GuideStepCard(
              title: '④ 机型差异与自动暂停说明',
              lines: [
                '• A1 / A1 mini / P1P / P1S：直连 6000 端口实时画面，零依赖开箱即用。',
                '• 是否必须开「仅局域网模式」？不需要！正常账号模式下即可实时看画面和 AI 报警；只有在新版固件需要第三方直接发「自动暂停」指令时，才需开启「仅局域网 + 开发者模式」。',
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exportJsonConfig() async {
    final jsonText = _collectConfig().toPrettyJson(includeSecrets: true);
    await Clipboard.setData(ClipboardData(text: jsonText));
    _toast('配置 JSON 已复制到剪贴板（兼容桌面版 config.json）');
  }

  Future<void> _importJsonConfig() async {
    final textCtrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('导入 JSON 配置'),
        content: TextField(
          controller: textCtrl,
          maxLines: 8,
          decoration: const InputDecoration(
            hintText: '粘贴桌面版 data/config.json 或手机端导出的 JSON 内容...',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, textCtrl.text.trim()),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    textCtrl.dispose();
    if (raw == null || raw.isEmpty) return;

    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) {
        throw const FormatException('JSON 顶层必须是对象');
      }
      final imported = AppConfig.fromJson(map);
      _applyConfigToControllers(imported);
      await widget.controller.updateConfig(imported);
      _toast('配置已成功导入并生效');
    } catch (e) {
      _toast('导入失败，请检查 JSON 格式: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final preset =
        kProviderPresets[_aiProvider] ?? kProviderPresets['custom']!;

    return Scaffold(
      appBar: AppBar(
        title: const Text('配置中心'),
        actions: [
          TextButton.icon(
            onPressed: _openSetupGuide,
            icon: const Icon(Icons.help_outline, size: 18),
            label: const Text('接入指南'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 96),
        children: [
          // 1. Printer Connection Config (Mode picker -> dedicated mode form + subtle switch link)
          _SectionCard(
            title: '1. 打印机接入配置',
            trailing: _connectionMode.isEmpty
                ? null
                : FilledButton.tonalIcon(
                    onPressed: _scanning ? null : _scanLanPrinters,
                    icon: _scanning
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.radar, size: 16),
                    label: Text(_scanning ? '扫描中...' : '自动扫描'),
                  ),
            child: _connectionMode.isEmpty
                ? _buildPrinterModePicker()
                : (_connectionMode == 'cloud'
                    ? _buildCloudPrinterForm()
                    : _buildLanPrinterForm()),
          ),
          const SizedBox(height: 14),

          // 2. Vision LLM config
          _SectionCard(
            title: '2. 视觉大模型配置',
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('启用自动定时巡检'),
                  subtitle: const Text(
                    '按设定间隔自动抓图并调用大模型识别炒面',
                    style: TextStyle(fontSize: 12, color: AppColors.muted),
                  ),
                  value: _aiEnabled,
                  onChanged: (v) => setState(() => _aiEnabled = v),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: _aiProvider,
                  decoration: const InputDecoration(labelText: '模型厂商'),
                  items: kProviderPresets.values
                      .map(
                        (p) => DropdownMenuItem(
                          value: p.key,
                          child: Text(p.label),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) _onProviderChanged(v);
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _aiModelCtrl,
                        decoration: InputDecoration(
                          labelText: '模型名称（可点右侧下拉或手填）',
                          hintText: preset.defaultModel,
                          suffixIcon: IconButton(
                            tooltip: '从下拉列表选择模型',
                            icon: const Icon(Icons.arrow_drop_down_circle_outlined),
                            onPressed: _openModelPicker,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      height: 48,
                      child: FilledButton.tonalIcon(
                        onPressed:
                            _fetchingModels ? null : _fetchModelsFromProvider,
                        icon: _fetchingModels
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.cloud_download_outlined, size: 16),
                        label: Text(_fetchingModels ? '拉取中' : '拉取'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _aiIntervalCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '巡检间隔（秒，15 ~ 3600）',
                    hintText: '120',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _aiKeyCtrl,
                  obscureText: _hideApiKey,
                  decoration: InputDecoration(
                    labelText: _aiProvider == 'ollama'
                        ? 'API Key（Ollama 可留空）'
                        : 'API Key（加密保存在本机）',
                    hintText: 'sk-... / AIza...',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _hideApiKey
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: () =>
                          setState(() => _hideApiKey = !_hideApiKey),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _aiBaseUrlCtrl,
                  decoration: InputDecoration(
                    labelText: 'API Base URL（留空使用厂商默认）',
                    hintText: preset.baseUrl.isEmpty
                        ? 'https://your-endpoint/v1'
                        : preset.baseUrl,
                  ),
                ),
                const SizedBox(height: 14),
                // Consecutive failures stepper
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('连续异常触发次数', style: TextStyle(fontSize: 14)),
                        Text(
                          '避免单帧误报，默认连续 2 次触发报警',
                          style:
                              TextStyle(fontSize: 11, color: AppColors.muted),
                        ),
                      ],
                    ),
                    SegmentedButton<int>(
                      segments: const [
                        ButtonSegment(value: 1, label: Text('1')),
                        ButtonSegment(value: 2, label: Text('2')),
                        ButtonSegment(value: 3, label: Text('3')),
                        ButtonSegment(value: 4, label: Text('4')),
                        ButtonSegment(value: 5, label: Text('5')),
                      ],
                      selected: {_aiConsecutive},
                      onSelectionChanged: (s) =>
                          setState(() => _aiConsecutive = s.first),
                      showSelectedIcon: false,
                      style: ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // Confidence slider
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('最低置信度阈值', style: TextStyle(fontSize: 14)),
                    Text(
                      '${(_aiMinConfidence * 100).round()}%',
                      style: const TextStyle(
                        color: AppColors.accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: _aiMinConfidence,
                  min: 0.1,
                  max: 1.0,
                  divisions: 18,
                  onChanged: (v) => setState(
                    () => _aiMinConfidence = double.parse(v.toStringAsFixed(2)),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('仅在打印中调用 AI'),
                  subtitle: const Text(
                    '空闲状态自动休眠，0 Token 费用',
                    style: TextStyle(fontSize: 12, color: AppColors.muted),
                  ),
                  value: _aiOnlyWhenPrinting,
                  onChanged: (v) => setState(() => _aiOnlyWhenPrinting = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('确认炒面后自动暂停打印'),
                  subtitle: const Text(
                    '通过局域网 MQTT 下发暂停（新版固件需开局域网+开发者模式）',
                    style: TextStyle(fontSize: 12, color: AppColors.muted),
                  ),
                  value: _aiAutoPause,
                  onChanged: (v) => setState(() => _aiAutoPause = v),
                ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text(
                    '自定义检测提示词 (System Prompt)',
                    style: TextStyle(fontSize: 13, color: AppColors.muted),
                  ),
                  children: [
                    TextField(
                      controller: _aiPromptCtrl,
                      maxLines: 7,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () {
                          setState(() => _aiPromptCtrl.text = kDefaultSystemPrompt);
                          _toast('已恢复默认提示词');
                        },
                        icon: const Icon(Icons.restore, size: 16),
                        label: const Text('恢复默认提示词'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 3. Notifications & Alarms
          _SectionCard(
            title: '3. 报警与外部推送',
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('手机本机强提醒报警（推荐）'),
                  subtitle: const Text(
                    '无需配置第三方服务，直接触发手机高优通知与震动警报',
                    style: TextStyle(fontSize: 12, color: AppColors.muted),
                  ),
                  value: _localAlertEnabled,
                  onChanged: (v) => setState(() => _localAlertEnabled = v),
                ),
                const Divider(),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('同时开启外部群机器人 / Bark 推送'),
                  subtitle: const Text(
                    '支持 Bark / 飞书 / 钉钉 / 企业微信 / 自定义 Webhook',
                    style: TextStyle(fontSize: 12, color: AppColors.muted),
                  ),
                  value: _notifyEnabled,
                  onChanged: (v) => setState(() => _notifyEnabled = v),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: _notifyChannel,
                  decoration: const InputDecoration(labelText: '外部推送渠道'),
                  items: kNotifyChannels.entries
                      .map(
                        (e) => DropdownMenuItem(
                          value: e.key,
                          child: Text(e.value),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _notifyChannel = v);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _notifyUrlCtrl,
                  decoration: const InputDecoration(
                    labelText: '推送地址 (URL)',
                    hintText: 'https://api.day.app/你的Key 或 Webhook URL',
                  ),
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('预警 (warning) 也推送'),
                  subtitle: const Text(
                    '关闭则仅在确认炒面 (spaghetti) 时推送',
                    style: TextStyle(fontSize: 12, color: AppColors.muted),
                  ),
                  value: _notifyOnWarning,
                  onChanged: (v) => setState(() => _notifyOnWarning = v),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _testingNotify
                        ? null
                        : () async {
                            setState(() => _testingNotify = true);
                            await widget.controller.updateConfig(_collectConfig());
                            final (_, msg) =
                                await widget.controller.testNotification();
                            if (mounted) {
                              setState(() => _testingNotify = false);
                              _toast(msg);
                            }
                          },
                    icon: const Icon(Icons.notifications_active_outlined, size: 17),
                    label: Text(_testingNotify ? '发送中...' : '发送测试通知'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 4. Remote Access (Away from home via Desktop Tunnel)
          _SectionCard(
            title: '4. 离家远程访问（连回家里桌面端）',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '连接模式',
                  style: TextStyle(fontSize: 13, color: AppColors.muted),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'auto', label: Text('智能自动')),
                      ButtonSegment(value: 'lan', label: Text('仅局域网')),
                      ButtonSegment(value: 'remote', label: Text('强制远程')),
                    ],
                    selected: {_remoteMode},
                    onSelectionChanged: (s) =>
                        setState(() => _remoteMode = s.first),
                    showSelectedIcon: false,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  '智能自动：在家同 Wi-Fi 直连打印机；出门连不上局域网时自动切到桌面端 HTTPS 隧道（不占手机 VPN）。',
                  style: TextStyle(fontSize: 11.5, color: AppColors.muted),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonalIcon(
                        onPressed: _scanRemotePairQr,
                        icon: const Icon(Icons.qr_code_scanner, size: 17),
                        label: const Text('扫桌面二维码'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _pasteRemotePairPayload,
                        icon: const Icon(Icons.content_paste, size: 16),
                        label: const Text('粘贴配对口令'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _remoteUrlCtrl,
                  decoration: const InputDecoration(
                    labelText: '桌面端远程 HTTPS 地址',
                    hintText: 'https://xxx.trycloudflare.com 或自定义域名',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _remoteTokenCtrl,
                  obscureText: _hideRemoteToken,
                  decoration: InputDecoration(
                    labelText: '安全访问密钥 (X-BambuGuard-Token)',
                    hintText: '扫码或粘贴自动填入',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _hideRemoteToken
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: () =>
                          setState(() => _hideRemoteToken = !_hideRemoteToken),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _testingRemote ? null : _testRemoteLink,
                    icon: _testingRemote
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cloud_done_outlined, size: 17),
                    label: Text(_testingRemote ? '测试中...' : '测试远程连接'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 5. Mobile guard & Config migration
          _SectionCard(
            title: '5. 手机守护与配置同步',
            child: Column(
              children: [
                if (Platform.isAndroid)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Android 后台前台服务守护'),
                    subtitle: const Text(
                      '在状态栏常驻打印进度，锁屏或切后台时防止系统断网与中断巡检',
                      style: TextStyle(fontSize: 12, color: AppColors.muted),
                    ),
                    value: _androidGuard,
                    onChanged: (v) => setState(() => _androidGuard = v),
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('监控页保持屏幕常亮'),
                  subtitle: const Text(
                    'iOS 锁屏后系统会挂起网络连接，建议开启常亮或使用首页「极暗守望模式」',
                    style: TextStyle(fontSize: 12, color: AppColors.muted),
                  ),
                  value: _keepScreenAwake,
                  onChanged: (v) => setState(() => _keepScreenAwake = v),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _importJsonConfig,
                        icon: const Icon(Icons.download_outlined, size: 16),
                        label: const Text('导入配置 JSON'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _exportJsonConfig,
                        icon: const Icon(Icons.copy_outlined, size: 16),
                        label: const Text('导出配置 JSON'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      bottomSheet: Container(
        color: AppColors.surface,
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
        child: SafeArea(
          top: false,
          child: SizedBox(
            width: double.infinity,
            height: 46,
            child: FilledButton.icon(
              onPressed: _saving ? null : _saveAll,
              icon: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.black,
                      ),
                    )
                  : const Icon(Icons.save_outlined),
              label: Text(
                _saving ? '保存中...' : '保存全部配置',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPrinterModePicker() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '请先选择一种打印机接入方式（选完后只展示对应配置，后续可随时切换）：',
          style: TextStyle(fontSize: 12, color: AppColors.muted),
        ),
        const SizedBox(height: 10),
        _modeChoiceCard(
          title: '方式一：开发者模式（局域网直连）',
          badge: '官方开放',
          badgeColor: AppColors.blue,
          desc: '零账号风险、完全本地离线运行。填写局域网 IP、SN 与 8 位访问码（新版固件自动暂停需开启开发者模式）。',
          onTap: () => setState(() => _connectionMode = 'lan'),
        ),
        const SizedBox(height: 10),
        _modeChoiceCard(
          title: '方式二：登录拓竹账号（免开发者模式）',
          badge: '保留官方 App',
          badgeColor: AppColors.accent,
          desc: '无需开开发者模式即可自动暂停打印，官方 Bambu Handy 照常使用。支持手机/邮箱验证码登录并自动拉取设备与访问码。',
          onTap: () => setState(() => _connectionMode = 'cloud'),
        ),
      ],
    );
  }

  Widget _modeChoiceCard({
    required String title,
    required String badge,
    required Color badgeColor,
    required String desc,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: AppColors.surface2,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badge,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: badgeColor,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              desc,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.muted,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSubtleModeSwitchFooter(String currentLabel) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        padding: const EdgeInsets.only(top: 8),
        decoration: const BoxDecoration(
          border: Border(
            top: BorderSide(color: AppColors.border, width: 0.7),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '当前：$currentLabel',
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
            ),
            GestureDetector(
              onTap: () => setState(() => _connectionMode = ''),
              child: const Text(
                '切换接入方式',
                style: TextStyle(
                  fontSize: 11.5,
                  color: Color(0xFF64748B),
                  decoration: TextDecoration.underline,
                  decorationColor: Color(0xFF64748B),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLanPrinterForm() {
    return Column(
      children: [
        DropdownButtonFormField<String>(
          initialValue: _printerModel,
          decoration: const InputDecoration(labelText: '打印机机型'),
          items: kPrinterModels.values
              .map(
                (m) => DropdownMenuItem(
                  value: m.key,
                  child: Text(m.label),
                ),
              )
              .toList(),
          onChanged: (v) {
            if (v != null) setState(() => _printerModel = v);
          },
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _printerNameCtrl,
          decoration: const InputDecoration(
            labelText: '自定义名称',
            hintText: 'Bambu Lab A1',
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _printerIpCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: '局域网 IP',
            hintText: '192.168.31.56',
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _printerCodeCtrl,
          obscureText: _hideAccessCode,
          decoration: InputDecoration(
            labelText: '局域网访问码 (8 位 Access Code)',
            hintText: '在打印机「仅局域网模式」页查看',
            suffixIcon: IconButton(
              icon: Icon(
                _hideAccessCode
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
              ),
              onPressed: () =>
                  setState(() => _hideAccessCode = !_hideAccessCode),
            ),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _printerSnCtrl,
          decoration: const InputDecoration(
            labelText: '设备序列号 (SN)',
            hintText: '03900D...（用于 MQTT 状态与暂停）',
          ),
        ),
        const SizedBox(height: 6),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text(
            '高级端口设置（通常无需修改）',
            style: TextStyle(fontSize: 13, color: AppColors.muted),
          ),
          children: [
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _cameraPortCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '摄像头端口',
                      hintText: '6000',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _mqttPortCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'MQTT 端口',
                      hintText: '8883',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ),
        _buildSubtleModeSwitchFooter('开发者模式（局域网）'),
      ],
    );
  }

  Widget _buildCloudPrinterForm() {
    final currentSn = _printerSnCtrl.text.trim();
    final hasMatchedDevice =
        _cloudDevices.any((d) => d.serialNumber == currentSn);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!_isCloudLoggedIn) ...[
          DropdownButtonFormField<String>(
            initialValue: _cloudRegion,
            decoration: const InputDecoration(labelText: '拓竹账号区域'),
            items: const [
              DropdownMenuItem(value: 'cn', child: Text('中国大陆区 (bambulab.cn)')),
              DropdownMenuItem(value: 'global', child: Text('国际区 (bambulab.com)')),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _cloudRegion = v);
            },
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _cloudAccountCtrl,
                  decoration: const InputDecoration(
                    labelText: '手机号或邮箱（微信用户填绑定手机号）',
                    hintText: '138xxxxxxxx / email',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 48,
                child: FilledButton.tonal(
                  onPressed: (_sendingCloudCode || _cloudCountdown > 0)
                      ? null
                      : _sendCloudCode,
                  child: Text(
                    _sendingCloudCode
                        ? '发送中'
                        : (_cloudCountdown > 0
                            ? '${_cloudCountdown}s'
                            : '获取验证码'),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _cloudCodeCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '短信 / 邮箱验证码',
                    hintText: '输入 6 位验证码',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 48,
                child: FilledButton(
                  onPressed: _verifyingCloud ? null : _verifyCloudLogin,
                  child: Text(_verifyingCloud ? '登录中' : '验证登录'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'Token 仅加密保存在你本机 Keychain/Keystore，直连拓竹云 MQTT 实现免开发者模式自动暂停。',
            style: TextStyle(fontSize: 11.5, color: AppColors.muted),
          ),
        ] else ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.accent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: AppColors.accent.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              children: [
                const Icon(Icons.verified_user,
                    size: 16, color: AppColors.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '已登录：${_cloudAccountCtrl.text.trim().isNotEmpty ? _cloudAccountCtrl.text.trim() : '拓竹账号'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFBBF7D0),
                    ),
                  ),
                ),
                TextButton(
                  onPressed:
                      _refreshingCloudDevices ? null : _refreshCloudDevices,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(_refreshingCloudDevices ? '刷新中' : '刷新设备'),
                ),
                TextButton(
                  onPressed: _logoutCloud,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.danger,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('退出'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_cloudDevices.isNotEmpty) ...[
            DropdownButtonFormField<String>(
              initialValue: hasMatchedDevice
                  ? currentSn
                  : _cloudDevices.first.serialNumber,
              decoration: const InputDecoration(
                labelText: '选择绑定打印机（自动带出 SN 与访问码）',
              ),
              items: _cloudDevices
                  .map(
                    (d) => DropdownMenuItem(
                      value: d.serialNumber,
                      child: Text(
                        '${d.name} (${d.productName.isEmpty ? d.modelKey : d.productName})',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (v) {
                if (v != null) _onCloudDevicePicked(v);
              },
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _printerIpCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: '局域网 IP（用于 6000 端口实时画面，可点右上角自动扫描）',
              hintText: '192.168.31.56',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _printerNameCtrl,
            decoration: const InputDecoration(
              labelText: '自定义名称',
              hintText: 'Bambu Lab A1',
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '已绑定 SN: ${currentSn.isEmpty ? "未选择" : currentSn} · 状态与暂停走拓竹云（免开发者模式），画面走局域网 6000 端口。',
            style: const TextStyle(fontSize: 11.5, color: AppColors.muted),
          ),
        ],
        _buildSubtleModeSwitchFooter('拓竹账号模式（免开发者模式）'),
      ],
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.child,
    this.trailing,
  });

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                ?trailing,
              ],
            ),
            const Divider(height: 22),
            child,
          ],
        ),
      ),
    );
  }
}

class _GuideStepCard extends StatelessWidget {
  const _GuideStepCard({required this.title, required this.lines});

  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: AppColors.accent,
              fontWeight: FontWeight.w700,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(height: 6),
          ...lines.map(
            (l) => Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                l,
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 12.5,
                  height: 1.45,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

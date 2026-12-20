import 'dart:convert';

const String kDefaultSystemPrompt = '''你是一名专业的 3D 打印质量监控专家。请仔细观察这张拓竹 3D 打印机热床的实时摄像头画面，判断当前打印是否出现严重异常。

重点检查以下故障：
1. 炒面（spaghetti）：大量散乱、悬空、缠绕的丝状耗材团，模型已经脱离正常形状。
2. 脱板/移位（detached）：打印件整体或大面积脱离热床、歪斜倒塌。
3. 严重拉丝/喷头裹料（blob）：喷头处聚集成大块熔融塑料坨或极严重的失控拉丝。
4. 严重翘边（warping）：底部边角明显翘起脱离热床。

注意区分正常情况：
- 正常的网格/螺旋体内部填充、少量细微拉丝、打印头移动拖影、光线偏暗、热床网格线、第一层薄铺料，均属于正常（ok），不要误报！
- 如果画面完全黑屏或严重遮挡看不清，请返回 warning 并说明原因，不要误判为 spaghetti。

请严格只输出一个 JSON 对象，不要包含任何 Markdown 代码块或额外文字，格式如下：
{
  "status": "ok" | "warning" | "spaghetti",
  "confidence": 0.0 到 1.0 之间的小数,
  "issue_type": "none" | "spaghetti" | "detached" | "blob" | "warping" | "unclear",
  "reason": "用一句简短清晰的中文描述你看到的画面状态（不超过40字）"
}''';

class ProviderPreset {
  const ProviderPreset({
    required this.key,
    required this.label,
    required this.baseUrl,
    required this.defaultModel,
    this.suggestedModels = const [],
  });

  final String key;
  final String label;
  final String baseUrl;
  final String defaultModel;
  final List<String> suggestedModels;
}

const Map<String, ProviderPreset> kProviderPresets = {
  'gemini': ProviderPreset(
    key: 'gemini',
    label: 'Google Gemini',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
    defaultModel: 'gemini-2.5-flash',
    suggestedModels: [
      'gemini-2.5-flash',
      'gemini-2.5-pro',
      'gemini-2.5-flash-lite',
      'gemini-2.0-flash',
    ],
  ),
  'openai': ProviderPreset(
    key: 'openai',
    label: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
    suggestedModels: [
      'gpt-4o-mini',
      'gpt-4o',
      'gpt-4.1-mini',
      'gpt-4.1',
    ],
  ),
  'qwen': ProviderPreset(
    key: 'qwen',
    label: '通义千问 (DashScope)',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    defaultModel: 'qwen-vl-plus',
    suggestedModels: [
      'qwen-vl-plus',
      'qwen-vl-max',
      'qwen2.5-vl-72b-instruct',
      'qwen2.5-vl-7b-instruct',
    ],
  ),
  'doubao': ProviderPreset(
    key: 'doubao',
    label: '豆包视觉 (火山方舟)',
    baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
    defaultModel: 'doubao-1-5-vision-pro-32k-250115',
    suggestedModels: [
      'doubao-1-5-vision-pro-32k-250115',
      'doubao-1-5-vision-lite-250315',
      'doubao-seed-1-6-vision-250815',
    ],
  ),
  'openrouter': ProviderPreset(
    key: 'openrouter',
    label: 'OpenRouter',
    baseUrl: 'https://openrouter.ai/api/v1',
    defaultModel: 'google/gemini-2.5-flash',
    suggestedModels: [
      'google/gemini-2.5-flash',
      'openai/gpt-4o-mini',
      'qwen/qwen2.5-vl-72b-instruct',
      'anthropic/claude-3.5-sonnet',
    ],
  ),
  'ollama': ProviderPreset(
    key: 'ollama',
    label: '局域网 Ollama (离线免费)',
    baseUrl: 'http://192.168.1.10:11434/v1',
    defaultModel: 'qwen2.5vl:3b',
    suggestedModels: [
      'qwen2.5vl:3b',
      'qwen2.5vl:7b',
      'llama3.2-vision:11b',
      'gemma3:4b',
    ],
  ),
  'custom': ProviderPreset(
    key: 'custom',
    label: '自定义 OpenAI 兼容接口',
    baseUrl: '',
    defaultModel: '',
  ),
};

class PrinterModelMeta {
  const PrinterModelMeta({
    required this.key,
    required this.label,
    required this.cameraProtocol,
  });

  final String key;
  final String label;
  final String cameraProtocol; // 'jpeg_6000' | 'rtsps_322'

  bool get supportsDirectJpeg => cameraProtocol == 'jpeg_6000';
}

const Map<String, PrinterModelMeta> kPrinterModels = {
  'a1': PrinterModelMeta(
    key: 'a1',
    label: 'Bambu Lab A1',
    cameraProtocol: 'jpeg_6000',
  ),
  'a1_mini': PrinterModelMeta(
    key: 'a1_mini',
    label: 'Bambu Lab A1 mini',
    cameraProtocol: 'jpeg_6000',
  ),
  'p1p': PrinterModelMeta(
    key: 'p1p',
    label: 'Bambu Lab P1P',
    cameraProtocol: 'jpeg_6000',
  ),
  'p1s': PrinterModelMeta(
    key: 'p1s',
    label: 'Bambu Lab P1S',
    cameraProtocol: 'jpeg_6000',
  ),
  'x1c': PrinterModelMeta(
    key: 'x1c',
    label: 'Bambu Lab X1 / X1C',
    cameraProtocol: 'rtsps_322',
  ),
  'x1e': PrinterModelMeta(
    key: 'x1e',
    label: 'Bambu Lab X1E',
    cameraProtocol: 'rtsps_322',
  ),
  'h2d': PrinterModelMeta(
    key: 'h2d',
    label: 'Bambu Lab H2D',
    cameraProtocol: 'rtsps_322',
  ),
};

const Map<String, String> kNotifyChannels = {
  'bark': 'Bark (iOS 强提醒)',
  'feishu': '飞书群机器人 Webhook',
  'dingtalk': '钉钉群机器人 Webhook',
  'wecom': '企业微信机器人 Webhook',
  'webhook': '通用自定义 Webhook',
};

class PrinterConfig {
  const PrinterConfig({
    this.connectionMode = '', // '' (unselected) | 'lan' | 'cloud'
    this.name = 'Bambu Lab A1',
    this.model = 'a1',
    this.ip = '',
    this.serialNumber = '',
    this.accessCode = '',
    this.cameraPort = 6000,
    this.mqttPort = 8883,
    this.cloudRegion = 'cn', // 'cn' | 'global'
    this.cloudAccount = '',
    this.cloudUid = '',
    this.cloudToken = '',
  });

  final String connectionMode;
  final String name;
  final String model;
  final String ip;
  final String serialNumber;
  final String accessCode;
  final int cameraPort;
  final int mqttPort;
  final String cloudRegion;
  final String cloudAccount;
  final String cloudUid;
  final String cloudToken;

  bool get isCloudMode => connectionMode == 'cloud';

  bool get isCloudLoggedIn =>
      cloudToken.trim().isNotEmpty && cloudUid.trim().isNotEmpty;

  PrinterModelMeta get modelMeta =>
      kPrinterModels[model] ?? kPrinterModels['a1']!;

  bool get isCameraConfigured =>
      ip.trim().isNotEmpty && accessCode.trim().isNotEmpty;

  bool get isMqttConfigured {
    if (isCloudMode) {
      return serialNumber.trim().isNotEmpty &&
          cloudUid.trim().isNotEmpty &&
          cloudToken.trim().isNotEmpty;
    }
    return ip.trim().isNotEmpty &&
        serialNumber.trim().isNotEmpty &&
        accessCode.trim().isNotEmpty;
  }

  PrinterConfig copyWith({
    String? connectionMode,
    String? name,
    String? model,
    String? ip,
    String? serialNumber,
    String? accessCode,
    int? cameraPort,
    int? mqttPort,
    String? cloudRegion,
    String? cloudAccount,
    String? cloudUid,
    String? cloudToken,
  }) {
    return PrinterConfig(
      connectionMode: connectionMode ?? this.connectionMode,
      name: name ?? this.name,
      model: model ?? this.model,
      ip: ip ?? this.ip,
      serialNumber: serialNumber ?? this.serialNumber,
      accessCode: accessCode ?? this.accessCode,
      cameraPort: cameraPort ?? this.cameraPort,
      mqttPort: mqttPort ?? this.mqttPort,
      cloudRegion: cloudRegion ?? this.cloudRegion,
      cloudAccount: cloudAccount ?? this.cloudAccount,
      cloudUid: cloudUid ?? this.cloudUid,
      cloudToken: cloudToken ?? this.cloudToken,
    );
  }

  Map<String, dynamic> toJson({bool includeSecrets = true}) => {
        'connection_mode': connectionMode,
        'name': name,
        'model': model,
        'ip': ip,
        'serial_number': serialNumber,
        if (includeSecrets) 'access_code': accessCode,
        'camera_port': cameraPort,
        'mqtt_port': mqttPort,
        'cloud_region': cloudRegion,
        'cloud_account': cloudAccount,
        'cloud_uid': cloudUid,
        if (includeSecrets) 'cloud_token': cloudToken,
      };

  factory PrinterConfig.fromJson(Map<String, dynamic> json) {
    final modelKey = (json['model'] as String?) ?? 'a1';
    final ip = (json['ip'] as String?) ?? '';
    final accessCode = (json['access_code'] as String?) ?? '';
    final rawMode = (json['connection_mode'] as String?) ?? '';
    String resolvedMode;
    if (rawMode == 'lan' || rawMode == 'cloud') {
      resolvedMode = rawMode;
    } else if (ip.trim().isNotEmpty || accessCode.trim().isNotEmpty) {
      // Backward compatibility for existing LAN configs
      resolvedMode = 'lan';
    } else {
      resolvedMode = '';
    }
    final region = (json['cloud_region'] as String?) ?? 'cn';
    return PrinterConfig(
      connectionMode: resolvedMode,
      name: (json['name'] as String?) ?? 'Bambu Lab A1',
      model: kPrinterModels.containsKey(modelKey) ? modelKey : 'a1',
      ip: ip,
      serialNumber: (json['serial_number'] as String?) ?? '',
      accessCode: accessCode,
      cameraPort: _parseInt(json['camera_port'], 6000),
      mqttPort: _parseInt(json['mqtt_port'], 8883),
      cloudRegion: region == 'global' ? 'global' : 'cn',
      cloudAccount: (json['cloud_account'] as String?) ?? '',
      cloudUid: (json['cloud_uid'] as String?) ?? '',
      cloudToken: (json['cloud_token'] as String?) ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PrinterConfig &&
        other.connectionMode == connectionMode &&
        other.name == name &&
        other.model == model &&
        other.ip == ip &&
        other.serialNumber == serialNumber &&
        other.accessCode == accessCode &&
        other.cameraPort == cameraPort &&
        other.mqttPort == mqttPort &&
        other.cloudRegion == cloudRegion &&
        other.cloudAccount == cloudAccount &&
        other.cloudUid == cloudUid &&
        other.cloudToken == cloudToken;
  }

  @override
  int get hashCode => Object.hash(
        connectionMode,
        name,
        model,
        ip,
        serialNumber,
        accessCode,
        cameraPort,
        mqttPort,
        cloudRegion,
        cloudAccount,
        cloudUid,
        cloudToken,
      );
}

class ProviderProfile {
  const ProviderProfile({
    this.apiKey = '',
    this.baseUrl = '',
    this.model = '',
  });

  final String apiKey;
  final String baseUrl;
  final String model;

  ProviderProfile copyWith({
    String? apiKey,
    String? baseUrl,
    String? model,
  }) {
    return ProviderProfile(
      apiKey: apiKey ?? this.apiKey,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
    );
  }

  Map<String, dynamic> toJson({bool includeSecrets = true}) => {
        if (includeSecrets) 'api_key': apiKey,
        'base_url': baseUrl,
        'model': model,
      };

  factory ProviderProfile.fromJson(Map<String, dynamic> json) {
    return ProviderProfile(
      apiKey: (json['api_key'] as String?) ?? '',
      baseUrl: (json['base_url'] as String?) ?? '',
      model: (json['model'] as String?) ?? '',
    );
  }
}

class AIConfig {
  const AIConfig({
    this.enabled = true,
    this.provider = 'gemini',
    this.apiKey = '',
    this.baseUrl = '',
    this.model = 'gemini-2.5-flash',
    this.intervalSeconds = 120,
    this.onlyWhenPrinting = true,
    this.consecutiveFailuresToTrigger = 2,
    this.minConfidence = 0.75,
    this.autoPauseOnFailure = false,
    this.systemPrompt = kDefaultSystemPrompt,
    this.providerProfiles = const {},
  });

  final bool enabled;
  final String provider;
  final String apiKey;
  final String baseUrl;
  final String model;
  final int intervalSeconds;
  final bool onlyWhenPrinting;
  final int consecutiveFailuresToTrigger;
  final double minConfidence;
  final bool autoPauseOnFailure;
  final String systemPrompt;
  final Map<String, ProviderProfile> providerProfiles;

  ProviderPreset get preset =>
      kProviderPresets[provider] ?? kProviderPresets['custom']!;

  String get effectiveModel =>
      model.trim().isNotEmpty ? model.trim() : preset.defaultModel;

  String get effectiveBaseUrl =>
      (baseUrl.trim().isNotEmpty ? baseUrl.trim() : preset.baseUrl)
          .replaceAll(RegExp(r'/+$'), '');

  AIConfig copyWith({
    bool? enabled,
    String? provider,
    String? apiKey,
    String? baseUrl,
    String? model,
    int? intervalSeconds,
    bool? onlyWhenPrinting,
    int? consecutiveFailuresToTrigger,
    double? minConfidence,
    bool? autoPauseOnFailure,
    String? systemPrompt,
    Map<String, ProviderProfile>? providerProfiles,
  }) {
    return AIConfig(
      enabled: enabled ?? this.enabled,
      provider: provider ?? this.provider,
      apiKey: apiKey ?? this.apiKey,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      intervalSeconds: intervalSeconds ?? this.intervalSeconds,
      onlyWhenPrinting: onlyWhenPrinting ?? this.onlyWhenPrinting,
      consecutiveFailuresToTrigger:
          consecutiveFailuresToTrigger ?? this.consecutiveFailuresToTrigger,
      minConfidence: minConfidence ?? this.minConfidence,
      autoPauseOnFailure: autoPauseOnFailure ?? this.autoPauseOnFailure,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      providerProfiles: providerProfiles ?? this.providerProfiles,
    );
  }

  Map<String, dynamic> toJson({bool includeSecrets = true}) {
    final mergedProfiles = Map<String, ProviderProfile>.from(providerProfiles);
    mergedProfiles[provider] = ProviderProfile(
      apiKey: apiKey,
      baseUrl: baseUrl,
      model: model,
    );
    return {
      'enabled': enabled,
      'provider': provider,
      if (includeSecrets) 'api_key': apiKey,
      'base_url': baseUrl,
      'model': model,
      'interval_seconds': intervalSeconds,
      'only_when_printing': onlyWhenPrinting,
      'consecutive_failures_to_trigger': consecutiveFailuresToTrigger,
      'min_confidence': minConfidence,
      'auto_pause_on_failure': autoPauseOnFailure,
      'system_prompt': systemPrompt,
      'provider_profiles': mergedProfiles.map(
        (k, v) => MapEntry(k, v.toJson(includeSecrets: includeSecrets)),
      ),
    };
  }

  factory AIConfig.fromJson(Map<String, dynamic> json) {
    final providerKey = (json['provider'] as String?) ?? 'gemini';
    final safeProvider =
        kProviderPresets.containsKey(providerKey) ? providerKey : 'custom';
    final apiKey = (json['api_key'] as String?) ?? '';
    final baseUrl = (json['base_url'] as String?) ?? '';
    final model = (json['model'] as String?) ??
        kProviderPresets[safeProvider]!.defaultModel;

    final profiles = <String, ProviderProfile>{};
    final rawProfiles = json['provider_profiles'];
    if (rawProfiles is Map) {
      for (final entry in rawProfiles.entries) {
        if (entry.key is String && entry.value is Map<String, dynamic>) {
          profiles[entry.key as String] =
              ProviderProfile.fromJson(entry.value as Map<String, dynamic>);
        }
      }
    }
    // Ensure active provider's top-level values stay synced into its profile.
    final existingActive = profiles[safeProvider];
    profiles[safeProvider] = ProviderProfile(
      apiKey: apiKey.isNotEmpty ? apiKey : (existingActive?.apiKey ?? ''),
      baseUrl: baseUrl.isNotEmpty ? baseUrl : (existingActive?.baseUrl ?? ''),
      model: model.isNotEmpty ? model : (existingActive?.model ?? ''),
    );

    return AIConfig(
      enabled: (json['enabled'] as bool?) ?? true,
      provider: safeProvider,
      apiKey: profiles[safeProvider]!.apiKey,
      baseUrl: profiles[safeProvider]!.baseUrl,
      model: profiles[safeProvider]!.model,
      intervalSeconds: _parseInt(json['interval_seconds'], 120).clamp(15, 3600),
      onlyWhenPrinting: (json['only_when_printing'] as bool?) ?? true,
      consecutiveFailuresToTrigger:
          _parseInt(json['consecutive_failures_to_trigger'], 2).clamp(1, 5),
      minConfidence: _parseDouble(json['min_confidence'], 0.75).clamp(0.1, 1.0),
      autoPauseOnFailure: (json['auto_pause_on_failure'] as bool?) ?? false,
      systemPrompt: (json['system_prompt'] as String?)?.isNotEmpty == true
          ? json['system_prompt'] as String
          : kDefaultSystemPrompt,
      providerProfiles: profiles,
    );
  }
}

class NotifyConfig {
  const NotifyConfig({
    this.localAlertEnabled = true,
    this.enabled = false,
    this.channel = 'bark',
    this.url = '',
    this.notifyOnWarning = false,
    this.notifyOnFinish = true,
    this.notifyOnPrinterError = true,
  });

  /// Mobile-native local notification + vibration alarm (enabled by default).
  final bool localAlertEnabled;

  /// External webhook notification (Bark / Feishu / DingTalk / WeCom / Custom).
  final bool enabled;
  final String channel;
  final String url;
  final bool notifyOnWarning;
  final bool notifyOnFinish;
  final bool notifyOnPrinterError;

  NotifyConfig copyWith({
    bool? localAlertEnabled,
    bool? enabled,
    String? channel,
    String? url,
    bool? notifyOnWarning,
    bool? notifyOnFinish,
    bool? notifyOnPrinterError,
  }) {
    return NotifyConfig(
      localAlertEnabled: localAlertEnabled ?? this.localAlertEnabled,
      enabled: enabled ?? this.enabled,
      channel: channel ?? this.channel,
      url: url ?? this.url,
      notifyOnWarning: notifyOnWarning ?? this.notifyOnWarning,
      notifyOnFinish: notifyOnFinish ?? this.notifyOnFinish,
      notifyOnPrinterError: notifyOnPrinterError ?? this.notifyOnPrinterError,
    );
  }

  Map<String, dynamic> toJson() => {
        'local_alert_enabled': localAlertEnabled,
        'enabled': enabled,
        'channel': channel,
        'url': url,
        'notify_on_warning': notifyOnWarning,
        'notify_on_finish': notifyOnFinish,
        'notify_on_printer_error': notifyOnPrinterError,
      };

  factory NotifyConfig.fromJson(Map<String, dynamic> json) {
    final ch = (json['channel'] as String?) ?? 'bark';
    return NotifyConfig(
      localAlertEnabled: (json['local_alert_enabled'] as bool?) ?? true,
      enabled: (json['enabled'] as bool?) ?? false,
      channel: kNotifyChannels.containsKey(ch) ? ch : 'webhook',
      url: (json['url'] as String?) ?? '',
      notifyOnWarning: (json['notify_on_warning'] as bool?) ?? false,
      notifyOnFinish: (json['notify_on_finish'] as bool?) ?? true,
      notifyOnPrinterError: (json['notify_on_printer_error'] as bool?) ?? true,
    );
  }
}

class MobileGuardConfig {
  const MobileGuardConfig({
    this.keepScreenAwakeOnMonitor = false,
    this.androidForegroundGuard = true,
  });

  final bool keepScreenAwakeOnMonitor;
  final bool androidForegroundGuard;

  MobileGuardConfig copyWith({
    bool? keepScreenAwakeOnMonitor,
    bool? androidForegroundGuard,
  }) {
    return MobileGuardConfig(
      keepScreenAwakeOnMonitor:
          keepScreenAwakeOnMonitor ?? this.keepScreenAwakeOnMonitor,
      androidForegroundGuard:
          androidForegroundGuard ?? this.androidForegroundGuard,
    );
  }

  Map<String, dynamic> toJson() => {
        'keep_screen_awake_on_monitor': keepScreenAwakeOnMonitor,
        'android_foreground_guard': androidForegroundGuard,
      };

  factory MobileGuardConfig.fromJson(Map<String, dynamic> json) {
    return MobileGuardConfig(
      keepScreenAwakeOnMonitor:
          (json['keep_screen_awake_on_monitor'] as bool?) ?? false,
      androidForegroundGuard:
          (json['android_foreground_guard'] as bool?) ?? true,
    );
  }
}

class RemoteAccessConfig {
  const RemoteAccessConfig({
    this.mode = 'auto', // 'auto' | 'lan' | 'remote'
    this.url = '',
    this.accessToken = '',
  });

  final String mode;
  final String url;
  final String accessToken;

  bool get isConfigured =>
      url.trim().isNotEmpty && accessToken.trim().isNotEmpty;

  String get normalizedUrl => url.trim().replaceAll(RegExp(r'/+$'), '');

  /// Parses `bambuguard://pair?url=...&token=...` or JSON `{"url":..., "token":...}`.
  static (String, String)? parsePairPayload(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('bambuguard://')) {
      final uri = Uri.tryParse(text);
      if (uri != null) {
        final u = (uri.queryParameters['url'] ?? '').trim();
        final t = (uri.queryParameters['token'] ?? '').trim();
        if (u.isNotEmpty && t.isNotEmpty) return (u, t);
      }
    }
    if (text.startsWith('{')) {
      try {
        final map = jsonDecode(text);
        if (map is Map) {
          final u = (map['url'] ?? map['active_url'] ?? '').toString().trim();
          final t =
              (map['token'] ?? map['access_token'] ?? '').toString().trim();
          if (u.isNotEmpty && t.isNotEmpty) return (u, t);
        }
      } catch (_) {}
    }
    return null;
  }

  RemoteAccessConfig copyWith({
    String? mode,
    String? url,
    String? accessToken,
  }) {
    return RemoteAccessConfig(
      mode: mode ?? this.mode,
      url: url ?? this.url,
      accessToken: accessToken ?? this.accessToken,
    );
  }

  Map<String, dynamic> toJson({bool includeSecrets = true}) => {
        'mode': mode,
        'url': url,
        if (includeSecrets) 'access_token': accessToken,
      };

  factory RemoteAccessConfig.fromJson(Map<String, dynamic> json) {
    final m = (json['mode'] as String?) ?? 'auto';
    final safeMode = (m == 'lan' || m == 'remote' || m == 'auto') ? m : 'auto';
    return RemoteAccessConfig(
      mode: safeMode,
      url: (json['url'] as String?) ?? '',
      accessToken: (json['access_token'] as String?) ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    return other is RemoteAccessConfig &&
        other.mode == mode &&
        other.url == url &&
        other.accessToken == accessToken;
  }

  @override
  int get hashCode => Object.hash(mode, url, accessToken);
}

class AppConfig {
  const AppConfig({
    this.printer = const PrinterConfig(),
    this.ai = const AIConfig(),
    this.notify = const NotifyConfig(),
    this.mobile = const MobileGuardConfig(),
    this.remote = const RemoteAccessConfig(),
  });

  final PrinterConfig printer;
  final AIConfig ai;
  final NotifyConfig notify;
  final MobileGuardConfig mobile;
  final RemoteAccessConfig remote;

  AppConfig copyWith({
    PrinterConfig? printer,
    AIConfig? ai,
    NotifyConfig? notify,
    MobileGuardConfig? mobile,
    RemoteAccessConfig? remote,
  }) {
    return AppConfig(
      printer: printer ?? this.printer,
      ai: ai ?? this.ai,
      notify: notify ?? this.notify,
      mobile: mobile ?? this.mobile,
      remote: remote ?? this.remote,
    );
  }

  Map<String, dynamic> toJson({bool includeSecrets = true}) => {
        'printer': printer.toJson(includeSecrets: includeSecrets),
        'ai': ai.toJson(includeSecrets: includeSecrets),
        'notify': notify.toJson(),
        'mobile': mobile.toJson(),
        'remote': remote.toJson(includeSecrets: includeSecrets),
      };

  String toPrettyJson({bool includeSecrets = true}) =>
      const JsonEncoder.withIndent('  ')
          .convert(toJson(includeSecrets: includeSecrets));

  factory AppConfig.fromJson(Map<String, dynamic> json) {
    return AppConfig(
      printer: json['printer'] is Map<String, dynamic>
          ? PrinterConfig.fromJson(json['printer'] as Map<String, dynamic>)
          : const PrinterConfig(),
      ai: json['ai'] is Map<String, dynamic>
          ? AIConfig.fromJson(json['ai'] as Map<String, dynamic>)
          : const AIConfig(),
      notify: json['notify'] is Map<String, dynamic>
          ? NotifyConfig.fromJson(json['notify'] as Map<String, dynamic>)
          : const NotifyConfig(),
      mobile: json['mobile'] is Map<String, dynamic>
          ? MobileGuardConfig.fromJson(json['mobile'] as Map<String, dynamic>)
          : const MobileGuardConfig(),
      remote: json['remote'] is Map<String, dynamic>
          ? RemoteAccessConfig.fromJson(json['remote'] as Map<String, dynamic>)
          : const RemoteAccessConfig(),
    );
  }
}

int _parseInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

double _parseDouble(dynamic v, double fallback) {
  if (v is double) return v;
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v) ?? fallback;
  return fallback;
}

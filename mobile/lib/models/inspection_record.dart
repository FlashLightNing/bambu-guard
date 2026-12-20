class InspectionResult {
  const InspectionResult({
    required this.status,
    required this.confidence,
    required this.issueType,
    required this.reason,
    required this.model,
    required this.provider,
    required this.latencyMs,
    this.rawText = '',
  });

  /// 'ok' | 'warning' | 'spaghetti' | 'error'
  final String status;
  final double confidence;
  final String issueType;
  final String reason;
  final String model;
  final String provider;
  final int latencyMs;
  final String rawText;
}

class InspectionRecord {
  const InspectionRecord({
    required this.id,
    required this.timestampMs,
    required this.timeStr,
    required this.trigger,
    required this.status,
    required this.confidence,
    required this.issueType,
    required this.reason,
    required this.model,
    required this.provider,
    required this.latencyMs,
    this.imagePath = '',
    this.imageUrl = '',
    this.consecutiveFailures = 0,
    this.triggeredAlert = false,
    this.actionTaken = '',
    this.layerNum = 0,
    this.mcPercent = 0,
  });

  final String id;
  final int timestampMs;
  final String timeStr;
  final String trigger; // 'auto' | 'manual'
  final String status; // 'ok' | 'warning' | 'spaghetti' | 'error'
  final double confidence;
  final String issueType;
  final String reason;
  final String model;
  final String provider;
  final int latencyMs;
  final String imagePath;
  final String imageUrl;
  final int consecutiveFailures;
  final bool triggeredAlert;
  final String actionTaken;
  final int layerNum;
  final int mcPercent;

  String get statusLabel {
    switch (status) {
      case 'ok':
        return '正常';
      case 'warning':
        return '预警';
      case 'spaghetti':
        return '疑似炒面';
      default:
        return '异常';
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'timestamp_ms': timestampMs,
        'time_str': timeStr,
        'trigger': trigger,
        'status': status,
        'confidence': confidence,
        'issue_type': issueType,
        'reason': reason,
        'model': model,
        'provider': provider,
        'latency_ms': latencyMs,
        'image_path': imagePath,
        'image_url': imageUrl,
        'consecutive_failures': consecutiveFailures,
        'triggered_alert': triggeredAlert,
        'action_taken': actionTaken,
        'layer_num': layerNum,
        'mc_percent': mcPercent,
      };

  factory InspectionRecord.fromJson(Map<String, dynamic> json) {
    return InspectionRecord(
      id: (json['id'] as String?) ?? '',
      timestampMs: (json['timestamp_ms'] as num?)?.toInt() ?? 0,
      timeStr: (json['time_str'] as String?) ?? '--:--:--',
      trigger: (json['trigger'] as String?) ?? 'manual',
      status: (json['status'] as String?) ?? 'error',
      confidence: (json['confidence'] as num?)?.toDouble() ?? 0.0,
      issueType: (json['issue_type'] as String?) ?? 'none',
      reason: (json['reason'] as String?) ?? '',
      model: (json['model'] as String?) ?? '',
      provider: (json['provider'] as String?) ?? '',
      latencyMs: (json['latency_ms'] as num?)?.toInt() ?? 0,
      imagePath: (json['image_path'] as String?) ?? '',
      imageUrl: (json['image_url'] as String?) ?? '',
      consecutiveFailures:
          (json['consecutive_failures'] as num?)?.toInt() ?? 0,
      triggeredAlert: (json['triggered_alert'] as bool?) ?? false,
      actionTaken: (json['action_taken'] as String?) ?? '',
      layerNum: (json['layer_num'] as num?)?.toInt() ?? 0,
      mcPercent: (json['mc_percent'] as num?)?.toInt() ?? 0,
    );
  }
}

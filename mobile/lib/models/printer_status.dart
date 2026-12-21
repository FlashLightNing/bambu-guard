import '../services/bambu_error_codes.dart';

class PrinterStatus {
  const PrinterStatus({
    this.connected = false,
    this.cloudAuthExpired = false,
    this.lastError = '',
    this.lastUpdateMs = 0,
    this.gcodeState = 'UNKNOWN',
    this.mcPercent = 0,
    this.mcRemainingTime = 0,
    this.layerNum = 0,
    this.totalLayerNum = 0,
    this.nozzleTemper = 0.0,
    this.nozzleTargetTemper = 0.0,
    this.bedTemper = 0.0,
    this.bedTargetTemper = 0.0,
    this.subtaskName = '',
    this.chamberLight = 'unknown',
    this.filamentType = '',
    this.filamentNozzleMin = 0,
    this.filamentNozzleMax = 0,
    this.filamentBedTemp = 0,
    this.printError = 0,
    this.activeErrors = const [],
  });

  final bool connected;
  final bool cloudAuthExpired;
  final String lastError;
  final int lastUpdateMs;
  final String gcodeState;
  final int mcPercent;
  final int mcRemainingTime; // minutes
  final int layerNum;
  final int totalLayerNum;
  final double nozzleTemper;
  final double nozzleTargetTemper;
  final double bedTemper;
  final double bedTargetTemper;
  final String subtaskName;
  final String chamberLight;
  final String filamentType;
  final int filamentNozzleMin;
  final int filamentNozzleMax;
  final int filamentBedTemp;
  final int printError;
  final List<PrinterErrorInfo> activeErrors;

  bool get isPrinting {
    final s = gcodeState.toUpperCase();
    return s == 'RUNNING' || s == 'PREPARE';
  }

  String get stateLabel {
    switch (gcodeState.toUpperCase()) {
      case 'RUNNING':
        return '打印中';
      case 'PREPARE':
        return '准备中';
      case 'PAUSE':
        return '已暂停';
      case 'FINISH':
        return '已完成';
      case 'FAILED':
        return '打印失败';
      case 'IDLE':
        return '空闲';
      default:
        return gcodeState.isEmpty ? '未知' : gcodeState;
    }
  }

  String get remainingTimeLabel {
    if (mcRemainingTime <= 0) return '--';
    final hours = mcRemainingTime ~/ 60;
    final mins = mcRemainingTime % 60;
    if (hours > 0) return '${hours}h ${mins}m';
    return '${mins}m';
  }

  String get contextNote =>
      '状态=$gcodeState, 进度=$mcPercent%, 层数=$layerNum/$totalLayerNum, '
      '喷嘴=${nozzleTemper.toStringAsFixed(0)}°C, 热床=${bedTemper.toStringAsFixed(0)}°C';

  PrinterStatus copyWith({
    bool? connected,
    bool? cloudAuthExpired,
    String? lastError,
    int? lastUpdateMs,
    String? gcodeState,
    int? mcPercent,
    int? mcRemainingTime,
    int? layerNum,
    int? totalLayerNum,
    double? nozzleTemper,
    double? nozzleTargetTemper,
    double? bedTemper,
    double? bedTargetTemper,
    String? subtaskName,
    String? chamberLight,
    String? filamentType,
    int? filamentNozzleMin,
    int? filamentNozzleMax,
    int? filamentBedTemp,
    int? printError,
    List<PrinterErrorInfo>? activeErrors,
  }) {
    return PrinterStatus(
      connected: connected ?? this.connected,
      cloudAuthExpired: cloudAuthExpired ?? this.cloudAuthExpired,
      lastError: lastError ?? this.lastError,
      lastUpdateMs: lastUpdateMs ?? this.lastUpdateMs,
      gcodeState: gcodeState ?? this.gcodeState,
      mcPercent: mcPercent ?? this.mcPercent,
      mcRemainingTime: mcRemainingTime ?? this.mcRemainingTime,
      layerNum: layerNum ?? this.layerNum,
      totalLayerNum: totalLayerNum ?? this.totalLayerNum,
      nozzleTemper: nozzleTemper ?? this.nozzleTemper,
      nozzleTargetTemper: nozzleTargetTemper ?? this.nozzleTargetTemper,
      bedTemper: bedTemper ?? this.bedTemper,
      bedTargetTemper: bedTargetTemper ?? this.bedTargetTemper,
      subtaskName: subtaskName ?? this.subtaskName,
      chamberLight: chamberLight ?? this.chamberLight,
      filamentType: filamentType ?? this.filamentType,
      filamentNozzleMin: filamentNozzleMin ?? this.filamentNozzleMin,
      filamentNozzleMax: filamentNozzleMax ?? this.filamentNozzleMax,
      filamentBedTemp: filamentBedTemp ?? this.filamentBedTemp,
      printError: printError ?? this.printError,
      activeErrors: activeErrors ?? this.activeErrors,
    );
  }
}

class TempSample {
  const TempSample({
    required this.tsMs,
    required this.nozzle,
    required this.nozzleTarget,
    required this.bed,
    required this.bedTarget,
  });

  final int tsMs;
  final double nozzle;
  final double nozzleTarget;
  final double bed;
  final double bedTarget;
}

class CameraStatus {
  const CameraStatus({
    this.connected = false,
    this.protocol = 'jpeg_6000',
    this.hasFrame = false,
    this.frameSeq = 0,
    this.lastFrameMs = 0,
    this.lastError = '',
  });

  final bool connected;
  final String protocol;
  final bool hasFrame;
  final int frameSeq;
  final int lastFrameMs;
  final String lastError;

  CameraStatus copyWith({
    bool? connected,
    String? protocol,
    bool? hasFrame,
    int? frameSeq,
    int? lastFrameMs,
    String? lastError,
  }) {
    return CameraStatus(
      connected: connected ?? this.connected,
      protocol: protocol ?? this.protocol,
      hasFrame: hasFrame ?? this.hasFrame,
      frameSeq: frameSeq ?? this.frameSeq,
      lastFrameMs: lastFrameMs ?? this.lastFrameMs,
      lastError: lastError ?? this.lastError,
    );
  }
}

class DiscoveredPrinter {
  const DiscoveredPrinter({
    required this.ip,
    required this.serialNumber,
    required this.devName,
    required this.modelKey,
    this.rawModel = '',
  });

  final String ip;
  final String serialNumber;
  final String devName;
  final String modelKey;
  final String rawModel;
}

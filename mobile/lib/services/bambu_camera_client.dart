import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/app_config.dart';
import '../models/printer_status.dart';

/// Direct LAN TLS binary JPEG stream client for Bambu Lab A1 / A1 mini / P1P / P1S (port 6000).
/// 1:1 port of app/bambu_camera.py with zero external native media dependencies.
class BambuCameraClient {
  PrinterConfig? _cfg;
  SecureSocket? _socket;
  StreamSubscription<Uint8List>? _socketSub;
  Timer? _idleWatchdog;
  Timer? _reconnectTimer;

  bool _running = false;
  int _generation = 0;

  Uint8List? _latestFrame;
  CameraStatus _status = const CameraStatus();

  final StreamController<Uint8List> _frameController =
      StreamController<Uint8List>.broadcast();
  final StreamController<CameraStatus> _statusController =
      StreamController<CameraStatus>.broadcast();

  Stream<Uint8List> get frameStream => _frameController.stream;
  Stream<CameraStatus> get statusStream => _statusController.stream;
  CameraStatus get status => _status;
  Uint8List? get latestFrame => _latestFrame;

  /// Builds the 80-byte binary auth packet required by Bambu port 6000.
  static Uint8List buildAuthPacket(
    String accessCode, {
    String username = 'bblp',
  }) {
    final packet = Uint8List(80);
    final header = ByteData.sublistView(packet, 0, 16);
    header.setUint32(0, 0x40, Endian.little);
    header.setUint32(4, 0x3000, Endian.little);
    header.setUint32(8, 0, Endian.little);
    header.setUint32(12, 0, Endian.little);

    final userBytes = ascii.encode(username);
    for (var i = 0; i < userBytes.length && i < 32; i++) {
      packet[16 + i] = userBytes[i];
    }

    final passBytes = ascii.encode(accessCode);
    for (var i = 0; i < passBytes.length && i < 32; i++) {
      packet[48 + i] = passBytes[i];
    }
    return packet;
  }

  void start(PrinterConfig cfg) {
    stop();
    _cfg = cfg;
    final protocol = cfg.modelMeta.cameraProtocol;

    if (!cfg.isCameraConfigured) {
      _emitStatus(
        CameraStatus(
          connected: false,
          protocol: protocol,
          hasFrame: _latestFrame != null,
          frameSeq: _status.frameSeq,
          lastFrameMs: _status.lastFrameMs,
          lastError: '未配置打印机 IP 或局域网访问码',
        ),
      );
      return;
    }

    if (protocol == 'rtsps_322') {
      _emitStatus(
        CameraStatus(
          connected: false,
          protocol: protocol,
          hasFrame: false,
          lastError:
              'X1/H2D 机型使用 322 端口 RTSPS 视频流；当前手机端首版已原生支持 A1 / A1 mini / P1P / P1S (6000 端口)',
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
    _cleanupSocket();
    _emitStatus(
      _status.copyWith(connected: false),
    );
  }

  void dispose() {
    stop();
    _frameController.close();
    _statusController.close();
  }

  void _cleanupSocket() {
    _idleWatchdog?.cancel();
    _idleWatchdog = null;
    _socketSub?.cancel();
    _socketSub = null;
    try {
      _socket?.destroy();
    } catch (_) {}
    _socket = null;
  }

  void _emitStatus(CameraStatus next) {
    _status = next;
    if (!_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  Future<void> _connect(int gen) async {
    if (!_running || gen != _generation || _cfg == null) return;
    _cleanupSocket();

    final ip = _cfg!.ip.trim();
    final port = _cfg!.cameraPort > 0 ? _cfg!.cameraPort : 6000;
    final accessCode = _cfg!.accessCode.trim();

    try {
      final sock = await SecureSocket.connect(
        ip,
        port,
        timeout: const Duration(seconds: 8),
        onBadCertificate: (_) => true,
      );

      if (!_running || gen != _generation) {
        sock.destroy();
        return;
      }

      _socket = sock;
      sock.add(buildAuthPacket(accessCode));
      await sock.flush();

      _emitStatus(
        _status.copyWith(
          connected: true,
          protocol: 'jpeg_6000',
          lastError: '',
        ),
      );

      final parser = _Jpeg6000StreamParser((jpeg) {
        if (!_running || gen != _generation) return;
        _latestFrame = jpeg;
        final now = DateTime.now().millisecondsSinceEpoch;
        _emitStatus(
          _status.copyWith(
            connected: true,
            protocol: 'jpeg_6000',
            hasFrame: true,
            frameSeq: _status.frameSeq + 1,
            lastFrameMs: now,
            lastError: '',
          ),
        );
        if (!_frameController.isClosed) {
          _frameController.add(jpeg);
        }
      });

      var lastDataMs = DateTime.now().millisecondsSinceEpoch;
      _idleWatchdog = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!_running || gen != _generation) return;
        final idleMs = DateTime.now().millisecondsSinceEpoch - lastDataMs;
        if (idleMs >= 15000) {
          _handleError(gen, '摄像头超过 15 秒无画面数据，正在自动重连...');
        }
      });

      _socketSub = sock.listen(
        (chunk) {
          if (!_running || gen != _generation) return;
          lastDataMs = DateTime.now().millisecondsSinceEpoch;
          try {
            parser.addChunk(chunk);
          } catch (e) {
            _handleError(gen, '视频帧解析异常: $e');
          }
        },
        onError: (Object err) {
          _handleError(gen, '摄像头连接错误: $err');
        },
        onDone: () {
          if (_running && gen == _generation) {
            _handleError(gen, '摄像头连接已断开，准备重连');
          }
        },
        cancelOnError: true,
      );
    } catch (e) {
      _handleError(gen, '连接 $ip:$port 失败: $e');
    }
  }

  void _handleError(int gen, String message) {
    if (!_running || gen != _generation) return;
    _cleanupSocket();
    _emitStatus(
      _status.copyWith(
        connected: false,
        lastError: message,
      ),
    );
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 4), () {
      _connect(gen);
    });
  }
}

/// Incremental binary parser for Bambu port 6000 frames:
/// Each frame consists of a 16-byte little-endian header where bytes [0..3]
/// give the JPEG payload byte length, followed by `payloadSize` JPEG bytes.
class _Jpeg6000StreamParser {
  _Jpeg6000StreamParser(this.onFrame);

  final void Function(Uint8List jpeg) onFrame;

  final List<int> _buffer = <int>[];
  int? _expectedPayloadSize;

  void addChunk(Uint8List chunk) {
    _buffer.addAll(chunk);

    while (true) {
      if (_expectedPayloadSize == null) {
        if (_buffer.length < 16) break;
        final header = Uint8List.fromList(_buffer.sublist(0, 16));
        final bd = ByteData.sublistView(header);
        final payloadSize = bd.getUint32(0, Endian.little);
        if (payloadSize == 0 || payloadSize > 10 * 1024 * 1024) {
          _buffer.clear();
          throw FormatException('非预期的视频帧大小: $payloadSize');
        }
        _buffer.removeRange(0, 16);
        _expectedPayloadSize = payloadSize;
      }

      final needed = _expectedPayloadSize!;
      if (_buffer.length < needed) break;

      final frame = Uint8List.fromList(_buffer.sublist(0, needed));
      _buffer.removeRange(0, needed);
      _expectedPayloadSize = null;

      if (frame.length > 4 && frame[0] == 0xFF && frame[1] == 0xD8) {
        onFrame(frame);
      }
    }
  }
}

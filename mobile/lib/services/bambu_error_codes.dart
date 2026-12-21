import 'dart:typed_data';

class PrinterErrorInfo {
  const PrinterErrorInfo({
    required this.code,
    required this.title,
    this.level = 2,
    this.levelLabel = '故障',
    this.source = 'print_error',
  });

  final String code;
  final String title;
  final int level;
  final String levelLabel;
  final String source;

  factory PrinterErrorInfo.fromJson(Map<String, dynamic> json) {
    final code = (json['code'] ?? '').toString();
    final title = (json['title'] ?? '').toString();
    return PrinterErrorInfo(
      code: code,
      title: title.isNotEmpty ? title : describeBambuErrorCode(code),
      level: (json['level'] as num?)?.toInt() ?? 2,
      levelLabel: (json['level_label'] ?? '故障').toString(),
      source: (json['source'] ?? 'hms').toString(),
    );
  }
}

const Map<String, String> _kExactCodes = {
  '0700-8011': 'AMS 1 号槽位耗材用尽 / 断料',
  '0701-8011': 'AMS 2 号槽位耗材用尽 / 断料',
  '0702-8011': 'AMS 3 号槽位耗材用尽 / 断料',
  '0703-8011': 'AMS 4 号槽位耗材用尽 / 断料',
  '07FF-8011': 'AMS 耗材用尽 / 断料',
  '1200-8011': '耗材用尽 / 断料检测触发',
  '0300-4006': '喷头疑似堵头 / 挤出异常',
  '0300-8016': '喷头堵头或挤出阻力过大',
  '0300-4005': '耗材切刀卡住 / 切料失败',
  '0300-0100': '热床温度异常',
  '0300-0200': '喷嘴温度异常（加热或测温故障）',
  '0300-0300': '热床加热异常',
  '0300-0400': '喷嘴温度失控保护',
  '0300-0500': '腔温 / 主板温度异常',
  '0300-0600': '喷嘴温度传感器异常',
  '0300-0700': '部件冷却风扇转速异常',
  '0300-0800': '热端散热风扇转速异常',
  '0300-0900': '辅助冷却风扇转速异常',
  '0300-0A00': 'Z 轴归零 / 运动异常',
  '0300-0B00': 'X/Y 轴归零 / 电机异常',
  '0300-0C00': '自动热床调平失败',
  '0300-4000': '打印机检测到运动或限位异常',
  '0300-4002': '自动调平或回零异常',
  '0300-4003': '喷嘴未正确安装或松动',
};

const Map<String, String> _kSuffixHints = {
  '8011': '耗材用尽 / 断料',
  '8010': 'AMS 进料阻力过大 / 料盘缠绕卡住',
  '8007': '挤出失败 / 耗材卡在挤出机',
  '8006': 'AMS 退料失败 / 耗材卡住',
  '8005': 'AMS 进料失败',
  '8004': 'AMS 拉料超时',
  '8008': 'AMS 供料通道阻塞',
  '8009': '切刀未回位或切料失败',
  '8014': '耗材缠绕 / 阻力异常',
  '8015': '耗材打滑 / 挤出异常',
  '8016': '喷头堵头 / 无法正常挤出',
  '4006': '喷头堵头 / 挤出异常',
  '4005': '耗材切刀异常',
};

const Map<String, String> _kModuleHints = {
  '0300': '打印核心 / 温控与运动异常',
  '0500': '系统通信 / 控制板异常',
  '0700': 'AMS 供料系统异常',
  '0701': 'AMS 2 号槽异常',
  '0702': 'AMS 3 号槽异常',
  '0703': 'AMS 4 号槽异常',
  '0C00': '激光雷达 / 视觉传感器异常',
  '1200': '耗材通道 / 挤出异常',
  '1201': '挤出机 1 异常',
  '1202': '挤出机 2 异常',
};

String _hex8(int value) =>
    (value & 0xFFFFFFFF).toRadixString(16).toUpperCase().padLeft(8, '0');

String formatPrintErrorCode(int errInt) {
  final h = _hex8(errInt);
  return '${h.substring(0, 4)}-${h.substring(4)}';
}

String formatHmsCode(int attr, int code) {
  final a = _hex8(attr);
  final c = _hex8(code);
  return '${a.substring(0, 4)}-${a.substring(4)}-${c.substring(0, 4)}-${c.substring(4)}';
}

String describeBambuErrorCode(String codeStr) {
  final upper = codeStr.toUpperCase();
  if (_kExactCodes.containsKey(upper)) return _kExactCodes[upper]!;
  final parts = upper.split('-');
  if (parts.length >= 2) {
    final shortPair = '${parts[0]}-${parts[1]}';
    if (_kExactCodes.containsKey(shortPair)) return _kExactCodes[shortPair]!;
    for (final candidate in [parts.last, parts[1]]) {
      if (_kSuffixHints.containsKey(candidate)) {
        return _kSuffixHints[candidate]!;
      }
    }
    if (_kModuleHints.containsKey(parts[0])) {
      return _kModuleHints[parts[0]]!;
    }
  }
  return '打印机硬件异常';
}

const Set<String> _kIgnoredHmsCodes = {
  '0500-0500-0001-0007', // MQTT Command verification failed (firmware security gate)
};

List<PrinterErrorInfo> parsePrinterErrors(
  int printError,
  List<dynamic>? hmsList,
) {
  final results = <PrinterErrorInfo>[];
  final seen = <String>{};

  if (printError != 0) {
    final codeStr = formatPrintErrorCode(printError);
    seen.add(codeStr);
    results.add(
      PrinterErrorInfo(
        code: codeStr,
        title: describeBambuErrorCode(codeStr),
        level: 2,
        levelLabel: '故障',
        source: 'print_error',
      ),
    );
  }

  if (hmsList != null) {
    for (final item in hmsList) {
      if (item is! Map) continue;
      final attr = (item['attr'] as num?)?.toInt() ?? 0;
      final code = (item['code'] as num?)?.toInt() ?? 0;
      if (attr == 0 && code == 0) continue;
      final severity = (code >> 16) & 0xFFFF;
      // Only surface Fatal (1) and Serious (2); ignore transient Common (3) & Info (4).
      if (severity != 1 && severity != 2) continue;
      final hmsStr = formatHmsCode(attr, code);
      if (_kIgnoredHmsCodes.contains(hmsStr) || seen.contains(hmsStr)) continue;
      seen.add(hmsStr);
      final label = switch (severity) {
        1 => '致命',
        2 => '严重',
        _ => '警告',
      };
      results.add(
        PrinterErrorInfo(
          code: hmsStr,
          title: describeBambuErrorCode(hmsStr),
          level: severity,
          levelLabel: label,
          source: 'hms',
        ),
      );
    }
  }

  return results;
}

/// Lightweight RFC 1321 MD5 hex digest (no external dependency needed for WeCom image push).
String md5Hex(Uint8List input) {
  const s = <int>[
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
  ];
  const k = <int>[
    0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee,
    0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
    0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
    0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
    0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
    0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
    0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
    0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
    0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
    0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
    0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05,
    0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
    0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039,
    0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
    0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
    0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
  ];

  final origLen = input.length;
  final padLen = ((origLen + 8) ~/ 64 + 1) * 64;
  final msg = Uint8List(padLen);
  msg.setRange(0, origLen, input);
  msg[origLen] = 0x80;
  final bitLen = origLen * 8;
  final bd = ByteData.view(msg.buffer);
  bd.setUint32(padLen - 8, bitLen & 0xFFFFFFFF, Endian.little);
  bd.setUint32(padLen - 4, (bitLen >> 32) & 0xFFFFFFFF, Endian.little);

  var a0 = 0x67452301;
  var b0 = 0xefcdab89;
  var c0 = 0x98badcfe;
  var d0 = 0x10325476;

  final m = Uint32List(16);
  for (var offset = 0; offset < padLen; offset += 64) {
    for (var j = 0; j < 16; j++) {
      m[j] = bd.getUint32(offset + j * 4, Endian.little);
    }
    var a = a0;
    var b = b0;
    var c = c0;
    var d = d0;
    for (var i = 0; i < 64; i++) {
      int f;
      int g;
      if (i < 16) {
        f = (b & c) | ((~b & 0xFFFFFFFF) & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | ((~d & 0xFFFFFFFF) & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | (~d & 0xFFFFFFFF));
        g = (7 * i) % 16;
      }
      final tmp = (a + f + k[i] + m[g]) & 0xFFFFFFFF;
      final rot = ((tmp << s[i]) | (tmp >>> (32 - s[i]))) & 0xFFFFFFFF;
      a = d;
      d = c;
      c = b;
      b = (b + rot) & 0xFFFFFFFF;
    }
    a0 = (a0 + a) & 0xFFFFFFFF;
    b0 = (b0 + b) & 0xFFFFFFFF;
    c0 = (c0 + c) & 0xFFFFFFFF;
    d0 = (d0 + d) & 0xFFFFFFFF;
  }

  final out = Uint8List(16);
  final outBd = ByteData.view(out.buffer);
  outBd.setUint32(0, a0, Endian.little);
  outBd.setUint32(4, b0, Endian.little);
  outBd.setUint32(8, c0, Endian.little);
  outBd.setUint32(12, d0, Endian.little);
  return out.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

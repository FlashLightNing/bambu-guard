import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/printer_status.dart';

/// Listens for Bambu Lab LAN SSDP announcements on UDP port 2021 (and 1990)
/// so mobile users don't have to hunt for the printer IP/SN manually.
class BambuDiscoveryService {
  static const int _ssdpPort = 2021;
  static const String _multicastAddr = '239.255.255.250';

  /// Scans the local network for Bambu Lab printers for [duration].
  Future<List<DiscoveredPrinter>> scan({
    Duration duration = const Duration(seconds: 6),
  }) async {
    final found = <String, DiscoveredPrinter>{};
    final sockets = <RawDatagramSocket>[];

    Future<void> bindAndListen(int port) async {
      try {
        final sock = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          port,
          reuseAddress: true,
          reusePort: !Platform.isWindows,
        );
        try {
          sock.joinMulticast(InternetAddress(_multicastAddr));
        } catch (_) {
          // Some mobile routers/interfaces deliver unicast/broadcast without multicast join.
        }
        sock.broadcastEnabled = true;
        sock.listen((event) {
          if (event != RawSocketEvent.read) return;
          final datagram = sock.receive();
          if (datagram == null) return;
          final text = utf8.decode(datagram.data, allowMalformed: true);
          final parsed = parseSsdpPacket(text, datagram.address.address);
          if (parsed != null) {
            final key = parsed.serialNumber.isNotEmpty
                ? parsed.serialNumber
                : parsed.ip;
            found[key] = parsed;
          }
        });
        sockets.add(sock);
      } catch (_) {
        // Ignore if port is already bound or restricted on this interface.
      }
    }

    await bindAndListen(_ssdpPort);
    await bindAndListen(1990);

    // Also send an M-SEARCH probe on an ephemeral socket for printers that reply actively.
    RawDatagramSocket? probeSocket;
    try {
      probeSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      probeSocket.broadcastEnabled = true;
      probeSocket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = probeSocket?.receive();
        if (datagram == null) return;
        final text = utf8.decode(datagram.data, allowMalformed: true);
        final parsed = parseSsdpPacket(text, datagram.address.address);
        if (parsed != null) {
          final key = parsed.serialNumber.isNotEmpty
              ? parsed.serialNumber
              : parsed.ip;
          found[key] = parsed;
        }
      });

      const probe = 'M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 3\r\n'
          'ST: urn:bambulab-com:device:3dprinter:1\r\n\r\n';
      final bytes = utf8.encode(probe);
      for (final targetPort in [1900, 1990, 2021]) {
        try {
          probeSocket.send(bytes, InternetAddress(_multicastAddr), targetPort);
        } catch (_) {}
      }
    } catch (_) {}

    await Future<void>.delayed(duration);

    for (final s in sockets) {
      s.close();
    }
    probeSocket?.close();

    return found.values.toList();
  }

  /// Parses a Bambu Lab SSDP announcement packet into a [DiscoveredPrinter].
  /// Strictly ignores M-SEARCH probe requests (from this phone or Bambu Studio)
  /// so only real printers responding with NOTIFY / HTTP 200 OK are listed.
  static DiscoveredPrinter? parseSsdpPacket(String packet, String sourceIp) {
    final trimmed = packet.trimLeft();
    final firstLineEnd = trimmed.indexOf('\n');
    final firstLine =
        (firstLineEnd >= 0 ? trimmed.substring(0, firstLineEnd) : trimmed)
            .trim()
            .toUpperCase();

    // Ignore M-SEARCH probes sent by this app, Bambu Studio, or other clients.
    if (firstLine.startsWith('M-SEARCH')) {
      return null;
    }
    if (!firstLine.startsWith('NOTIFY') && !firstLine.startsWith('HTTP/1.1 200')) {
      return null;
    }

    final lower = packet.toLowerCase();
    if (!lower.contains('bambu') && !lower.contains('3dprinter')) {
      return null;
    }

    final headers = <String, String>{};
    for (final line in packet.split(RegExp(r'\r?\n'))) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      final k = line.substring(0, idx).trim().toLowerCase();
      final v = line.substring(idx + 1).trim();
      headers[k] = v;
    }

    final usn = headers['usn'] ?? '';
    final sn = usn.replaceAll(RegExp(r'^uuid:', caseSensitive: false), '').trim();
    final rawModel = headers['devmodel.bambu.com'] ?? '';
    final devName = headers['devname.bambu.com'] ?? '';

    // Real Bambu printer SSDP broadcasts always carry USN or DevModel/DevName.
    if (sn.isEmpty && rawModel.isEmpty && devName.isEmpty) {
      return null;
    }

    final location = headers['location'] ?? sourceIp;
    final ipMatch = RegExp(r'(\d{1,3}(?:\.\d{1,3}){3})').firstMatch(location);
    final ip = ipMatch?.group(1) ?? sourceIp;
    final modelKey = mapModelCode(rawModel, devName);

    return DiscoveredPrinter(
      ip: ip,
      serialNumber: sn,
      devName: devName.isNotEmpty ? devName : 'Bambu Lab ($ip)',
      modelKey: modelKey,
      rawModel: rawModel,
    );
  }

  /// Maps Bambu hardware model codes (e.g. N2S = A1, N1 = A1 mini, C11 = P1P, C12 = P1S) to config keys.
  static String mapModelCode(String rawModel, [String devName = '']) {
    final combined = '${rawModel.toUpperCase()} ${devName.toUpperCase()}';
    if (combined.contains('N1') || combined.contains('A1 MINI')) {
      return 'a1_mini';
    }
    if (combined.contains('N2S') || combined.contains('A1')) {
      return 'a1';
    }
    if (combined.contains('C12') || combined.contains('P1S')) {
      return 'p1s';
    }
    if (combined.contains('C11') || combined.contains('P1P')) {
      return 'p1p';
    }
    if (combined.contains('C13') || combined.contains('X1E')) {
      return 'x1e';
    }
    if (combined.contains('BL-P001') || combined.contains('X1')) {
      return 'x1c';
    }
    if (combined.contains('H2D') || combined.contains('O1D')) {
      return 'h2d';
    }
    return 'a1';
  }
}

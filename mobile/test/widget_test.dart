import 'dart:convert';
import 'dart:typed_data';

import 'package:bambu_guard/models/app_config.dart';
import 'package:bambu_guard/services/ai_detector.dart';
import 'package:bambu_guard/services/bambu_camera_client.dart';
import 'package:bambu_guard/services/bambu_discovery.dart';
import 'package:bambu_guard/services/bambu_error_codes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('BambuCameraClient.buildAuthPacket matches port 6000 binary layout', () {
    final packet = BambuCameraClient.buildAuthPacket('12345678');
    expect(packet.length, 80);

    final bd = ByteData.sublistView(packet, 0, 16);
    expect(bd.getUint32(0, Endian.little), 0x40);
    expect(bd.getUint32(4, Endian.little), 0x3000);
    expect(bd.getUint32(8, Endian.little), 0);
    expect(bd.getUint32(12, Endian.little), 0);

    final user = ascii.decode(packet.sublist(16, 20));
    expect(user, 'bblp');
    expect(packet[20], 0);

    final pass = ascii.decode(packet.sublist(48, 56));
    expect(pass, '12345678');
    expect(packet[56], 0);
  });

  test('BambuDiscoveryService parses Bambu A1 SSDP announcement', () {
    const sample = 'NOTIFY * HTTP/1.1\r\n'
        'HOST: 239.255.255.250:1990\r\n'
        'Location: 192.168.31.88\r\n'
        'NT: urn:bambulab-com:device:3dprinter:1\r\n'
        'USN: 03900D4A1234567\r\n'
        'DevModel.bambu.com: N2S\r\n'
        'DevName.bambu.com: Studio-A1\r\n\r\n';

    final printer = BambuDiscoveryService.parseSsdpPacket(sample, '192.168.31.88');
    expect(printer, isNotNull);
    expect(printer!.ip, '192.168.31.88');
    expect(printer.serialNumber, '03900D4A1234567');
    expect(printer.devName, 'Studio-A1');
    expect(printer.modelKey, 'a1');

    // M-SEARCH probes sent by clients/Bambu Studio must be ignored.
    const probe = 'M-SEARCH * HTTP/1.1\r\n'
        'HOST: 239.255.255.250:1900\r\n'
        'MAN: "ssdp:discover"\r\n'
        'ST: urn:bambulab-com:device:3dprinter:1\r\n\r\n';
    expect(BambuDiscoveryService.parseSsdpPacket(probe, '192.168.31.9'), isNull);
  });

  test('AiDetector.extractJson handles raw JSON and markdown fences', () {
    final a = AiDetector.extractJson(
      '{"status":"spaghetti","confidence":0.92,"issue_type":"spaghetti","reason":"热床右侧出现大团散丝"}',
    );
    expect(a['status'], 'spaghetti');
    expect(a['confidence'], 0.92);

    final b = AiDetector.extractJson(
      '```json\n{"status":"ok","confidence":0.95,"issue_type":"none","reason":"打印正常"}\n```',
    );
    expect(b['status'], 'ok');

    final c = AiDetector.extractJson(
      '分析结果如下：{"status":"warning","confidence":0.6,"issue_type":"unclear","reason":"画面较暗"}',
    );
    expect(c['status'], 'warning');
  });

  test('AppConfig round-trips with desktop config.json schema', () {
    const desktopJson = {
      'printer': {
        'name': '客厅 A1',
        'model': 'a1',
        'ip': '192.168.31.56',
        'serial_number': '03900D000001',
        'access_code': '87654321',
        'camera_port': 6000,
        'mqtt_port': 8883,
      },
      'ai': {
        'enabled': true,
        'provider': 'qwen',
        'api_key': 'sk-test-123',
        'base_url': '',
        'model': 'qwen-vl-plus',
        'interval_seconds': 90,
        'only_when_printing': true,
        'consecutive_failures_to_trigger': 3,
        'min_confidence': 0.8,
        'auto_pause_on_failure': true,
      },
      'notify': {
        'enabled': true,
        'channel': 'bark',
        'url': 'https://api.day.app/demo',
        'notify_on_warning': true,
      },
    };

    final cfg = AppConfig.fromJson(desktopJson);
    expect(cfg.printer.name, '客厅 A1');
    expect(cfg.printer.ip, '192.168.31.56');
    expect(cfg.printer.accessCode, '87654321');
    expect(cfg.ai.provider, 'qwen');
    expect(cfg.ai.intervalSeconds, 90);
    expect(cfg.ai.consecutiveFailuresToTrigger, 3);
    expect(cfg.ai.autoPauseOnFailure, isTrue);
    expect(cfg.notify.localAlertEnabled, isTrue);
    expect(cfg.notify.channel, 'bark');

    final reEncoded = AppConfig.fromJson(cfg.toJson());
    expect(reEncoded.printer, cfg.printer);
    expect(reEncoded.ai.model, cfg.ai.model);
    expect(reEncoded.ai.providerProfiles['qwen']?.apiKey, 'sk-test-123');
  });

  test('AIConfig preserves independent API keys and models per provider', () {
    final cfg = AppConfig(
      ai: AIConfig(
        provider: 'gemini',
        apiKey: 'demo-gemini-key',
        model: 'gemini-2.5-flash',
        providerProfiles: {
          'gemini': const ProviderProfile(
            apiKey: 'demo-gemini-key',
            model: 'gemini-2.5-flash',
          ),
          'qwen': const ProviderProfile(
            apiKey: 'demo-qwen-key',
            model: 'qwen-vl-max',
            baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
          ),
        },
      ),
    );

    final restored = AppConfig.fromJson(cfg.toJson());
    expect(restored.ai.providerProfiles['gemini']?.apiKey, 'demo-gemini-key');
    expect(restored.ai.providerProfiles['qwen']?.apiKey, 'demo-qwen-key');
    expect(restored.ai.providerProfiles['qwen']?.model, 'qwen-vl-max');
  });

  test('RemoteAccessConfig.parsePairPayload parses pair URI and JSON', () {
    const uri =
        'bambuguard://pair?url=https%3A%2F%2Fdemo-abc.trycloudflare.com&token=secret_12345';
    final parsedUri = RemoteAccessConfig.parsePairPayload(uri);
    expect(parsedUri, isNotNull);
    expect(parsedUri!.$1, 'https://demo-abc.trycloudflare.com');
    expect(parsedUri.$2, 'secret_12345');

    const jsonStr =
        '{"url":"https://bambu.example.com","token":"tok_999"}';
    final parsedJson = RemoteAccessConfig.parsePairPayload(jsonStr);
    expect(parsedJson, isNotNull);
    expect(parsedJson!.$1, 'https://bambu.example.com');
    expect(parsedJson.$2, 'tok_999');
  });

  test('parsePrinterErrors decodes runout/clog and filters Common/Info HMS', () {
    final errors = parsePrinterErrors(
      0x07008011,
      [
        // Serious AMS clog/overload (severity 2 in high 16 bits of code)
        {'attr': 0x07008010, 'code': 0x00020001},
        // Firmware MQTT verification rejection (non-hardware) should be ignored
        {'attr': 0x05000500, 'code': 0x00010007},
        // Common warning (severity 3) should be ignored to avoid transient noise
        {'attr': 0x05000500, 'code': 0x00030001},
        // Pure Info (severity 4) should be ignored
        {'attr': 0x03000100, 'code': 0x00040001},
      ],
    );
    expect(errors.length, 2);
    expect(errors[0].code, '0700-8011');
    expect(errors[0].title, contains('断料'));
    expect(errors[1].code, '0700-8010-0002-0001');
    expect(errors[1].title, contains('阻力过大'));
  });

  test('md5Hex matches RFC 1321 test vectors', () {
    expect(md5Hex(Uint8List(0)), 'd41d8cd98f00b204e9800998ecf8427e');
    expect(
      md5Hex(Uint8List.fromList(utf8.encode('abc'))),
      '900150983cd24fb0d6963f7d28e17f72',
    );
    expect(
      md5Hex(Uint8List.fromList(utf8.encode('message digest'))),
      'f96b697d7cb7938d525a2f31aaf161d0',
    );
  });
}

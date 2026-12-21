import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_config.dart';
import '../models/inspection_record.dart';
import '../models/printer_status.dart';

class LocalStore {
  static const _kConfigKey = 'bambuguard_config_v1';
  static const _kHistoryKey = 'bambuguard_history_v1';
  static const _kTempHistoryKey = 'bambuguard_temp_history_v1';
  static const _kSecretAccessCode = 'bambuguard_access_code';
  static const _kSecretApiKey = 'bambuguard_api_key';
  static const _kSecretProviderKeys = 'bambuguard_provider_api_keys';
  static const _kSecretRemoteToken = 'bambuguard_remote_token';
  static const _kSecretCloudToken = 'bambuguard_bambu_cloud_token';
  static const int maxHistoryItems = 60;

  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  Future<AppConfig> loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kConfigKey);
    AppConfig cfg = const AppConfig();
    if (raw != null && raw.isNotEmpty) {
      try {
        final map = jsonDecode(raw);
        if (map is Map<String, dynamic>) {
          cfg = AppConfig.fromJson(map);
        }
      } catch (e) {
        debugPrint('Failed to decode saved config: $e');
      }
    }

    // Hydrate sensitive fields from secure storage (fallback to prefs value)
    try {
      final secCode = await _secureStorage.read(key: _kSecretAccessCode);
      final secKey = await _secureStorage.read(key: _kSecretApiKey);
      final secProviderKeysRaw =
          await _secureStorage.read(key: _kSecretProviderKeys);
      final secRemoteToken = await _secureStorage.read(key: _kSecretRemoteToken);
      final secCloudToken = await _secureStorage.read(key: _kSecretCloudToken);

      if (secCode != null && secCode.isNotEmpty) {
        cfg = cfg.copyWith(printer: cfg.printer.copyWith(accessCode: secCode));
      }
      if (secCloudToken != null && secCloudToken.isNotEmpty) {
        cfg = cfg.copyWith(
          printer: cfg.printer.copyWith(cloudToken: secCloudToken),
        );
      }
      if (secRemoteToken != null && secRemoteToken.isNotEmpty) {
        cfg = cfg.copyWith(
          remote: cfg.remote.copyWith(accessToken: secRemoteToken),
        );
      }

      final profiles = Map<String, ProviderProfile>.from(cfg.ai.providerProfiles);
      if (secProviderKeysRaw != null && secProviderKeysRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(secProviderKeysRaw);
          if (decoded is Map) {
            for (final entry in decoded.entries) {
              final k = entry.key.toString();
              final v = (entry.value ?? '').toString();
              final existing = profiles[k] ?? const ProviderProfile();
              profiles[k] = existing.copyWith(apiKey: v);
            }
          }
        } catch (e) {
          debugPrint('SecureStorage provider keys parse warning: $e');
        }
      }

      // Backward compatibility with legacy single apiKey slot
      final activeProfile = profiles[cfg.ai.provider];
      final resolvedActiveKey = (activeProfile?.apiKey.isNotEmpty == true)
          ? activeProfile!.apiKey
          : (secKey != null && secKey.isNotEmpty ? secKey : cfg.ai.apiKey);

      profiles[cfg.ai.provider] = (activeProfile ??
              ProviderProfile(
                baseUrl: cfg.ai.baseUrl,
                model: cfg.ai.model,
              ))
          .copyWith(apiKey: resolvedActiveKey);

      cfg = cfg.copyWith(
        ai: cfg.ai.copyWith(
          apiKey: resolvedActiveKey,
          providerProfiles: profiles,
        ),
      );
    } catch (e) {
      debugPrint('SecureStorage read fallback: $e');
    }

    return cfg;
  }

  Future<void> saveConfig(AppConfig cfg) async {
    final prefs = await SharedPreferences.getInstance();
    final providerKeyMap = <String, String>{};
    for (final entry in cfg.ai.providerProfiles.entries) {
      providerKeyMap[entry.key] = entry.value.apiKey;
    }
    providerKeyMap[cfg.ai.provider] = cfg.ai.apiKey;

    bool savedSecretsSecurely = false;
    try {
      await _secureStorage.write(
        key: _kSecretAccessCode,
        value: cfg.printer.accessCode,
      );
      await _secureStorage.write(
        key: _kSecretApiKey,
        value: cfg.ai.apiKey,
      );
      await _secureStorage.write(
        key: _kSecretProviderKeys,
        value: jsonEncode(providerKeyMap),
      );
      await _secureStorage.write(
        key: _kSecretRemoteToken,
        value: cfg.remote.accessToken,
      );
      await _secureStorage.write(
        key: _kSecretCloudToken,
        value: cfg.printer.cloudToken,
      );
      savedSecretsSecurely = true;
    } catch (e) {
      debugPrint('SecureStorage write fallback: $e');
    }

    final jsonMap = cfg.toJson(includeSecrets: !savedSecretsSecurely);
    await prefs.setString(_kConfigKey, jsonEncode(jsonMap));
  }

  Future<Directory> _historyDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/bambuguard_history');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<String> saveSnapshot(Uint8List jpeg, {required String trigger}) async {
    final dir = await _historyDir();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final file = File('${dir.path}/snap_${ts}_$trigger.jpg');
    await file.writeAsBytes(jpeg, flush: true);
    return file.path;
  }

  Future<List<InspectionRecord>> loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kHistoryKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        return list
            .whereType<Map<String, dynamic>>()
            .map(InspectionRecord.fromJson)
            .take(maxHistoryItems)
            .toList();
      }
    } catch (e) {
      debugPrint('Failed to decode history: $e');
    }
    return [];
  }

  Future<void> saveHistory(List<InspectionRecord> records) async {
    final trimmed = records.take(maxHistoryItems).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kHistoryKey,
      jsonEncode(trimmed.map((e) => e.toJson()).toList()),
    );

    // Clean up orphaned snapshot images
    try {
      final dir = await _historyDir();
      final keepPaths = trimmed
          .map((e) => e.imagePath)
          .where((p) => p.isNotEmpty)
          .toSet();
      await for (final entity in dir.list()) {
        if (entity is File &&
            entity.path.endsWith('.jpg') &&
            !keepPaths.contains(entity.path)) {
          await entity.delete();
        }
      }
    } catch (e) {
      debugPrint('History image cleanup warning: $e');
    }
  }

  Future<Map<String, dynamic>> getHistoryStats(int recordCount) async {
    try {
      final dir = await _historyDir();
      var count = 0;
      var totalBytes = 0;
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is File && entity.path.endsWith('.jpg')) {
            count++;
            totalBytes += await entity.length();
          }
        }
      }
      return {
        'history_dir': dir.path,
        'record_count': recordCount,
        'image_count': count,
        'size_mb': double.parse((totalBytes / 1024 / 1024).toStringAsFixed(2)),
      };
    } catch (_) {
      return {
        'history_dir': 'App 沙盒目录',
        'record_count': recordCount,
        'image_count': 0,
        'size_mb': 0.0,
      };
    }
  }

  Future<(int, double)> clearHistory() async {
    var removed = 0;
    var freedBytes = 0;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kHistoryKey);
    try {
      final dir = await _historyDir();
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is File && entity.path.endsWith('.jpg')) {
            freedBytes += await entity.length();
            removed++;
          }
        }
        await dir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('Failed to clear history dir: $e');
    }
    return (removed, double.parse((freedBytes / 1024 / 1024).toStringAsFixed(2)));
  }

  Future<(String, List<TempSample>)> loadTempHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kTempHistoryKey);
    if (raw == null || raw.isEmpty) return ('', const <TempSample>[]);
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return ('', const <TempSample>[]);
      final taskName = (decoded['task_name'] ?? '').toString();
      final rawPts = decoded['points'];
      final pts = <TempSample>[];
      if (rawPts is List) {
        for (final item in rawPts) {
          if (item is Map) {
            pts.add(
              TempSample(
                tsMs: (item['ts'] as num?)?.toInt() ?? 0,
                nozzle: (item['n'] as num?)?.toDouble() ?? 0,
                nozzleTarget: (item['nt'] as num?)?.toDouble() ?? 0,
                bed: (item['b'] as num?)?.toDouble() ?? 0,
                bedTarget: (item['bt'] as num?)?.toDouble() ?? 0,
              ),
            );
          }
        }
      }
      return (taskName, pts);
    } catch (_) {
      return ('', const <TempSample>[]);
    }
  }

  Future<void> saveTempHistory(String taskName, List<TempSample> points) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = {
        'task_name': taskName,
        'points': points
            .map(
              (p) => {
                'ts': p.tsMs,
                'n': double.parse(p.nozzle.toStringAsFixed(1)),
                'nt': double.parse(p.nozzleTarget.toStringAsFixed(1)),
                'b': double.parse(p.bed.toStringAsFixed(1)),
                'bt': double.parse(p.bedTarget.toStringAsFixed(1)),
              },
            )
            .toList(),
      };
      await prefs.setString(_kTempHistoryKey, jsonEncode(payload));
    } catch (e) {
      debugPrint('Failed to save temp history: $e');
    }
  }
}

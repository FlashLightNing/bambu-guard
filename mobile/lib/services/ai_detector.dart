import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/app_config.dart';
import '../models/inspection_record.dart';

/// Multimodal LLM spaghetti / print failure detector.
/// 1:1 port of app/ai_detector.py supporting Gemini and all OpenAI-compatible providers.
class AiDetector {
  static Map<String, dynamic> extractJson(String text) {
    var cleaned = text.trim();
    if (cleaned.startsWith('```')) {
      cleaned = cleaned.replaceFirst(RegExp(r'^```(?:json)?\s*'), '');
      cleaned = cleaned.replaceFirst(RegExp(r'\s*```$'), '');
    }
    try {
      final decoded = jsonDecode(cleaned);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}

    final match = RegExp(r'\{[\s\S]*\}').firstMatch(cleaned);
    if (match != null) {
      final decoded = jsonDecode(match.group(0)!);
      if (decoded is Map<String, dynamic>) return decoded;
    }
    final snippet = text.length > 200 ? text.substring(0, 200) : text;
    throw FormatException('无法解析模型返回的 JSON: $snippet');
  }

  static Future<InspectionResult> analyzeFrame(
    Uint8List jpegBytes,
    AIConfig cfg, {
    String contextNote = '',
    http.Client? httpClient,
  }) async {
    final sw = Stopwatch()..start();
    final provider = cfg.provider;
    final model = cfg.effectiveModel;
    final baseUrl = cfg.effectiveBaseUrl;
    final apiKey = cfg.apiKey.trim();

    var prompt = (cfg.systemPrompt.trim().isNotEmpty
            ? cfg.systemPrompt
            : kDefaultSystemPrompt)
        .trim();
    if (contextNote.isNotEmpty) {
      prompt = '$prompt\n\n当前打印机状态参考：$contextNote';
    }

    if (model.isEmpty) {
      return InspectionResult(
        status: 'error',
        confidence: 0.0,
        issueType: 'config',
        reason: '未配置模型名称',
        model: '',
        provider: provider,
        latencyMs: 0,
      );
    }

    if (provider != 'ollama' && apiKey.isEmpty) {
      return InspectionResult(
        status: 'error',
        confidence: 0.0,
        issueType: 'config',
        reason: '请先在「设置 → 视觉大模型」填写 ${cfg.preset.label} 的 API Key',
        model: model,
        provider: provider,
        latencyMs: 0,
      );
    }

    final b64Img = base64Encode(jpegBytes);
    final client = httpClient ?? http.Client();
    final shouldClose = httpClient == null;

    try {
      final rawText = provider == 'gemini'
          ? await _callGemini(client, baseUrl, apiKey, model, prompt, b64Img)
          : await _callOpenAiCompat(
              client,
              baseUrl,
              apiKey,
              model,
              prompt,
              b64Img,
            );

      final parsed = extractJson(rawText);
      var status = (parsed['status'] ?? 'warning').toString().toLowerCase().trim();
      if (status != 'ok' && status != 'warning' && status != 'spaghetti') {
        status = 'warning';
      }
      final conf = ((parsed['confidence'] as num?)?.toDouble() ?? 0.5)
          .clamp(0.0, 1.0);
      final issueType = (parsed['issue_type'] ?? 'none').toString().trim();
      final reason = (parsed['reason'] ?? '模型未返回描述').toString().trim();

      return InspectionResult(
        status: status,
        confidence: double.parse(conf.toStringAsFixed(2)),
        issueType: issueType,
        reason: reason,
        model: model,
        provider: provider,
        latencyMs: sw.elapsedMilliseconds,
        rawText: rawText.length > 500 ? rawText.substring(0, 500) : rawText,
      );
    } on _ApiHttpException catch (e) {
      return InspectionResult(
        status: 'error',
        confidence: 0.0,
        issueType: 'http_error',
        reason: 'API 请求失败 (${e.statusCode}): ${e.body}',
        model: model,
        provider: provider,
        latencyMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      return InspectionResult(
        status: 'error',
        confidence: 0.0,
        issueType: 'exception',
        reason: '调用异常: $e',
        model: model,
        provider: provider,
        latencyMs: sw.elapsedMilliseconds,
      );
    } finally {
      if (shouldClose) client.close();
    }
  }

  static Future<String> _callGemini(
    http.Client client,
    String baseUrl,
    String apiKey,
    String model,
    String prompt,
    String b64Img,
  ) async {
    final uri = Uri.parse('$baseUrl/models/$model:generateContent')
        .replace(queryParameters: {'key': apiKey});
    final payload = {
      'contents': [
        {
          'parts': [
            {'text': prompt},
            {
              'inline_data': {'mime_type': 'image/jpeg', 'data': b64Img}
            },
          ]
        }
      ],
      'generationConfig': {
        'temperature': 0.1,
        'responseMimeType': 'application/json',
      },
    };

    final resp = await client
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 45));

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw _ApiHttpException(resp.statusCode, _snippet(resp.body));
    }

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final candidates = data['candidates'] as List?;
    if (candidates == null || candidates.isEmpty) {
      throw FormatException('Gemini 未返回候选结果');
    }
    final content = candidates.first['content'] as Map<String, dynamic>?;
    final parts = content?['parts'] as List? ?? const [];
    return parts
        .whereType<Map<String, dynamic>>()
        .map((p) => (p['text'] ?? '').toString())
        .join()
        .trim();
  }

  static Future<String> _callOpenAiCompat(
    http.Client client,
    String baseUrl,
    String apiKey,
    String model,
    String prompt,
    String b64Img,
  ) async {
    if (baseUrl.isEmpty) {
      throw const FormatException('自定义接口必须填写 Base URL');
    }
    final uri = Uri.parse('$baseUrl/chat/completions');
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (apiKey.isNotEmpty) {
      headers['Authorization'] = 'Bearer $apiKey';
    }
    final payload = {
      'model': model,
      'temperature': 0.1,
      'max_tokens': 300,
      'messages': [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': prompt},
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/jpeg;base64,$b64Img',
                'detail': 'low',
              },
            },
          ],
        }
      ],
    };

    final resp = await client
        .post(uri, headers: headers, body: jsonEncode(payload))
        .timeout(const Duration(seconds: 45));

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw _ApiHttpException(resp.statusCode, _snippet(resp.body));
    }

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final choices = data['choices'] as List?;
    if (choices == null || choices.isEmpty) {
      throw FormatException('模型未返回 choices');
    }
    final message = choices.first['message'] as Map<String, dynamic>?;
    final content = message?['content'];
    if (content is List) {
      return content
          .whereType<Map<String, dynamic>>()
          .map((c) => (c['text'] ?? '').toString())
          .join()
          .trim();
    }
    return (content ?? '').toString().trim();
  }

  static String _snippet(String body) =>
      body.length > 240 ? body.substring(0, 240) : body;

  /// Queries the provider's official models endpoint (Gemini / OpenAI-compatible / Ollama).
  static Future<(bool, List<String>, String)> fetchModels({
    required String provider,
    required String apiKey,
    String baseUrl = '',
    http.Client? httpClient,
  }) async {
    final preset = kProviderPresets[provider] ?? kProviderPresets['custom']!;
    final effBase = (baseUrl.trim().isNotEmpty ? baseUrl.trim() : preset.baseUrl)
        .replaceAll(RegExp(r'/+$'), '');
    final suggested = List<String>.from(preset.suggestedModels);
    final key = apiKey.trim();

    if (effBase.isEmpty) {
      return (false, suggested, '请先填写 Base URL');
    }
    if (provider != 'ollama' && key.isEmpty) {
      return (false, suggested, '请先填写 ${preset.label} 的 API Key 后再拉取列表');
    }

    final client = httpClient ?? http.Client();
    final shouldClose = httpClient == null;

    try {
      if (provider == 'gemini') {
        final uri = Uri.parse('$effBase/models')
            .replace(queryParameters: {'key': key, 'pageSize': '200'});
        final resp = await client.get(uri).timeout(const Duration(seconds: 20));
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          return (
            false,
            suggested,
            '拉取失败 (${resp.statusCode}): ${_snippet(resp.body)}',
          );
        }
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final rawList = data['models'] as List? ?? const [];
        final models = <String>[];
        for (final item in rawList) {
          if (item is! Map) continue;
          final methods = item['supportedGenerationMethods'];
          if (methods is List &&
              methods.isNotEmpty &&
              !methods.contains('generateContent')) {
            continue;
          }
          var name = (item['name'] ?? '').toString();
          if (name.startsWith('models/')) {
            name = name.substring('models/'.length);
          }
          if (name.isNotEmpty && !name.toLowerCase().contains('embedding')) {
            models.add(name);
          }
        }
        models.sort((a, b) {
          final aGem = a.startsWith('gemini-') ? 0 : 1;
          final bGem = b.startsWith('gemini-') ? 0 : 1;
          if (aGem != bGem) return aGem.compareTo(bGem);
          return a.compareTo(b);
        });
        return (
          true,
          _dedup([...models, ...suggested]),
          '已拉取 ${models.length} 个模型',
        );
      }

      // OpenAI-compatible GET /models
      final headers = <String, String>{};
      if (key.isNotEmpty) {
        headers['Authorization'] = 'Bearer $key';
      }
      try {
        final resp = await client
            .get(Uri.parse('$effBase/models'), headers: headers)
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          final decoded = jsonDecode(resp.body);
          final rawList = decoded is Map ? decoded['data'] : decoded;
          final models = <String>[];
          if (rawList is List) {
            for (final item in rawList) {
              if (item is Map && item['id'] != null) {
                models.add(item['id'].toString());
              }
            }
          }
          if (models.isNotEmpty) {
            models.sort();
            return (true, _dedup(models), '已拉取 ${models.length} 个模型');
          }
        } else if (provider != 'ollama') {
          return (
            false,
            suggested,
            '拉取失败 (${resp.statusCode}): ${_snippet(resp.body)}',
          );
        }
      } catch (e) {
        if (provider != 'ollama') {
          return (false, suggested, '拉取失败: $e');
        }
      }

      // Ollama native fallback GET /api/tags
      if (provider == 'ollama') {
        final root = effBase.endsWith('/v1')
            ? effBase.substring(0, effBase.length - 3)
            : effBase;
        final resp = await client
            .get(Uri.parse('$root/api/tags'))
            .timeout(const Duration(seconds: 15));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
          final models = (decoded['models'] as List? ?? const [])
              .whereType<Map>()
              .map((m) => (m['name'] ?? '').toString())
              .where((s) => s.isNotEmpty)
              .toList();
          return (
            true,
            _dedup([...models, ...suggested]),
            '已拉取本地 Ollama ${models.length} 个模型',
          );
        }
      }

      return (false, suggested, '未获取到在线列表，已显示默认推荐模型');
    } catch (e) {
      return (false, suggested, '拉取失败: $e');
    } finally {
      if (shouldClose) client.close();
    }
  }

  static List<String> _dedup(List<String> list) {
    final seen = <String>{};
    final out = <String>[];
    for (final item in list) {
      final s = item.trim();
      if (s.isNotEmpty && seen.add(s)) out.add(s);
    }
    return out;
  }
}

class _ApiHttpException implements Exception {
  _ApiHttpException(this.statusCode, this.body);
  final int statusCode;
  final String body;
}

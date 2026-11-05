import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/ai_models.dart';
import '../models/json_helpers.dart';
import '../models/message_models.dart';

final class AiException implements Exception {
  const AiException(this.message);
  final String message;

  @override
  String toString() => 'AI 助手：$message';
}

/// Minimal client for OpenAI-compatible `/chat/completions` and
/// `/images/generations`. Requests go straight from this device to the
/// provider the user configured; they never pass through the MyWechat server.
final class AiClient {
  AiClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  final http.Client _http;

  static const Duration _chatTimeout = Duration(seconds: 60);
  static const Duration _imageTimeout = Duration(seconds: 120);
  static const int _maxImageBytes = 20 * 1024 * 1024;

  /// Only HTTPS, except plain HTTP to this machine or a private LAN address
  /// (for a local Ollama). Keeps API keys off the open network in cleartext.
  static String? validateBaseUrl(String value) {
    final Uri? uri = Uri.tryParse(value.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return '请输入完整地址，例如 https://api.openai.com/v1';
    }
    if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) {
      return '地址不能包含查询参数、片段或账号信息';
    }
    if (uri.scheme == 'https') {
      return null;
    }
    if (uri.scheme == 'http' && _isLocalHost(uri.host)) {
      return null;
    }
    return '只允许 https 地址；http 仅限本机或局域网（如 Ollama）';
  }

  static bool _isLocalHost(String host) {
    if (host == 'localhost' || host == '127.0.0.1' || host == '::1') {
      return true;
    }
    final List<int>? octets = _ipv4(host);
    if (octets == null) {
      return false;
    }
    return octets[0] == 10 ||
        (octets[0] == 192 && octets[1] == 168) ||
        (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31);
  }

  static List<int>? _ipv4(String host) {
    final List<String> parts = host.split('.');
    if (parts.length != 4) {
      return null;
    }
    final List<int> values = <int>[];
    for (final String part in parts) {
      final int? value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) {
        return null;
      }
      values.add(value);
    }
    return values;
  }

  Future<String> chat({
    required AiSettings settings,
    required List<({String role, String content})> messages,
    double temperature = 0.7,
  }) async {
    final JsonMap json = await _postJson(
      settings: settings,
      path: '/chat/completions',
      timeout: _chatTimeout,
      body: <String, dynamic>{
        'model': settings.chatModel.trim(),
        'messages': messages
            .map(
              (({String role, String content}) message) => <String, dynamic>{
                'role': message.role,
                'content': message.content,
              },
            )
            .toList(growable: false),
        'temperature': temperature,
        'stream': false,
      },
    );
    final Object? choices = json['choices'];
    if (choices is! List<Object?> || choices.isEmpty) {
      throw const AiException('模型没有返回内容');
    }
    final JsonMap first = requireJsonMap(choices.first, 'choices[0]');
    final JsonMap message = requireJsonMap(first['message'], 'message');
    final Object? content = message['content'];
    if (content is! String || content.trim().isEmpty) {
      throw const AiException('模型没有返回文字内容');
    }
    return content.trim();
  }

  /// Returns raw image bytes (PNG/JPEG/WebP/GIF). Handles both `b64_json`
  /// and `url` responses because providers differ.
  Future<Uint8List> generateImage({
    required AiSettings settings,
    required String prompt,
  }) async {
    if (!settings.imageConfigured) {
      throw const AiException('尚未设置图片模型');
    }
    final JsonMap json = await _postJson(
      settings: settings,
      path: '/images/generations',
      timeout: _imageTimeout,
      body: <String, dynamic>{
        'model': settings.imageModel.trim(),
        'prompt': prompt,
        'n': 1,
        'size': '1024x1024',
      },
    );
    final Object? data = json['data'];
    if (data is! List<Object?> || data.isEmpty) {
      throw const AiException('图片接口没有返回结果');
    }
    final JsonMap first = requireJsonMap(data.first, 'data[0]');
    final Object? b64 = first['b64_json'];
    Uint8List bytes;
    if (b64 is String && b64.isNotEmpty) {
      try {
        bytes = base64Decode(b64);
      } on FormatException {
        throw const AiException('图片数据格式无效');
      }
    } else if (first['url'] case final String url when url.isNotEmpty) {
      bytes = await _download(url);
    } else {
      throw const AiException('图片接口没有返回图片数据');
    }
    if (bytes.length > _maxImageBytes) {
      throw const AiException('生成的图片过大');
    }
    if (sniffImageMimeType(bytes) == null) {
      throw const AiException('返回的数据不是可识别的图片');
    }
    return bytes;
  }

  Future<Uint8List> _download(String url) async {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https') {
      throw const AiException('图片下载地址必须是 https');
    }
    try {
      final http.Response response =
          await _http.get(uri).timeout(_imageTimeout);
      if (response.statusCode != 200) {
        throw AiException('下载生成的图片失败（${response.statusCode}）');
      }
      return response.bodyBytes;
    } on AiException {
      rethrow;
    } on Object catch (error) {
      throw AiException(_networkHint(error));
    }
  }

  Future<JsonMap> _postJson({
    required AiSettings settings,
    required String path,
    required Duration timeout,
    required JsonMap body,
  }) async {
    final String? invalid = validateBaseUrl(settings.baseUrl);
    if (invalid != null) {
      throw AiException(invalid);
    }
    String base = settings.baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    final Uri uri = Uri.parse('$base$path');
    final String apiKey = settings.apiKey.trim();
    http.Response response;
    try {
      response = await _http
          .post(
            uri,
            headers: <String, String>{
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const AiException('请求超时，请稍后重试');
    } on Object catch (error) {
      throw AiException(_networkHint(error));
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AiException(_statusMessage(response));
    }
    try {
      return requireJsonMap(jsonDecode(utf8.decode(response.bodyBytes)));
    } on Object {
      throw const AiException('服务返回的不是有效 JSON');
    }
  }

  static String _statusMessage(http.Response response) {
    String detail = '';
    try {
      final JsonMap json = requireJsonMap(jsonDecode(utf8.decode(response.bodyBytes)));
      final Object? error = json['error'];
      if (error is Map<Object?, Object?> && error['message'] is String) {
        detail = error['message']! as String;
      } else if (json['message'] is String) {
        detail = json['message']! as String;
      }
    } on Object {
      // Fall back to the status-only message.
    }
    if (detail.length > 200) {
      detail = '${detail.substring(0, 200)}…';
    }
    final String prefix = switch (response.statusCode) {
      400 => '请求被拒绝（模型名称或参数可能不正确）',
      401 || 403 => 'API Key 无效或没有权限',
      404 => '接口地址或模型不存在',
      429 => '额度不足或请求过于频繁',
      >= 500 => 'AI 服务暂时不可用',
      _ => '请求失败（${response.statusCode}）',
    };
    return detail.isEmpty ? prefix : '$prefix：$detail';
  }

  static String _networkHint(Object error) => kIsWeb
      ? '无法连接 AI 服务。网页版要求该服务允许浏览器跨域访问（CORS）；'
          '不支持时请改用手机或桌面客户端。'
      : '无法连接 AI 服务：$error';

  void dispose() => _http.close();
}

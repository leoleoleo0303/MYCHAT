import 'dart:convert';

import 'json_helpers.dart';

/// Built-in starting points for OpenAI-compatible providers. Every field is
/// editable in settings because model names change often.
final class AiProviderPreset {
  const AiProviderPreset({
    required this.id,
    required this.label,
    required this.baseUrl,
    required this.chatModel,
    this.imageModel = '',
    this.requiresApiKey = true,
    this.note = '',
  });

  final String id;
  final String label;
  final String baseUrl;
  final String chatModel;

  /// Empty when the provider has no OpenAI-compatible image endpoint.
  final String imageModel;
  final bool requiresApiKey;
  final String note;

  static const List<AiProviderPreset> all = <AiProviderPreset>[
    AiProviderPreset(
      id: 'openai',
      label: 'OpenAI',
      baseUrl: 'https://api.openai.com/v1',
      chatModel: 'gpt-4o-mini',
      imageModel: 'gpt-image-1',
    ),
    AiProviderPreset(
      id: 'deepseek',
      label: 'DeepSeek',
      baseUrl: 'https://api.deepseek.com/v1',
      chatModel: 'deepseek-chat',
      note: '不提供图片生成',
    ),
    AiProviderPreset(
      id: 'qwen',
      label: '通义千问（阿里云百炼）',
      baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
      chatModel: 'qwen-plus',
      note: '兼容模式不含图片生成',
    ),
    AiProviderPreset(
      id: 'kimi',
      label: 'Kimi（月之暗面）',
      baseUrl: 'https://api.moonshot.cn/v1',
      chatModel: 'moonshot-v1-8k',
      note: '不提供图片生成',
    ),
    AiProviderPreset(
      id: 'zhipu',
      label: '智谱 GLM',
      baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
      chatModel: 'glm-4-flash',
      imageModel: 'cogview-3-flash',
    ),
    AiProviderPreset(
      id: 'ollama',
      label: 'Ollama（本机）',
      baseUrl: 'http://localhost:11434/v1',
      chatModel: 'qwen2.5:7b',
      requiresApiKey: false,
      note: '需先在本机运行 ollama serve；网页版需设置 OLLAMA_ORIGINS',
    ),
    AiProviderPreset(
      id: 'custom',
      label: '自定义（OpenAI 兼容）',
      baseUrl: '',
      chatModel: '',
      requiresApiKey: false,
    ),
  ];

  static AiProviderPreset byId(String id) => all.firstWhere(
        (AiProviderPreset preset) => preset.id == id,
        orElse: () => all.last,
      );
}

/// Account-wide assistant settings. Stored only in this device's secure
/// storage; the API key never reaches the MYChat server.
final class AiSettings {
  const AiSettings({
    this.enabled = false,
    this.paused = false,
    this.providerId = 'openai',
    this.baseUrl = 'https://api.openai.com/v1',
    this.apiKey = '',
    this.chatModel = 'gpt-4o-mini',
    this.imageModel = '',
    this.persona = defaultPersona,
    this.maxAutoRepliesPerMinute = 3,
    this.contextMessages = 12,
  });

  factory AiSettings.fromJson(JsonMap json) => AiSettings(
        enabled: json['enabled'] == true,
        paused: json['paused'] == true,
        providerId: optionalString(json, 'providerId') ?? 'custom',
        baseUrl: optionalString(json, 'baseUrl') ?? '',
        apiKey: optionalString(json, 'apiKey') ?? '',
        chatModel: optionalString(json, 'chatModel') ?? '',
        imageModel: optionalString(json, 'imageModel') ?? '',
        persona: optionalString(json, 'persona') ?? defaultPersona,
        maxAutoRepliesPerMinute:
            (optionalInt(json, 'maxAutoRepliesPerMinute') ?? 3).clamp(1, 10),
        contextMessages: (optionalInt(json, 'contextMessages') ?? 12).clamp(4, 40),
      );

  static const String defaultPersona =
      '用我的口吻回复，语气自然、友好、简短，像真人聊天一样，不要说自己是 AI。'
      '不确定或涉及金钱、隐私、承诺的事情，先礼貌地说稍后确认。';

  final bool enabled;

  /// One-tap stop for every automatic action (auto-send, drafts, intents).
  final bool paused;
  final String providerId;
  final String baseUrl;
  final String apiKey;
  final String chatModel;
  final String imageModel;
  final String persona;
  final int maxAutoRepliesPerMinute;
  final int contextMessages;

  bool get chatConfigured =>
      baseUrl.trim().isNotEmpty && chatModel.trim().isNotEmpty;
  bool get imageConfigured => chatConfigured && imageModel.trim().isNotEmpty;

  /// Enough to start a direct AI chat: an endpoint, a model, and a key when
  /// the provider needs one.
  bool get chatReady =>
      chatConfigured &&
      (apiKey.trim().isNotEmpty || !AiProviderPreset.byId(providerId).requiresApiKey);

  /// True when automatic work (intents, drafts, auto-send) may run.
  bool get active => enabled && !paused && chatConfigured;

  AiSettings copyWith({
    bool? enabled,
    bool? paused,
    String? providerId,
    String? baseUrl,
    String? apiKey,
    String? chatModel,
    String? imageModel,
    String? persona,
    int? maxAutoRepliesPerMinute,
    int? contextMessages,
  }) =>
      AiSettings(
        enabled: enabled ?? this.enabled,
        paused: paused ?? this.paused,
        providerId: providerId ?? this.providerId,
        baseUrl: baseUrl ?? this.baseUrl,
        apiKey: apiKey ?? this.apiKey,
        chatModel: chatModel ?? this.chatModel,
        imageModel: imageModel ?? this.imageModel,
        persona: persona ?? this.persona,
        maxAutoRepliesPerMinute:
            maxAutoRepliesPerMinute ?? this.maxAutoRepliesPerMinute,
        contextMessages: contextMessages ?? this.contextMessages,
      );

  /// Parses a pasted provider configuration: this app's exported JSON,
  /// OpenAI-style JSON (`base_url`/`api_key`/`model`), or `KEY=VALUE` lines
  /// such as `OPENAI_BASE_URL=... OPENAI_API_KEY=... OPENAI_MODEL=...`.
  /// Returns a copy of [this] with the recognised fields replaced.
  AiSettings importFrom(String source) {
    final String text = source.trim();
    if (text.isEmpty) {
      throw const FormatException('内容为空');
    }
    final Map<String, String> fields = <String, String>{};
    if (text.startsWith('{')) {
      final Object? decoded = jsonDecode(text);
      if (decoded is! Map) {
        throw const FormatException('不是 JSON 对象');
      }
      decoded.forEach((Object? key, Object? value) {
        if (key is String && value != null && value is! Map && value is! List) {
          fields[key.toLowerCase()] = value.toString();
        }
      });
    } else {
      for (final String raw in text.split(RegExp(r'[\r\n]+|\s+(?=[A-Za-z_]+\s*[=:])'))) {
        final String line = raw.trim().replaceFirst(RegExp(r'^export\s+'), '');
        final int sep = line.indexOf(RegExp(r'[=:]'));
        if (line.isEmpty || line.startsWith('#') || sep <= 0) {
          continue;
        }
        final String value = line.substring(sep + 1).trim().replaceAll(RegExp(r'''^["']|["']$'''), '');
        fields[line.substring(0, sep).trim().toLowerCase()] = value;
      }
    }
    // Exact names win over prefixed ones (OPENAI_API_KEY), and keys are
    // tried in priority order, so `image_model` never fills the chat model.
    String? pick(List<String> keys, {List<String> exclude = const <String>[]}) {
      for (final String key in keys) {
        final String? value = fields[key];
        if (value != null) {
          return value.trim();
        }
      }
      for (final String key in keys) {
        for (final MapEntry<String, String> entry in fields.entries) {
          if (entry.key.endsWith('_$key') &&
              !exclude.any((String word) => entry.key.contains(word))) {
            return entry.value.trim();
          }
        }
      }
      return null;
    }

    final String? baseUrl = pick(<String>['baseurl', 'base_url', 'api_base', 'endpoint', 'url']);
    final String? apiKey = pick(<String>['apikey', 'api_key', 'key', 'token']);
    final String? chatModel = pick(
      <String>['chatmodel', 'chat_model', 'model'],
      exclude: <String>['image', 'embed'],
    );
    final String? imageModel = pick(<String>['imagemodel', 'image_model']);
    final String? persona = pick(<String>['persona', 'system_prompt']);
    if (baseUrl == null && apiKey == null && chatModel == null) {
      throw const FormatException('没有找到 baseUrl / apiKey / model 字段');
    }
    if (baseUrl != null) {
      final Uri? uri = Uri.tryParse(baseUrl);
      if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
        throw FormatException('接口地址无效：$baseUrl');
      }
    }
    String providerId = 'custom';
    for (final AiProviderPreset preset in AiProviderPreset.all) {
      if (baseUrl != null && preset.baseUrl.isNotEmpty && baseUrl.startsWith(preset.baseUrl)) {
        providerId = preset.id;
      }
    }
    return copyWith(
      // Keep the current provider when only the key or model was pasted.
      providerId: baseUrl == null ? null : providerId,
      baseUrl: baseUrl?.replaceFirst(RegExp(r'/+$'), ''),
      apiKey: apiKey,
      chatModel: chatModel,
      imageModel: imageModel,
      persona: persona,
    );
  }

  /// Shareable configuration. The API key is included only on request.
  String exportJson({bool includeKey = false}) =>
      const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        'providerId': providerId,
        'baseUrl': baseUrl,
        if (includeKey) 'apiKey': apiKey,
        'chatModel': chatModel,
        'imageModel': imageModel,
        'persona': persona,
      });

  JsonMap toJson() => <String, dynamic>{
        'enabled': enabled,
        'paused': paused,
        'providerId': providerId,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'chatModel': chatModel,
        'imageModel': imageModel,
        'persona': persona,
        'maxAutoRepliesPerMinute': maxAutoRepliesPerMinute,
        'contextMessages': contextMessages,
      };
}

enum AiReplyMode {
  off('off', '关闭'),
  review('review', '审核后发送'),
  auto('auto', '自动发送');

  const AiReplyMode(this.wireValue, this.label);
  final String wireValue;
  final String label;

  static AiReplyMode fromWire(String? value) => switch (value) {
        'review' => AiReplyMode.review,
        'auto' => AiReplyMode.auto,
        _ => AiReplyMode.off,
      };
}

/// Per-conversation assistant switches; everything defaults to off.
final class ConversationAiSettings {
  const ConversationAiSettings({
    this.mode = AiReplyMode.off,
    this.intentNotes = false,
    this.allowImages = false,
    this.allowMedia = false,
  });

  factory ConversationAiSettings.fromJson(JsonMap json) =>
      ConversationAiSettings(
        mode: AiReplyMode.fromWire(optionalString(json, 'mode')),
        intentNotes: json['intentNotes'] == true,
        allowImages: json['allowImages'] == true,
        allowMedia: json['allowMedia'] == true,
      );

  final AiReplyMode mode;
  final bool intentNotes;

  /// The assistant may attach an AI-generated image to a reply.
  final bool allowImages;

  /// The assistant may pick an item from the media library.
  final bool allowMedia;

  bool get anyEnabled => mode != AiReplyMode.off || intentNotes;

  ConversationAiSettings copyWith({
    AiReplyMode? mode,
    bool? intentNotes,
    bool? allowImages,
    bool? allowMedia,
  }) =>
      ConversationAiSettings(
        mode: mode ?? this.mode,
        intentNotes: intentNotes ?? this.intentNotes,
        allowImages: allowImages ?? this.allowImages,
        allowMedia: allowMedia ?? this.allowMedia,
      );

  JsonMap toJson() => <String, dynamic>{
        'mode': mode.wireValue,
        'intentNotes': intentNotes,
        'allowImages': allowImages,
        'allowMedia': allowMedia,
      };
}

enum MediaKind {
  image('image', '图片'),
  video('video', '视频');

  const MediaKind(this.wireValue, this.label);
  final String wireValue;
  final String label;

  static MediaKind fromWire(String value) =>
      value == 'video' ? MediaKind.video : MediaKind.image;
}

/// An image or video the user pre-approved for the assistant to send. The
/// description is what the model sees; it never sees the media itself.
final class MediaLibraryItem {
  const MediaLibraryItem({
    required this.id,
    required this.kind,
    required this.name,
    required this.mimeType,
    required this.description,
    required this.size,
    required this.createdAt,
  });

  factory MediaLibraryItem.fromJson(JsonMap json) => MediaLibraryItem(
        id: requireString(json, 'id'),
        kind: MediaKind.fromWire(requireString(json, 'kind')),
        name: requireString(json, 'name'),
        mimeType: requireString(json, 'mimeType'),
        description: requireString(json, 'description'),
        size: requireInt(json, 'size'),
        createdAt: requireDateTime(json, 'createdAt'),
      );

  final String id;
  final MediaKind kind;
  final String name;
  final String mimeType;
  final String description;
  final int size;
  final DateTime createdAt;

  MediaLibraryItem copyWith({String? description}) => MediaLibraryItem(
        id: id,
        kind: kind,
        name: name,
        mimeType: mimeType,
        description: description ?? this.description,
        size: size,
        createdAt: createdAt,
      );

  JsonMap toJson() => <String, dynamic>{
        'id': id,
        'kind': kind.wireValue,
        'name': name,
        'mimeType': mimeType,
        'description': description,
        'size': size,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };
}

/// One message in the direct "AI 助手" chat.
final class AiChatTurn {
  const AiChatTurn({
    required this.role,
    required this.content,
    required this.at,
    this.failed = false,
  });

  factory AiChatTurn.fromJson(JsonMap json) => AiChatTurn(
        role: requireString(json, 'role') == 'assistant' ? 'assistant' : 'user',
        content: requireString(json, 'content'),
        at: requireDateTime(json, 'at'),
        failed: json['failed'] == true,
      );

  /// `user` or `assistant`.
  final String role;
  final String content;
  final DateTime at;

  /// An error notice shown in the chat; never sent back to the model.
  final bool failed;

  bool get mine => role == 'user';

  JsonMap toJson() => <String, dynamic>{
        'role': role,
        'content': content,
        'at': at.toUtc().toIso8601String(),
        if (failed) 'failed': true,
      };
}

/// A reply the assistant prepared and is waiting for the user to review.
final class AiDraft {
  const AiDraft({
    required this.conversationId,
    required this.sourceMessageId,
    required this.text,
    required this.createdAt,
    this.imagePrompt,
    this.mediaId,
    this.notice,
  });

  final String conversationId;
  final String? sourceMessageId;
  final String text;
  final String? imagePrompt;
  final String? mediaId;

  /// Why this is a draft instead of an auto-sent reply, if it was downgraded.
  final String? notice;
  final DateTime createdAt;

  bool get isEmpty =>
      text.trim().isEmpty && imagePrompt == null && mediaId == null;
}

/// Parsed model output for one assist call.
final class AiAssistResult {
  const AiAssistResult({this.intent, this.reply, this.imagePrompt, this.mediaId});

  final String? intent;
  final String? reply;
  final String? imagePrompt;
  final String? mediaId;
}

/// One line of conversation context sent to the model.
final class AiTranscriptLine {
  const AiTranscriptLine({
    required this.mine,
    required this.speaker,
    required this.content,
  });

  final bool mine;
  final String speaker;
  final String content;
}

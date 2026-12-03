import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:uuid/uuid.dart';

import '../config/app_config.dart';
import '../models/auth_models.dart';
import '../models/circle_models.dart';
import '../models/json_helpers.dart';
import '../models/message_models.dart';
import '../models/user_models.dart';
import 'api_client.dart';
import 'cipher_codec.dart';
import 'e2ee_service.dart';
import 'message_archive.dart';
import 'secure_storage_service.dart';

final class MessageService {
  MessageService({
    required ApiClient api,
    required SecureStorageService storage,
    required E2eeService e2ee,
  })  : _api = api,
        _storage = storage,
        _e2ee = e2ee;

  final ApiClient _api;
  final SecureStorageService _storage;
  final E2eeService _e2ee;
  final Uuid _uuid = const Uuid();

  /// Encrypted local copy of what this device decrypts; set while signed in.
  MessageArchive? archive;

  // Decrypted media for inline previews, newest last. Bounded so a long chat
  // full of photos cannot exhaust memory.
  static const int _cacheBudgetBytes = 64 * 1024 * 1024;
  final Map<String, Uint8List> _decryptedFiles = <String, Uint8List>{};
  final Map<String, Future<Uint8List>> _inFlight = <String, Future<Uint8List>>{};
  int _cachedBytes = 0;

  /// [ai] marks text written by the user's AI assistant. The marker is inside
  /// the signed ciphertext, so recipients can trust it came from the sender.
  Future<MessageView> sendText({
    required String conversationId,
    required String text,
    bool ai = false,
    ReplyReference? reply,
  }) async {
    final Uint8List encoded = Uint8List.fromList(utf8.encode(text));
    if (encoded.isEmpty) {
      throw const FormatException('消息不能为空');
    }
    if (encoded.length > AppConfig.maxTextUtf8Bytes) {
      throw const FormatException('文字消息 UTF-8 编码后不能超过 16 KiB');
    }
    final JsonMap payload = <String, dynamic>{
      'v': 1,
      'type': 'text',
      'text': text,
      'sentAt': DateTime.now().toUtc().toIso8601String(),
      if (ai) 'ai': true,
      if (reply != null) 'reply': reply.toJson(),
    };
    return _sendPayload(
      conversationId: conversationId,
      kind: MessageKind.text,
      payload: payload,
    );
  }

  /// Shares a point. It uses the TEXT wire kind, so the server only sees an
  /// ordinary encrypted message.
  Future<MessageView> sendLocation({
    required String conversationId,
    required double latitude,
    required double longitude,
    double? accuracyMeters,
    String? label,
  }) {
    final String? trimmed = label?.trim();
    final LocationPayload location = LocationPayload(
      latitude: latitude,
      longitude: longitude,
      accuracyMeters: accuracyMeters,
      label: trimmed == null || trimmed.isEmpty
          ? null
          : trimmed.substring(
              0,
              trimmed.length.clamp(0, LocationPayload.maxLabelLength),
            ),
      sentAt: DateTime.now().toUtc(),
    );
    return _sendPayload(
      conversationId: conversationId,
      kind: MessageKind.text,
      payload: location.toJson(),
    );
  }

  /// Withdraws one of the caller's messages (within [MessageView.recallWindow]).
  Future<RecallResult> recall(String messageId) async {
    final RecallResult result = await _api.recallMessage(messageId);
    unawaited(
      archive?.markRecalled(result.conversationId, result.id, result.recalledAt),
    );
    return result;
  }

  /// Sends [plainText] encoded with [scheme]; both sides see the encoded form
  /// until they decode it.
  Future<MessageView> sendCipher({
    required String conversationId,
    required CipherScheme scheme,
    required String plainText,
    String? password,
    String? hint,
  }) async {
    if (plainText.trim().isEmpty) {
      throw const FormatException('消息不能为空');
    }
    final String data = await CipherCodec.encode(scheme, plainText, password: password);
    final CipherPayload payload = CipherPayload(
      scheme: scheme.wire,
      data: data,
      hint: hint,
      sentAt: DateTime.now().toUtc(),
    );
    if (utf8.encode(jsonEncode(payload.toJson())).length > 64 * 1024) {
      throw const FormatException('密文过长');
    }
    return _sendPayload(
      conversationId: conversationId,
      kind: MessageKind.text,
      payload: payload.toJson(),
    );
  }

  /// Re-encrypts an own text message with [newText] for every active device.
  /// The quote (if any) is kept; the original clientMessageId is reused so
  /// the signature still binds to the same message.
  Future<MessageView> editText({
    required MessageView message,
    required DecryptedMessage original,
    required String newText,
  }) async {
    final Uint8List encoded = Uint8List.fromList(utf8.encode(newText));
    if (newText.trim().isEmpty) {
      throw const FormatException('消息不能为空');
    }
    if (encoded.length > AppConfig.maxTextUtf8Bytes) {
      throw const FormatException('文字消息 UTF-8 编码后不能超过 16 KiB');
    }
    final ({SessionData session, DeviceIdentity identity}) context =
        await _currentCryptoContext();
    final JsonMap payload = <String, dynamic>{
      'v': 1,
      'type': 'text',
      'text': newText,
      'sentAt': DateTime.now().toUtc().toIso8601String(),
      if (original.ai) 'ai': true,
      if (original.reply != null) 'reply': original.reply!.toJson(),
    };
    for (int attempt = 0; attempt < 2; attempt += 1) {
      final List<DeviceBundle> devices =
          await _api.getConversationDevices(message.conversationId);
      final SendMessageRequest request = await _e2ee.encryptMessage(
        clientMessageId: message.clientMessageId,
        conversationId: message.conversationId,
        senderDeviceId: context.session.device.id,
        kind: MessageKind.text,
        plaintext: payload,
        recipients: devices,
        identity: context.identity,
      );
      try {
        return await _api.editMessage(message.id, request);
      } on ApiException catch (error) {
        if (attempt == 0 && error.isEnvelopeRace) {
          continue;
        }
        rethrow;
      }
    }
    throw StateError('编辑重试状态异常');
  }

  Future<void> delete(String messageId, {required bool forEveryone}) async {
    await _api.deleteMessage(messageId, forEveryone: forEveryone);
    unawaited(archive?.removeLoaded(messageId));
  }

  Future<void> clearConversation(String conversationId) async {
    await _api.clearConversation(conversationId);
    unawaited(archive?.clearConversation(conversationId));
  }

  /// [mimeType] defaults from the file name; images and videos get inline
  /// previews on the receiving side.
  Future<MessageView> sendFile({
    required String conversationId,
    required String name,
    required Uint8List plaintext,
    String? mimeType,
    bool ai = false,
  }) async {
    if (plaintext.length > AppConfig.maxPlainFileBytes) {
      throw FormatException(
        '文件超过默认 ${_mebibytes(AppConfig.maxPlainFileBytes)} MiB 明文上限',
      );
    }
    final EncryptedFileData encrypted = await _e2ee.encryptFile(plaintext);
    final UploadedFile uploaded = await _api.uploadCiphertext(
      conversationId: conversationId,
      ciphertext: encrypted.ciphertext,
    );
    if (uploaded.conversationId != conversationId ||
        uploaded.size != encrypted.ciphertext.length ||
        uploaded.sha256 != encrypted.sha256) {
      throw const ApiException(502, '上传后的密文完整性信息不匹配');
    }
    final String resolvedMime = mimeType ?? mimeTypeForFileName(name);
    final FileMessagePayload filePayload = FileMessagePayload(
      fileId: uploaded.id,
      name: name,
      mimeType: previewImageMimeTypes.contains(resolvedMime) ||
              previewVideoMimeTypes.contains(resolvedMime)
          ? resolvedMime
          : genericFileMimeType,
      plainSize: plaintext.length,
      cipherSize: encrypted.ciphertext.length,
      cipherSha256: encrypted.sha256,
      fileKey: base64Encode(encrypted.key),
      sentAt: DateTime.now().toUtc(),
    );
    // The sender already has the plaintext; seed the preview cache.
    _remember(uploaded.id, plaintext);
    unawaited(_archiveFile(filePayload, plaintext));
    return _sendPayload(
      conversationId: conversationId,
      kind: MessageKind.file,
      payload: <String, dynamic>{
        ...filePayload.toJson(),
        if (ai) 'ai': true,
      },
    );
  }

  /// Downloads, verifies (length + SHA-256 + AES-GCM tag), and decrypts a
  /// file. Results are cached in memory for previews.
  Future<Uint8List> fetchDecryptedFile(FileMessagePayload payload) {
    final Uint8List? cached = _decryptedFiles.remove(payload.fileId);
    if (cached != null) {
      _decryptedFiles[payload.fileId] = cached;
      return Future<Uint8List>.value(cached);
    }
    // Block body on purpose: `=> _inFlight.remove(...)` would return this very
    // future to whenComplete, which then waits on itself forever.
    return _inFlight[payload.fileId] ??=
        _downloadAndDecrypt(payload).whenComplete(() {
      _inFlight.remove(payload.fileId);
    });
  }

  Future<Uint8List> _downloadAndDecrypt(FileMessagePayload payload) async {
    final Uint8List? local = await _readArchivedFile(payload);
    if (local != null) {
      _remember(payload.fileId, local);
      return local;
    }
    final Uint8List ciphertext =
        await _api.downloadCiphertext(payload.fileId);
    if (ciphertext.length != payload.cipherSize) {
      throw const FormatException('下载的密文长度不匹配');
    }
    final String actualHash = await _e2ee.sha256Hex(ciphertext);
    if (actualHash != payload.cipherSha256) {
      throw const FormatException('下载的密文 SHA-256 校验失败');
    }
    final Uint8List plaintext = await _e2ee.decryptFile(
      ciphertext: ciphertext,
      fileKeyBase64: payload.fileKey,
    );
    if (plaintext.length != payload.plainSize) {
      throw const FormatException('解密后的文件长度不匹配');
    }
    _remember(payload.fileId, plaintext);
    unawaited(_archiveFile(payload, plaintext));
    return plaintext;
  }

  Future<Uint8List?> _readArchivedFile(FileMessagePayload payload) async {
    try {
      return await archive?.readFile(payload);
    } on Object {
      return null;
    }
  }

  Future<void> _archiveFile(FileMessagePayload payload, Uint8List bytes) async {
    try {
      await archive?.writeFile(payload, bytes);
    } on Object {
      // The local copy is a convenience; the server still has the file.
    }
  }

  void _remember(String fileId, Uint8List bytes) {
    if (bytes.length > _cacheBudgetBytes ~/ 2) {
      return;
    }
    final Uint8List? previous = _decryptedFiles.remove(fileId);
    if (previous != null) {
      _cachedBytes -= previous.length;
    }
    _decryptedFiles[fileId] = bytes;
    _cachedBytes += bytes.length;
    while (_cachedBytes > _cacheBudgetBytes && _decryptedFiles.isNotEmpty) {
      final String oldest = _decryptedFiles.keys.first;
      _cachedBytes -= _decryptedFiles.remove(oldest)!.length;
    }
  }

  void clearCache() {
    _decryptedFiles.clear();
    _cachedBytes = 0;
    _previews.clear();
  }

  Future<String?> saveDecrypted(FileMessagePayload payload, Uint8List bytes) =>
      FilePicker.saveFile(
        dialogTitle: '保存已解密文件',
        fileName: _safeFileName(payload.name),
        bytes: bytes,
      );

  Future<MessagePage> getMessages({
    required String conversationId,
    String? cursor,
    int limit = 100,
  }) async {
    final MessagePage page = await _api.getMessages(
      conversationId: conversationId,
      cursor: cursor,
      limit: limit,
    );
    final String? currentUserId = _api.session?.user.id;
    if (currentUserId != null) {
      final List<String> sentMessageIds = page.items
          .where(
            (MessageView message) =>
                message.senderUserId != currentUserId &&
                message.receipt.status == MessageReceiptStatus.sent,
          )
          .map((MessageView message) => message.id)
          .take(100)
          .toList(growable: false);
      if (sentMessageIds.isNotEmpty) {
        unawaited(
          _markDeliveredBestEffort(
            conversationId: conversationId,
            messageIds: sentMessageIds,
          ),
        );
      }
    }
    return page;
  }

  Future<MessageReceiptUpdateResult> markRead({
    required String conversationId,
    required List<String> messageIds,
  }) =>
      _api.updateMessageReceipts(
        conversationId: conversationId,
        messageIds: messageIds,
        status: MessageReceiptStatus.read,
      );

  /// Decrypts [message] and keeps a copy in the local archive. Messages
  /// this device cannot decrypt (sent before it existed, for example) come
  /// from the archive when a restored backup has them.
  Future<DecryptedMessage> decrypt(MessageView message) async {
    final MessageArchive? local = archive;
    if (message.recalled) {
      if (local != null) {
        unawaited(
          local.markRecalled(message.conversationId, message.id, message.recalledAt!),
        );
      }
      return const DecryptedMessage.unavailable();
    }
    final ({SessionData session, DeviceIdentity identity}) context =
        await _currentCryptoContext();
    DecryptedMessage decrypted = await _e2ee.decryptMessage(
      message: message,
      currentDeviceId: context.session.device.id,
      identity: context.identity,
    );
    if (decrypted.decryptable) {
      if (local != null) {
        unawaited(local.record(message, decrypted).catchError((Object _) {}));
      }
    } else if (local != null) {
      try {
        decrypted = await local.lookup(message) ?? decrypted;
      } on Object {
        // Fall back to "cannot decrypt".
      }
    }
    if (decrypted.decryptable) {
      _rememberPreview(message.id, decrypted.previewText);
    }
    return decrypted;
  }

  Future<void> sendCirclePost({
    required String circleId,
    required int level,
    required String text,
  }) async {
    if (level == 0) {
      await _api.createCirclePost(circleId, text, makePublic: true);
      return;
    }
    final context = await _currentCryptoContext();
    for (int attempt = 0; ; attempt++) {
      final List<DeviceBundle> devices = await _api.getCirclePostDevices(circleId, level);
      if (devices.isEmpty) throw StateError('这个等级暂时没有可用的接收设备');
      final SendMessageRequest message = await _e2ee.encryptMessage(
        clientMessageId: _uuid.v4(),
        conversationId: circleMessageContext(circleId, level),
        senderDeviceId: context.session.device.id,
        kind: MessageKind.text,
        plaintext: <String, dynamic>{
          'v': 1,
          'type': 'text',
          'sentAt': DateTime.now().toUtc().toIso8601String(),
          'text': text,
        },
        recipients: devices,
        identity: context.identity,
      );
      try {
        await _api.sendEncryptedCirclePost(circleId, level, message);
        return;
      } on ApiException catch (error) {
        if (attempt != 0 || !error.isEnvelopeRace) rethrow;
      }
    }
  }

  Future<String> decryptCirclePost(CirclePost post) async {
    final MessageView? message = post.secureMessage;
    final int? level = post.accessLevel;
    if (message == null || level == null || level <= 0 ||
        message.conversationId != circleMessageContext(post.circleId, level) ||
        message.clientMessageId != post.id ||
        message.senderUserId != post.author.id ||
        message.senderDevice.userId != post.author.id) {
      throw StateError('消息身份或等级校验失败');
    }
    final context = await _currentCryptoContext();
    final DecryptedMessage result = await _e2ee.decryptMessage(
      message: message, currentDeviceId: context.session.device.id, identity: context.identity,
    );
    final String? text = result.text;
    if (text == null) throw StateError('此设备无法解密这条消息');
    return text;
  }

  // One-line plaintext previews for the conversation list, kept only in
  // memory on this device.
  static const int _maxPreviews = 500;
  final Map<String, String> _previews = <String, String>{};

  void _rememberPreview(String messageId, String text) {
    _previews.remove(messageId);
    _previews[messageId] = text;
    while (_previews.length > _maxPreviews) {
      _previews.remove(_previews.keys.first);
    }
  }

  String? previewFor(String messageId) => _previews[messageId];

  void forgetPreview(String messageId) => _previews.remove(messageId);

  /// Decrypts the newest message of a conversation for its list preview.
  /// Returns null when it cannot be decrypted on this device.
  Future<String?> loadPreview(String conversationId, String messageId) async {
    final String? cached = _previews[messageId];
    if (cached != null) {
      return cached;
    }
    final MessagePage page =
        await _api.getMessages(conversationId: conversationId, limit: 1);
    if (page.items.isEmpty) {
      return null;
    }
    final MessageView latest = page.items.first;
    if (latest.recalled) {
      return null;
    }
    final DecryptedMessage decrypted = await decrypt(latest);
    return decrypted.decryptable ? decrypted.previewText : null;
  }

  Future<String?> downloadDecryptAndSave(FileMessagePayload payload) async =>
      saveDecrypted(payload, await fetchDecryptedFile(payload));

  Future<void> _markDeliveredBestEffort({
    required String conversationId,
    required List<String> messageIds,
  }) async {
    try {
      await _api.updateMessageReceipts(
        conversationId: conversationId,
        messageIds: messageIds,
        status: MessageReceiptStatus.delivered,
      );
    } on Object {
      // Message retrieval must succeed even when receipt sync is unavailable.
    }
  }

  Future<MessageView> _sendPayload({
    required String conversationId,
    required MessageKind kind,
    required JsonMap payload,
  }) async {
    final ({SessionData session, DeviceIdentity identity}) context =
        await _currentCryptoContext();
    for (int attempt = 0; attempt < 2; attempt += 1) {
      // Always fetch the latest complete active-device set immediately before
      // encrypting. It includes both users' offline-but-not-revoked devices.
      final List<DeviceBundle> devices =
          await _api.getConversationDevices(conversationId);
      final String clientMessageId = _uuid.v4();
      final SendMessageRequest request = await _e2ee.encryptMessage(
        clientMessageId: clientMessageId,
        conversationId: conversationId,
        senderDeviceId: context.session.device.id,
        kind: kind,
        plaintext: payload,
        recipients: devices,
        identity: context.identity,
      );
      try {
        return await _api.sendMessage(request);
      } on ApiException catch (error) {
        if (attempt == 0 && error.isEnvelopeRace) {
          // The device set changed after our GET. A fresh ID, content key,
          // payload ciphertext, signature, and all wraps are created once.
          // Never reuse an ID that may already have reached the server.
          continue;
        }
        rethrow;
      }
    }
    throw StateError('消息重试状态异常');
  }

  Future<({SessionData session, DeviceIdentity identity})>
      _currentCryptoContext() async {
    final SessionData? session = _api.session;
    if (session == null) {
      throw StateError('尚未登录');
    }
    final DeviceIdentity? identity =
        await _storage.readIdentity(session.username);
    if (identity == null) {
      throw StateError('当前账户的设备私钥不存在');
    }
    return (session: session, identity: identity);
  }

  static String _safeFileName(String value) {
    final String sanitized = value
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'[\x00-\x1f]'), '_')
        .trim();
    return sanitized.isEmpty ? '已解密文件' : sanitized;
  }

  static String _mebibytes(int bytes) =>
      (bytes / (1024 * 1024)).toStringAsFixed(1);
}

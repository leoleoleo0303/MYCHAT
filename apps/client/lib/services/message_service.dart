import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:uuid/uuid.dart';

import '../config/app_config.dart';
import '../models/auth_models.dart';
import '../models/json_helpers.dart';
import '../models/message_models.dart';
import '../models/user_models.dart';
import 'api_client.dart';
import 'e2ee_service.dart';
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
    };
    return _sendPayload(
      conversationId: conversationId,
      kind: MessageKind.text,
      payload: payload,
    );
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
    return plaintext;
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

  Future<DecryptedMessage> decrypt(MessageView message) async {
    final ({SessionData session, DeviceIdentity identity}) context =
        await _currentCryptoContext();
    return _e2ee.decryptMessage(
      message: message,
      currentDeviceId: context.session.device.id,
      identity: context.identity,
    );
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

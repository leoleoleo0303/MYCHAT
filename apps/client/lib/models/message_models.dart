import 'json_helpers.dart';

const String e2eeProtocolVersion = 'e2ee-v1';

enum MessageKind {
  text('TEXT'),
  file('FILE');

  const MessageKind(this.wireValue);
  final String wireValue;

  static MessageKind fromWire(String value) => switch (value) {
        'TEXT' => MessageKind.text,
        'FILE' => MessageKind.file,
        _ => throw FormatException('未知消息类型：$value'),
      };
}

enum MessageReceiptStatus {
  sent('SENT'),
  delivered('DELIVERED'),
  read('READ');

  const MessageReceiptStatus(this.wireValue);
  final String wireValue;

  static MessageReceiptStatus fromWire(String value) => switch (value) {
        'SENT' => MessageReceiptStatus.sent,
        'DELIVERED' => MessageReceiptStatus.delivered,
        'READ' => MessageReceiptStatus.read,
        _ => throw FormatException('未知消息回执状态：$value'),
      };
}

final class MessageReceiptView {
  const MessageReceiptView({
    required this.status,
    required this.deliveredAt,
    required this.readAt,
    this.readCount,
    this.recipientCount,
  });

  const MessageReceiptView.sent()
      : status = MessageReceiptStatus.sent,
        deliveredAt = null,
        readAt = null,
        readCount = null,
        recipientCount = null;

  factory MessageReceiptView.fromJson(JsonMap json) => MessageReceiptView(
        status: MessageReceiptStatus.fromWire(requireString(json, 'status')),
        deliveredAt: optionalDateTime(json, 'deliveredAt'),
        readAt: optionalDateTime(json, 'readAt'),
        readCount: optionalInt(json, 'readCount'),
        recipientCount: optionalInt(json, 'recipientCount'),
      );

  final MessageReceiptStatus status;
  final DateTime? deliveredAt;
  final DateTime? readAt;

  /// Only present on your own messages in circle (GROUP) conversations.
  final int? readCount;
  final int? recipientCount;
}

final class MessageEnvelope {
  const MessageEnvelope({
    required this.recipientDeviceId,
    required this.wrappedKey,
  });

  final String recipientDeviceId;
  final String wrappedKey;

  JsonMap toJson() => <String, dynamic>{
        'recipientDeviceId': recipientDeviceId,
        'wrappedKey': wrappedKey,
      };
}

final class SendMessageRequest {
  const SendMessageRequest({
    required this.clientMessageId,
    required this.conversationId,
    required this.kind,
    required this.encryptedPayload,
    required this.signature,
    required this.envelopes,
  });

  final String clientMessageId;
  final String conversationId;
  final MessageKind kind;
  final String encryptedPayload;
  final String signature;
  final List<MessageEnvelope> envelopes;

  JsonMap toJson() => <String, dynamic>{
        'clientMessageId': clientMessageId,
        'conversationId': conversationId,
        'kind': kind.wireValue,
        'encryptedPayload': encryptedPayload,
        'signature': signature,
        'protocolVersion': e2eeProtocolVersion,
        'envelopes': envelopes
            .map((MessageEnvelope envelope) => envelope.toJson())
            .toList(growable: false),
      };
}

final class SenderDevice {
  const SenderDevice({
    required this.id,
    required this.userId,
    required this.encryptionPublicKey,
    required this.signingPublicKey,
    required this.revokedAt,
  });

  factory SenderDevice.fromJson(JsonMap json) => SenderDevice(
        id: requireString(json, 'id'),
        userId: requireString(json, 'userId'),
        encryptionPublicKey: requireString(json, 'encryptionPublicKey'),
        signingPublicKey: requireString(json, 'signingPublicKey'),
        revokedAt: optionalDateTime(json, 'revokedAt'),
      );

  final String id;
  final String userId;
  final String encryptionPublicKey;
  final String signingPublicKey;
  final DateTime? revokedAt;
}

final class MessageView {
  const MessageView({
    required this.id,
    required this.clientMessageId,
    required this.conversationId,
    required this.senderUserId,
    required this.kind,
    required this.encryptedPayload,
    required this.signature,
    required this.protocolVersion,
    required this.createdAt,
    required this.wrappedKey,
    required this.senderDevice,
    this.receipt = const MessageReceiptView.sent(),
  });

  factory MessageView.fromJson(JsonMap json) {
    final Object? receiptJson = json['receipt'];
    return MessageView(
      id: requireString(json, 'id'),
      clientMessageId: requireString(json, 'clientMessageId'),
      conversationId: requireString(json, 'conversationId'),
      senderUserId: requireString(json, 'senderUserId'),
      kind: MessageKind.fromWire(requireString(json, 'kind')),
      encryptedPayload: requireString(json, 'encryptedPayload'),
      signature: requireString(json, 'signature'),
      protocolVersion: requireString(json, 'protocolVersion'),
      createdAt: requireDateTime(json, 'createdAt'),
      wrappedKey: optionalString(json, 'wrappedKey'),
      senderDevice: SenderDevice.fromJson(
        requireJsonMap(json['senderDevice'], 'senderDevice'),
      ),
      receipt: receiptJson == null
          ? const MessageReceiptView.sent()
          : MessageReceiptView.fromJson(
              requireJsonMap(receiptJson, 'receipt'),
            ),
    );
  }

  final String id;
  final String clientMessageId;
  final String conversationId;
  final String senderUserId;
  final MessageKind kind;
  final String encryptedPayload;
  final String signature;
  final String protocolVersion;
  final DateTime createdAt;
  final String? wrappedKey;
  final SenderDevice senderDevice;
  final MessageReceiptView receipt;

  MessageView copyWithReceipt(MessageReceiptView value) => MessageView(
        id: id,
        clientMessageId: clientMessageId,
        conversationId: conversationId,
        senderUserId: senderUserId,
        kind: kind,
        encryptedPayload: encryptedPayload,
        signature: signature,
        protocolVersion: protocolVersion,
        createdAt: createdAt,
        wrappedKey: wrappedKey,
        senderDevice: senderDevice,
        receipt: value,
      );
}

final class MessagePage {
  const MessagePage({required this.items, required this.nextCursor});

  factory MessagePage.fromJson(JsonMap json) => MessagePage(
        items: parseObjectList<MessageView>(
          json['items'],
          MessageView.fromJson,
          'items',
        ),
        nextCursor: optionalString(json, 'nextCursor'),
      );

  final List<MessageView> items;
  final String? nextCursor;
}

final class MessageReceiptUpdate {
  const MessageReceiptUpdate({
    required this.messageId,
    required this.status,
    required this.deliveredAt,
    required this.readAt,
  });

  factory MessageReceiptUpdate.fromJson(JsonMap json) => MessageReceiptUpdate(
        messageId: requireString(json, 'messageId'),
        status: MessageReceiptStatus.fromWire(requireString(json, 'status')),
        deliveredAt: optionalDateTime(json, 'deliveredAt'),
        readAt: optionalDateTime(json, 'readAt'),
      );

  final String messageId;
  final MessageReceiptStatus status;
  final DateTime? deliveredAt;
  final DateTime? readAt;

  MessageReceiptView get receipt => MessageReceiptView(
        status: status,
        deliveredAt: deliveredAt,
        readAt: readAt,
      );
}

final class MessageReceiptUpdateResult {
  const MessageReceiptUpdateResult({
    required this.conversationId,
    required this.recipientUserId,
    required this.receipts,
  });

  factory MessageReceiptUpdateResult.fromJson(JsonMap json) =>
      MessageReceiptUpdateResult(
        conversationId: requireString(json, 'conversationId'),
        recipientUserId: requireString(json, 'recipientUserId'),
        receipts: parseObjectList<MessageReceiptUpdate>(
          json['receipts'],
          MessageReceiptUpdate.fromJson,
          'receipts',
        ),
      );

  final String conversationId;
  final String recipientUserId;
  final List<MessageReceiptUpdate> receipts;
}

final class UnreadConversation {
  const UnreadConversation({
    required this.conversationId,
    required this.unreadCount,
  });

  factory UnreadConversation.fromJson(JsonMap json) => UnreadConversation(
        conversationId: requireString(json, 'conversationId'),
        unreadCount: requireInt(json, 'unreadCount'),
      );

  final String conversationId;
  final int unreadCount;
}

final class UnreadSummary {
  const UnreadSummary({
    required this.totalUnreadCount,
    required this.conversations,
  });

  factory UnreadSummary.fromJson(JsonMap json) => UnreadSummary(
        totalUnreadCount: requireInt(json, 'totalUnreadCount'),
        conversations: parseObjectList<UnreadConversation>(
          json['conversations'],
          UnreadConversation.fromJson,
          'conversations',
        ),
      );

  final int totalUnreadCount;
  final List<UnreadConversation> conversations;
}

final class UploadedFile {
  const UploadedFile({
    required this.id,
    required this.conversationId,
    required this.sha256,
    required this.size,
    required this.createdAt,
  });

  factory UploadedFile.fromJson(JsonMap json) => UploadedFile(
        id: requireString(json, 'id'),
        conversationId: requireString(json, 'conversationId'),
        sha256: requireString(json, 'sha256'),
        size: requireInt(json, 'size'),
        createdAt: requireDateTime(json, 'createdAt'),
      );

  final String id;
  final String conversationId;
  final String sha256;
  final int size;
  final DateTime createdAt;
}

/// MIME types the client previews inline. Anything else is a generic file.
/// The value travels inside the encrypted payload; the server never sees it.
const Set<String> previewImageMimeTypes = <String>{
  'image/jpeg',
  'image/png',
  'image/gif',
  'image/webp',
};
const Set<String> previewVideoMimeTypes = <String>{
  'video/mp4',
  'video/webm',
  'video/quicktime',
};
const String genericFileMimeType = 'application/octet-stream';

/// Infers a preview MIME type from a file name; falls back to a generic file.
String mimeTypeForFileName(String name) {
  final int dot = name.lastIndexOf('.');
  final String extension =
      dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  return switch (extension) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'mp4' || 'm4v' => 'video/mp4',
    'webm' => 'video/webm',
    'mov' => 'video/quicktime',
    _ => genericFileMimeType,
  };
}

/// Detects common image formats from magic bytes (used for AI-generated images).
String? sniffImageMimeType(List<int> bytes) {
  bool startsWith(List<int> prefix, [int offset = 0]) {
    if (bytes.length < offset + prefix.length) {
      return false;
    }
    for (int index = 0; index < prefix.length; index += 1) {
      if (bytes[offset + index] != prefix[index]) {
        return false;
      }
    }
    return true;
  }

  if (startsWith(<int>[0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (startsWith(<int>[0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (startsWith(<int>[0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (startsWith(<int>[0x52, 0x49, 0x46, 0x46]) &&
      startsWith(<int>[0x57, 0x45, 0x42, 0x50], 8)) {
    return 'image/webp';
  }
  return null;
}

final class FileMessagePayload {
  const FileMessagePayload({
    required this.fileId,
    required this.name,
    required this.plainSize,
    required this.cipherSize,
    required this.cipherSha256,
    required this.fileKey,
    required this.sentAt,
    this.mimeType = genericFileMimeType,
  });

  factory FileMessagePayload.fromJson(JsonMap json) {
    if (requireInt(json, 'v') != 1 || requireString(json, 'type') != 'file') {
      throw const FormatException('文件消息 schema 不受支持');
    }
    final String mimeType = requireString(json, 'mimeType');
    if (mimeType != genericFileMimeType &&
        !previewImageMimeTypes.contains(mimeType) &&
        !previewVideoMimeTypes.contains(mimeType)) {
      throw const FormatException('文件消息 MIME 不受支持');
    }
    return FileMessagePayload(
      fileId: requireString(json, 'fileId'),
      name: requireString(json, 'name'),
      mimeType: mimeType,
      plainSize: requireInt(json, 'plainSize'),
      cipherSize: requireInt(json, 'cipherSize'),
      cipherSha256: requireString(json, 'cipherSha256'),
      fileKey: requireString(json, 'fileKey'),
      sentAt: requireDateTime(json, 'sentAt'),
    );
  }

  final String fileId;
  final String name;
  final String mimeType;
  final int plainSize;
  final int cipherSize;
  final String cipherSha256;
  final String fileKey;
  final DateTime sentAt;

  bool get isImage => previewImageMimeTypes.contains(mimeType);
  bool get isVideo => previewVideoMimeTypes.contains(mimeType);

  JsonMap toJson() => <String, dynamic>{
        'v': 1,
        'type': 'file',
        'fileId': fileId,
        'name': name,
        'mimeType': mimeType,
        'plainSize': plainSize,
        'cipherSize': cipherSize,
        'cipherSha256': cipherSha256,
        'fileKey': fileKey,
        'sentAt': sentAt.toUtc().toIso8601String(),
      };
}

final class DecryptedMessage {
  const DecryptedMessage._({
    required this.decryptable,
    this.text,
    this.file,
    this.ai = false,
  });

  const DecryptedMessage.unavailable()
      : this._(decryptable: false);

  const DecryptedMessage.text(String value, {bool ai = false})
      : this._(decryptable: true, text: value, ai: ai);

  const DecryptedMessage.file(FileMessagePayload value, {bool ai = false})
      : this._(decryptable: true, file: value, ai: ai);

  final bool decryptable;
  final String? text;
  final FileMessagePayload? file;

  /// The sender's AI assistant wrote this message (signed `ai: true` marker
  /// inside the encrypted payload). Auto-reply never answers these, which
  /// stops two assistants from replying to each other forever.
  final bool ai;
}

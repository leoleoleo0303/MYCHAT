import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../models/auth_models.dart';
import '../models/json_helpers.dart';
import '../models/message_models.dart';
import '../models/user_models.dart';

final class EncryptedFileData {
  const EncryptedFileData({
    required this.ciphertext,
    required this.key,
    required this.sha256,
  });

  final Uint8List ciphertext;
  final Uint8List key;
  final String sha256;
}

/// Implements this application's documented `e2ee-v1` wire format.
///
/// This is a small static-key protocol for the MVP; it is not Signal and does
/// not claim Signal's ratchets, prekeys, forward secrecy, or post-compromise
/// security. Every active conversation device receives a separate key wrap.
final class E2eeService {
  E2eeService()
      : _aes = AesGcm.with256bits(),
        _x25519 = X25519(),
        _ed25519 = Ed25519(),
        _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32),
        _sha256 = Sha256();

  static final Uint8List _wrapSalt =
      Uint8List.fromList(utf8.encode('mywechat-e2ee-v1-wrap'));

  final AesGcm _aes;
  final X25519 _x25519;
  final Ed25519 _ed25519;
  final Hkdf _hkdf;
  final Sha256 _sha256;

  Future<SendMessageRequest> encryptMessage({
    required String clientMessageId,
    required String conversationId,
    required String senderDeviceId,
    required MessageKind kind,
    required JsonMap plaintext,
    required List<DeviceBundle> recipients,
    required DeviceIdentity identity,
  }) async {
    if (recipients.isEmpty) {
      throw StateError('会话没有可用设备，无法构建消息信封');
    }
    final Uint8List contentKey = Uint8List.fromList(
      await (await _aes.newSecretKey()).extractBytes(),
    );
    final Uint8List plainBytes =
        Uint8List.fromList(utf8.encode(jsonEncode(plaintext)));
    final String encryptedPayload = base64Encode(
      await _encryptConcatenated(plainBytes, SecretKey(contentKey)),
    );

    final String canonical = _signatureInput(
      clientMessageId: clientMessageId,
      conversationId: conversationId,
      senderDeviceId: senderDeviceId,
      kind: kind,
      encryptedPayload: encryptedPayload,
    );
    final Signature signed = await _ed25519.sign(
      utf8.encode(canonical),
      keyPair: _signingKeyPair(identity),
    );
    if (signed.bytes.length != 64) {
      throw StateError('Ed25519 签名长度异常');
    }

    final List<MessageEnvelope> envelopes = <MessageEnvelope>[];
    for (final DeviceBundle recipient in recipients) {
      final SecretKey wrapKey = await _deriveWrapKey(
        identity: identity,
        remotePublicKeyBase64: recipient.encryptionPublicKey,
        conversationId: conversationId,
        senderDeviceId: senderDeviceId,
        recipientDeviceId: recipient.id,
      );
      final Uint8List wrapped =
          await _encryptConcatenated(contentKey, wrapKey);
      envelopes.add(
        MessageEnvelope(
          recipientDeviceId: recipient.id,
          wrappedKey: base64Encode(wrapped),
        ),
      );
    }

    return SendMessageRequest(
      clientMessageId: clientMessageId,
      conversationId: conversationId,
      kind: kind,
      encryptedPayload: encryptedPayload,
      signature: base64Encode(signed.bytes),
      envelopes: envelopes,
    );
  }

  Future<DecryptedMessage> decryptMessage({
    required MessageView message,
    required String currentDeviceId,
    required DeviceIdentity identity,
  }) async {
    try {
      if (message.protocolVersion != e2eeProtocolVersion ||
          message.wrappedKey == null) {
        return const DecryptedMessage.unavailable();
      }
      final Uint8List signatureBytes =
          _canonicalBase64(message.signature, exactLength: 64);
      final Uint8List signingPublic = _canonicalBase64(
        message.senderDevice.signingPublicKey,
        exactLength: 32,
      );
      final String canonical = _signatureInput(
        clientMessageId: message.clientMessageId,
        conversationId: message.conversationId,
        senderDeviceId: message.senderDevice.id,
        kind: message.kind,
        encryptedPayload: message.encryptedPayload,
      );
      final bool verified = await _ed25519.verify(
        utf8.encode(canonical),
        signature: Signature(
          signatureBytes,
          publicKey: SimplePublicKey(
            signingPublic,
            type: KeyPairType.ed25519,
          ),
        ),
      );
      if (!verified) {
        return const DecryptedMessage.unavailable();
      }

      // Verify first, then derive the per-device shared key and unwrap.
      final SecretKey wrapKey = await _deriveWrapKey(
        identity: identity,
        remotePublicKeyBase64: message.senderDevice.encryptionPublicKey,
        conversationId: message.conversationId,
        senderDeviceId: message.senderDevice.id,
        recipientDeviceId: currentDeviceId,
      );
      final Uint8List contentKey = await _decryptConcatenated(
        _canonicalBase64(message.wrappedKey!),
        wrapKey,
      );
      if (contentKey.length != 32) {
        return const DecryptedMessage.unavailable();
      }
      final Uint8List plain = await _decryptConcatenated(
        _canonicalBase64(message.encryptedPayload),
        SecretKey(contentKey),
      );
      final Object? decoded = jsonDecode(utf8.decode(plain));
      final JsonMap json = requireJsonMap(decoded, '消息明文');
      if (requireInt(json, 'v') != 1) {
        return const DecryptedMessage.unavailable();
      }
      final String type = requireString(json, 'type');
      // The marker is inside the signed ciphertext, so the server cannot add
      // or strip it. Anything other than literal `true` means "not AI".
      final bool ai = json['ai'] == true;
      if (message.kind == MessageKind.text && type == 'text') {
        final String text = requireString(json, 'text');
        requireDateTime(json, 'sentAt');
        return DecryptedMessage.text(text, ai: ai);
      }
      if (message.kind == MessageKind.file && type == 'file') {
        return DecryptedMessage.file(FileMessagePayload.fromJson(json), ai: ai);
      }
      return const DecryptedMessage.unavailable();
    } on Object {
      // Authentication failure, malformed canonical Base64, missing envelope,
      // invalid UTF-8, or an unsupported schema are all indistinguishable in UI.
      return const DecryptedMessage.unavailable();
    }
  }

  Future<EncryptedFileData> encryptFile(Uint8List plaintext) async {
    final Uint8List key = Uint8List.fromList(
      await (await _aes.newSecretKey()).extractBytes(),
    );
    final Uint8List ciphertext =
        await _encryptConcatenated(plaintext, SecretKey(key));
    return EncryptedFileData(
      ciphertext: ciphertext,
      key: key,
      sha256: await sha256Hex(ciphertext),
    );
  }

  Future<Uint8List> decryptFile({
    required Uint8List ciphertext,
    required String fileKeyBase64,
  }) async {
    final Uint8List key = _canonicalBase64(fileKeyBase64, exactLength: 32);
    return _decryptConcatenated(ciphertext, SecretKey(key));
  }

  Future<String> sha256Hex(List<int> value) async {
    final Hash hash = await _sha256.hash(value);
    return hash.bytes
        .map((int byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  Future<SecretKey> _deriveWrapKey({
    required DeviceIdentity identity,
    required String remotePublicKeyBase64,
    required String conversationId,
    required String senderDeviceId,
    required String recipientDeviceId,
  }) async {
    final Uint8List remote =
        _canonicalBase64(remotePublicKeyBase64, exactLength: 32);
    final SecretKey shared = await _x25519.sharedSecretKey(
      keyPair: _encryptionKeyPair(identity),
      remotePublicKey: SimplePublicKey(remote, type: KeyPairType.x25519),
    );
    // cryptography's HKDF `nonce` is the RFC5869 salt. The protocol fixes it
    // to UTF-8 "mywechat-e2ee-v1-wrap" and binds all device IDs in `info`.
    return _hkdf.deriveKey(
      secretKey: shared,
      nonce: _wrapSalt,
      info: utf8.encode(
        '$conversationId|$senderDeviceId|$recipientDeviceId',
      ),
    );
  }

  Future<Uint8List> _encryptConcatenated(
    List<int> plaintext,
    SecretKey key,
  ) async {
    final List<int> nonce = _aes.newNonce();
    if (nonce.length != 12) {
      throw StateError('AES-GCM nonce 长度异常');
    }
    final SecretBox box = await _aes.encrypt(
      plaintext,
      secretKey: key,
      nonce: nonce,
    );
    // e2ee-v1 always serializes nonce(12) || ciphertext || tag(16).
    return Uint8List.fromList(<int>[
      ...box.nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
  }

  Future<Uint8List> _decryptConcatenated(
    List<int> serialized,
    SecretKey key,
  ) async {
    if (serialized.length < 28) {
      throw const FormatException('AES-GCM 密文太短');
    }
    final List<int> nonce = serialized.sublist(0, 12);
    final List<int> tag = serialized.sublist(serialized.length - 16);
    final List<int> ciphertext = serialized.sublist(12, serialized.length - 16);
    final List<int> plain = await _aes.decrypt(
      SecretBox(ciphertext, nonce: nonce, mac: Mac(tag)),
      secretKey: key,
    );
    return Uint8List.fromList(plain);
  }

  SimpleKeyPairData _encryptionKeyPair(DeviceIdentity identity) =>
      SimpleKeyPairData(
        identity.encryptionPrivateKey,
        publicKey: SimplePublicKey(
          identity.encryptionPublicKey,
          type: KeyPairType.x25519,
        ),
        type: KeyPairType.x25519,
      );

  SimpleKeyPairData _signingKeyPair(DeviceIdentity identity) =>
      SimpleKeyPairData(
        identity.signingPrivateKey,
        publicKey: SimplePublicKey(
          identity.signingPublicKey,
          type: KeyPairType.ed25519,
        ),
        type: KeyPairType.ed25519,
      );

  static Uint8List _canonicalBase64(String value, {int? exactLength}) {
    final Uint8List decoded = base64Decode(value);
    if (base64Encode(decoded) != value ||
        (exactLength != null && decoded.length != exactLength)) {
      throw const FormatException('非 canonical Base64');
    }
    return decoded;
  }

  static String _signatureInput({
    required String clientMessageId,
    required String conversationId,
    required String senderDeviceId,
    required MessageKind kind,
    required String encryptedPayload,
  }) =>
      '$e2eeProtocolVersion\n$clientMessageId\n$conversationId\n'
      '$senderDeviceId\n${kind.wireValue}\n$encryptedPayload';
}

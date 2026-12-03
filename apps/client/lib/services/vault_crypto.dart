import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import '../models/json_helpers.dart';

/// The password or backup file does not match (wrong password, wrong
/// account, or the data was modified).
final class VaultAuthException implements Exception {
  const VaultAuthException([this.message = '密码不正确或备份已损坏']);

  final String message;

  @override
  String toString() => message;
}

/// Argon2id parameters stored next to a password-wrapped key.
final class KdfParams {
  const KdfParams({
    required this.salt,
    this.memoryKiB = defaultMemoryKiB,
    this.iterations = defaultIterations,
    this.parallelism = 1,
  });

  factory KdfParams.fromJson(JsonMap json) {
    if (requireString(json, 'name') != 'argon2id') {
      throw const FormatException('不支持的密钥派生算法');
    }
    final KdfParams params = KdfParams(
      salt: base64Decode(requireString(json, 'salt')),
      memoryKiB: requireInt(json, 'memoryKiB'),
      iterations: requireInt(json, 'iterations'),
      parallelism: requireInt(json, 'parallelism'),
    );
    // Bounds stop a crafted file from making the device hash for minutes.
    if (params.salt.length < 16 ||
        params.salt.length > 64 ||
        params.memoryKiB < 8192 ||
        params.memoryKiB > 262144 ||
        params.iterations < 1 ||
        params.iterations > 10 ||
        params.parallelism < 1 ||
        params.parallelism > 4) {
      throw const FormatException('密钥派生参数超出范围');
    }
    return params;
  }

  /// OWASP's minimum Argon2id profile (19 MiB, 2 passes). About one second
  /// in pure Dart on a phone; it runs only when backup is enabled or restored.
  static const int defaultMemoryKiB = 19456;
  static const int defaultIterations = 2;

  final Uint8List salt;
  final int memoryKiB;
  final int iterations;
  final int parallelism;

  JsonMap toJson() => <String, dynamic>{
        'name': 'argon2id',
        'salt': base64Encode(salt),
        'memoryKiB': memoryKiB,
        'iterations': iterations,
        'parallelism': parallelism,
      };

  /// Stable text form bound into the wrap's associated data.
  String get canonical =>
      'argon2id:${base64Encode(salt)}:$memoryKiB:$iterations:$parallelism';
}

/// XChaCha20-Poly1305 with random 24-byte nonces. Serialized as
/// nonce(24) || ciphertext || tag(16). It is about three times faster than
/// AES-GCM in pure Dart, which matters for attachments.
final class VaultCrypto {
  VaultCrypto._();

  static const int keyLength = 32;
  static const int nonceLength = 24;
  static const int macLength = 16;
  static const int overhead = nonceLength + macLength;

  // Bigger payloads are sealed in a background isolate so the UI keeps
  // drawing. The web has no isolates; `compute` runs inline there.
  static const int _isolateThreshold = 256 * 1024;

  static Uint8List randomBytes(int length) =>
      Uint8List.fromList(SecretKeyData.random(length: length).bytes);

  static Uint8List newKey() => randomBytes(keyLength);

  static Future<Uint8List> seal(
    Uint8List key,
    List<int> plaintext,
    String associatedData,
  ) {
    final _SealJob job = _SealJob(
      key,
      plaintext is Uint8List ? plaintext : Uint8List.fromList(plaintext),
      associatedData,
    );
    return plaintext.length >= _isolateThreshold && !kIsWeb
        ? compute(_sealJob, job)
        : _sealJob(job);
  }

  /// Throws [VaultAuthException] when the tag does not verify.
  static Future<Uint8List> open(
    Uint8List key,
    List<int> sealed,
    String associatedData,
  ) async {
    if (sealed.length < overhead) {
      throw const VaultAuthException('加密数据太短');
    }
    final _SealJob job = _SealJob(
      key,
      sealed is Uint8List ? sealed : Uint8List.fromList(sealed),
      associatedData,
    );
    final Uint8List? plain = sealed.length >= _isolateThreshold && !kIsWeb
        ? await compute(_openJob, job)
        : await _openJob(job);
    if (plain == null) {
      throw const VaultAuthException();
    }
    return plain;
  }

  /// Derives a 32-byte key-encryption key from the account password.
  static Future<Uint8List> deriveKek(String password, KdfParams params) {
    final _KdfJob job = _KdfJob(password, params.salt, params.memoryKiB,
        params.iterations, params.parallelism);
    return kIsWeb ? _kdfJob(job) : compute(_kdfJob, job);
  }

  static Future<Uint8List> sha256(List<int> data) async =>
      Uint8List.fromList((await Sha256().hash(data)).bytes);
}

final class _SealJob {
  const _SealJob(this.key, this.data, this.associatedData);

  final Uint8List key;
  final Uint8List data;
  final String associatedData;
}

final class _KdfJob {
  const _KdfJob(
    this.password,
    this.salt,
    this.memoryKiB,
    this.iterations,
    this.parallelism,
  );

  final String password;
  final Uint8List salt;
  final int memoryKiB;
  final int iterations;
  final int parallelism;
}

final Xchacha20 _aead = Xchacha20.poly1305Aead();

Future<Uint8List> _sealJob(_SealJob job) async {
  final Uint8List nonce = VaultCrypto.randomBytes(VaultCrypto.nonceLength);
  final SecretBox box = await _aead.encrypt(
    job.data,
    secretKey: SecretKeyData(job.key),
    nonce: nonce,
    aad: utf8.encode(job.associatedData),
  );
  final Uint8List out =
      Uint8List(nonce.length + box.cipherText.length + box.mac.bytes.length);
  out.setAll(0, nonce);
  out.setAll(nonce.length, box.cipherText);
  out.setAll(nonce.length + box.cipherText.length, box.mac.bytes);
  return out;
}

Future<Uint8List?> _openJob(_SealJob job) async {
  final Uint8List data = job.data;
  final int macStart = data.length - VaultCrypto.macLength;
  try {
    final List<int> plain = await _aead.decrypt(
      SecretBox(
        Uint8List.sublistView(data, VaultCrypto.nonceLength, macStart),
        nonce: Uint8List.sublistView(data, 0, VaultCrypto.nonceLength),
        mac: Mac(Uint8List.sublistView(data, macStart)),
      ),
      secretKey: SecretKeyData(job.key),
      aad: utf8.encode(job.associatedData),
    );
    return plain is Uint8List ? plain : Uint8List.fromList(plain);
  } on SecretBoxAuthenticationError {
    return null;
  }
}

Future<Uint8List> _kdfJob(_KdfJob job) async {
  final Argon2id argon = Argon2id(
    memory: job.memoryKiB,
    iterations: job.iterations,
    parallelism: job.parallelism,
    hashLength: VaultCrypto.keyLength,
  );
  final SecretKey key = await argon.deriveKey(
    secretKey: SecretKey(utf8.encode(job.password)),
    nonce: job.salt,
  );
  return Uint8List.fromList(await key.extractBytes());
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mywechat_client/services/e2ee_service.dart';

void main() {
  final E2eeService e2ee = E2eeService();

  test('encrypted file round-trips and reports its ciphertext hash', () async {
    final Uint8List plaintext =
        Uint8List.fromList(utf8.encode('跨平台加密附件 ✓'));
    final EncryptedFileData encrypted = await e2ee.encryptFile(plaintext);

    // 12-byte nonce + 16-byte GCM tag around the plaintext.
    expect(encrypted.ciphertext.length, plaintext.length + 28);
    expect(encrypted.sha256, await e2ee.sha256Hex(encrypted.ciphertext));

    final Uint8List decrypted = await e2ee.decryptFile(
      ciphertext: encrypted.ciphertext,
      fileKeyBase64: base64Encode(encrypted.key),
    );
    expect(decrypted, plaintext);
  });

  test('tampered ciphertext is rejected', () async {
    final EncryptedFileData encrypted =
        await e2ee.encryptFile(Uint8List.fromList(<int>[1, 2, 3, 4]));
    final Uint8List tampered = Uint8List.fromList(encrypted.ciphertext);
    tampered[tampered.length - 1] ^= 0x01;

    await expectLater(
      e2ee.decryptFile(
        ciphertext: tampered,
        fileKeyBase64: base64Encode(encrypted.key),
      ),
      throwsA(anything),
    );
  });
}

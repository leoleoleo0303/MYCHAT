import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Encodings for "cipher messages": shown as gibberish to both sides until
/// someone decodes them. They travel inside the normal end-to-end encryption;
/// the encoding only hides the text on screen.
enum CipherScheme {
  base64('b64', 'Base64'),
  hex('hex', '十六进制'),
  rot13('rot13', 'ROT13（含汉字轮换）'),
  morse('morse', '摩斯码'),
  reverse('rev', '倒序'),
  password('lock', '口令加密');

  const CipherScheme(this.wire, this.label);

  final String wire;
  final String label;

  bool get needsPassword => this == CipherScheme.password;

  static CipherScheme? fromWire(String value) {
    for (final CipherScheme scheme in CipherScheme.values) {
      if (scheme.wire == value) {
        return scheme;
      }
    }
    return null;
  }
}

final class CipherException implements Exception {
  const CipherException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract final class CipherCodec {
  static const String _passwordPrefix = 'MWC1:';
  static const int _pbkdf2Iterations = 60000;

  static Future<String> encode(
    CipherScheme scheme,
    String text, {
    String? password,
  }) async {
    switch (scheme) {
      case CipherScheme.base64:
        return base64Encode(utf8.encode(text));
      case CipherScheme.hex:
        return utf8
            .encode(text)
            .map((int b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
      case CipherScheme.rot13:
        return _rotate(text);
      case CipherScheme.morse:
        return _toMorse(text);
      case CipherScheme.reverse:
        return String.fromCharCodes(text.runes.toList().reversed);
      case CipherScheme.password:
        return _lock(text, _requirePassword(password));
    }
  }

  static Future<String> decode(
    CipherScheme scheme,
    String data, {
    String? password,
  }) async {
    try {
      switch (scheme) {
        case CipherScheme.base64:
          return utf8.decode(base64Decode(data.trim()));
        case CipherScheme.hex:
          return utf8.decode(_fromHex(data.trim()));
        case CipherScheme.rot13:
          return _rotate(data);
        case CipherScheme.morse:
          return _fromMorse(data);
        case CipherScheme.reverse:
          return String.fromCharCodes(data.runes.toList().reversed);
        case CipherScheme.password:
          return _unlock(data.trim(), _requirePassword(password));
      }
    } on CipherException {
      rethrow;
    } on Object {
      throw CipherException('不是有效的${scheme.label}内容');
    }
  }

  /// Best-effort decoding of pasted text: returns the first scheme that
  /// produces readable output (password-locked text is recognised but needs
  /// a password).
  static Future<({CipherScheme scheme, String text})?> detect(String input) async {
    final String data = input.trim();
    if (data.isEmpty) {
      return null;
    }
    if (data.startsWith(_passwordPrefix)) {
      throw const CipherException('这是口令加密内容，请使用 /unlock 口令 解码');
    }
    if (RegExp(r'^[.\-/ ]+$').hasMatch(data)) {
      return (scheme: CipherScheme.morse, text: _fromMorse(data));
    }
    if (data.length.isEven && RegExp(r'^[0-9a-fA-F]+$').hasMatch(data)) {
      try {
        return (scheme: CipherScheme.hex, text: utf8.decode(_fromHex(data)));
      } on Object {
        // Fall through to Base64.
      }
    }
    if (data.length % 4 == 0 && RegExp(r'^[A-Za-z0-9+/]+=*$').hasMatch(data)) {
      try {
        return (scheme: CipherScheme.base64, text: utf8.decode(base64Decode(data)));
      } on Object {
        // Fall through to ROT13.
      }
    }
    return (scheme: CipherScheme.rot13, text: _rotate(data));
  }

  static String _requirePassword(String? password) {
    if (password == null || password.isEmpty) {
      throw const CipherException('需要口令');
    }
    return password;
  }

  // ---------------------------------------------------------------- ROT13

  /// ROT13 for Latin letters plus a half-turn of the CJK Unified Ideographs
  /// block, so Chinese text is scrambled too. Applying it twice restores the text.
  static String _rotate(String text) {
    const int cjkStart = 0x4E00;
    const int cjkSize = 0x9FFF - 0x4E00 + 1;
    final StringBuffer out = StringBuffer();
    for (final int rune in text.runes) {
      if (rune >= 0x41 && rune <= 0x5A) {
        out.writeCharCode((rune - 0x41 + 13) % 26 + 0x41);
      } else if (rune >= 0x61 && rune <= 0x7A) {
        out.writeCharCode((rune - 0x61 + 13) % 26 + 0x61);
      } else if (rune >= cjkStart && rune < cjkStart + cjkSize) {
        out.writeCharCode((rune - cjkStart + cjkSize ~/ 2) % cjkSize + cjkStart);
      } else {
        out.writeCharCode(rune);
      }
    }
    return out.toString();
  }

  // ---------------------------------------------------------------- Morse

  static const Map<String, String> _morse = <String, String>{
    'A': '.-', 'B': '-...', 'C': '-.-.', 'D': '-..', 'E': '.', 'F': '..-.',
    'G': '--.', 'H': '....', 'I': '..', 'J': '.---', 'K': '-.-', 'L': '.-..',
    'M': '--', 'N': '-.', 'O': '---', 'P': '.--.', 'Q': '--.-', 'R': '.-.',
    'S': '...', 'T': '-', 'U': '..-', 'V': '...-', 'W': '.--', 'X': '-..-',
    'Y': '-.--', 'Z': '--..', '0': '-----', '1': '.----', '2': '..---',
    '3': '...--', '4': '....-', '5': '.....', '6': '-....', '7': '--...',
    '8': '---..', '9': '----.', '.': '.-.-.-', ',': '--..--', '?': '..--..',
    "'": '.----.', '!': '-.-.--', ':': '---...', ';': '-.-.-.', '=': '-...-',
    '+': '.-.-.', '-': '-....-', '_': '..--.-', '"': '.-..-.', r'$': '...-..-',
    '@': '.--.-.', '&': '.-...',
  };
  static const String _open = '-.--.';
  static const String _close = '-.--.-';

  /// Letters map to standard Morse; any other character (e.g. Chinese) is
  /// written as its code point in hex inside Morse parentheses.
  static String _toMorse(String text) {
    final List<String> words = <String>[];
    for (final String word in text.split(RegExp(r'\s+'))) {
      if (word.isEmpty) {
        continue;
      }
      final List<String> codes = <String>[];
      for (final int rune in word.runes) {
        final String char = String.fromCharCode(rune).toUpperCase();
        final String? code = char == '(' || char == ')' ? null : _morse[char];
        if (code != null) {
          codes.add(code);
        } else {
          codes.add(_open);
          for (final String digit in rune.toRadixString(16).toUpperCase().split('')) {
            codes.add(_morse[digit]!);
          }
          codes.add(_close);
        }
      }
      words.add(codes.join(' '));
    }
    return words.join(' / ');
  }

  static String _fromMorse(String data) {
    final Map<String, String> reverse = <String, String>{
      for (final MapEntry<String, String> entry in _morse.entries) entry.value: entry.key,
    };
    final StringBuffer out = StringBuffer();
    final List<String> words = data.trim().split(RegExp(r'\s*/\s*'));
    for (int w = 0; w < words.length; w += 1) {
      if (w > 0) {
        out.write(' ');
      }
      final List<String> codes =
          words[w].split(RegExp(r'\s+')).where((String c) => c.isNotEmpty).toList();
      for (int i = 0; i < codes.length; i += 1) {
        if (codes[i] == _open) {
          final StringBuffer hex = StringBuffer();
          i += 1;
          while (i < codes.length && codes[i] != _close) {
            hex.write(reverse[codes[i]] ?? (throw const CipherException('摩斯码格式错误')));
            i += 1;
          }
          out.writeCharCode(int.parse(hex.toString(), radix: 16));
          continue;
        }
        out.write(reverse[codes[i]] ?? (throw const CipherException('摩斯码格式错误')));
      }
    }
    return out.toString();
  }

  // ------------------------------------------------------------- password

  static Future<String> _lock(String text, String password) async {
    final List<int> salt = SecretKeyData.random(length: 16).bytes;
    final SecretKey key = await _derive(password, salt);
    final SecretBox box = await AesGcm.with256bits().encrypt(
      utf8.encode(text),
      secretKey: key,
    );
    final Uint8List packed = Uint8List.fromList(<int>[
      ...salt,
      ...box.nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
    return '$_passwordPrefix${base64Encode(packed)}';
  }

  static Future<String> _unlock(String data, String password) async {
    if (!data.startsWith(_passwordPrefix)) {
      throw const CipherException('不是口令加密内容');
    }
    final Uint8List packed = base64Decode(data.substring(_passwordPrefix.length));
    if (packed.length < 16 + 12 + 16) {
      throw const CipherException('口令加密内容已损坏');
    }
    final List<int> salt = packed.sublist(0, 16);
    final List<int> nonce = packed.sublist(16, 28);
    final List<int> cipherText = packed.sublist(28, packed.length - 16);
    final Mac mac = Mac(packed.sublist(packed.length - 16));
    try {
      final List<int> plain = await AesGcm.with256bits().decrypt(
        SecretBox(cipherText, nonce: nonce, mac: mac),
        secretKey: await _derive(password, salt),
      );
      return utf8.decode(plain);
    } on SecretBoxAuthenticationError {
      throw const CipherException('口令错误');
    }
  }

  static Future<SecretKey> _derive(String password, List<int> salt) =>
      Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: _pbkdf2Iterations,
        bits: 256,
      ).deriveKeyFromPassword(password: password, nonce: salt);

  static Uint8List _fromHex(String hex) {
    if (hex.length.isOdd) {
      throw const FormatException('hex');
    }
    return Uint8List.fromList(<int>[
      for (int i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16),
    ]);
  }
}

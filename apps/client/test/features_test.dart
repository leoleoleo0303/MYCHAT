import 'package:flutter_test/flutter_test.dart';
import 'package:mywechat_client/models/ai_models.dart';
import 'package:mywechat_client/models/message_models.dart';
import 'package:mywechat_client/services/cipher_codec.dart';
import 'package:mywechat_client/services/music_service.dart';
import 'package:mywechat_client/widgets/common_widgets.dart';
import 'package:mywechat_client/widgets/map_widgets.dart';

void main() {
  group('CipherCodec', () {
    const List<String> samples = <String>[
      'Hello, World! 123',
      '你好，世界：今晚八点见',
      'Mixed 中文 and emoji 😀 / symbols ?=+',
    ];

    for (final CipherScheme scheme in CipherScheme.values) {
      test('${scheme.wire} round-trips', () async {
        for (final String sample in samples) {
          final String encoded =
              await CipherCodec.encode(scheme, sample, password: 'p@ss 口令');
          expect(encoded, isNot(sample), reason: 'encoded output must differ');
          final String decoded =
              await CipherCodec.decode(scheme, encoded, password: 'p@ss 口令');
          // Morse code has no letter case and one kind of word gap.
          expect(
            decoded,
            scheme == CipherScheme.morse
                ? sample.toUpperCase().replaceAll(RegExp(r'\s+'), ' ')
                : sample,
          );
        }
      });
    }

    test('rot13 scrambles Chinese text', () async {
      final String encoded = await CipherCodec.encode(CipherScheme.rot13, '你好');
      expect(encoded.contains('你'), isFalse);
      expect(encoded.contains('好'), isFalse);
    });

    test('password scheme rejects a wrong or missing password', () async {
      final String locked =
          await CipherCodec.encode(CipherScheme.password, 'secret', password: 'right');
      expect(locked.startsWith('MWC1:'), isTrue);
      await expectLater(
        CipherCodec.decode(CipherScheme.password, locked, password: 'wrong'),
        throwsA(isA<CipherException>()),
      );
      await expectLater(
        CipherCodec.decode(CipherScheme.password, locked),
        throwsA(isA<CipherException>()),
      );
    });

    test('password scheme uses a fresh salt and nonce each time', () async {
      final String a = await CipherCodec.encode(CipherScheme.password, 'x', password: 'k');
      final String b = await CipherCodec.encode(CipherScheme.password, 'x', password: 'k');
      expect(a, isNot(b));
    });

    test('invalid input reports a readable error', () async {
      await expectLater(
        CipherCodec.decode(CipherScheme.base64, '%%%not base64%%%'),
        throwsA(isA<CipherException>()),
      );
      await expectLater(
        CipherCodec.decode(CipherScheme.hex, 'zz'),
        throwsA(isA<CipherException>()),
      );
    });

    test('detect recognises hex, base64 and morse', () async {
      final String hex = await CipherCodec.encode(CipherScheme.hex, '密文');
      final String b64 = await CipherCodec.encode(CipherScheme.base64, 'hello world');
      final String morse = await CipherCodec.encode(CipherScheme.morse, 'SOS');
      expect((await CipherCodec.detect(hex))?.text, '密文');
      expect((await CipherCodec.detect(b64))?.text, 'hello world');
      expect((await CipherCodec.detect(morse))?.text, 'SOS');
      expect(CipherScheme.fromWire('b64'), CipherScheme.base64);
      expect(CipherScheme.fromWire('nope'), isNull);
    });

    test('detect asks for a password for locked text', () async {
      final String locked =
          await CipherCodec.encode(CipherScheme.password, 'x', password: 'k');
      await expectLater(CipherCodec.detect(locked), throwsA(isA<CipherException>()));
    });
  });

  group('CipherPayload', () {
    test('JSON round-trip keeps scheme, data and hint', () {
      final CipherPayload payload = CipherPayload(
        scheme: 'lock',
        data: 'MWC1:abc',
        hint: '生日',
        sentAt: DateTime.utc(2026, 12, 1, 8),
      );
      final CipherPayload parsed = CipherPayload.fromJson(payload.toJson());
      expect(parsed.scheme, 'lock');
      expect(parsed.data, 'MWC1:abc');
      expect(parsed.hint, '生日');
      expect(parsed.sentAt, DateTime.utc(2026, 12, 1, 8));
    });

    test('rejects empty data and the wrong type', () {
      expect(
        () => CipherPayload.fromJson(<String, dynamic>{
          'v': 1,
          'type': 'cipher',
          'scheme': 'b64',
          'data': '',
          'sentAt': '2026-12-01T00:00:00Z',
        }),
        throwsFormatException,
      );
      expect(
        () => CipherPayload.fromJson(<String, dynamic>{
          'v': 1,
          'type': 'text',
          'scheme': 'b64',
          'data': 'aGk=',
          'sentAt': '2026-12-01T00:00:00Z',
        }),
        throwsFormatException,
      );
    });
  });

  group('AiSettings.importFrom', () {
    const AiSettings base = AiSettings();

    test('reads KEY=VALUE environment lines', () {
      final AiSettings value = base.importFrom(
        'export OPENAI_BASE_URL="https://api.deepseek.com/v1/"\n'
        'OPENAI_API_KEY=sk-test-123\n'
        'OPENAI_MODEL=deepseek-chat\n',
      );
      expect(value.baseUrl, 'https://api.deepseek.com/v1');
      expect(value.apiKey, 'sk-test-123');
      expect(value.chatModel, 'deepseek-chat');
      expect(value.providerId, 'deepseek');
      expect(value.chatReady, isTrue);
    });

    test('reads OpenAI-style JSON and does not mistake image_model for the chat model', () {
      final AiSettings value = base.importFrom(
        '{"image_model":"cogview-3-flash","base_url":"https://open.bigmodel.cn/api/paas/v4",'
        '"api_key":"abc.def","model":"glm-4-flash"}',
      );
      expect(value.chatModel, 'glm-4-flash');
      expect(value.imageModel, 'cogview-3-flash');
      expect(value.providerId, 'zhipu');
    });

    test('reads this app\'s export', () {
      final AiSettings source = base.copyWith(
        providerId: 'kimi',
        baseUrl: 'https://api.moonshot.cn/v1',
        chatModel: 'moonshot-v1-8k',
        apiKey: 'sk-kimi',
      );
      final AiSettings value = base.importFrom(source.exportJson(includeKey: true));
      expect(value.baseUrl, source.baseUrl);
      expect(value.chatModel, source.chatModel);
      expect(value.apiKey, 'sk-kimi');
      expect(source.exportJson().contains('sk-kimi'), isFalse);
    });

    test('a pasted key alone keeps the current provider', () {
      final AiSettings value = base.importFrom('API_KEY=sk-only');
      expect(value.apiKey, 'sk-only');
      expect(value.providerId, base.providerId);
      expect(value.baseUrl, base.baseUrl);
    });

    test('rejects text without any known field', () {
      expect(() => base.importFrom('hello world'), throwsFormatException);
      expect(() => base.importFrom(''), throwsFormatException);
      expect(() => base.importFrom('base_url=not a url'), throwsFormatException);
    });

    test('chatReady needs a key unless the provider runs locally', () {
      expect(base.chatReady, isFalse);
      final AiSettings ollama = base.copyWith(
        providerId: 'ollama',
        baseUrl: 'http://localhost:11434/v1',
        chatModel: 'qwen2.5:7b',
      );
      expect(ollama.chatReady, isTrue);
    });

    test('AiChatTurn JSON round-trip', () {
      final AiChatTurn turn = AiChatTurn(
        role: 'assistant',
        content: '你好',
        at: DateTime.utc(2026, 12, 1),
        failed: true,
      );
      final AiChatTurn parsed = AiChatTurn.fromJson(turn.toJson());
      expect(parsed.role, 'assistant');
      expect(parsed.content, '你好');
      expect(parsed.failed, isTrue);
      expect(parsed.mine, isFalse);
    });
  });

  group('Gcj02', () {
    test('shifts points inside China by a few hundred metres', () {
      final (double lat, double lng) = Gcj02.fromWgs84(31.2304, 121.4737);
      expect((lat - 31.2304).abs(), inInclusiveRange(0.0005, 0.005));
      expect((lng - 121.4737).abs(), inInclusiveRange(0.0005, 0.01));
    });

    test('leaves points outside China unchanged', () {
      final (double lat, double lng) = Gcj02.fromWgs84(48.8566, 2.3522);
      expect(lat, 48.8566);
      expect(lng, 2.3522);
    });
  });

  group('MusicTrack', () {
    test('parses an Openverse result', () {
      final MusicTrack track = MusicTrack.fromOpenverse(<String, dynamic>{
        'id': '5d08a8ad',
        'title': 'Old Movie Ragtime Piano',
        'url': 'https://prod-1.storage.jamendo.com/?trackid=923463&format=mp32',
        'creator': 'Akashic Records',
        'license': 'by-nc-nd',
        'license_version': '3.0',
        'foreign_landing_url': 'https://www.jamendo.com/track/923463',
        'source': 'jamendo',
        'duration': 72000,
        'thumbnail': 'https://api.openverse.org/v1/audio/5d08a8ad/thumb/',
      });
      expect(track.id, 'ov:5d08a8ad');
      expect(track.kind, MusicSourceKind.online);
      expect(track.duration, const Duration(seconds: 72));
      expect(track.license, 'CC BY-NC-ND 3.0');
      expect(track.subtitle, contains('Akashic Records'));
    });

    test('recognises audio file names and formats durations', () {
      expect(MusicService.isAudioFileName('song.FLAC'), isTrue);
      expect(MusicService.isAudioFileName('album.ape'), isTrue);
      expect(MusicService.isAudioFileName('notes.txt'), isFalse);
      expect(MusicService.titleFromFileName('my_song.mp3'), 'my song');
      expect(formatTrackDuration(const Duration(seconds: 65)), '1:05');
      expect(formatTrackDuration(const Duration(hours: 1, seconds: 5)), '1:00:05');
    });
  });

  group('listTime', () {
    final DateTime now = DateTime(2026, 12, 3, 15, 30);

    test('formats by distance from today', () {
      expect(listTime(DateTime(2026, 12, 3, 9, 5), now: now), '09:05');
      expect(listTime(DateTime(2026, 12, 2, 23, 0), now: now), '昨天');
      expect(listTime(DateTime(2026, 11, 30, 8, 0), now: now), startsWith('星期'));
      expect(listTime(DateTime(2026, 3, 7), now: now), '3月7日');
      expect(listTime(DateTime(2025, 3, 7), now: now), '2025/3/7');
    });
  });
}

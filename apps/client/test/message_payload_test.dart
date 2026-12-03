import 'package:flutter_test/flutter_test.dart';
import 'package:mywechat_client/models/message_models.dart';

void main() {
  group('LocationPayload', () {
    test('round-trips through JSON and builds an AMap WGS-84 link', () {
      final LocationPayload original = LocationPayload(
        latitude: 31.2304,
        longitude: 121.4737,
        accuracyMeters: 12.5,
        label: '人民广场',
        sentAt: DateTime.utc(2026, 12, 1, 8),
      );
      final LocationPayload parsed = LocationPayload.fromJson(original.toJson());
      expect(parsed.latitude, 31.2304);
      expect(parsed.longitude, 121.4737);
      expect(parsed.accuracyMeters, 12.5);
      expect(parsed.label, '人民广场');
      expect(parsed.coordinatesLabel, '31.23040, 121.47370');

      final Uri uri = parsed.amapUri;
      expect(uri.host, 'uri.amap.com');
      expect(uri.queryParameters['position'], '121.473700,31.230400');
      expect(uri.queryParameters['coordinate'], 'wgs84');
    });

    test('accepts integer coordinates and rejects out-of-range ones', () {
      final Map<String, dynamic> json = <String, dynamic>{
        'v': 1,
        'type': 'location',
        'lat': 30,
        'lng': 120,
        'sentAt': '2026-12-01T00:00:00.000Z',
      };
      expect(LocationPayload.fromJson(json).latitude, 30.0);
      expect(
        () => LocationPayload.fromJson(<String, dynamic>{...json, 'lat': 91}),
        throwsFormatException,
      );
      expect(
        () => LocationPayload.fromJson(<String, dynamic>{...json, 'lng': 'x'}),
        throwsFormatException,
      );
    });
  });

  group('ReplyReference', () {
    test('parses valid quotes and ignores malformed ones', () {
      final ReplyReference? reply = ReplyReference.tryParse(<String, dynamic>{
        'id': 'm1',
        'sender': 'u1',
        'preview': 'x' * 500,
      });
      expect(reply?.messageId, 'm1');
      expect(reply?.preview.length, ReplyReference.maxPreviewLength);
      expect(ReplyReference.tryParse(<String, dynamic>{'id': 1}), isNull);
      expect(ReplyReference.tryParse('nope'), isNull);
    });
  });

  test('previewText summarises every message type', () {
    expect(const DecryptedMessage.text('a\n b').previewText, 'a b');
    expect(
      DecryptedMessage.location(
        LocationPayload(latitude: 1, longitude: 2, sentAt: DateTime.utc(2026)),
      ).previewText,
      '[位置] 1.00000, 2.00000',
    );
  });
}

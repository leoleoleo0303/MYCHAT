import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mywechat_client/models/auth_models.dart';
import 'package:mywechat_client/models/message_models.dart';
import 'package:mywechat_client/services/api_client.dart';
import 'package:mywechat_client/services/backup_archive.dart';
import 'package:mywechat_client/services/backup_platform.dart';
import 'package:mywechat_client/services/e2ee_service.dart';
import 'package:mywechat_client/services/local_backup_service.dart';
import 'package:mywechat_client/services/message_archive.dart';
import 'package:mywechat_client/services/message_service.dart';
import 'package:mywechat_client/services/realtime_service.dart';
import 'package:mywechat_client/services/secure_storage_service.dart';
import 'package:mywechat_client/services/vault_crypto.dart';
import 'package:mywechat_client/services/vault_files.dart';
import 'package:mywechat_client/services/vault_files_memory.dart';

import 'support/memory_secure_storage.dart';

const String _password = 'correct-horse-battery-staple';

MessageView _message(
  String id, {
  String conversationId = 'c0000000-0000-4000-8000-000000000001',
  DateTime? createdAt,
  DateTime? editedAt,
  MessageKind kind = MessageKind.text,
}) =>
    MessageView(
      id: id,
      clientMessageId: 'client-$id',
      conversationId: conversationId,
      senderUserId: 'u1',
      kind: kind,
      encryptedPayload: 'x',
      signature: 'x',
      protocolVersion: 'e2ee-v1',
      createdAt: createdAt ?? DateTime.utc(2026, 12, 3, 10),
      wrappedKey: null,
      senderDevice: const SenderDevice(
        id: 'd1',
        userId: 'u1',
        encryptionPublicKey: 'k',
        signingPublicKey: 'k',
        revokedAt: null,
      ),
      editedAt: editedAt,
    );

Future<({BackupHeader header, Uint8List key})> _header({
  String username = 'alice',
  String userId = 'u1',
}) async {
  final Uint8List key = VaultCrypto.newKey();
  final KdfParams kdf = KdfParams(salt: VaultCrypto.randomBytes(16));
  final Uint8List wrapped = await VaultCrypto.seal(
    await VaultCrypto.deriveKek(_password, kdf),
    key,
    BackupHeader.wrapAssociatedData(username: username, userId: userId, kdf: kdf),
  );
  return (
    header: BackupHeader(
      archiveId: 'archive-1',
      createdAt: DateTime.utc(2026, 12, 3),
      username: username,
      userId: userId,
      displayName: 'Alice',
      kind: 'auto',
      kdf: kdf,
      wrappedKey: wrapped,
    ),
    key: key,
  );
}

Future<Uint8List> _archive(
  BackupHeader header,
  Uint8List key,
  Map<String, String> entries,
) async {
  final MemoryByteSink sink = MemoryByteSink();
  final BackupWriter writer = await BackupWriter.start(sink, header, key);
  for (final MapEntry<String, String> entry in entries.entries) {
    await writer.add(entry.key, utf8.encode(entry.value));
  }
  await writer.finish();
  return sink.takeBytes();
}

/// Keeps published backups in memory, like Download/MYChat would.
final class _MemoryPlatform implements BackupPlatform {
  final Map<String, Uint8List> published = <String, Uint8List>{};

  @override
  bool get supportsAutoBackup => true;

  @override
  String get autoBackupFolder => 'memory';

  @override
  Future<BackupBuffer> createBuffer() async => _Buffer();

  @override
  Future<String> publish(BackupBuffer buffer, String fileName) async {
    published[fileName] = (buffer as _Buffer).sink.takeBytes();
    return 'memory/$fileName';
  }

  @override
  Future<String?> export(BackupBuffer buffer, String fileName) =>
      publish(buffer, fileName);

  @override
  Future<BackupFile?> findAutomatic(String fileName) async {
    final Uint8List? bytes = published[fileName];
    return bytes == null
        ? null
        : BackupFile(label: fileName, open: () async => MemoryByteSource(bytes));
  }

  @override
  Future<BackupFile?> pick() async => null;
}

final class _Buffer implements BackupBuffer {
  final MemoryByteSink sink = MemoryByteSink();

  @override
  Future<void> add(List<int> bytes) => sink.add(bytes);

  @override
  Future<void> close() => sink.close();

  @override
  Future<void> discard() async => sink.takeBytes();
}

/// One install: its own secure storage, vault files, and services.
final class _Install {
  _Install(this.platform)
      : secure = MemorySecureStorage(),
        files = MemoryVaultFiles() {
    storage = SecureStorageService(storage: secure);
    api = ApiClient(storage: storage);
    messages = MessageService(api: api, storage: storage, e2ee: E2eeService());
    backup = LocalBackupService(
      storage: storage,
      api: api,
      realtime: RealtimeService(),
      messages: messages,
      platform: platform,
      openFiles: (_) => files,
    );
  }

  final _MemoryPlatform platform;
  final MemorySecureStorage secure;
  final MemoryVaultFiles files;
  late final SecureStorageService storage;
  late final ApiClient api;
  late final MessageService messages;
  late final LocalBackupService backup;

  SessionData session(String deviceId) => SessionData(
        username: 'alice',
        accessToken: 'a',
        refreshToken: 'r',
        accessTokenExpiresAt: DateTime.utc(2030),
        user: const UserProfile(id: 'u1', username: 'alice', displayName: 'Alice'),
        device: AuthDevice(id: deviceId, name: 'test', platform: 'ANDROID'),
      );
}

void main() {
  group('backup container', () {
    test('round-trips entries and unlocks only with the password', () async {
      final (:BackupHeader header, :Uint8List key) = await _header();
      final Uint8List bytes = await _archive(header, key, <String, String>{
        'settings/ai.json': '{"enabled":true}',
        'messages/c1/2026-12.jsonl': '{"id":"m1"}\n',
      });

      final BackupReader reader = await BackupReader.open(MemoryByteSource(bytes));
      expect(reader.header.username, 'alice');
      expect(await reader.header.unlock(_password), key);
      final List<BackupEntry> entries = await reader.readAll(key);
      expect(entries.map((BackupEntry e) => e.path), <String>[
        'settings/ai.json',
        'messages/c1/2026-12.jsonl',
      ]);
      expect(utf8.decode(entries.first.bytes), '{"enabled":true}');

      final BackupReader again = await BackupReader.open(MemoryByteSource(bytes));
      await expectLater(
        again.header.unlock('wrong password'),
        throwsA(isA<VaultAuthException>()),
      );
    });

    test('rejects edited headers, flipped bytes and truncation', () async {
      final (:BackupHeader header, :Uint8List key) = await _header();
      final Uint8List bytes = await _archive(header, key, <String, String>{
        'settings/ai.json': '{"enabled":true}',
      });

      // Renaming the account in the plain header breaks the wrapped key.
      final String text = latin1.decode(bytes);
      final Uint8List renamed =
          Uint8List.fromList(latin1.encode(text.replaceFirst('"alice"', '"mallo"')));
      final BackupReader edited = await BackupReader.open(MemoryByteSource(renamed));
      await expectLater(
        edited.header.unlock(_password),
        throwsA(isA<VaultAuthException>()),
      );

      final Uint8List flipped = Uint8List.fromList(bytes);
      flipped[flipped.length - 40] ^= 0x01;
      final BackupReader damaged = await BackupReader.open(MemoryByteSource(flipped));
      await expectLater(damaged.readAll(key), throwsA(isA<VaultAuthException>()));

      // Drop the manifest and end marker: the reader must notice.
      final MemoryByteSink sink = MemoryByteSink();
      final BackupWriter writer = await BackupWriter.start(sink, header, key);
      await writer.add('settings/ai.json', utf8.encode('{}'));
      final Uint8List partial = Uint8List.fromList(<int>[...sink.takeBytes(), 0, 0]);
      final BackupReader truncated = await BackupReader.open(MemoryByteSource(partial));
      await expectLater(truncated.readAll(key), throwsA(isA<FormatException>()));
    });
  });

  group('MessageArchive', () {
    test('stores typed records per month and reads them back', () async {
      final MemoryVaultFiles files = MemoryVaultFiles();
      final Uint8List key = VaultCrypto.newKey();
      final MessageArchive archive = MessageArchive(files: files, key: key);
      await archive.record(
        _message('m1'),
        const DecryptedMessage.text('你好 MYChat'),
      );
      await archive.record(
        _message('m2', createdAt: DateTime.utc(2026, 11, 30)),
        DecryptedMessage.location(LocationPayload(
          latitude: 31.2,
          longitude: 121.5,
          label: '上海',
          sentAt: DateTime.utc(2026, 11, 30),
        )),
      );
      await archive.flush();

      final List<String> paths =
          (await files.list('messages/')).map((VaultFileInfo f) => f.path).toList()..sort();
      expect(paths, <String>[
        'messages/c0000000-0000-4000-8000-000000000001/2026-11.jsonl',
        'messages/c0000000-0000-4000-8000-000000000001/2026-12.jsonl',
      ]);
      // Sealed at rest: the plaintext is not in the file.
      final Uint8List raw = (await files.read(paths.last))!;
      expect(utf8.decode(raw, allowMalformed: true).contains('MYChat'), isFalse);

      final MessageArchive reopened = MessageArchive(files: files, key: key);
      expect((await reopened.lookup(_message('m1')))?.text, '你好 MYChat');
      expect(
        (await reopened.lookup(_message('m2', createdAt: DateTime.utc(2026, 11, 30))))
            ?.location
            ?.label,
        '上海',
      );
      // Another key cannot read it.
      final MessageArchive stranger =
          MessageArchive(files: files, key: VaultCrypto.newKey());
      expect(await stranger.lookup(_message('m1')), isNull);
    });

    test('applies recall, delete, edit and pruning', () async {
      final MessageArchive archive =
          MessageArchive(files: MemoryVaultFiles(), key: VaultCrypto.newKey());
      for (final String id in <String>['a', 'b', 'c']) {
        await archive.record(
          _message(id, createdAt: DateTime.utc(2026, 12, 3, id.codeUnitAt(0) - 90)),
          DecryptedMessage.text('text $id'),
        );
      }
      final String conversation = _message('a').conversationId;

      expect(await archive.markRecalled(conversation, 'a', DateTime.utc(2026, 12, 4)), isTrue);
      expect(await archive.lookup(_message('a', createdAt: DateTime.utc(2026, 12, 3, 7))), isNull);

      expect(await archive.remove(conversation, 'b'), isTrue);
      expect((await archive.messagesOf(conversation)).map((ArchivedMessage m) => m.id),
          <String>['a', 'c']);

      final MessageView edited = _message(
        'c',
        createdAt: DateTime.utc(2026, 12, 3, 9),
        editedAt: DateTime.utc(2026, 12, 3, 11),
      );
      expect(await archive.isCurrent(edited), isFalse);
      await archive.record(edited, const DecryptedMessage.text('edited'));
      expect(await archive.isCurrent(edited), isTrue);
      expect((await archive.lookup(edited))?.text, 'edited');

      // The server no longer returns "c" between these times.
      expect(
        await archive.pruneRange(
          conversationId: conversation,
          after: DateTime.utc(2026, 12, 3, 8),
          present: const <String>{},
        ),
        1,
      );
      expect((await archive.messagesOf(conversation)).map((ArchivedMessage m) => m.id),
          <String>['a']);
    });
  });

  group('LocalBackupService', () {
    test('a fresh install restores keys, settings and history', () async {
      final _MemoryPlatform platform = _MemoryPlatform();
      final _Install first = _Install(platform);
      final DeviceIdentity identity = await first.storage.getOrCreateIdentity('alice');
      await first.backup.attach(first.session('device-1'));
      await first.backup.ensureEnabled(_password);
      await first.storage.writeAccountValue('alice', 'ai.settings', '{"enabled":true}');
      await first.storage.writeAccountValue('alice', 'ai.conv.c1', '{"mode":"draft"}');
      await first.storage.writeAccountValue(
        'alice',
        'ai.chat',
        jsonEncode(<Object>[
          <String, String>{'role': 'user', 'content': '你好'},
          <String, String>{'role': 'assistant', 'content': '你好！'},
        ]),
      );
      await first.storage.writeAccountValue('alice', 'misc.flag', 'on');
      await first.messages.archive!.record(
        _message('m1'),
        const DecryptedMessage.text('before reinstall'),
      );

      final BackupSummary summary = await first.backup.backupNow(syncHistory: false);
      expect(summary.messages, 1);
      expect(summary.settings, 4);
      expect(platform.published.keys, <String>['MYChat-alice.mychat']);

      // "Reinstall": new secure storage and vault, same shared folder.
      final _Install second = _Install(platform);
      expect(await second.storage.readIdentity('alice'), isNull);
      final BackupFile file = (await second.backup.findAutomatic('alice'))!;

      await expectLater(
        second.backup.restore(file, username: 'alice', password: 'nope', signedIn: false),
        throwsA(isA<VaultAuthException>()),
      );
      await expectLater(
        second.backup.restore(file, username: 'bob', password: _password, signedIn: false),
        throwsA(isA<BackupMismatchException>()),
      );

      final RestoreResult result = await second.backup.restore(
        file,
        username: 'alice',
        password: _password,
        signedIn: false,
      );
      expect(result.identityRestored, isTrue);
      expect(result.summary.messages, 1);
      final DeviceIdentity restored = (await second.storage.readIdentity('alice'))!;
      expect(restored.encryptionPrivateKey, identity.encryptionPrivateKey);
      expect(restored.signingPrivateKey, identity.signingPrivateKey);

      final Map<String, String> values =
          await second.storage.readAllAccountValues('alice');
      expect(values['ai.settings'], '{"enabled":true}');
      expect(values['ai.conv.c1'], '{"mode":"draft"}');
      expect(values['misc.flag'], 'on');
      expect(jsonDecode(values['ai.chat']!), hasLength(2));

      // Signed in on the restored device: history and backups keep working
      // with the same password.
      await second.backup.attach(second.session('device-1'));
      expect(second.backup.enabled, isTrue);
      expect(
        (await second.messages.archive!.lookup(_message('m1')))?.text,
        'before reinstall',
      );
      await second.backup.backupNow(syncHistory: false);
      final BackupReader reader = await BackupReader.open(
        MemoryByteSource(platform.published['MYChat-alice.mychat']!),
      );
      expect(await reader.header.unlock(_password), hasLength(32));
    });

    test('restoring into a session with other keys reports the switch', () async {
      final _MemoryPlatform platform = _MemoryPlatform();
      final _Install first = _Install(platform);
      await first.storage.getOrCreateIdentity('alice');
      await first.backup.attach(first.session('device-1'));
      await first.backup.ensureEnabled(_password);
      await first.backup.backupNow(syncHistory: false);

      final _Install second = _Install(platform);
      await second.storage.getOrCreateIdentity('alice');
      await second.backup.attach(second.session('device-2'));
      final RestoreResult result = await second.backup.restore(
        (await second.backup.findAutomatic('alice'))!,
        username: 'alice',
        password: _password,
        signedIn: true,
      );
      expect(result.identityRestored, isFalse);
      expect(result.identityDiffers, isTrue);
      expect(result.backupIdentity, isNotNull);
      // The current install's own key gained a wrap during the restore.
      expect(second.backup.enabled, isTrue);
    });
  });
}

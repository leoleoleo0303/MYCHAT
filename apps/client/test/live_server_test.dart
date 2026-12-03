// End-to-end check of the shared client service layer against a running
// server. Skipped unless explicitly enabled:
//
//   flutter test test/live_server_test.dart \
//     --dart-define=LIVE_SERVER=true \
//     --dart-define=API_BASE_URL=http://localhost:3000/api
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mywechat_client/models/auth_models.dart';
import 'package:mywechat_client/models/circle_models.dart';
import 'package:mywechat_client/models/conversation_models.dart';
import 'package:mywechat_client/models/friend_models.dart';
import 'package:mywechat_client/models/message_models.dart';
import 'package:mywechat_client/models/realtime_models.dart';
import 'package:mywechat_client/models/user_models.dart';
import 'package:mywechat_client/services/api_client.dart';
import 'package:mywechat_client/services/cipher_codec.dart';
import 'package:mywechat_client/services/e2ee_service.dart';
import 'package:mywechat_client/services/message_service.dart';
import 'package:mywechat_client/services/realtime_service.dart';
import 'package:mywechat_client/services/secure_storage_service.dart';

import 'support/memory_secure_storage.dart';

const bool _enabled = bool.fromEnvironment('LIVE_SERVER');

/// One signed-in user with its own key store, API client, and socket.
final class _Client {
  _Client(this.username)
      : storage = SecureStorageService(storage: MemorySecureStorage()) {
    api = ApiClient(storage: storage);
    messages = MessageService(api: api, storage: storage, e2ee: E2eeService());
  }

  final String username;
  final SecureStorageService storage;
  late final ApiClient api;
  late final MessageService messages;
  final RealtimeService realtime = RealtimeService();

  SessionData get session => api.session!;

  Future<void> register() async {
    final DeviceIdentity identity = await storage.getOrCreateIdentity(username);
    await api.register(
      username: username,
      displayName: '测试 $username',
      password: 'correct-horse-battery-staple',
      deviceName: '集成测试',
      platform: 'DESKTOP',
      identity: identity,
    );
  }

  Future<void> dispose() async {
    await realtime.dispose();
    api.dispose();
  }
}

Future<T> _firstEvent<T extends RealtimeEvent>(
  RealtimeService realtime,
  bool Function(T event) where,
) =>
    realtime.events
        .where((RealtimeEvent event) => event is T && where(event))
        .cast<T>()
        .first
        .timeout(const Duration(seconds: 15));

Future<void> _waitConnected(RealtimeService realtime) async {
  final DateTime deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!realtime.isConnected) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('实时连接未建立');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  final String run = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
  late _Client alice;
  late _Client bob;
  late _Client carol;
  late ConversationView conversation;

  setUpAll(() async {
    if (!_enabled) {
      return;
    }
    alice = _Client('a_$run');
    bob = _Client('b_$run');
    carol = _Client('c_$run');
    await alice.register();
    await bob.register();
    await carol.register();
  });

  tearDownAll(() async {
    if (!_enabled) {
      return;
    }
    await alice.dispose();
    await bob.dispose();
    await carol.dispose();
  });

  group('live server', skip: _enabled ? false : '需要 --dart-define=LIVE_SERVER=true', () {
    test('friend request: search, send, accept', () async {
      final List<PublicUser> found = await alice.api.searchUsers(bob.username);
      final PublicUser target =
          found.firstWhere((PublicUser user) => user.username == bob.username);

      bob.realtime.connect(bob.session.accessToken);
      await _waitConnected(bob.realtime);
      final Future<FriendsChangedNotification> notified =
          _firstEvent<FriendsChangedNotification>(
        bob.realtime,
        (FriendsChangedNotification _) => true,
      );
      final FriendRequest sent = await alice.api.sendFriendRequest(target.id);
      // The addressee hears about the request immediately.
      await notified;
      final List<FriendRequest> inbox = await bob.api.getFriendInbox();
      expect(inbox.map((FriendRequest r) => r.id), contains(sent.id));

      await bob.api.acceptFriendRequest(sent.id);
      final List<FriendEntry> friends = await alice.api.getFriends();
      expect(
        friends.map((FriendEntry f) => f.user.id),
        contains(bob.session.user.id),
      );
    });

    test('friend invite link can be redeemed once', () async {
      final CreatedFriendInvite invite = await alice.api.createFriendInvite();
      final FriendEntry entry = await carol.api.redeemFriendInvite(invite.token);
      expect(entry.user.id, alice.session.user.id);

      await expectLater(
        bob.api.redeemFriendInvite(invite.token),
        throwsA(isA<ApiException>()),
      );
    });

    test('encrypted text reaches the peer in realtime and decrypts', () async {
      conversation =
          await alice.api.createDirectConversation(bob.session.user.id);
      bob.realtime.connect(bob.session.accessToken);
      await _waitConnected(bob.realtime);

      final Future<MessageNotification> notified =
          _firstEvent<MessageNotification>(
        bob.realtime,
        (MessageNotification n) => n.conversationId == conversation.id,
      );
      const String text = '你好，跨平台端到端加密 👋';
      final MessageView sent = await alice.messages.sendText(
        conversationId: conversation.id,
        text: text,
      );
      final MessageNotification notification = await notified;
      expect(notification.id, sent.id);

      final MessagePage page =
          await bob.messages.getMessages(conversationId: conversation.id);
      final MessageView received =
          page.items.firstWhere((MessageView m) => m.id == sent.id);
      final DecryptedMessage decrypted = await bob.messages.decrypt(received);
      expect(decrypted.decryptable, isTrue);
      expect(decrypted.text, text);

      // The sender's own device also holds an envelope.
      final DecryptedMessage own = await alice.messages.decrypt(sent);
      expect(own.text, text);
    });

    test('a third party cannot read the conversation', () async {
      await expectLater(
        carol.api.getMessages(conversationId: conversation.id),
        throwsA(isA<ApiException>()),
      );
    });

    test('encrypted file upload, download, and verification', () async {
      final Uint8List bytes = Uint8List.fromList(
        List<int>.generate(64 * 1024, (int i) => (i * 31) & 0xff),
      );
      final MessageView sent = await alice.messages.sendFile(
        conversationId: conversation.id,
        name: '报告.bin',
        plaintext: bytes,
      );
      final MessagePage page =
          await bob.messages.getMessages(conversationId: conversation.id);
      final MessageView received =
          page.items.firstWhere((MessageView m) => m.id == sent.id);
      final DecryptedMessage decrypted = await bob.messages.decrypt(received);
      final FileMessagePayload file = decrypted.file!;
      expect(file.name, '报告.bin');
      expect(file.plainSize, bytes.length);

      final Uint8List downloaded = await bob.messages.fetchDecryptedFile(file);
      expect(downloaded, bytes);
    });

    test('read receipt is pushed back to the sender', () async {
      alice.realtime.connect(alice.session.accessToken);
      await _waitConnected(alice.realtime);

      final MessageView sent = await alice.messages.sendText(
        conversationId: conversation.id,
        text: '请回执',
      );
      final Future<ReceiptNotification> receipt =
          _firstEvent<ReceiptNotification>(
        alice.realtime,
        (ReceiptNotification n) => n.receipts.any(
          (MessageReceiptUpdate u) =>
              u.messageId == sent.id && u.status == MessageReceiptStatus.read,
        ),
      );
      await bob.messages.markRead(
        conversationId: conversation.id,
        messageIds: <String>[sent.id],
      );
      await receipt;

      final MessagePage page =
          await alice.messages.getMessages(conversationId: conversation.id);
      final MessageView mine =
          page.items.firstWhere((MessageView m) => m.id == sent.id);
      expect(mine.receipt.status, MessageReceiptStatus.read);
    });

    test('location message is encrypted and decrypts to coordinates', () async {
      final MessageView sent = await alice.messages.sendLocation(
        conversationId: conversation.id,
        latitude: 31.2304,
        longitude: 121.4737,
        accuracyMeters: 15,
        label: '人民广场',
      );
      // The server only sees an ordinary TEXT message.
      expect(sent.kind, MessageKind.text);
      final MessagePage page =
          await bob.messages.getMessages(conversationId: conversation.id);
      final DecryptedMessage decrypted = await bob.messages.decrypt(
        page.items.firstWhere((MessageView m) => m.id == sent.id),
      );
      expect(decrypted.location?.latitude, 31.2304);
      expect(decrypted.location?.label, '人民广场');
      expect(decrypted.text, isNull);
    });

    test('quote reply carries the quoted preview', () async {
      final MessageView original = await alice.messages.sendText(
        conversationId: conversation.id,
        text: '周五一起吃饭？',
      );
      final MessageView reply = await bob.messages.sendText(
        conversationId: conversation.id,
        text: '好的',
        reply: ReplyReference(
          messageId: original.id,
          senderUserId: alice.session.user.id,
          preview: '周五一起吃饭？',
        ),
      );
      final MessagePage page =
          await alice.messages.getMessages(conversationId: conversation.id);
      final DecryptedMessage decrypted = await alice.messages.decrypt(
        page.items.firstWhere((MessageView m) => m.id == reply.id),
      );
      expect(decrypted.text, '好的');
      expect(decrypted.reply?.messageId, original.id);
      expect(decrypted.reply?.preview, '周五一起吃饭？');
    });

    test('recall erases content, notifies the peer, and clears unread', () async {
      Future<int> bobUnread() async => (await bob.api.getUnreadSummary())
          .conversations
          .where((UnreadConversation c) => c.conversationId == conversation.id)
          .fold<int>(0, (int sum, UnreadConversation c) => sum + c.unreadCount);

      final MessageView sent = await alice.messages.sendText(
        conversationId: conversation.id,
        text: '发错了',
      );
      final int unreadBefore = await bobUnread();
      expect(unreadBefore, greaterThanOrEqualTo(1));
      final Future<MessageRecalledNotification> notified =
          _firstEvent<MessageRecalledNotification>(
        bob.realtime,
        (MessageRecalledNotification n) => n.id == sent.id,
      );

      // Only the sender may recall.
      await expectLater(
        bob.messages.recall(sent.id),
        throwsA(isA<ApiException>()),
      );
      final RecallResult result = await alice.messages.recall(sent.id);
      expect(result.id, sent.id);
      await notified;

      final MessagePage page =
          await bob.messages.getMessages(conversationId: conversation.id);
      final MessageView recalled =
          page.items.firstWhere((MessageView m) => m.id == sent.id);
      expect(recalled.recalled, isTrue);
      expect(recalled.encryptedPayload, isEmpty);
      expect(recalled.wrappedKey, isNull);
      expect((await bob.messages.decrypt(recalled)).decryptable, isFalse);

      // A recalled message no longer counts as unread.
      expect(await bobUnread(), unreadBefore - 1);

      // Recalling again is idempotent.
      expect((await alice.messages.recall(sent.id)).id, sent.id);
    });

    Future<MessageView?> find(_Client who, String messageId) async {
      final MessagePage page =
          await who.messages.getMessages(conversationId: conversation.id);
      for (final MessageView message in page.items) {
        if (message.id == messageId) {
          return message;
        }
      }
      return null;
    }

    test('edit re-encrypts the text and notifies the peer', () async {
      final MessageView sent = await alice.messages.sendText(
        conversationId: conversation.id,
        text: '明天下午三点',
      );
      final DecryptedMessage original = await alice.messages.decrypt(sent);
      final Future<MessageEditedNotification> notified =
          _firstEvent<MessageEditedNotification>(
        bob.realtime,
        (MessageEditedNotification n) => n.id == sent.id,
      );

      // Only the sender may edit, and only text messages.
      await expectLater(
        bob.messages.editText(message: sent, original: original, newText: '改不了'),
        throwsA(isA<ApiException>()),
      );
      final MessageView edited = await alice.messages.editText(
        message: sent,
        original: original,
        newText: '明天下午四点',
      );
      expect(edited.id, sent.id);
      expect(edited.editedAt, isNotNull);
      await notified;

      final MessageView received = (await find(bob, sent.id))!;
      expect(received.editedAt, isNotNull);
      expect((await bob.messages.decrypt(received)).text, '明天下午四点');
      expect((await alice.messages.decrypt(edited)).text, '明天下午四点');
    });

    test('cipher message stays encoded until decoded', () async {
      final MessageView sent = await alice.messages.sendCipher(
        conversationId: conversation.id,
        scheme: CipherScheme.password,
        plainText: '暗号：月亮',
        password: '口令123',
        hint: '我们的口令',
      );
      expect(sent.kind, MessageKind.text);
      final DecryptedMessage received =
          await bob.messages.decrypt((await find(bob, sent.id))!);
      final CipherPayload cipher = received.cipher!;
      expect(received.text, isNull);
      expect(cipher.scheme, 'lock');
      expect(cipher.hint, '我们的口令');
      expect(cipher.data.contains('月亮'), isFalse);
      expect(
        await CipherCodec.decode(CipherScheme.password, cipher.data, password: '口令123'),
        '暗号：月亮',
      );
      expect(received.previewText, '[密文消息]');
    });

    test('delete for me hides the message only for that user', () async {
      final MessageView sent = await alice.messages.sendText(
        conversationId: conversation.id,
        text: '只在 bob 这边删除',
      );
      await bob.messages.delete(sent.id, forEveryone: false);
      expect(await find(bob, sent.id), isNull);
      expect(await find(alice, sent.id), isNotNull);
      // Deleting again is harmless.
      await bob.messages.delete(sent.id, forEveryone: false);
    });

    test('delete for everyone removes the message on both sides', () async {
      final MessageView sent = await alice.messages.sendText(
        conversationId: conversation.id,
        text: '双方删除',
      );
      final Future<MessageRemovedNotification> notified =
          _firstEvent<MessageRemovedNotification>(
        bob.realtime,
        (MessageRemovedNotification n) => n.id == sent.id,
      );
      // Only the sender may delete for everyone.
      await expectLater(
        bob.messages.delete(sent.id, forEveryone: true),
        throwsA(isA<ApiException>()),
      );
      await alice.messages.delete(sent.id, forEveryone: true);
      await notified;
      expect(await find(bob, sent.id), isNull);
      expect(await find(alice, sent.id), isNull);
    });

    test('clear history empties the chat for one user only', () async {
      final MessageView sent = await bob.messages.sendText(
        conversationId: conversation.id,
        text: '清空前的消息',
      );
      await alice.messages.clearConversation(conversation.id);
      final MessagePage alicePage =
          await alice.messages.getMessages(conversationId: conversation.id);
      expect(alicePage.items, isEmpty);
      expect(await find(bob, sent.id), isNotNull);

      // New messages after the clear show up again.
      final MessageView later = await bob.messages.sendText(
        conversationId: conversation.id,
        text: '清空后的消息',
      );
      expect(await find(alice, later.id), isNotNull);
      final List<ConversationView> list = await alice.api.getConversations();
      final ConversationView entry =
          list.firstWhere((ConversationView c) => c.id == conversation.id);
      expect(entry.lastMessage?.id, later.id);
    });

    test('refresh token rotation keeps the session usable', () async {
      final String before = bob.session.refreshToken;
      expect(await bob.api.refreshSession(), isTrue);
      expect(bob.session.refreshToken, isNot(before));
      expect((await bob.api.getMe()).id, bob.session.user.id);
    });

    test('circle tier messages reach only authorized devices, including an offline reader', () async {
      final _Client reader = _Client('reader_$run');
      addTearDown(reader.dispose);
      await reader.register();
      final CircleView circle = await alice.api.createCircle(
        name: '分级消息 $run',
        description: '',
        visibility: CircleVisibility.public,
        joinMode: CircleJoinMode.approval,
      );
      expect(circle.joinMode, CircleJoinMode.open);
      expect(circle.myAccessLevel, 3);
      await alice.api.createCirclePost(circle.id, '旧圈内消息');
      await alice.messages.sendCirclePost(circleId: circle.id, level: 0, text: '圈子公开消息');
      final CursorPage<CirclePost> guest = await reader.api.getCirclePosts(circle.id);
      expect(guest.items.map((post) => post.body), ['圈子公开消息']);

      for (final _Client member in <_Client>[bob, reader, carol]) {
        expect((await member.api.joinCircle(circle.id)).joined, isTrue);
      }
      expect((await reader.api.getCirclePosts(circle.id)).items.map((post) => post.body),
        unorderedEquals(<String>['旧圈内消息', '圈子公开消息']));
      await alice.api.setCircleMemberAccessLevel(circle.id, reader.session.user.id, 2);
      await alice.api.setCircleMemberAccessLevel(circle.id, carol.session.user.id, 1);
      await alice.api.setCircleMemberRole(circle.id, bob.session.user.id, CircleRole.admin);
      await expectLater(
        bob.api.setCircleMemberAccessLevel(circle.id, bob.session.user.id, 3),
        throwsA(isA<ApiException>().having((error) => error.statusCode, 'status', 403)),
      );
      await expectLater(
        bob.api.setCircleMemberAccessLevel(circle.id, reader.session.user.id, 0),
        throwsA(isA<ApiException>().having((error) => error.statusCode, 'status', 403)),
      );

      final List<DeviceBundle> tierOne = await bob.api.getCirclePostDevices(circle.id, 1);
      final List<DeviceBundle> tierTwo = await bob.api.getCirclePostDevices(circle.id, 2);
      expect(tierTwo.map((device) => device.id), unorderedEquals(<String>[
        alice.session.device.id, reader.session.device.id,
      ]));
      expect(reader.realtime.isConnected, isFalse);
      final DeviceIdentity identity = (await bob.storage.readIdentity(bob.username))!;
      final SendMessageRequest extraEnvelope = await E2eeService().encryptMessage(
        clientMessageId: '3312bdc3-84c6-4baf-91d2-589549a45422',
        conversationId: circleMessageContext(circle.id, 2),
        senderDeviceId: bob.session.device.id,
        kind: MessageKind.text,
        plaintext: <String, dynamic>{'v': 1, 'type': 'text', 'text': '拒绝多余收件人'},
        recipients: tierOne,
        identity: identity,
      );
      await expectLater(
        bob.api.sendEncryptedCirclePost(circle.id, 2, extraEnvelope),
        throwsA(isA<ApiException>().having((error) => error.isEnvelopeRace, 'audience mismatch', true)),
      );

      await bob.messages.sendCirclePost(circleId: circle.id, level: 2, text: '二级密文，接收者未连实时服务');
      for (final _Client unauthorized in <_Client>[bob, carol]) {
        await expectLater(
          unauthorized.api.getCirclePosts(circle.id, level: 2),
          throwsA(isA<ApiException>().having((error) => error.statusCode, 'status', 403)),
        );
      }
      reader.realtime.connect(reader.session.accessToken);
      await _waitConnected(reader.realtime);
      final CirclePost received = (await reader.api.getCirclePosts(circle.id, level: 2)).items.single;
      expect(received.body, isEmpty);
      expect(received.secureMessage!.wrappedKey, isNotEmpty);
      expect(await reader.messages.decryptCirclePost(received), '二级密文，接收者未连实时服务');
      await expectLater(
        reader.api.createCircleComment(circle.id, received.id, '这不是公开评论'),
        throwsA(isA<ApiException>().having((error) => error.statusCode, 'status', 404)),
      );

      await alice.api.setCircleMemberAccessLevel(circle.id, carol.session.user.id, 2);
      expect((await carol.api.getCirclePosts(circle.id, level: 2)).items, isEmpty);
      await alice.messages.sendCirclePost(circleId: circle.id, level: 1, text: '高等级可以读一级');
      final CirclePost lower = (await reader.api.getCirclePosts(circle.id, level: 1)).items.single;
      expect(await reader.messages.decryptCirclePost(lower), '高等级可以读一级');
      await alice.api.setCircleMemberAccessLevel(circle.id, reader.session.user.id, 0);
      await expectLater(
        reader.api.getCirclePosts(circle.id, level: 2),
        throwsA(isA<ApiException>().having((error) => error.statusCode, 'status', 403)),
      );
    });

    test('private circles still require invitations and keep plaintext inside', () async {
      final CircleView circle = await alice.api.createCircle(
        name: '私密圈子 $run',
        description: '',
        visibility: CircleVisibility.private,
        joinMode: CircleJoinMode.open,
      );
      await alice.messages.sendCirclePost(circleId: circle.id, level: 0, text: '仅圈内可见');
      for (final Future<Object> Function() action in <Future<Object> Function()>[
        () => bob.api.joinCircle(circle.id),
        () => bob.api.getCirclePosts(circle.id),
      ]) {
        await expectLater(
          action(),
          throwsA(isA<ApiException>().having((error) => error.statusCode, 'status', 404)),
        );
      }
    });
  });
}

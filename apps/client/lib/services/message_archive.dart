import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../models/conversation_models.dart';
import '../models/json_helpers.dart';
import '../models/message_models.dart';
import 'vault_crypto.dart';
import 'vault_files.dart';

/// One message as kept in the local archive: routing metadata plus the
/// decrypted payload in its wire schema (`{"v":1,"type":"text",...}`).
final class ArchivedMessage {
  const ArchivedMessage({
    required this.id,
    required this.clientMessageId,
    required this.conversationId,
    required this.senderUserId,
    required this.senderDeviceId,
    required this.kind,
    required this.createdAt,
    this.editedAt,
    this.recalledAt,
    this.content,
  });

  factory ArchivedMessage.fromJson(JsonMap json) {
    final Object? content = json['content'];
    return ArchivedMessage(
      id: requireString(json, 'id'),
      clientMessageId: requireString(json, 'clientMessageId'),
      conversationId: requireString(json, 'conversationId'),
      senderUserId: requireString(json, 'senderUserId'),
      senderDeviceId: requireString(json, 'senderDeviceId'),
      kind: MessageKind.fromWire(requireString(json, 'kind')),
      createdAt: requireDateTime(json, 'createdAt'),
      editedAt: optionalDateTime(json, 'editedAt'),
      recalledAt: optionalDateTime(json, 'recalledAt'),
      content: content == null ? null : requireJsonMap(content, 'content'),
    );
  }

  final String id;
  final String clientMessageId;
  final String conversationId;
  final String senderUserId;
  final String senderDeviceId;
  final MessageKind kind;
  final DateTime createdAt;
  final DateTime? editedAt;
  final DateTime? recalledAt;

  /// Null once recalled.
  final JsonMap? content;

  /// The decrypted message, or null when there is no usable content.
  DecryptedMessage? toDecrypted() {
    final JsonMap? value = content;
    if (value == null || recalledAt != null) {
      return null;
    }
    try {
      return DecryptedMessage.fromPlaintext(kind, value);
    } on FormatException {
      return null;
    }
  }

  ArchivedMessage asRecalled(DateTime at) => ArchivedMessage(
        id: id,
        clientMessageId: clientMessageId,
        conversationId: conversationId,
        senderUserId: senderUserId,
        senderDeviceId: senderDeviceId,
        kind: kind,
        createdAt: createdAt,
        editedAt: editedAt,
        recalledAt: at,
      );

  JsonMap toJson() => <String, dynamic>{
        'id': id,
        'clientMessageId': clientMessageId,
        'conversationId': conversationId,
        'senderUserId': senderUserId,
        'senderDeviceId': senderDeviceId,
        'kind': kind.wireValue,
        'createdAt': createdAt.toUtc().toIso8601String(),
        if (editedAt != null) 'editedAt': editedAt!.toUtc().toIso8601String(),
        if (recalledAt != null)
          'recalledAt': recalledAt!.toUtc().toIso8601String(),
        if (content != null) 'content': content,
      };
}

/// Encrypted local copy of decrypted chat history and attachments.
///
/// Layout inside the account vault (every file sealed with the account's
/// local key; the path is bound into the associated data):
///   messages/<conversationId>/<yyyy-MM>.jsonl   one JSON object per line
///   files/<fileId>.<ext>                         attachment bytes, original format
///   conversations.json                           titles for the archive
final class MessageArchive {
  MessageArchive({
    required VaultFiles files,
    required Uint8List key,
    this.fileBudgetBytes = defaultFileBudgetBytes,
    this.onChanged,
    Duration flushDelay = const Duration(seconds: 2),
  })  : _files = files,
        _key = key,
        _flushDelay = flushDelay;

  static const int defaultFileBudgetBytes = 256 * 1024 * 1024;
  static const String associatedPrefix = 'mychat-vault-v1|';

  final VaultFiles _files;
  final Uint8List _key;
  final Duration _flushDelay;
  final int fileBudgetBytes;

  /// Called after archived content changes (for scheduling backups).
  final void Function()? onChanged;

  // conversationId -> month -> messageId -> record
  final Map<String, Map<String, Map<String, ArchivedMessage>>> _months =
      <String, Map<String, Map<String, ArchivedMessage>>>{};
  final Set<String> _fullyLoaded = <String>{};
  final Set<String> _dirty = <String>{}; // "<conversationId>/<month>"
  Timer? _flushTimer;
  Future<void> _writes = Future<void>.value();

  VaultFiles get files => _files;

  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  static String monthOf(DateTime at) {
    final DateTime utc = at.toUtc();
    return '${utc.year.toString().padLeft(4, '0')}-'
        '${utc.month.toString().padLeft(2, '0')}';
  }

  static String monthPath(String conversationId, String month) =>
      'messages/$conversationId/$month.jsonl';

  // ------------------------------------------------------------ encryption

  Future<Uint8List?> readSealed(String path) async {
    final Uint8List? sealed = await _files.read(path);
    if (sealed == null) {
      return null;
    }
    return VaultCrypto.open(_key, sealed, '$associatedPrefix$path');
  }

  Future<void> writeSealed(String path, List<int> plaintext) async {
    await _files.write(
      path,
      await VaultCrypto.seal(_key, plaintext, '$associatedPrefix$path'),
    );
  }

  // -------------------------------------------------------------- messages

  /// Stores (or replaces) the decrypted content of [message].
  Future<void> record(MessageView message, DecryptedMessage decrypted) async {
    if (!_idPattern.hasMatch(message.conversationId) ||
        !_idPattern.hasMatch(message.id)) {
      return;
    }
    final JsonMap? content = decrypted.toPlaintext(sentAt: message.createdAt);
    if (!decrypted.decryptable || content == null) {
      return;
    }
    final ArchivedMessage next = ArchivedMessage(
      id: message.id,
      clientMessageId: message.clientMessageId,
      conversationId: message.conversationId,
      senderUserId: message.senderUserId,
      senderDeviceId: message.senderDevice.id,
      kind: message.kind,
      createdAt: message.createdAt,
      editedAt: message.editedAt,
      content: content,
    );
    final Map<String, ArchivedMessage> month =
        await _month(message.conversationId, monthOf(message.createdAt));
    final ArchivedMessage? previous = month[message.id];
    if (previous != null &&
        previous.recalledAt == null &&
        previous.editedAt == next.editedAt &&
        jsonEncode(previous.content) == jsonEncode(next.content)) {
      return;
    }
    month[message.id] = next;
    _markDirty(message.conversationId, monthOf(message.createdAt));
  }

  /// Archived content for a message this device can no longer decrypt.
  Future<DecryptedMessage?> lookup(MessageView message) async {
    if (message.recalled || !_idPattern.hasMatch(message.conversationId)) {
      return null;
    }
    final ArchivedMessage? record =
        (await _month(message.conversationId, monthOf(message.createdAt)))[message.id];
    // Only trust a record that belongs to this exact message.
    if (record == null ||
        record.clientMessageId != message.clientMessageId ||
        record.senderUserId != message.senderUserId ||
        record.kind != message.kind) {
      return null;
    }
    return record.toDecrypted();
  }

  Future<ArchivedMessage?> find(String conversationId, String messageId) async {
    for (final Map<String, ArchivedMessage> month
        in (await _conversation(conversationId)).values) {
      final ArchivedMessage? record = month[messageId];
      if (record != null) {
        return record;
      }
    }
    return null;
  }

  /// The content is dropped; the record stays as a recalled placeholder.
  /// Returns whether an archived message changed.
  Future<bool> markRecalled(
    String conversationId,
    String messageId,
    DateTime at,
  ) async {
    bool changed = false;
    for (final MapEntry<String, Map<String, ArchivedMessage>> entry
        in (await _conversation(conversationId)).entries) {
      final ArchivedMessage? record = entry.value[messageId];
      if (record != null && record.recalledAt == null) {
        entry.value[messageId] = record.asRecalled(at);
        _markDirty(conversationId, entry.key);
        changed = true;
      }
    }
    return changed;
  }

  Future<bool> remove(String conversationId, String messageId) async {
    bool removed = false;
    for (final MapEntry<String, Map<String, ArchivedMessage>> entry
        in (await _conversation(conversationId)).entries) {
      if (entry.value.remove(messageId) != null) {
        _markDirty(conversationId, entry.key);
        removed = true;
      }
    }
    return removed;
  }

  /// Removes [messageId] from whichever loaded conversation holds it.
  Future<void> removeLoaded(String messageId) async {
    for (final String conversationId in _months.keys.toList()) {
      await remove(conversationId, messageId);
    }
  }

  Future<void> clearConversation(String conversationId) async {
    if (!_idPattern.hasMatch(conversationId)) {
      return;
    }
    await _writes;
    _months.remove(conversationId);
    _fullyLoaded.remove(conversationId);
    _dirty.removeWhere((String key) => key.startsWith('$conversationId/'));
    await _files.deletePrefix('messages/$conversationId/');
    onChanged?.call();
  }

  /// Drops records created strictly between [after] and [before] (no upper
  /// bound when null) that are not in [present]: the server no longer
  /// returns them (deleted for me, for everyone, or cleared). The bounds
  /// are exclusive because messages with equal timestamps can straddle a
  /// page boundary.
  Future<int> pruneRange({
    required String conversationId,
    required DateTime after,
    DateTime? before,
    required Set<String> present,
  }) async {
    int removed = 0;
    for (final MapEntry<String, Map<String, ArchivedMessage>> entry
        in (await _conversation(conversationId)).entries) {
      final List<String> gone = <String>[
        for (final ArchivedMessage record in entry.value.values)
          if (!present.contains(record.id) &&
              record.createdAt.isAfter(after) &&
              (before == null || record.createdAt.isBefore(before)))
            record.id,
      ];
      for (final String id in gone) {
        entry.value.remove(id);
      }
      if (gone.isNotEmpty) {
        removed += gone.length;
        _markDirty(conversationId, entry.key);
      }
    }
    return removed;
  }

  /// Whether the archive already holds this exact version of [message].
  Future<bool> isCurrent(MessageView message) async {
    final ArchivedMessage? record =
        (await _month(message.conversationId, monthOf(message.createdAt)))[message.id];
    if (record == null) {
      return false;
    }
    if (message.recalled) {
      return record.recalledAt != null;
    }
    return record.recalledAt == null && record.editedAt == message.editedAt;
  }

  Future<List<String>> conversationIds() async {
    final Set<String> ids = <String>{..._months.keys};
    for (final VaultFileInfo info in await _files.list('messages/')) {
      final List<String> parts = info.path.split('/');
      if (parts.length == 3) {
        ids.add(parts[1]);
      }
    }
    return ids.toList()..sort();
  }

  /// All records of a conversation, oldest first.
  Future<List<ArchivedMessage>> messagesOf(String conversationId) async {
    final List<ArchivedMessage> all = <ArchivedMessage>[
      for (final Map<String, ArchivedMessage> month
          in (await _conversation(conversationId)).values)
        ...month.values,
    ]..sort((ArchivedMessage a, ArchivedMessage b) {
        final int byTime = a.createdAt.compareTo(b.createdAt);
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
    return all;
  }

  /// Every month file as `(path, jsonl bytes)`, after flushing pending writes.
  Stream<({String path, Uint8List bytes})> exportMonths() async* {
    await flush();
    for (final String conversationId in await conversationIds()) {
      final Map<String, Map<String, ArchivedMessage>> months =
          await _conversation(conversationId);
      final List<String> keys = months.keys.toList()..sort();
      for (final String month in keys) {
        if (months[month]!.isEmpty) {
          continue;
        }
        yield (
          path: monthPath(conversationId, month),
          bytes: _encodeMonth(months[month]!),
        );
      }
    }
  }

  /// Merges records from a backup. Newer edits and recalls win.
  Future<int> importRecords(Iterable<ArchivedMessage> records) async {
    int changed = 0;
    for (final ArchivedMessage record in records) {
      if (!_idPattern.hasMatch(record.conversationId) ||
          !_idPattern.hasMatch(record.id)) {
        continue;
      }
      final String month = monthOf(record.createdAt);
      final Map<String, ArchivedMessage> values =
          await _month(record.conversationId, month);
      final ArchivedMessage? current = values[record.id];
      if (current != null && !_isNewer(record, current)) {
        continue;
      }
      values[record.id] = record;
      _markDirty(record.conversationId, month);
      changed += 1;
    }
    return changed;
  }

  static bool _isNewer(ArchivedMessage incoming, ArchivedMessage current) {
    if (current.recalledAt != null) {
      return false;
    }
    if (incoming.recalledAt != null) {
      return true;
    }
    final DateTime? a = incoming.editedAt;
    final DateTime? b = current.editedAt;
    return a != null && (b == null || a.isAfter(b));
  }

  static List<ArchivedMessage> decodeMonth(Uint8List bytes) {
    final List<ArchivedMessage> result = <ArchivedMessage>[];
    for (final String line in const LineSplitter().convert(utf8.decode(bytes))) {
      if (line.trim().isEmpty) {
        continue;
      }
      try {
        result.add(
          ArchivedMessage.fromJson(requireJsonMap(jsonDecode(line), 'message')),
        );
      } on Object {
        // Skip one damaged line rather than losing the whole month.
      }
    }
    return result;
  }

  static Uint8List _encodeMonth(Map<String, ArchivedMessage> values) {
    final List<ArchivedMessage> sorted = values.values.toList()
      ..sort((ArchivedMessage a, ArchivedMessage b) =>
          a.createdAt.compareTo(b.createdAt));
    final StringBuffer buffer = StringBuffer();
    for (final ArchivedMessage record in sorted) {
      buffer
        ..write(jsonEncode(record.toJson()))
        ..write('\n');
    }
    return Uint8List.fromList(utf8.encode(buffer.toString()));
  }

  Future<Map<String, ArchivedMessage>> _month(
    String conversationId,
    String month,
  ) async {
    final Map<String, Map<String, ArchivedMessage>> months =
        _months.putIfAbsent(conversationId, () => <String, Map<String, ArchivedMessage>>{});
    final Map<String, ArchivedMessage>? cached = months[month];
    if (cached != null) {
      return cached;
    }
    final Map<String, ArchivedMessage> loaded = <String, ArchivedMessage>{};
    try {
      final Uint8List? bytes =
          await readSealed(monthPath(conversationId, month));
      if (bytes != null) {
        for (final ArchivedMessage record in decodeMonth(bytes)) {
          loaded[record.id] = record;
        }
      }
    } on VaultAuthException {
      // A file sealed with another key (for example after a key reset) is
      // unreadable; it is replaced on the next write.
    }
    // Another caller may have loaded it while we awaited.
    return months.putIfAbsent(month, () => loaded);
  }

  Future<Map<String, Map<String, ArchivedMessage>>> _conversation(
    String conversationId,
  ) async {
    if (!_idPattern.hasMatch(conversationId)) {
      return <String, Map<String, ArchivedMessage>>{};
    }
    if (!_fullyLoaded.contains(conversationId)) {
      for (final VaultFileInfo info
          in await _files.list('messages/$conversationId/')) {
        final String name = info.path.split('/').last;
        if (name.endsWith('.jsonl')) {
          await _month(conversationId, name.substring(0, name.length - 6));
        }
      }
      _fullyLoaded.add(conversationId);
    }
    return _months[conversationId] ?? <String, Map<String, ArchivedMessage>>{};
  }

  void _markDirty(String conversationId, String month) {
    _dirty.add('$conversationId/$month');
    _flushTimer?.cancel();
    _flushTimer = Timer(_flushDelay, () => unawaited(flush()));
    onChanged?.call();
  }

  /// Writes pending month files now.
  Future<void> flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    final List<String> pending = _dirty.toList();
    _dirty.clear();
    final Future<void> next = _writes.then((_) async {
      for (final String key in pending) {
        final int slash = key.indexOf('/');
        final String conversationId = key.substring(0, slash);
        final String month = key.substring(slash + 1);
        final Map<String, ArchivedMessage>? values =
            _months[conversationId]?[month];
        final String path = monthPath(conversationId, month);
        if (values == null || values.isEmpty) {
          await _files.delete(path);
        } else {
          await writeSealed(path, _encodeMonth(values));
        }
      }
    });
    _writes = next.catchError((Object _) {});
    return next;
  }

  void dispose() {
    _flushTimer?.cancel();
  }

  // ------------------------------------------------------------ attachments

  static String filePath(String fileId, String name) {
    final int dot = name.lastIndexOf('.');
    final String raw = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
    final String extension =
        RegExp(r'^[a-z0-9]{1,10}$').hasMatch(raw) ? raw : 'bin';
    return 'files/$fileId.$extension';
  }

  Future<Uint8List?> readFile(FileMessagePayload payload) async {
    if (!_idPattern.hasMatch(payload.fileId)) {
      return null;
    }
    try {
      final Uint8List? bytes =
          await readSealed(filePath(payload.fileId, payload.name));
      return bytes != null && bytes.length == payload.plainSize ? bytes : null;
    } on VaultAuthException {
      return null;
    }
  }

  Future<void> writeFile(FileMessagePayload payload, Uint8List bytes) async {
    if (!_idPattern.hasMatch(payload.fileId) ||
        bytes.length > fileBudgetBytes ~/ 4) {
      return;
    }
    final String path = filePath(payload.fileId, payload.name);
    if ((await _files.list('files/')).any((VaultFileInfo f) => f.path == path)) {
      return;
    }
    await writeSealed(path, bytes);
    await _trimFiles();
  }

  Future<void> _trimFiles() async {
    final List<VaultFileInfo> all = await _files.list('files/')
      ..sort((VaultFileInfo a, VaultFileInfo b) => b.modified.compareTo(a.modified));
    int total = 0;
    for (final VaultFileInfo info in all) {
      total += info.size;
      if (total > fileBudgetBytes) {
        await _files.delete(info.path);
      }
    }
  }

  // --------------------------------------------------------- conversations

  Future<void> saveConversations(List<ConversationView> conversations) async {
    final JsonMap index = <String, dynamic>{
      for (final ConversationView c in conversations)
        c.id: <String, dynamic>{
          'type': c.type,
          'title': c.displayName,
          if (c.otherUser != null) 'otherUserId': c.otherUser!.id,
          if (c.circle != null) 'circleId': c.circle!.id,
          'updatedAt': c.updatedAt.toUtc().toIso8601String(),
        },
    };
    await writeSealed('conversations.json', utf8.encode(jsonEncode(index)));
  }
}

import 'json_helpers.dart';

enum ShortVideoFeedMode { recommended, following, saved }

final class ShortVideoItem {
  ShortVideoItem.fromJson(JsonMap json)
    : id = requireString(json, 'id'),
      authorId = requireString(json, 'authorId'),
      authorName = requireString(json, 'authorName'),
      caption = requireString(json, 'caption'),
      tags = (json['tags'] as List<Object?>).cast<String>(),
      durationMs = requireInt(json, 'durationMs'),
      liked = json['liked'] == true,
      saved = json['saved'] == true,
      following = json['following'] == true,
      likeCount = requireInt(json, 'likeCount'),
      commentCount = requireInt(json, 'commentCount');

  final String id;
  final String authorId;
  final String authorName;
  final String caption;
  final List<String> tags;
  final int durationMs;
  bool liked;
  bool saved;
  bool following;
  int likeCount;
  int commentCount;
}

final class ShortVideoComment {
  ShortVideoComment.fromJson(JsonMap json)
    : id = requireString(json, 'id'),
      authorName = requireString(json, 'authorName'),
      body = requireString(json, 'body');

  final String id;
  final String authorName;
  final String body;
}

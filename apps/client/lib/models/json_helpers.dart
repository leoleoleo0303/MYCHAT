typedef JsonMap = Map<String, dynamic>;

JsonMap requireJsonMap(Object? value, [String label = '响应']) {
  if (value is! Map<Object?, Object?>) {
    throw FormatException('$label 不是 JSON 对象');
  }
  final JsonMap normalized = <String, dynamic>{};
  for (final MapEntry<Object?, Object?> entry in value.entries) {
    final Object? key = entry.key;
    if (key is! String) {
      throw FormatException('$label 包含非字符串字段名');
    }
    normalized[key] = _normalizeJsonValue(entry.value, '$label.$key');
  }
  return normalized;
}

List<Object?> requireJsonList(Object? value, [String label = '响应']) {
  if (value is! List<Object?>) {
    throw FormatException('$label 不是 JSON 数组');
  }
  return value
      .asMap()
      .entries
      .map(
        (MapEntry<int, Object?> entry) =>
            _normalizeJsonValue(entry.value, '$label[${entry.key}]'),
      )
      .toList(growable: false);
}

Object? _normalizeJsonValue(Object? value, String label) {
  if (value == null || value is String || value is bool || value is num) {
    return value;
  }
  if (value is Map<Object?, Object?>) {
    return requireJsonMap(value, label);
  }
  if (value is List<Object?>) {
    return requireJsonList(value, label);
  }
  throw FormatException('$label 不是有效 JSON 值');
}

String requireString(JsonMap json, String key) {
  final Object? value = json[key];
  if (value is! String) {
    throw FormatException('字段 $key 不是字符串');
  }
  return value;
}

String? optionalString(JsonMap json, String key) {
  final Object? value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! String) {
    throw FormatException('字段 $key 不是字符串或 null');
  }
  return value;
}

int requireInt(JsonMap json, String key) {
  final Object? value = json[key];
  if (value is! int) {
    throw FormatException('字段 $key 不是整数');
  }
  return value;
}

int? optionalInt(JsonMap json, String key) {
  final Object? value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! int) {
    throw FormatException('字段 $key 不是整数或 null');
  }
  return value;
}

bool requireBool(JsonMap json, String key) {
  final Object? value = json[key];
  if (value is! bool) {
    throw FormatException('字段 $key 不是布尔值');
  }
  return value;
}

DateTime requireDateTime(JsonMap json, String key) =>
    DateTime.parse(requireString(json, key));

DateTime? optionalDateTime(JsonMap json, String key) {
  final String? value = optionalString(json, key);
  return value == null ? null : DateTime.parse(value);
}

List<T> parseObjectList<T>(
  Object? value,
  T Function(JsonMap json) parser, [
  String label = '响应',
]) =>
    requireJsonList(value, label)
        .map((Object? item) => parser(requireJsonMap(item, '$label 项')))
        .toList(growable: false);

/// 轻量 JSON 工具：只做类型收敛与深比较，不引入第三方依赖。
library;

typedef JsonMap = Map<String, Object?>;

JsonMap? asJsonMap(Object? value) {
  if (value is Map) {
    final result = <String, Object?>{};
    value.forEach((key, item) => result[key.toString()] = item);
    return result;
  }
  return null;
}

List<Object?> asJsonList(Object? value) =>
    value is List ? List<Object?>.unmodifiable(value) : const <Object?>[];

String? asStringOrNull(Object? value) => value is String ? value : null;

String asString(Object? value, [String fallback = '']) =>
    value is String ? value : fallback;

int asInt(Object? value, [int fallback = 0]) {
  if (value is int) {
    return value;
  }
  if (value is num && value.isFinite) {
    return value.toInt();
  }
  return fallback;
}

double asDouble(Object? value, [double fallback = 0]) {
  if (value is num && value.isFinite) {
    return value.toDouble();
  }
  return fallback;
}

bool asBool(Object? value, [bool fallback = false]) =>
    value is bool ? value : fallback;

/// 深比较用于不可变模型与 fixture 断言。
bool deepEquals(Object? left, Object? right) {
  if (identical(left, right)) {
    return true;
  }
  if (left is Map && right is Map) {
    if (left.length != right.length) {
      return false;
    }
    for (final entry in left.entries) {
      if (!right.containsKey(entry.key)) {
        return false;
      }
      if (!deepEquals(entry.value, right[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (left is List && right is List) {
    if (left.length != right.length) {
      return false;
    }
    for (var index = 0; index < left.length; index++) {
      if (!deepEquals(left[index], right[index])) {
        return false;
      }
    }
    return true;
  }
  return left == right;
}

int deepHash(Object? value) {
  if (value is Map) {
    var hash = 0;
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    for (final key in keys) {
      hash = 0x1fffffff & (hash * 31 + key.hashCode);
      hash = 0x1fffffff & (hash * 31 + deepHash(value[key]));
    }
    return hash;
  }
  if (value is List) {
    var hash = 0;
    for (final item in value) {
      hash = 0x1fffffff & (hash * 31 + deepHash(item));
    }
    return hash;
  }
  return value.hashCode;
}

/// 深拷贝可序列化 JSON，避免模型与调用方共享可变集合。
Object? deepCopyJson(Object? value) {
  if (value is Map) {
    final copy = <String, Object?>{};
    value.forEach((key, item) => copy[key.toString()] = deepCopyJson(item));
    return copy;
  }
  if (value is List) {
    return value.map(deepCopyJson).toList(growable: false);
  }
  return value;
}

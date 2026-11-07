/// 本地收藏文件的 JSON 编解码；容错读取，坏文件按“没有收藏”处理。
library;

import 'dart:convert';

import '../../../domain/domain.dart';
import 'local_collections.dart';

class LocalCollectionsCodec {
  const LocalCollectionsCodec();

  String encode(LocalCollections collections) =>
      jsonEncode(collections.toJson());

  /// 空串、非法 JSON、版本或来源不匹配都返回 null。
  LocalCollections? decode(String payload, {MusicProvider? expectedProvider}) {
    if (payload.trim().isEmpty) {
      return null;
    }
    try {
      return LocalCollections.tryParse(
        jsonDecode(payload),
        expectedProvider: expectedProvider,
      );
    } on FormatException {
      return null;
    }
  }
}

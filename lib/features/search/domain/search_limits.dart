/// 检索关键词约束，与 Qt 端 QQ 60、其他平台 100 个 Unicode 码点对齐。
library;

import '../../../domain/provider.dart';

const int defaultSearchQueryLimit = 100;
const int qqSearchQueryLimit = 60;

int searchQueryLimit(MusicProvider provider) =>
    provider == MusicProvider.qq ? qqSearchQueryLimit : defaultSearchQueryLimit;

String normalizeSearchQuery(String raw) => raw.trim();

/// 返回 null 表示合法；空串与超长都按计划给出同一类提示。
String? validateSearchQuery(String raw, MusicProvider provider) {
  final query = normalizeSearchQuery(raw);
  final limit = searchQueryLimit(provider);
  final length = query.runes.length;
  if (length == 0 || length > limit) {
    return '请输入 1–$limit 字关键词';
  }
  return null;
}

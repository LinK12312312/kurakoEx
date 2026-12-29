import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../rust/models.dart';
import 'bangumi_credentials.dart';
import 'bangumi_mirror.dart';

DateTime? _parseFlexDate(String? raw) {
  final clean = (raw ?? '').trim();
  if (clean.isEmpty) return null;
  final m = RegExp(r'(\d{4})[-/年](\d{1,2})[-/月](\d{1,2})').firstMatch(clean);
  if (m == null) return null;
  final y = int.tryParse(m.group(1)!);
  final mo = int.tryParse(m.group(2)!);
  final d = int.tryParse(m.group(3)!);
  if (y == null || mo == null || d == null || mo < 1 || mo > 12 || d < 1 || d > 31) {
    return null;
  }
  return DateTime(y, mo, d);
}

String _formatIsoDate(DateTime dt) =>
    '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

String extractEndDateFromInfobox(Object? infobox) {
  if (infobox is! List) return '';
  for (final raw in infobox) {
    if (raw is! Map) continue;
    final key = (raw['key'] as String? ?? '').trim();
    if (key == '放送结束' || key == '播出结束' || key == '结束日期') {
      final val = raw['value']?.toString() ?? '';
      final parsed = _parseFlexDate(val);
      if (parsed != null) return _formatIsoDate(parsed);
    }
  }
  return '';
}

({String status, String? endDate})? analyzeEpisodesAiringStatus({
  required List<Map<String, dynamic>> episodes,
  required int expectedEps,
  DateTime? now,
}) {
  final mainEps = episodes.where((e) {
    final t = (e['type'] as num?)?.toInt();
    return t == null || t == 0;
  }).toList();
  if (mainEps.isEmpty) return null;

  final ref = now ?? DateTime.now();
  final today = DateTime(ref.year, ref.month, ref.day);
  DateTime? latest;
  var hasFutureOrUndated = false;

  for (final ep in mainEps) {
    final d = _parseFlexDate(ep['airdate']?.toString());
    if (d == null || !d.isBefore(today)) {
      hasFutureOrUndated = true;
    }
    if (d != null && (latest == null || d.isAfter(latest))) {
      latest = d;
    }
  }

  final latestStr = latest != null ? _formatIsoDate(latest) : null;
  if (hasFutureOrUndated) {
    return (status: '连载中', endDate: latestStr);
  }
  if (latest != null &&
      ((expectedEps <= 0 || mainEps.length >= expectedEps) ||
          today.difference(latest).inDays >= 14)) {
    return (status: '已完结', endDate: latestStr);
  }
  return null;
}

/// Auto-estimates airing status ('未开播' | '连载中' | '已完结') from airDate + eps,
/// enhanced by optional explicit [endDate] and verified episode-table cache.
String estimateAnimeAiringStatus({
  required String? airDate,
  required int? eps,
  String? endDate,
  int? subjectId,
  DateTime? now,
}) {
  final ref = now ?? DateTime.now();
  final today = DateTime(ref.year, ref.month, ref.day);

  // Layer 1 & 2: Check explicit infobox endDate or verified episode-table cache.
  final explicitEnd = _parseFlexDate(endDate);
  if (explicitEnd != null && today.isAfter(explicitEnd)) {
    return '已完结';
  }
  if (subjectId != null && subjectId > 0) {
    final verified = BangumiDiscoveryService.instance.peekVerifiedAiring(
      subjectId,
    );
    if (verified != null) {
      if (verified.status == '已完结') {
        final vEnd = _parseFlexDate(verified.endDate);
        if (vEnd == null || today.isAfter(vEnd)) return '已完结';
      } else if (verified.status == '连载中') {
        return '连载中';
      }
    }
  }

  final parsed = _parseFlexDate(airDate);
  final totalEps = eps ?? 0;
  if (parsed == null) {
    return totalEps > 0 ? '已完结' : '连载中';
  }
  final start = DateTime(parsed.year, parsed.month, parsed.day);
  if (start.isAfter(today)) {
    return '未开播';
  }
  final totalWeeks = totalEps > 0 ? totalEps : 12;
  final estimatedEnd = start.add(Duration(days: (totalWeeks - 1) * 7 + 3));
  if (today.isAfter(estimatedEnd)) {
    return '已完结';
  }
  return '连载中';
}

bool isAnimeAiringOrUpcoming({
  required String? airDate,
  required int? eps,
  String? endDate,
  int? subjectId,
  DateTime? now,
}) {
  final status = estimateAnimeAiringStatus(
    airDate: airDate,
    eps: eps,
    endDate: endDate,
    subjectId: subjectId,
    now: now,
  );
  return status == '连载中' || status == '未开播';
}

bool patchDiscoveryCacheMapRating(
  Map<String, dynamic> root, {
  required int subjectId,
  required double rating,
  int? ratingTotal,
}) {
  var changed = false;

  void patchList(Object? rawList) {
    if (rawList is! List) return;
    for (final entry in rawList) {
      if (entry is! Map) continue;
      final id = (entry['id'] as num?)?.toInt();
      if (id != subjectId) continue;
      final prevRating = (entry['rating'] as num?)?.toDouble();
      if (prevRating != rating) {
        entry['rating'] = rating;
        changed = true;
      }
      if (ratingTotal != null && ratingTotal > 0) {
        final prevTotal = (entry['rating_total'] as num?)?.toInt();
        if (prevTotal != ratingTotal) {
          entry['rating_total'] = ratingTotal;
          changed = true;
        }
      }
    }
  }

  final hot = root['hot'];
  if (hot is Map) patchList(hot['items']);

  final hotNsfw = root['hot_nsfw'];
  if (hotNsfw is Map) patchList(hotNsfw['items']);

  final calendar = root['calendar'];
  if (calendar is Map && calendar['days'] is Map) {
    final days = calendar['days'] as Map;
    for (final list in days.values) {
      patchList(list);
    }
  }

  return changed;
}

class DiscoveryAnimeItem {
  const DiscoveryAnimeItem({
    required this.id,
    required this.name,
    required this.nameCn,
    required this.airDate,
    required this.airWeekday,
    required this.eps,
    required this.rating,
    required this.ratingTotal,
    required this.doingCount,
    required this.coverUrl,
    this.endDate = '',
    this.nsfw = false,
  });

  final int id;
  final String name;
  final String nameCn;
  final String airDate;
  final int? airWeekday;
  final int eps;
  final double? rating;
  final int ratingTotal;
  final int doingCount;
  final String coverUrl;
  final String endDate;
  final bool nsfw;

  String get displayTitle {
    if (nameCn.trim().isNotEmpty) return nameCn.trim();
    if (name.trim().isNotEmpty) return name.trim();
    return '条目 #$id';
  }

  /// Auto-estimates airing status ('未开播' | '连载中' | '已完结') from airDate + eps.
  String estimateAiringStatus(DateTime now) => estimateAnimeAiringStatus(
    airDate: airDate,
    eps: eps,
    endDate: endDate,
    subjectId: id,
    now: now,
  );

  String formattedMetaLine(DateTime now) {
    final effectiveRating =
        BangumiDiscoveryService.instance.peekFreshRating(id) ?? rating;
    final scoreStr = (effectiveRating != null && effectiveRating > 0)
        ? '★ ${effectiveRating.toStringAsFixed(1)}'
        : '暂无评分';
    final status = estimateAiringStatus(now);
    return '$scoreStr · $status';
  }

  /// Lightweight [Anime] snapshot built from card data so the shared
  /// detail header renders immediately while `/v0/subjects/{id}` loads.
  Anime toPreviewAnime({int collection = 0}) {
    final parsed = _parseAirDate(airDate);
    return Anime(
      id: id,
      titleRaw: displayTitle,
      bangumiId: id,
      name: name.isNotEmpty ? name : null,
      nameCn: nameCn.isNotEmpty ? nameCn : null,
      coverUrl: coverUrl.isNotEmpty ? coverUrl : null,
      airDate: airDate.isNotEmpty ? airDate : null,
      airWeekday: airWeekday ?? parsed?.weekday,
      totalEps: eps > 0 ? eps : null,
      rating: rating,
      ratingTotal: ratingTotal > 0 ? ratingTotal : null,
      hasNewFiles: false,
      collection: collection,
      matchConfidence: 'high',
      corrected: false,
      episodeCount: 0,
      watchedCount: 0,
      specialCount: 0,
    );
  }

  Map<String, dynamic> toCacheJson() => {
    'id': id,
    'name': name,
    'name_cn': nameCn,
    'air_date': airDate,
    'air_weekday': airWeekday,
    'eps': eps,
    'rating': rating,
    'rating_total': ratingTotal,
    'doing_count': doingCount,
    'cover_url': coverUrl,
    if (endDate.isNotEmpty) 'end_date': endDate,
    'nsfw': nsfw,
  };

  factory DiscoveryAnimeItem.fromCacheJson(Map<String, dynamic> json) {
    return DiscoveryAnimeItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String? ?? '').trim(),
      nameCn: (json['name_cn'] as String? ?? '').trim(),
      airDate: (json['air_date'] as String? ?? '').trim(),
      airWeekday: (json['air_weekday'] as num?)?.toInt(),
      eps: (json['eps'] as num?)?.toInt() ?? 0,
      rating: (json['rating'] as num?)?.toDouble(),
      ratingTotal: (json['rating_total'] as num?)?.toInt() ?? 0,
      doingCount: (json['doing_count'] as num?)?.toInt() ?? 0,
      coverUrl: _normalizeTo800Cover((json['cover_url'] as String? ?? '').trim()),
      endDate: (json['end_date'] as String? ?? '').trim(),
      nsfw: json['nsfw'] as bool? ?? false,
    );
  }

  static DateTime? _parseAirDate(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final parts = clean.split('-');
    if (parts.length < 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(
      parts[2].substring(0, parts[2].length >= 2 ? 2 : parts[2].length),
    );
    if (y == null || m == null || d == null) return null;
    if (m < 1 || m > 12 || d < 1 || d > 31) return null;
    return DateTime(y, m, d);
  }

  factory DiscoveryAnimeItem.fromSearchJson(Map<String, dynamic> json) {
    final id = (json['id'] as num?)?.toInt() ?? 0;
    final name = (json['name'] as String? ?? '').trim();
    final nameCn = (json['name_cn'] as String? ?? '').trim();
    final airDate =
        (json['date'] as String? ?? json['air_date'] as String? ?? '').trim();
    // Prefer main episode count `eps` over `total_episodes` (which includes
    // SPs/PVs and can inflate estimated airing windows by several weeks).
    final mainEps = (json['eps'] as num?)?.toInt() ?? 0;
    final totalEpsFallback = (json['total_episodes'] as num?)?.toInt() ?? 0;
    final eps = mainEps > 0 ? mainEps : totalEpsFallback;
    final endDate = extractEndDateFromInfobox(json['infobox']);

    final ratingMap = json['rating'] as Map<String, dynamic>?;
    final score = (ratingMap?['score'] as num?)?.toDouble();
    final total = (ratingMap?['total'] as num?)?.toInt() ?? 0;

    final collectionMap = json['collection'] as Map<String, dynamic>?;
    final doing = (collectionMap?['doing'] as num?)?.toInt() ?? 0;

    final images = json['images'] as Map<String, dynamic>?;
    final cover = _pickCoverUrl(images) ??
        (json['image'] as String? ?? '').trim();

    return DiscoveryAnimeItem(
      id: id,
      name: name,
      nameCn: nameCn,
      airDate: airDate,
      airWeekday: (json['air_weekday'] as num?)?.toInt(),
      eps: eps,
      rating: score,
      ratingTotal: total,
      doingCount: doing,
      coverUrl: cover,
      endDate: endDate,
      nsfw: json['nsfw'] as bool? ?? false,
    );
  }

  factory DiscoveryAnimeItem.fromCalendarJson(
    Map<String, dynamic> json, {
    int? weekdayFallback,
  }) {
    final id = (json['id'] as num?)?.toInt() ?? 0;
    final name = (json['name'] as String? ?? '').trim();
    final nameCn = (json['name_cn'] as String? ?? '').trim();
    final airDate = (json['air_date'] as String? ?? '').trim();
    final airWeekday =
        (json['air_weekday'] as num?)?.toInt() ?? weekdayFallback;
    final eps = (json['eps_count'] as num?)?.toInt() ??
        (json['eps'] as num?)?.toInt() ??
        0;

    final ratingMap = json['rating'] as Map<String, dynamic>?;
    final score = (ratingMap?['score'] as num?)?.toDouble();
    final total = (ratingMap?['total'] as num?)?.toInt() ?? 0;

    final collectionMap = json['collection'] as Map<String, dynamic>?;
    final doing = (collectionMap?['doing'] as num?)?.toInt() ?? 0;

    final images = json['images'] as Map<String, dynamic>?;
    final cover = _pickCoverUrl(images) ?? '';

    return DiscoveryAnimeItem(
      id: id,
      name: name,
      nameCn: nameCn,
      airDate: airDate,
      airWeekday: airWeekday,
      eps: eps,
      rating: score,
      ratingTotal: total,
      doingCount: doing,
      coverUrl: cover,
      nsfw: json['nsfw'] as bool? ?? false,
    );
  }

  /// Upgrades legacy Bangumi `/pic/cover/{l,m,c,s}/...` URLs (especially the
  /// tiny 100px `medium` thumbnails returned by `/calendar`) to crisp 800px
  /// `https://.../r/800/pic/cover/l/...` URLs.
  static String _normalizeTo800Cover(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return trimmed;
    final scheme = uri.scheme == 'http' ? 'https' : uri.scheme;
    final path = uri.path;
    final legacyMatch = RegExp(r'^/pic/cover/[lmcs]/(.+)$').firstMatch(path);
    if (legacyMatch != null) {
      return uri
          .replace(
            scheme: scheme,
            path: '/r/800/pic/cover/l/${legacyMatch.group(1)}',
          )
          .toString();
    }
    return uri.replace(scheme: scheme).toString();
  }

  static String? _pickCoverUrl(Map<String, dynamic>? images) {
    if (images == null) return null;
    final medium = (images['medium'] as String? ?? '').trim();
    // `/v0/search/subjects` sets `medium` to `/r/800/pic/cover/l/...` (800px),
    // whereas legacy `/calendar` sets `medium` to `/pic/cover/m/...` (tiny 100px).
    if (medium.contains('/r/800/')) {
      return _normalizeTo800Cover(medium);
    }
    for (final key in const ['large', 'common', 'medium', 'small', 'grid']) {
      final val = (images[key] as String? ?? '').trim();
      if (val.isNotEmpty) return _normalizeTo800Cover(val);
    }
    return null;
  }

  static int compareSeasonal(DiscoveryAnimeItem a, DiscoveryAnimeItem b) {
    final aScore = a.rating ?? 0;
    final bScore = b.rating ?? 0;
    final aRated = aScore > 0;
    final bRated = bScore > 0;
    if (aRated != bRated) {
      return bRated ? 1 : -1;
    }
    if (aRated && bRated) {
      final scoreCmp = bScore.compareTo(aScore);
      if (scoreCmp != 0) return scoreCmp;
    }
    final doingCmp = b.doingCount.compareTo(a.doingCount);
    if (doingCmp != 0) return doingCmp;
    return b.ratingTotal.compareTo(a.ratingTotal);
  }
}

/// Lightweight cancellation token that immediately closes active [HttpClient]
/// sockets when a detail page is popped before background prefetch finishes.
class BangumiCancelToken {
  bool _cancelled = false;
  final Set<HttpClient> _clients = {};

  bool get isCancelled => _cancelled;

  void attach(HttpClient client) {
    if (_cancelled) {
      client.close(force: true);
      return;
    }
    _clients.add(client);
  }

  void detach(HttpClient client) {
    _clients.remove(client);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final client in List<HttpClient>.of(_clients)) {
      try {
        client.close(force: true);
      } catch (_) {}
    }
    _clients.clear();
  }
}

class BangumiCancelledException implements Exception {
  const BangumiCancelledException();

  @override
  String toString() => '请求已取消';
}

class BangumiAuthRequiredException implements Exception {
  const BangumiAuthRequiredException([
    this.message = '需要登录 Bangumi 账号后才能使用此功能',
  ]);

  final String message;

  @override
  String toString() => message;
}

/// Returns `true` if [raw] is a reusable general anime genre/theme/format tag
/// suitable for persisting into the search filter's saved tag bar.
/// Excludes dates/years (`2024年7月`, `2021`), studio/English proper nouns
/// (`TROYCA`, `Passione`, `ATRI`), staff/CV names (`花田十辉`), season/country
/// labels (`日本`, `第二季`, `续作`), etc.
bool isGeneralGenreTag(String raw) {
  final t = raw.trim();
  if (t.isEmpty || t.length > 10) return false;
  // Years, year-months, decades, seasons (e.g. 2024, 2024年7月, 2020s, 2024秋)
  if (RegExp(r'^(19|20)\d{2}').hasMatch(t)) return false;
  if (RegExp(r'^\d+$').hasMatch(t)) return false;
  if (RegExp(r'^第?[一二三四五六七八九十\d]+[季期话集部]$').hasMatch(t)) {
    return false;
  }

  final upper = t.toUpperCase();
  const allowedAsciiTags = {
    'TV',
    'OVA',
    'OAD',
    'WEB',
    'NTR',
    '2D',
    '3D',
    'SF',
    'BL',
    'GL',
    'CG',
    'ASMR',
    'GAL',
    'GAL改',
    'GALGAME改',
    'AVG改',
    'RPG改',
    'PV',
    'BD',
  };
  if (allowedAsciiTags.contains(upper)) return true;

  // Reject purely Latin/ASCII/number/punctuation tags (studios, English titles,
  // e.g. TROYCA, Passione, Engi, ATRI, MAPPA, A-1 Pictures).
  if (RegExp(r'^[A-Za-z0-9\s\.\-\_&/!]+$').hasMatch(t)) return false;

  // Known general anime genre / trope / format tags.
  const generalGenreTags = {
    '日常', '原创', '校园', '搞笑', '奇幻', '百合', '恋爱', '悬疑', '热血', '后宫',
    '机战', '轻改', '轻小说改', '漫改', '漫画改', '游改', '游戏改', '小说改', '偶像',
    '治愈', '异世界', '科幻', '冒险', '战斗', '催泪', '推理', '运动', '音乐', '致郁',
    '剧场版', '短片', '泡面番', '里番', '纯爱', '巨乳', '人妻', '姐妹', '触手', '魔物娘',
    '卖肉', '肉番', '福利', '萌系', '萌', '白毛', '黑丝', '丝袜', '萝莉', '御姐',
    '傲娇', '病娇', '伪娘', '性转', '机娘', '兽娘', '猫娘', '精灵', '吸血鬼', '魔法少女',
    '职场', '美食', '穿越', '转生', '龙傲天', '恶役千金', '党争', '胃痛', '发糖', '狗粮',
    '甜宠', '虐恋', '牛头人', '沙雕', '无厘头', '反套路', '公路片', '群像', '青春', '成长',
    '家庭', '亲情', '友情', '师徒', '姐弟', '兄妹', '青梅竹马', '耽美', '乙女', '逆后宫',
    '赛博朋克', '蒸汽朋克', '末世', '废土', '暗黑', '猎奇', '血腥', '恐怖', '惊悚', '克苏鲁',
    '架空', '历史', '战争', '武侠', '修仙', '玄幻', '仙侠', '神魔', '妖怪', '幽灵',
    '超能力', '时间循环', '平行世界', '大逃杀', '智斗', '权谋', '商战', '电竞', '棋牌', '麻将',
    '钓鱼', '露营', '乐队', '舞蹈', '绘画', '摄影', '文学', '哲学', '电波', '意识流',
    '文艺', '写实', '复古', '怀旧', '童话', '寓言', '动物', '拟人', '特摄', '喜剧',
    '悲剧', '动作', '剧情', '励志', '犯罪', '黑帮', '间谍', '侦探', '僵尸',
    '丧尸', '怪兽', '太空', '宇宙', '国漫', '国产', '欧美', '黏土', '定格动画',
    '治愈系', '致郁系', '搞笑日常', '恋爱喜剧', '青春恋爱', '校园恋爱', '异世界转生',
    '异世界穿越', '异世界奇幻', '冒险奇幻', '战斗奇幻', '热血战斗', '职场日常', '美食日常',
    '乐队番', '偶像番', '运动番', '机战番', '后宫番', '百合番', '悬疑推理', '黑暗奇幻',
  };
  if (generalGenreTags.contains(t)) return true;

  // Common unmistakable genre suffixes (e.g. XX改, XX向, XX系, XX番, XX娘, XX流).
  if (t.length >= 2 &&
      t.length <= 6 &&
      RegExp(r'(改|向|系|番|娘|流|恋|战|斗|剧|漫)$').hasMatch(t)) {
    const blockedEnds = {'日本', '续作', '未确定', '新番', '旧番', '烂番'};
    if (!blockedEnds.contains(t)) return true;
  }

  return false;
}

class BangumiCharacterItem {
  const BangumiCharacterItem({
    required this.id,
    required this.name,
    required this.relation,
    required this.avatarUrl,
    required this.actorName,
    this.actorId = 0,
    this.largeImageUrl = '',
    this.summary = '',
    this.actorAvatarUrl = '',
  });

  final int id;
  final String name;
  final String relation;
  final String avatarUrl;
  final String actorName;
  final int actorId;
  final String largeImageUrl;
  final String summary;
  final String actorAvatarUrl;

  factory BangumiCharacterItem.fromApiJson(Map<String, dynamic> json) {
    final images = json['images'] as Map<String, dynamic>?;
    String normalizeUrl(String v) =>
        v.startsWith('http://') ? 'https://${v.substring(7)}' : v;

    var avatar = '';
    var large = '';
    if (images != null) {
      for (final key in const ['medium', 'large', 'small', 'grid']) {
        final v = (images[key] as String? ?? '').trim();
        if (v.isNotEmpty) {
          avatar = normalizeUrl(v);
          break;
        }
      }
      for (final key in const ['large', 'medium', 'small', 'grid']) {
        final v = (images[key] as String? ?? '').trim();
        if (v.isNotEmpty) {
          large = normalizeUrl(v);
          break;
        }
      }
    }
    final actors = json['actors'] as List? ?? const [];
    var actor = '';
    var actorId = 0;
    var actorAvatar = '';
    for (final a in actors) {
      if (a is Map) {
        final n = (a['name'] as String? ?? '').trim();
        if (n.isNotEmpty) {
          actor = n;
          actorId = (a['id'] as num?)?.toInt() ?? 0;
          final aImages = a['images'] as Map?;
          if (aImages != null) {
            for (final k in const ['medium', 'grid', 'small', 'large']) {
              final av = (aImages[k] as String? ?? '').trim();
              if (av.isNotEmpty) {
                actorAvatar = normalizeUrl(av);
                break;
              }
            }
          }
          break;
        }
      }
    }
    return BangumiCharacterItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String? ?? '').trim(),
      relation: (json['relation'] as String? ?? '').trim(),
      avatarUrl: avatar,
      actorName: actor,
      actorId: actorId,
      largeImageUrl: large.isNotEmpty ? large : avatar,
      summary: (json['summary'] as String? ?? '').trim(),
      actorAvatarUrl: actorAvatar,
    );
  }

  factory BangumiCharacterItem.fromP1Json(Map<String, dynamic> json) {
    String normalizeUrl(String v) =>
        v.startsWith('http://') ? 'https://${v.substring(7)}' : v;

    final ch = json['character'] as Map?;
    final id = (ch?['id'] as num?)?.toInt() ?? 0;
    final rawName = (ch?['name'] as String? ?? '').trim();
    final nameCn = (ch?['nameCN'] as String? ?? '').trim();
    final displayName = nameCn.isNotEmpty ? nameCn : rawName;

    final images = ch?['images'] as Map?;
    var avatar = '';
    var large = '';
    if (images != null) {
      // Prefer compact 200px `medium` for 60x80 list thumbnails (10x faster
      // download & decode) while keeping full-res `large` for the profile modal.
      for (final key in const ['medium', 'small', 'large', 'grid']) {
        final v = (images[key] as String? ?? '').trim();
        if (v.isNotEmpty) {
          avatar = normalizeUrl(v);
          break;
        }
      }
      for (final key in const ['large', 'medium', 'small', 'grid']) {
        final v = (images[key] as String? ?? '').trim();
        if (v.isNotEmpty) {
          large = normalizeUrl(v);
          break;
        }
      }
    }

    final casts = json['casts'] as List? ?? const [];
    var actor = '';
    var actorId = 0;
    var actorAvatar = '';
    for (final c in casts) {
      if (c is Map) {
        final p = c['person'] as Map?;
        if (p == null) continue;
        final n = (p['name'] as String? ?? '').trim();
        final nCn = (p['nameCN'] as String? ?? '').trim();
        final picked = n.isNotEmpty ? n : nCn;
        if (picked.isNotEmpty) {
          actor = picked;
          actorId = (p['id'] as num?)?.toInt() ?? 0;
          final pImages = p['images'] as Map?;
          if (pImages != null) {
            for (final k in const ['medium', 'grid', 'small', 'large']) {
              final av = (pImages[k] as String? ?? '').trim();
              if (av.isNotEmpty) {
                actorAvatar = normalizeUrl(av);
                break;
              }
            }
          }
          break;
        }
      }
    }

    final relation = switch ((json['type'] as num?)?.toInt()) {
      1 => '主角',
      2 => '配角',
      3 => '客串',
      4 => '闲角',
      _ => '',
    };

    return BangumiCharacterItem(
      id: id,
      name: displayName,
      relation: relation,
      avatarUrl: avatar,
      actorName: actor,
      actorId: actorId,
      largeImageUrl: large.isNotEmpty ? large : avatar,
      actorAvatarUrl: actorAvatar,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'relation': relation,
    'avatar_url': avatarUrl,
    'actor_name': actorName,
    'actor_id': actorId,
    'large_image_url': largeImageUrl,
    'summary': summary,
    'actor_avatar_url': actorAvatarUrl,
  };

  factory BangumiCharacterItem.fromJson(Map<String, dynamic> json) =>
      BangumiCharacterItem(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: (json['name'] as String? ?? '').trim(),
        relation: (json['relation'] as String? ?? '').trim(),
        avatarUrl: (json['avatar_url'] as String? ?? '').trim(),
        actorName: (json['actor_name'] as String? ?? '').trim(),
        actorId: (json['actor_id'] as num?)?.toInt() ?? 0,
        largeImageUrl: (json['large_image_url'] as String? ?? '').trim(),
        summary: (json['summary'] as String? ?? '').trim(),
        actorAvatarUrl: (json['actor_avatar_url'] as String? ?? '').trim(),
      );
}

/// Anime voiced by a Bangumi person (CV), parsed from
/// `https://next.bgm.tv/p1/persons/{id}/casts?subjectType=2`.
class BangumiPersonCastItem {
  const BangumiPersonCastItem({
    required this.item,
    required this.rank,
    required this.metaTags,
    required this.roleType,
  });

  final DiscoveryAnimeItem item;

  /// Bangumi ranking (0 if unranked).
  final int rank;

  /// Subject metaTags for local tag filtering.
  final List<String> metaTags;

  /// 1 = 主角, 2 = 配角, 3 = 客串, 0 = other.
  final int roleType;

  static (String airDate, int eps) _parseInfoString(String info) {
    var airDate = '';
    var eps = 0;
    final epsMatch = RegExp(r'(\d+)\s*话').firstMatch(info);
    if (epsMatch != null) {
      eps = int.tryParse(epsMatch.group(1)!) ?? 0;
    }
    final fullDate = RegExp(r'(\d{4})年(\d{1,2})月(\d{1,2})日').firstMatch(info);
    if (fullDate != null) {
      final y = fullDate.group(1)!;
      final m = fullDate.group(2)!.padLeft(2, '0');
      final d = fullDate.group(3)!.padLeft(2, '0');
      airDate = '$y-$m-$d';
    } else {
      final ym = RegExp(r'(\d{4})年(\d{1,2})月').firstMatch(info);
      if (ym != null) {
        final y = ym.group(1)!;
        final m = ym.group(2)!.padLeft(2, '0');
        airDate = '$y-$m-01';
      } else {
        final yOnly = RegExp(r'(\d{4})年').firstMatch(info);
        if (yOnly != null) {
          airDate = '${yOnly.group(1)!}-01-01';
        }
      }
    }
    return (airDate, eps);
  }

  factory BangumiPersonCastItem.fromP1Subject(
    Map<String, dynamic> subject, {
    int roleType = 0,
  }) {
    final id = (subject['id'] as num?)?.toInt() ?? 0;
    final name = (subject['name'] as String? ?? '').trim();
    final nameCn = (subject['nameCN'] as String? ?? '').trim();
    final info = (subject['info'] as String? ?? '').trim();
    final (airDate, eps) = _parseInfoString(info);

    final rating = subject['rating'] as Map?;
    final rawScore = (rating?['score'] as num?)?.toDouble();
    final score = (rawScore != null && rawScore > 0) ? rawScore : null;
    final total = (rating?['total'] as num?)?.toInt() ?? 0;
    final rank = (rating?['rank'] as num?)?.toInt() ?? 0;

    final images = subject['images'] as Map?;
    final cover = DiscoveryAnimeItem._pickCoverUrl(
      images == null ? null : Map<String, dynamic>.from(images),
    );

    final rawMeta = subject['metaTags'];
    final metaTags = <String>[];
    if (rawMeta is List) {
      for (final m in rawMeta) {
        final s = '$m'.trim();
        if (s.isNotEmpty) metaTags.add(s);
      }
    } else if (rawMeta is String && rawMeta.trim().isNotEmpty) {
      for (final part in rawMeta.trim().split(RegExp(r'\s+'))) {
        if (part.isNotEmpty) metaTags.add(part);
      }
    }

    return BangumiPersonCastItem(
      item: DiscoveryAnimeItem(
        id: id,
        name: name,
        nameCn: nameCn,
        airDate: airDate,
        airWeekday: null,
        eps: eps,
        rating: score,
        ratingTotal: total,
        doingCount: total,
        coverUrl: cover ?? '',
        nsfw: subject['nsfw'] as bool? ?? false,
      ),
      rank: rank,
      metaTags: metaTags,
      roleType: roleType,
    );
  }

  Map<String, dynamic> toJson() => {
    'item': item.toCacheJson(),
    'rank': rank,
    'meta_tags': metaTags,
    'role_type': roleType,
  };

  factory BangumiPersonCastItem.fromJson(Map<String, dynamic> json) =>
      BangumiPersonCastItem(
        item: DiscoveryAnimeItem.fromCacheJson(
          Map<String, dynamic>.from(json['item'] as Map),
        ),
        rank: (json['rank'] as num?)?.toInt() ?? 0,
        metaTags: [
          for (final t in (json['meta_tags'] as List? ?? const []))
            '$t'.trim(),
        ],
        roleType: (json['role_type'] as num?)?.toInt() ?? 0,
      );
}

class BangumiCharacterDetail {
  const BangumiCharacterDetail({
    required this.id,
    required this.name,
    required this.nameCn,
    required this.summary,
    required this.largeImageUrl,
    required this.mediumImageUrl,
    required this.gender,
    required this.birthday,
    required this.bloodType,
    required this.collects,
    required this.aliases,
    required this.facts,
  });

  final int id;
  final String name;
  final String nameCn;
  final String summary;
  final String largeImageUrl;
  final String mediumImageUrl;
  final String gender;
  final String birthday;
  final String bloodType;
  final int collects;

  /// List of `(label, value)` alias rows parsed from `infobox['别名']`.
  final List<(String, String)> aliases;

  /// All remaining `infobox` key/value pairs (身高, 体重, 三围, 年龄, 兴趣, etc.).
  final List<(String, String)> facts;

  String get displayName => nameCn.isNotEmpty ? nameCn : name;

  factory BangumiCharacterDetail.fromApiJson(Map<String, dynamic> json) {
    String normalizeUrl(String v) =>
        v.startsWith('http://') ? 'https://${v.substring(7)}' : v;

    final images = json['images'] as Map<String, dynamic>?;
    var large = '';
    var medium = '';
    if (images != null) {
      for (final k in const ['large', 'medium', 'small', 'grid']) {
        final v = (images[k] as String? ?? '').trim();
        if (v.isNotEmpty) {
          large = normalizeUrl(v);
          break;
        }
      }
      for (final k in const ['medium', 'large', 'small', 'grid']) {
        final v = (images[k] as String? ?? '').trim();
        if (v.isNotEmpty) {
          medium = normalizeUrl(v);
          break;
        }
      }
    }

    var nameCn = '';
    var gender = switch ((json['gender'] as String? ?? '').trim().toLowerCase()) {
      'male' => '男',
      'female' => '女',
      final other when other.isNotEmpty => other,
      _ => '',
    };
    final birthMon = (json['birth_mon'] as num?)?.toInt();
    final birthDay = (json['birth_day'] as num?)?.toInt();
    final birthYear = (json['birth_year'] as num?)?.toInt();
    var birthday = '';
    if (birthMon != null && birthDay != null) {
      birthday = birthYear != null
          ? '$birthYear年$birthMon月$birthDay日'
          : '$birthMon月$birthDay日';
    }
    var bloodType = switch ((json['blood_type'] as num?)?.toInt()) {
      1 => 'A',
      2 => 'B',
      3 => 'AB',
      4 => 'O',
      _ => '',
    };

    final aliases = <(String, String)>[];
    final facts = <(String, String)>[];
    final infobox = json['infobox'] as List? ?? const [];
    for (final raw in infobox) {
      if (raw is! Map) continue;
      final key = (raw['key'] as String? ?? '').trim();
      final val = raw['value'];
      if (key.isEmpty || val == null) continue;

      if (key == '简体中文名') {
        if (val is String && val.trim().isNotEmpty) {
          nameCn = val.trim();
        }
        continue;
      }
      if (key == '别名') {
        if (val is List) {
          for (final entry in val) {
            if (entry is Map) {
              final k = (entry['k'] as String? ?? '').trim();
              final v = (entry['v'] as String? ?? '').trim();
              if (v.isNotEmpty) aliases.add((k, v));
            } else if (entry is String && entry.trim().isNotEmpty) {
              aliases.add(('', entry.trim()));
            }
          }
        } else if (val is String && val.trim().isNotEmpty) {
          aliases.add(('', val.trim()));
        }
        continue;
      }

      final textVal = _stringifyInfoboxValue(val);
      if (textVal.isEmpty) continue;

      if (key == '性别') {
        gender = textVal;
      } else if (key == '生日') {
        birthday = textVal;
      } else if (key == '血型') {
        bloodType = textVal;
      } else {
        facts.add((key, textVal));
      }
    }

    final stat = json['stat'] as Map<String, dynamic>?;
    final collects = (stat?['collects'] as num?)?.toInt() ?? 0;

    return BangumiCharacterDetail(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String? ?? '').trim(),
      nameCn: nameCn,
      summary: (json['summary'] as String? ?? '').trim(),
      largeImageUrl: large,
      mediumImageUrl: medium,
      gender: gender,
      birthday: birthday,
      bloodType: bloodType,
      collects: collects,
      aliases: aliases,
      facts: facts,
    );
  }

  static String _stringifyInfoboxValue(Object val) {
    if (val is String) return val.trim();
    if (val is List) {
      final parts = <String>[];
      for (final item in val) {
        if (item is Map) {
          final k = (item['k'] as String? ?? '').trim();
          final v = (item['v'] as String? ?? '').trim();
          if (v.isEmpty) continue;
          parts.add(k.isNotEmpty ? '$k: $v' : v);
        } else if (item is String && item.trim().isNotEmpty) {
          parts.add(item.trim());
        }
      }
      return parts.join(' / ');
    }
    return '$val'.trim();
  }

  factory BangumiCharacterDetail.fromP1Json(Map<String, dynamic> json) {
    String normalizeUrl(String v) =>
        v.startsWith('http://') ? 'https://${v.substring(7)}' : v;

    final images = json['images'] as Map?;
    var large = '';
    var medium = '';
    if (images != null) {
      for (final k in const ['large', 'medium', 'small', 'grid']) {
        final v = (images[k] as String? ?? '').trim();
        if (v.isNotEmpty) {
          large = normalizeUrl(v);
          break;
        }
      }
      for (final k in const ['medium', 'large', 'small', 'grid']) {
        final v = (images[k] as String? ?? '').trim();
        if (v.isNotEmpty) {
          medium = normalizeUrl(v);
          break;
        }
      }
    }

    var nameCn = (json['nameCN'] as String? ?? '').trim();
    var gender = '';
    var birthday = '';
    var bloodType = '';
    final aliases = <(String, String)>[];
    final facts = <(String, String)>[];

    final infobox = json['infobox'] as List? ?? const [];
    for (final raw in infobox) {
      if (raw is! Map) continue;
      final key = (raw['key'] as String? ?? '').trim();
      final values = raw['values'] as List? ?? const [];
      if (key.isEmpty || values.isEmpty) continue;

      if (key == '简体中文名') {
        for (final entry in values) {
          if (entry is Map) {
            final v = (entry['v'] as String? ?? '').trim();
            if (v.isNotEmpty) {
              nameCn = v;
              break;
            }
          }
        }
        continue;
      }

      if (key == '别名') {
        for (final entry in values) {
          if (entry is Map) {
            final k = (entry['k'] as String? ?? '').trim();
            final v = (entry['v'] as String? ?? '').trim();
            if (v.isNotEmpty) aliases.add((k, v));
          }
        }
        continue;
      }

      final parts = <String>[];
      for (final entry in values) {
        if (entry is Map) {
          final k = (entry['k'] as String? ?? '').trim();
          final v = (entry['v'] as String? ?? '').trim();
          if (v.isEmpty) continue;
          parts.add(k.isNotEmpty ? '$k: $v' : v);
        }
      }
      final textVal = parts.join(' / ');
      if (textVal.isEmpty) continue;

      if (key == '性别') {
        gender = textVal;
      } else if (key == '生日') {
        birthday = textVal;
      } else if (key == '血型') {
        bloodType = textVal;
      } else {
        facts.add((key, textVal));
      }
    }

    return BangumiCharacterDetail(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String? ?? '').trim(),
      nameCn: nameCn,
      summary: (json['summary'] as String? ?? '').trim(),
      largeImageUrl: large,
      mediumImageUrl: medium,
      gender: gender,
      birthday: birthday,
      bloodType: bloodType,
      collects: (json['collects'] as num?)?.toInt() ?? 0,
      aliases: aliases,
      facts: facts,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'name_cn': nameCn,
    'summary': summary,
    'large_image_url': largeImageUrl,
    'medium_image_url': mediumImageUrl,
    'gender': gender,
    'birthday': birthday,
    'blood_type': bloodType,
    'collects': collects,
    'aliases': [
      for (final a in aliases) {'k': a.$1, 'v': a.$2},
    ],
    'facts': [
      for (final f in facts) {'k': f.$1, 'v': f.$2},
    ],
  };

  factory BangumiCharacterDetail.fromJson(Map<String, dynamic> json) {
    List<(String, String)> parsePairs(Object? raw) {
      if (raw is! List) return const [];
      return [
        for (final item in raw)
          if (item is Map)
            (
              (item['k'] as String? ?? '').trim(),
              (item['v'] as String? ?? '').trim(),
            ),
      ];
    }

    return BangumiCharacterDetail(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String? ?? '').trim(),
      nameCn: (json['name_cn'] as String? ?? '').trim(),
      summary: (json['summary'] as String? ?? '').trim(),
      largeImageUrl: (json['large_image_url'] as String? ?? '').trim(),
      mediumImageUrl: (json['medium_image_url'] as String? ?? '').trim(),
      gender: (json['gender'] as String? ?? '').trim(),
      birthday: (json['birthday'] as String? ?? '').trim(),
      bloodType: (json['blood_type'] as String? ?? '').trim(),
      collects: (json['collects'] as num?)?.toInt() ?? 0,
      aliases: parsePairs(json['aliases']),
      facts: parsePairs(json['facts']),
    );
  }
}

class BangumiCharacterSubjectItem {
  const BangumiCharacterSubjectItem({
    required this.id,
    required this.type,
    required this.name,
    required this.nameCn,
    required this.staff,
    required this.coverUrl,
  });

  final int id;
  final int type;
  final String name;
  final String nameCn;
  final String staff;
  final String coverUrl;

  bool get isAnime => type == 2;

  String get displayTitle {
    if (nameCn.isNotEmpty) return nameCn;
    if (name.isNotEmpty) return name;
    return '条目 #$id';
  }

  String get typeLabel => switch (type) {
    1 => '书籍',
    2 => '动画',
    3 => '音乐',
    4 => '游戏',
    6 => '三次元',
    _ => '作品',
  };

  DiscoveryAnimeItem toDiscoveryItem() => DiscoveryAnimeItem(
    id: id,
    name: name,
    nameCn: nameCn,
    airDate: '',
    airWeekday: null,
    eps: 0,
    rating: null,
    ratingTotal: 0,
    doingCount: 0,
    coverUrl: coverUrl,
  );

  factory BangumiCharacterSubjectItem.fromApiJson(Map<String, dynamic> json) {
    final rawImg = (json['image'] as String? ?? '').trim();
    return BangumiCharacterSubjectItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      type: (json['type'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String? ?? '').trim(),
      nameCn: (json['name_cn'] as String? ?? '').trim(),
      staff: (json['staff'] as String? ?? '').trim(),
      coverUrl: DiscoveryAnimeItem._normalizeTo800Cover(rawImg),
    );
  }

  factory BangumiCharacterSubjectItem.fromP1Json(Map<String, dynamic> json) {
    final subject = json['subject'] as Map?;
    final images = subject?['images'] as Map?;
    final cover = DiscoveryAnimeItem._pickCoverUrl(
      images == null ? null : Map<String, dynamic>.from(images),
    );
    final staff = switch ((json['type'] as num?)?.toInt()) {
      1 => '主角',
      2 => '配角',
      3 => '客串',
      4 => '闲角',
      _ => '',
    };
    return BangumiCharacterSubjectItem(
      id: (subject?['id'] as num?)?.toInt() ?? 0,
      type: (subject?['type'] as num?)?.toInt() ?? 0,
      name: (subject?['name'] as String? ?? '').trim(),
      nameCn: (subject?['nameCN'] as String? ?? '').trim(),
      staff: staff,
      coverUrl: cover ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type,
    'name': name,
    'name_cn': nameCn,
    'staff': staff,
    'cover_url': coverUrl,
  };

  factory BangumiCharacterSubjectItem.fromJson(Map<String, dynamic> json) =>
      BangumiCharacterSubjectItem(
        id: (json['id'] as num?)?.toInt() ?? 0,
        type: (json['type'] as num?)?.toInt() ?? 0,
        name: (json['name'] as String? ?? '').trim(),
        nameCn: (json['name_cn'] as String? ?? '').trim(),
        staff: (json['staff'] as String? ?? '').trim(),
        coverUrl: DiscoveryAnimeItem._normalizeTo800Cover(
          json['cover_url'] as String? ?? '',
        ),
      );
}

class BangumiRelationItem {
  const BangumiRelationItem({
    required this.id,
    required this.type,
    required this.name,
    required this.nameCn,
    required this.relation,
    required this.coverUrl,
  });

  final int id;

  /// Bangumi subject type: 1=Book, 2=Anime, 3=Music, 4=Game, 6=Real.
  final int type;
  final String name;
  final String nameCn;
  final String relation;
  final String coverUrl;

  bool get isAnime => type == 2;

  String get displayTitle {
    if (nameCn.isNotEmpty) return nameCn;
    if (name.isNotEmpty) return name;
    return '条目 #$id';
  }

  DiscoveryAnimeItem toDiscoveryItem() => DiscoveryAnimeItem(
    id: id,
    name: name,
    nameCn: nameCn,
    airDate: '',
    airWeekday: null,
    eps: 0,
    rating: null,
    ratingTotal: 0,
    doingCount: 0,
    coverUrl: coverUrl,
  );

  factory BangumiRelationItem.fromApiJson(Map<String, dynamic> json) {
    final images = json['images'] as Map<String, dynamic>?;
    final cover = DiscoveryAnimeItem._pickCoverUrl(images) ?? '';
    return BangumiRelationItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      type: (json['type'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String? ?? '').trim(),
      nameCn: (json['name_cn'] as String? ?? '').trim(),
      relation: (json['relation'] as String? ?? '').trim(),
      coverUrl: cover,
    );
  }

  factory BangumiRelationItem.fromP1Json(Map<String, dynamic> json) {
    final subject = json['subject'] as Map?;
    final rel = json['relation'] as Map?;
    final images = subject?['images'] as Map?;
    final cover = DiscoveryAnimeItem._pickCoverUrl(
      images == null ? null : Map<String, dynamic>.from(images),
    );
    final relLabel = (rel?['cn'] as String? ?? '').trim().isNotEmpty
        ? (rel?['cn'] as String).trim()
        : (rel?['en'] as String? ?? '').trim();
    return BangumiRelationItem(
      id: (subject?['id'] as num?)?.toInt() ?? 0,
      type: (subject?['type'] as num?)?.toInt() ?? 0,
      name: (subject?['name'] as String? ?? '').trim(),
      nameCn: (subject?['nameCN'] as String? ?? '').trim(),
      relation: relLabel,
      coverUrl: cover ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type,
    'name': name,
    'name_cn': nameCn,
    'relation': relation,
    'cover_url': coverUrl,
  };

  factory BangumiRelationItem.fromJson(Map<String, dynamic> json) =>
      BangumiRelationItem(
        id: (json['id'] as num?)?.toInt() ?? 0,
        type: (json['type'] as num?)?.toInt() ?? 0,
        name: (json['name'] as String? ?? '').trim(),
        nameCn: (json['name_cn'] as String? ?? '').trim(),
        relation: (json['relation'] as String? ?? '').trim(),
        coverUrl: DiscoveryAnimeItem._normalizeTo800Cover(
          json['cover_url'] as String? ?? '',
        ),
      );
}

class DiscoveryCacheSnapshot {
  const DiscoveryCacheSnapshot({
    this.hotItems = const [],
    this.hotTotal = 0,
    this.hotUpdatedAtMs = 0,
    this.hotSort = 'heat',
    this.hotWindowDays = 180,
    this.calendarByWeekday,
    this.calendarUpdatedAtMs = 0,
    this.collections = const {},
    this.collectionsUpdatedAtMs = 0,
    this.cachedUsername,
  });

  final List<DiscoveryAnimeItem> hotItems;
  final int hotTotal;
  final int hotUpdatedAtMs;
  final String hotSort;
  final int hotWindowDays;
  final Map<int, List<DiscoveryAnimeItem>>? calendarByWeekday;
  final int calendarUpdatedAtMs;

  /// subjectId -> Bangumi collection type (1:想看, 2:看过, 3:在看, 4:搁置, 5:抛弃)
  final Map<int, int> collections;
  final int collectionsUpdatedAtMs;
  final String? cachedUsername;

  static const int hotTtlMs = 45 * 60 * 1000;
  static const int calendarTtlMs = 60 * 60 * 1000;
  static const int collectionsTtlMs = 30 * 60 * 1000;

  bool isHotFresh(int nowMs) =>
      hotItems.isNotEmpty && (nowMs - hotUpdatedAtMs) < hotTtlMs;

  bool isCalendarFresh(int nowMs) =>
      calendarByWeekday != null && (nowMs - calendarUpdatedAtMs) < calendarTtlMs;

  bool isCollectionsFresh(int nowMs) =>
      collectionsUpdatedAtMs > 0 &&
      (nowMs - collectionsUpdatedAtMs) < collectionsTtlMs;
}

class BangumiDiscoveryService {
  BangumiDiscoveryService._();

  static final BangumiDiscoveryService instance = BangumiDiscoveryService._();
  static const Duration _timeout = Duration(seconds: 10);
  static const Duration _p1SearchTimeout = Duration(seconds: 7);
  static const Duration _officialFastTimeout = Duration(seconds: 8);
  static const String _officialApiOrigin = 'https://api.bgm.tv';
  static const String _officialP1Origin = 'https://next.bgm.tv';
  static const String _mirrorP1Origin = 'https://next.bgm.lat';
  static const int _searchCacheTtlMs = 10 * 60 * 1000;
  static const int _searchCacheMaxEntries = 60;
  final BangumiCredentialStore _creds = createPlatformCredentialStore();

  /// Persistent Keep-Alive client shared by non-cancellable API requests so
  /// sequential pages & metadata fetches reuse TLS connections instead of
  /// redoing DNS + TCP + TLS handshakes every call.
  late final HttpClient _sharedClient = HttpClient()
    ..connectionTimeout = _timeout
    ..idleTimeout = const Duration(seconds: 30)
    ..maxConnectionsPerHost = 6;

  String? _cachedUsername;
  String? _cachedUsernameToken;
  DateTime? _officialApiDegradedUntil;
  Future<void> _cacheWriteQueue = Future.value();

  bool get _isOfficialApiDegraded =>
      _officialApiDegradedUntil != null &&
      DateTime.now().isBefore(_officialApiDegradedUntil!);

  void _markOfficialApiDegraded() {
    _officialApiDegradedUntil = DateTime.now().add(const Duration(minutes: 5));
  }

  void _clearOfficialApiDegraded() {
    _officialApiDegradedUntil = null;
  }

  /// Notifies Home / Detail listeners when episode-table airing verification
  /// resolves a subject as finished (or updated).
  final ValueNotifier<int> airingStatusRevision = ValueNotifier<int>(0);
  final Map<int, double> _freshRatingCache = <int, double>{};

  double? peekFreshRating(int subjectId) => _freshRatingCache[subjectId];

  Future<void> syncCachedSubjectRating({
    required int subjectId,
    required double? rating,
    int? ratingTotal,
    bool persistDisk = true,
  }) async {
    if (subjectId <= 0 || rating == null || rating <= 0) return;
    if (_freshRatingCache[subjectId] == rating) return;
    _freshRatingCache[subjectId] = rating;
    airingStatusRevision.value++;
    if (!persistDisk) return;
    await _updateCache((root) {
      patchDiscoveryCacheMapRating(
        root,
        subjectId: subjectId,
        rating: rating,
        ratingTotal: ratingTotal,
      );
    });
  }
  final Map<int, ({String status, String? endDate, int checkedAtMs})>
  _verifiedAiringCache = {};
  final Set<int> _verifyingAiringIds = {};
  bool _verifiedAiringLoaded = false;

  ({String status, String? endDate})? peekVerifiedAiring(int subjectId) {
    final entry = _verifiedAiringCache[subjectId];
    if (entry == null) return null;
    final ageMs = DateTime.now().millisecondsSinceEpoch - entry.checkedAtMs;
    final ttlMs = entry.status == '已完结'
        ? const Duration(days: 7).inMilliseconds
        : const Duration(hours: 12).inMilliseconds;
    if (ageMs > ttlMs) return null;
    return (status: entry.status, endDate: entry.endDate);
  }

  Future<File> _airingVerifyCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'bangumi_airing_verify_v1.json'));
  }

  Future<void> loadVerifiedAiringCache() async {
    if (_verifiedAiringLoaded) return;
    try {
      final file = await _airingVerifyCacheFile();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final id = int.tryParse(entry.key.toString());
            final val = entry.value;
            if (id == null || val is! Map) continue;
            final status = (val['status']?.toString() ?? '').trim();
            final checkedAtMs = (val['checkedAtMs'] as num?)?.toInt() ?? 0;
            if (status.isEmpty || checkedAtMs <= 0) continue;
            _verifiedAiringCache[id] = (
              status: status,
              endDate: val['endDate']?.toString(),
              checkedAtMs: checkedAtMs,
            );
          }
        }
      }
    } catch (_) {}
    _verifiedAiringLoaded = true;
    if (_verifiedAiringCache.isNotEmpty) {
      airingStatusRevision.value++;
    }
  }

  Future<void> _saveVerifiedAiringCache() async {
    try {
      final file = await _airingVerifyCacheFile();
      final payload = {
        for (final e in _verifiedAiringCache.entries)
          '${e.key}': {
            'status': e.value.status,
            if (e.value.endDate != null) 'endDate': e.value.endDate,
            'checkedAtMs': e.value.checkedAtMs,
          },
      };
      await file.writeAsString(jsonEncode(payload));
    } catch (_) {}
  }

  Future<({String status, String? endDate})?> verifySubjectAiringStatus(
    int subjectId, {
    int expectedEps = 0,
    bool force = false,
  }) async {
    if (subjectId <= 0) return null;
    await loadVerifiedAiringCache();
    if (!force) {
      final cached = peekVerifiedAiring(subjectId);
      if (cached != null) return cached;
    }
    if (!_verifyingAiringIds.add(subjectId)) return null;
    try {
      final json = await _getJsonMap(
        '/v0/episodes?subject_id=$subjectId&type=0&limit=100',
      );
      final rawList = json['data'];
      if (rawList is! List) return null;
      final epsList = [
        for (final it in rawList)
          if (it is Map) Map<String, dynamic>.from(it),
      ];
      final res = analyzeEpisodesAiringStatus(
        episodes: epsList,
        expectedEps: expectedEps,
      );
      if (res == null) return null;
      _verifiedAiringCache[subjectId] = (
        status: res.status,
        endDate: res.endDate,
        checkedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      airingStatusRevision.value++;
      unawaited(_saveVerifiedAiringCache());
      return res;
    } catch (_) {
      return null;
    } finally {
      _verifyingAiringIds.remove(subjectId);
    }
  }

  Future<void> verifyOngoingBatch(
    List<DiscoveryAnimeItem> items, {
    int maxConcurrent = 3,
    int maxChecks = 24,
  }) async {
    await loadVerifiedAiringCache();
    final now = DateTime.now();
    final targets = <DiscoveryAnimeItem>[];
    for (final it in items) {
      if (it.id <= 0) continue;
      if (peekVerifiedAiring(it.id) != null) continue;
      if (_verifyingAiringIds.contains(it.id)) continue;
      if (it.estimateAiringStatus(now) == '连载中') {
        targets.add(it);
        if (targets.length >= maxChecks) break;
      }
    }
    if (targets.isEmpty) return;

    for (var i = 0; i < targets.length; i += maxConcurrent) {
      final batch = targets.skip(i).take(maxConcurrent).toList();
      await Future.wait(
        batch.map(
          (it) => verifySubjectAiringStatus(it.id, expectedEps: it.eps),
        ),
      );
    }
  }

  /// Reads whichever Bangumi token is currently active — supports both
  /// one-click OAuth login (`bangumi_token`) and Personal Access Token
  /// (`BangumiCredentialStore`).
  Future<String?> _readActiveAuthToken() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final authKind = BangumiAuthKind.fromPersisted(
        prefs.getString('bangumi_auth_kind'),
      );
      if (authKind == BangumiAuthKind.personalAccessToken) {
        final pat = (await _creds.readPersonalToken() ?? '').trim();
        if (pat.isNotEmpty) return pat;
      }
      final oauth = (prefs.getString('bangumi_token') ?? '').trim();
      if (oauth.isNotEmpty) return oauth;
    } catch (_) {}
    try {
      final pat = (await _creds.readPersonalToken() ?? '').trim();
      if (pat.isNotEmpty) return pat;
    } catch (_) {}
    return null;
  }

  /// Returns true when the user has logged into Bangumi via OAuth or a
  /// Personal Access Token.
  Future<bool> hasAuthToken() async => (await _readActiveAuthToken()) != null;

  final Map<
    String,
    ({
      int savedAtMs,
      List<DiscoveryAnimeItem> items,
      int total,
      int consumed,
      bool mergedMultiYear,
    })
  >
  _searchMemCache = {};

  // Memory + disk LRU cache for subject details, characters, and relations so
  // reopening a detail page or switching tabs never refetches unnecessarily.
  static const int _subjectCacheMaxEntries = 60;
  static const int _subjectCacheTtlMs = 7 * 24 * 60 * 60 * 1000;
  static const int _characterCacheMaxEntries = 120;
  static const int _personCacheMaxEntries = 60;
  final Map<int, Anime> _detailMemCache = {};
  final Map<int, List<BangumiCharacterItem>> _charactersMemCache = {};
  final Map<int, List<BangumiRelationItem>> _relationsMemCache = {};
  final Map<int, BangumiCharacterDetail> _characterDetailMemCache = {};
  final Map<int, List<BangumiCharacterSubjectItem>>
  _characterSubjectsMemCache = {};
  final Map<int, List<BangumiPersonCastItem>> _personCastMemCache = {};
  final Map<int, Future<List<BangumiCharacterItem>>> _inFlightCharacters = {};
  final Map<int, Future<List<BangumiRelationItem>>> _inFlightRelations = {};
  Map<String, dynamic>? _subjectDiskCache;
  Future<void> _subjectCacheWriteQueue = Future.value();
  Map<String, dynamic>? _characterDiskCache;
  Future<void> _characterCacheWriteQueue = Future.value();
  Map<String, dynamic>? _personDiskCache;
  Future<void> _personCacheWriteQueue = Future.value();

  Future<File> _cacheFile() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'bangumi_discovery_cache_v1.json'));
  }

  Future<File> _subjectCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'bangumi_subject_cache_v1.json'));
  }

  Future<Map<String, dynamic>> _ensureSubjectDiskCache() async {
    if (_subjectDiskCache != null) return _subjectDiskCache!;
    try {
      final file = await _subjectCacheFile();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          _subjectDiskCache = decoded;
          return decoded;
        }
      }
    } catch (_) {}
    _subjectDiskCache = <String, dynamic>{};
    return _subjectDiskCache!;
  }

  void _persistSubjectEntry(
    int subjectId,
    void Function(Map<String, dynamic> entry) mutate,
  ) {
    _subjectCacheWriteQueue = _subjectCacheWriteQueue.then((_) async {
      try {
        final root = await _ensureSubjectDiskCache();
        final key = '$subjectId';
        final existing = root[key];
        final entry = existing is Map<String, dynamic>
            ? Map<String, dynamic>.from(existing)
            : <String, dynamic>{};
        mutate(entry);
        entry['touched_at_ms'] = DateTime.now().millisecondsSinceEpoch;
        root[key] = entry;
        if (root.length > _subjectCacheMaxEntries) {
          final keys = root.keys.toList()
            ..sort((a, b) {
              final at =
                  ((root[a] as Map?)?['touched_at_ms'] as num?)?.toInt() ?? 0;
              final bt =
                  ((root[b] as Map?)?['touched_at_ms'] as num?)?.toInt() ?? 0;
              return at.compareTo(bt);
            });
          final removeCount = root.length - _subjectCacheMaxEntries;
          for (var i = 0; i < removeCount; i++) {
            root.remove(keys[i]);
          }
        }
        final file = await _subjectCacheFile();
        await file.writeAsString(jsonEncode(root));
      } catch (_) {}
    });
  }

  Anime? peekSubjectDetail(int subjectId, {int collection = 0}) {
    final cached = _detailMemCache[subjectId];
    if (cached == null) return null;
    if (cached.collection == collection) return cached;
    return _copyAnimeCollection(cached, collection);
  }

  List<BangumiCharacterItem>? peekSubjectCharacters(int subjectId) =>
      _charactersMemCache[subjectId];

  List<BangumiRelationItem>? peekSubjectRelations(int subjectId) =>
      _relationsMemCache[subjectId];

  BangumiCharacterDetail? peekCharacterDetail(int characterId) =>
      _characterDetailMemCache[characterId];

  List<BangumiCharacterSubjectItem>? peekCharacterSubjects(int characterId) =>
      _characterSubjectsMemCache[characterId];

  List<BangumiPersonCastItem>? peekPersonCastAnime(int personId) =>
      _personCastMemCache[personId];

  Future<File> _personCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'bangumi_person_cache_v1.json'));
  }

  Future<Map<String, dynamic>> _ensurePersonDiskCache() async {
    if (_personDiskCache != null) return _personDiskCache!;
    try {
      final file = await _personCacheFile();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          _personDiskCache = decoded;
          return decoded;
        }
      }
    } catch (_) {}
    _personDiskCache = <String, dynamic>{};
    return _personDiskCache!;
  }

  void _persistPersonEntry(
    int personId,
    void Function(Map<String, dynamic> entry) mutate,
  ) {
    _personCacheWriteQueue = _personCacheWriteQueue.then((_) async {
      try {
        final root = await _ensurePersonDiskCache();
        final key = '$personId';
        final existing = root[key];
        final entry = existing is Map<String, dynamic>
            ? Map<String, dynamic>.from(existing)
            : <String, dynamic>{};
        mutate(entry);
        entry['touched_at_ms'] = DateTime.now().millisecondsSinceEpoch;
        root[key] = entry;
        if (root.length > _personCacheMaxEntries) {
          final keys = root.keys.toList()
            ..sort((a, b) {
              final at =
                  ((root[a] as Map?)?['touched_at_ms'] as num?)?.toInt() ?? 0;
              final bt =
                  ((root[b] as Map?)?['touched_at_ms'] as num?)?.toInt() ?? 0;
              return at.compareTo(bt);
            });
          final removeCount = root.length - _personCacheMaxEntries;
          for (var i = 0; i < removeCount; i++) {
            root.remove(keys[i]);
          }
        }
        final file = await _personCacheFile();
        await file.writeAsString(jsonEncode(root));
      } catch (_) {}
    });
  }

  Future<File> _characterCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'bangumi_character_cache_v1.json'));
  }

  Future<Map<String, dynamic>> _ensureCharacterDiskCache() async {
    if (_characterDiskCache != null) return _characterDiskCache!;
    try {
      final file = await _characterCacheFile();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          _characterDiskCache = decoded;
          return decoded;
        }
      }
    } catch (_) {}
    _characterDiskCache = <String, dynamic>{};
    return _characterDiskCache!;
  }

  void _persistCharacterEntry(
    int characterId,
    void Function(Map<String, dynamic> entry) mutate,
  ) {
    _characterCacheWriteQueue = _characterCacheWriteQueue.then((_) async {
      try {
        final root = await _ensureCharacterDiskCache();
        final key = '$characterId';
        final existing = root[key];
        final entry = existing is Map<String, dynamic>
            ? Map<String, dynamic>.from(existing)
            : <String, dynamic>{};
        mutate(entry);
        entry['touched_at_ms'] = DateTime.now().millisecondsSinceEpoch;
        root[key] = entry;
        if (root.length > _characterCacheMaxEntries) {
          final keys = root.keys.toList()
            ..sort((a, b) {
              final at =
                  ((root[a] as Map?)?['touched_at_ms'] as num?)?.toInt() ?? 0;
              final bt =
                  ((root[b] as Map?)?['touched_at_ms'] as num?)?.toInt() ?? 0;
              return at.compareTo(bt);
            });
          final removeCount = root.length - _characterCacheMaxEntries;
          for (var i = 0; i < removeCount; i++) {
            root.remove(keys[i]);
          }
        }
        final file = await _characterCacheFile();
        await file.writeAsString(jsonEncode(root));
      } catch (_) {}
    });
  }

  static Anime _copyAnimeCollection(Anime a, int collection) => Anime(
    id: a.id,
    titleRaw: a.titleRaw,
    bangumiId: a.bangumiId,
    name: a.name,
    nameCn: a.nameCn,
    summary: a.summary,
    coverUrl: a.coverUrl,
    airDate: a.airDate,
    totalEps: a.totalEps,
    rating: a.rating,
    ratingTotal: a.ratingTotal,
    ratingRank: a.ratingRank,
    ratingCounts: a.ratingCounts,
    airWeekday: a.airWeekday,
    tags: a.tags,
    tagCounts: a.tagCounts,
    hasNewFiles: a.hasNewFiles,
    collection: collection,
    matchConfidence: a.matchConfidence,
    corrected: a.corrected,
    episodeCount: a.episodeCount,
    watchedCount: a.watchedCount,
    specialCount: a.specialCount,
  );

  static Map<String, dynamic> _animeToCacheMap(Anime a) => {
    'id': a.id,
    'title_raw': a.titleRaw,
    'bangumi_id': a.bangumiId,
    'name': a.name,
    'name_cn': a.nameCn,
    'summary': a.summary,
    'cover_url': a.coverUrl,
    'air_date': a.airDate,
    'total_eps': a.totalEps,
    'rating': a.rating,
    'rating_total': a.ratingTotal,
    'rating_rank': a.ratingRank,
    'rating_counts': a.ratingCounts,
    'air_weekday': a.airWeekday,
    'tags': a.tags,
    'tag_counts': a.tagCounts,
  };

  static Anime _animeFromCacheMap(
    Map<String, dynamic> m, {
    required int collection,
  }) => Anime(
    id: (m['id'] as num?)?.toInt() ?? 0,
    titleRaw: (m['title_raw'] as String? ?? '').trim(),
    bangumiId: (m['bangumi_id'] as num?)?.toInt(),
    name: m['name'] as String?,
    nameCn: m['name_cn'] as String?,
    summary: m['summary'] as String?,
    coverUrl: m['cover_url'] is String
        ? DiscoveryAnimeItem._normalizeTo800Cover(m['cover_url'] as String)
        : null,
    airDate: m['air_date'] as String?,
    totalEps: (m['total_eps'] as num?)?.toInt(),
    rating: (m['rating'] as num?)?.toDouble(),
    ratingTotal: (m['rating_total'] as num?)?.toInt(),
    ratingRank: (m['rating_rank'] as num?)?.toInt(),
    ratingCounts: m['rating_counts'] as String?,
    airWeekday: (m['air_weekday'] as num?)?.toInt(),
    tags: m['tags'] as String?,
    tagCounts: m['tag_counts'] as String?,
    hasNewFiles: false,
    collection: collection,
    matchConfidence: 'high',
    corrected: false,
    episodeCount: 0,
    watchedCount: 0,
    specialCount: 0,
  );

  Future<DiscoveryCacheSnapshot> loadCache() async {
    try {
      final file = await _cacheFile();
      if (!await file.exists()) return const DiscoveryCacheSnapshot();
      final text = await file.readAsString();
      final root = jsonDecode(text);
      if (root is! Map<String, dynamic>) return const DiscoveryCacheSnapshot();

      final hotMap = root['hot'] as Map<String, dynamic>?;
      final hotRaw = hotMap?['items'] as List? ?? const [];
      final hotItems = <DiscoveryAnimeItem>[
        for (final item in hotRaw)
          if (item is Map)
            DiscoveryAnimeItem.fromCacheJson(Map<String, dynamic>.from(item)),
      ];

      Map<int, List<DiscoveryAnimeItem>>? calendar;
      final calMap = root['calendar'] as Map<String, dynamic>?;
      final daysMap = calMap?['days'] as Map<String, dynamic>?;
      if (daysMap != null) {
        calendar = {
          for (var d = 1; d <= 7; d++) d: <DiscoveryAnimeItem>[],
        };
        for (var d = 1; d <= 7; d++) {
          final listRaw = daysMap['$d'] as List? ?? const [];
          calendar[d] = [
            for (final item in listRaw)
              if (item is Map)
                DiscoveryAnimeItem.fromCacheJson(
                  Map<String, dynamic>.from(item),
                ),
          ];
        }
      }

      final colMap = root['collections'] as Map<String, dynamic>?;
      final colEntries = colMap?['map'] as Map<String, dynamic>? ?? const {};
      final collections = <int, int>{};
      colEntries.forEach((k, v) {
        final id = int.tryParse(k);
        final type = (v as num?)?.toInt();
        if (id != null && type != null) {
          collections[id] = type;
        }
      });
      final username = colMap?['username'] as String?;
      if (username != null && username.isNotEmpty) {
        _cachedUsername = username;
      }

      return DiscoveryCacheSnapshot(
        hotItems: hotItems,
        hotTotal: (hotMap?['total'] as num?)?.toInt() ?? hotItems.length,
        hotUpdatedAtMs: (hotMap?['updated_at_ms'] as num?)?.toInt() ?? 0,
        hotSort: (hotMap?['sort'] as String?) ?? 'heat',
        hotWindowDays: (hotMap?['window_days'] as num?)?.toInt() ?? 180,
        calendarByWeekday: calendar,
        calendarUpdatedAtMs: (calMap?['updated_at_ms'] as num?)?.toInt() ?? 0,
        collections: collections,
        collectionsUpdatedAtMs: (colMap?['updated_at_ms'] as num?)?.toInt() ?? 0,
        cachedUsername: username,
      );
    } catch (_) {
      return const DiscoveryCacheSnapshot();
    }
  }

  Future<void> _updateCache(void Function(Map<String, dynamic> root) mutate) {
    _cacheWriteQueue = _cacheWriteQueue.then((_) async {
      try {
        final file = await _cacheFile();
        Map<String, dynamic> root = {};
        if (await file.exists()) {
          final parsed = jsonDecode(await file.readAsString());
          if (parsed is Map<String, dynamic>) {
            root = parsed;
          }
        }
        mutate(root);
        await file.writeAsString(jsonEncode(root));
      } catch (_) {}
    });
    return _cacheWriteQueue;
  }

  /// Returns true when the app can query Bangumi NSFW (里) entries:
  /// requires a Bangumi login (OAuth or personal Access Token) and official API
  /// (mirror disabled).
  Future<bool> hasNsfwAuthAvailable() async {
    if (BangumiMirrorService.instance.enabled) return false;
    return hasAuthToken();
  }

  Future<({List<DiscoveryAnimeItem> items, int total, int consumed})>
  fetchRecentHot({
    int limit = 20,
    int offset = 0,
    String keyword = '',
    String sort = 'heat',
    int windowDays = 180,
    bool nsfw = false,
    bool persistCache = true,
  }) async {
    final cleanKw = keyword.trim();
    final cappedLimit = limit.clamp(1, 20);

    // Community reverse proxy (`api.bgm.lat`) does not expose POST
    // `/v0/search/subjects` (404), and domestic networks can stall on
    // `api.bgm.tv`. For public SFW browse without keyword, route via fast
    // `p1` endpoints when mirror is active or official API is degraded.
    if (!nsfw &&
        cleanKw.isEmpty &&
        (BangumiMirrorService.instance.enabled || _isOfficialApiDegraded)) {
      final p1Res = await _fetchRecentHotViaP1(
        sort: sort,
        windowDays: windowDays,
        limit: cappedLimit,
        offset: offset,
      );
      if (persistCache && offset == 0) {
        await saveHotCache(
          items: p1Res.items,
          total: p1Res.total,
          sort: sort,
          windowDays: windowDays,
        );
      }
      return p1Res;
    }

    final filter = <String, dynamic>{
      'type': const [2],
      'nsfw': nsfw,
      if (nsfw) 'tag': const ['里番'],
    };
    if (cleanKw.isEmpty && windowDays > 0) {
      final cutoff = DateTime.now().subtract(Duration(days: windowDays));
      final cutoffStr =
          '${cutoff.year.toString().padLeft(4, '0')}-${cutoff.month.toString().padLeft(2, '0')}-${cutoff.day.toString().padLeft(2, '0')}';
      filter['air_date'] = ['>=$cutoffStr'];
    }
    // Bangumi stores unranked entries as rank=0, which otherwise sort BEFORE rank #1.
    if (cleanKw.isEmpty && (sort == 'rank' || sort == 'score')) {
      filter['rank'] = const ['>0'];
    }

    final body = <String, dynamic>{
      if (cleanKw.isNotEmpty) 'keyword': cleanKw,
      'sort': sort,
      'filter': filter,
    };

    // Bangumi treats `filter.nsfw: true` as "include NSFW", not "NSFW only",
    // so in 里 mode we strictly filter `item.nsfw == true` and read up to 4
    // raw server pages until we collect enough real R18 entries.
    final maxRawPages = nsfw ? 4 : 1;
    var rawOffset = offset;
    var consumed = 0;
    var total = 0;
    final items = <DiscoveryAnimeItem>[];
    final seen = <int>{};

    try {
      for (var page = 0; page < maxRawPages; page++) {
        final json = await _postJson(
          '/v0/search/subjects?limit=$cappedLimit&offset=$rawOffset',
          body,
          timeout: !nsfw ? _officialFastTimeout : _timeout,
          maxAttempts: !nsfw && cleanKw.isEmpty ? 1 : 2,
          forceOfficial: nsfw,
        );
        if (!nsfw && !BangumiMirrorService.instance.enabled) {
          _clearOfficialApiDegraded();
        }
        final rawList = json['data'] as List? ?? const [];
        total = (json['total'] as num?)?.toInt() ?? rawList.length;
        consumed += rawList.length;
        rawOffset += rawList.length;

        for (final raw in rawList) {
          if (raw is! Map) continue;
          final item = DiscoveryAnimeItem.fromSearchJson(
            Map<String, dynamic>.from(raw),
          );
          if (nsfw ? !item.nsfw : item.nsfw) continue;
          if (seen.add(item.id)) items.add(item);
        }

        if (rawList.length < cappedLimit || (total > 0 && rawOffset >= total)) {
          break;
        }
        if (items.length >= cappedLimit) break;
      }
    } catch (e) {
      if (!nsfw && cleanKw.isEmpty) {
        if (e is TimeoutException ||
            e is SocketException ||
            e is HandshakeException) {
          _markOfficialApiDegraded();
        }
        final p1Res = await _fetchRecentHotViaP1(
          sort: sort,
          windowDays: windowDays,
          limit: cappedLimit,
          offset: offset,
        );
        if (persistCache && offset == 0) {
          await saveHotCache(
            items: p1Res.items,
            total: p1Res.total,
            sort: sort,
            windowDays: windowDays,
          );
        }
        return p1Res;
      }
      rethrow;
    }

    // Bangumi v0 search often returns empty or misses newly aired / CJK titles;
    // merge results from the legacy search endpoint on the first page (SFW only
    // so non-NSFW titles never leak into 里 mode).
    if (!nsfw && cleanKw.isNotEmpty && offset == 0 && items.length < 10) {
      try {
        final legacyItems = await _searchLegacy(cleanKw, maxResults: 25);
        for (final it in legacyItems) {
          if (!it.nsfw && seen.add(it.id)) {
            items.add(it);
          }
        }
        if (items.length > total) {
          total = items.length;
        }
      } catch (_) {
        // Keep v0 results if legacy endpoint fails.
      }
    }

    if (persistCache && !nsfw && offset == 0 && cleanKw.isEmpty) {
      await saveHotCache(
        items: items,
        total: total,
        sort: sort,
        windowDays: windowDays,
      );
    }

    return (items: items, total: total, consumed: consumed);
  }

  /// Persists up to 80 recent-hot items so reopening the home page shows a
  /// full buffer immediately for 全部 / 连载中 / 已完结 without extra fetches.
  Future<void> saveHotCache({
    required List<DiscoveryAnimeItem> items,
    required int total,
    required String sort,
    required int windowDays,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final capped = items.length > 80 ? items.sublist(0, 80) : items;
    unawaited(
      _updateCache((root) {
        root['hot'] = {
          'updated_at_ms': nowMs,
          'sort': sort,
          'window_days': windowDays,
          'total': total,
          'items': [for (final it in capped) it.toCacheJson()],
        };
      }),
    );
  }

  /// Persists NSFW (里) mode items under a separate key so switching into 里
  /// mode renders cached covers instantly without ever leaking into SFW boot.
  Future<void> saveNsfwHotCache({
    required List<DiscoveryAnimeItem> items,
    required int total,
    required int serverOffset,
    required String sort,
    required int windowDays,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final capped = items.length > 80 ? items.sublist(0, 80) : items;
    unawaited(
      _updateCache((root) {
        root['hot_nsfw'] = {
          'updated_at_ms': nowMs,
          'sort': sort,
          'window_days': windowDays,
          'total': total,
          'server_offset': serverOffset,
          'items': [for (final it in capped) it.toCacheJson()],
        };
      }),
    );
  }

  Future<
    ({
      List<DiscoveryAnimeItem> items,
      int total,
      int serverOffset,
      String sort,
      int windowDays,
      int updatedAtMs,
    })?
  >
  loadNsfwHotCache() async {
    try {
      final file = await _cacheFile();
      if (!await file.exists()) return null;
      final parsed = jsonDecode(await file.readAsString());
      if (parsed is! Map<String, dynamic>) return null;
      final nsfwMap = parsed['hot_nsfw'] as Map<String, dynamic>?;
      if (nsfwMap == null) return null;
      final rawItems = nsfwMap['items'] as List? ?? const [];
      final items = [
        for (final item in rawItems)
          if (item is Map)
            DiscoveryAnimeItem.fromCacheJson(
              Map<String, dynamic>.from(item),
            ),
      ].where((it) => it.nsfw).toList();
      if (items.isEmpty) return null;
      return (
        items: items,
        total: (nsfwMap['total'] as num?)?.toInt() ?? items.length,
        serverOffset: (nsfwMap['server_offset'] as num?)?.toInt() ?? items.length,
        sort: (nsfwMap['sort'] as String?) ?? 'heat',
        windowDays: (nsfwMap['window_days'] as num?)?.toInt() ?? 180,
        updatedAtMs: (nsfwMap['updated_at_ms'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  /// Dedicated search endpoint for the secondary search page.
  /// Supports user `tag` multi-select (AND), contiguous `dateStart`/`dateEnd`
  /// range (for presets like 今年 / 近3年 / 近20年 / 季度快捷选), sort,
  /// `minRating`, and `rankedOnly`.
  Future<
    ({
      List<DiscoveryAnimeItem> items,
      int total,
      int consumed,
      bool mergedMultiYear,
    })
  >
  searchSubjects({
    String keyword = '',
    List<String> tags = const [],
    List<int> years = const [],
    String? dateStart,
    String? dateEnd,
    String? sort,
    double? minRating,
    bool rankedOnly = false,
    bool nsfw = false,
    int limit = 20,
    int offset = 0,
  }) async {
    final cleanKw = keyword.trim();
    final cleanTags = [
      for (final t in tags)
        if (t.trim().isNotEmpty) t.trim(),
    ];
    final effectiveTags = (nsfw && cleanKw.isEmpty && cleanTags.isEmpty)
        ? const ['里番']
        : cleanTags;
    final cleanYears = years.toSet().toList()..sort((a, b) => b.compareTo(a));
    if (cleanYears.length > 5) {
      cleanYears.removeRange(5, cleanYears.length);
    }

    final effectiveSort = (sort != null && sort.isNotEmpty)
        ? sort
        : (cleanKw.isNotEmpty ? 'match' : 'heat');
    final useRankFilter =
        rankedOnly || effectiveSort == 'rank' || effectiveSort == 'score';
    final cappedLimit = limit.clamp(1, 20);

    final hasExplicitRange =
        (dateStart != null && dateStart.isNotEmpty) ||
        (dateEnd != null && dateEnd.isNotEmpty);

    Map<String, dynamic> buildFilter({int? year}) {
      final airDate = <String>[];
      if (year != null) {
        airDate.add('>=$year-01-01');
        airDate.add('<=$year-12-31');
      } else if (hasExplicitRange) {
        if (dateStart != null && dateStart.isNotEmpty) {
          airDate.add('>=$dateStart');
        }
        if (dateEnd != null && dateEnd.isNotEmpty) {
          airDate.add('<=$dateEnd');
        }
      }
      return <String, dynamic>{
        'type': const [2],
        'nsfw': nsfw,
        if (effectiveTags.isNotEmpty) 'tag': effectiveTags,
        if (airDate.isNotEmpty) 'air_date': airDate,
        if (minRating != null && minRating > 0) 'rating': ['>=$minRating'],
        if (useRankFilter) 'rank': const ['>0'],
      };
    }

    if (hasExplicitRange || cleanYears.length <= 1) {
      final cacheKey = jsonEncode({
        'kw': cleanKw,
        'tags': effectiveTags,
        'years': cleanYears,
        'ds': dateStart ?? '',
        'de': dateEnd ?? '',
        'sort': effectiveSort,
        'mr': minRating,
        'rk': rankedOnly,
        'nsfw': nsfw,
        'l': cappedLimit,
        'o': offset,
      });
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final cached = _searchMemCache[cacheKey];
      if (cached != null && (nowMs - cached.savedAtMs) < _searchCacheTtlMs) {
        return (
          items: cached.items,
          total: cached.total,
          consumed: cached.consumed,
          mergedMultiYear: cached.mergedMultiYear,
        );
      }

      // In mirror mode (where `api.bgm.lat` does not expose POST
      // `/v0/search/subjects`), go straight to mirror-compatible endpoints.
      if (!nsfw && BangumiMirrorService.instance.enabled) {
        final fallback = await _searchFallbackViaMirrorOrP1(
          keyword: cleanKw,
          tags: effectiveTags,
          years: cleanYears,
          dateStart: dateStart,
          dateEnd: dateEnd,
          sort: effectiveSort,
          minRating: minRating,
          rankedOnly: rankedOnly,
          limit: cappedLimit,
          offset: offset,
        );
        _putSearchCache(
          cacheKey,
          items: fallback.items,
          total: fallback.total,
          consumed: fallback.consumed,
          mergedMultiYear: false,
        );
        return (
          items: fallback.items,
          total: fallback.total,
          consumed: fallback.consumed,
          mergedMultiYear: false,
        );
      }

      // Fast primary path: Bangumi `next.bgm.tv/p1/search/subjects` (~0.4s)
      // for SFW direct queries using fields cleanly supported by p1;
      // automatically falls back to `api.bgm.tv/v0/search/subjects` on any
      // error, mirror mode, NSFW mode, date filters, or decimal ratings.
      final hasAnyDate = hasExplicitRange || cleanYears.isNotEmpty;
      final ratingIsWhole =
          minRating == null ||
          minRating <= 0 ||
          minRating == minRating.truncateToDouble();
      final canUseP1 =
          !nsfw &&
          !BangumiMirrorService.instance.enabled &&
          !_isOfficialApiDegraded &&
          !hasAnyDate &&
          ratingIsWhole;

      if (canUseP1) {
        try {
          final p1Res = await _searchP1Subjects(
            keyword: cleanKw,
            tags: effectiveTags,
            sort: effectiveSort,
            minRating: (minRating != null && minRating > 0)
                ? minRating.toInt()
                : null,
            useRankFilter: useRankFilter,
            limit: cappedLimit,
            offset: offset,
          );
          final resultItems = List<DiscoveryAnimeItem>.of(p1Res.items);
          var resultTotal = p1Res.total;
          if (cleanKw.isNotEmpty &&
              cleanTags.isEmpty &&
              minRating == null &&
              !rankedOnly &&
              offset == 0 &&
              resultItems.length < 10) {
            try {
              final seen = resultItems.map((e) => e.id).toSet();
              final legacyItems = await _searchLegacy(cleanKw, maxResults: 25);
              for (final it in legacyItems) {
                if (!it.nsfw && seen.add(it.id)) resultItems.add(it);
              }
              if (resultItems.length > resultTotal) {
                resultTotal = resultItems.length;
              }
            } catch (_) {}
          }
          _putSearchCache(
            cacheKey,
            items: resultItems,
            total: resultTotal,
            consumed: p1Res.consumed,
            mergedMultiYear: false,
          );
          return (
            items: resultItems,
            total: resultTotal,
            consumed: p1Res.consumed,
            mergedMultiYear: false,
          );
        } catch (_) {
          // Silently fall back to official v0 search endpoint below.
        }
      }

      final body = <String, dynamic>{
        if (cleanKw.isNotEmpty) 'keyword': cleanKw,
        'sort': effectiveSort,
        'filter': buildFilter(
          year: (!hasExplicitRange && cleanYears.length == 1)
              ? cleanYears.first
              : null,
        ),
      };
      final maxRawPages = nsfw ? 4 : 1;
      var rawOffset = offset;
      var consumed = 0;
      var total = 0;
      final items = <DiscoveryAnimeItem>[];
      final seen = <int>{};

      try {
        for (var page = 0; page < maxRawPages; page++) {
          final json = await _postJson(
            '/v0/search/subjects?limit=$cappedLimit&offset=$rawOffset',
            body,
            timeout: !nsfw ? _officialFastTimeout : _timeout,
            maxAttempts: !nsfw ? 1 : 2,
            forceOfficial: nsfw,
          );
          final rawList = json['data'] as List? ?? const [];
          total = (json['total'] as num?)?.toInt() ?? rawList.length;
          consumed += rawList.length;
          rawOffset += rawList.length;

          for (final raw in rawList) {
            if (raw is! Map) continue;
            final item = DiscoveryAnimeItem.fromSearchJson(
              Map<String, dynamic>.from(raw),
            );
            if (nsfw ? !item.nsfw : item.nsfw) continue;
            if (seen.add(item.id)) items.add(item);
          }

          if (rawList.length < cappedLimit ||
              (total > 0 && rawOffset >= total)) {
            break;
          }
          if (items.length >= cappedLimit) break;
        }
      } catch (e) {
        if (!nsfw) {
          if (e is TimeoutException ||
              e is SocketException ||
              e is HandshakeException) {
            _markOfficialApiDegraded();
          }
          final fallback = await _searchFallbackViaMirrorOrP1(
            keyword: cleanKw,
            tags: effectiveTags,
            years: cleanYears,
            dateStart: dateStart,
            dateEnd: dateEnd,
            sort: effectiveSort,
            minRating: minRating,
            rankedOnly: rankedOnly,
            limit: cappedLimit,
            offset: offset,
          );
          _putSearchCache(
            cacheKey,
            items: fallback.items,
            total: fallback.total,
            consumed: fallback.consumed,
            mergedMultiYear: false,
          );
          return (
            items: fallback.items,
            total: fallback.total,
            consumed: fallback.consumed,
            mergedMultiYear: false,
          );
        }
        rethrow;
      }

      if (!nsfw &&
          cleanKw.isNotEmpty &&
          cleanTags.isEmpty &&
          cleanYears.isEmpty &&
          !hasExplicitRange &&
          minRating == null &&
          !rankedOnly &&
          offset == 0 &&
          items.length < 10) {
        try {
          final legacyItems = await _searchLegacy(cleanKw, maxResults: 25);
          for (final it in legacyItems) {
            if (!it.nsfw && seen.add(it.id)) items.add(it);
          }
          if (items.length > total) total = items.length;
        } catch (_) {}
      }

      _putSearchCache(
        cacheKey,
        items: items,
        total: total,
        consumed: consumed,
        mergedMultiYear: false,
      );
      return (
        items: items,
        total: total,
        consumed: consumed,
        mergedMultiYear: false,
      );
    }

    // Multi-year (2..5 years): query each year concurrently and merge.
    final results = await Future.wait([
      for (final y in cleanYears)
        () async {
          final body = <String, dynamic>{
            if (cleanKw.isNotEmpty) 'keyword': cleanKw,
            'sort': effectiveSort,
            'filter': buildFilter(year: y),
          };
          final json = await _postJson(
            '/v0/search/subjects?limit=$cappedLimit&offset=$offset',
            body,
          );
          final rawList = json['data'] as List? ?? const [];
          final yearTotal = (json['total'] as num?)?.toInt() ?? rawList.length;
          final yearItems = <DiscoveryAnimeItem>[
            for (final raw in rawList)
              if (raw is Map)
                DiscoveryAnimeItem.fromSearchJson(
                  Map<String, dynamic>.from(raw),
                ),
          ].where((it) => nsfw ? it.nsfw : !it.nsfw).toList();
          return (
            items: yearItems,
            total: yearTotal,
            consumed: rawList.length,
          );
        }(),
    ]);

    final seen = <int>{};
    final merged = <DiscoveryAnimeItem>[];
    var totalSum = 0;
    var maxConsumed = 0;
    for (final r in results) {
      totalSum += r.total;
      if (r.consumed > maxConsumed) maxConsumed = r.consumed;
      for (final it in r.items) {
        if (seen.add(it.id)) merged.add(it);
      }
    }

    merged.sort((a, b) {
      if (effectiveSort == 'score' || effectiveSort == 'rank') {
        final scoreCmp = (b.rating ?? 0).compareTo(a.rating ?? 0);
        if (scoreCmp != 0) return scoreCmp;
      }
      final doingCmp = b.doingCount.compareTo(a.doingCount);
      if (doingCmp != 0) return doingCmp;
      return b.ratingTotal.compareTo(a.ratingTotal);
    });

    return (
      items: merged,
      total: totalSum,
      consumed: maxConsumed,
      mergedMultiYear: true,
    );
  }

  Future<Map<int, List<DiscoveryAnimeItem>>> fetchCalendar({
    bool persistCache = true,
  }) async {
    final map = <int, List<DiscoveryAnimeItem>>{
      for (var d = 1; d <= 7; d++) d: <DiscoveryAnimeItem>[],
    };

    var loadedFromP1 = false;
    try {
      final p1 = await _getP1JsonMap('/p1/calendar', timeout: _p1SearchTimeout);
      var parsedCount = 0;
      for (var d = 1; d <= 7; d++) {
        final rows = p1['$d'] as List? ?? const [];
        final list = <DiscoveryAnimeItem>[];
        for (final row in rows) {
          if (row is! Map) continue;
          final rawSubject = row['subject'];
          if (rawSubject is! Map) continue;
          final base = BangumiPersonCastItem.fromP1Subject(
            Map<String, dynamic>.from(rawSubject),
          ).item;
          if (base.id <= 0 || base.nsfw) continue;
          list.add(
            DiscoveryAnimeItem(
              id: base.id,
              name: base.name,
              nameCn: base.nameCn,
              airDate: base.airDate,
              airWeekday: d,
              eps: base.eps,
              rating: base.rating,
              ratingTotal: base.ratingTotal,
              doingCount: base.doingCount,
              coverUrl: base.coverUrl,
              nsfw: base.nsfw,
            ),
          );
          parsedCount++;
        }
        list.sort(DiscoveryAnimeItem.compareSeasonal);
        map[d] = list;
      }
      loadedFromP1 = parsedCount > 0;
    } catch (_) {
      loadedFromP1 = false;
    }

    if (!loadedFromP1) {
      final raw = await _getJsonList('/calendar');
      for (final bucket in raw) {
        if (bucket is! Map) continue;
        final weekdayMap = bucket['weekday'] as Map?;
        final weekdayId = (weekdayMap?['id'] as num?)?.toInt() ?? 0;
        if (weekdayId < 1 || weekdayId > 7) continue;
        final itemsRaw = bucket['items'] as List? ?? const [];
        final list = <DiscoveryAnimeItem>[
          for (final item in itemsRaw)
            if (item is Map)
              DiscoveryAnimeItem.fromCalendarJson(
                Map<String, dynamic>.from(item),
                weekdayFallback: weekdayId,
              ),
        ];
        list.sort(DiscoveryAnimeItem.compareSeasonal);
        map[weekdayId] = list;
      }
    }

    if (persistCache) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      unawaited(
        _updateCache((root) {
          root['calendar'] = {
            'updated_at_ms': nowMs,
            'days': {
              for (var d = 1; d <= 7; d++)
                '$d': [for (final it in map[d]!) it.toCacheJson()],
            },
          };
        }),
      );
    }

    return map;
  }

  /// Browse hot / ranked anime via Bangumi `p1` GET endpoints, which work
  /// cleanly across both official `next.bgm.tv` (~0.45s) and community reverse
  /// proxy `next.bgm.lat` (~1.4s) without needing POST `/v0/search/subjects`.
  Future<({List<DiscoveryAnimeItem> items, int total, int consumed})>
  _fetchRecentHotViaP1({
    required String sort,
    required int windowDays,
    required int limit,
    required int offset,
  }) async {
    final items = <DiscoveryAnimeItem>[];
    final seen = <int>{};
    if (sort == 'heat') {
      final json = await _getP1JsonMap(
        '/p1/trending/subjects?type=2&limit=$limit&offset=$offset',
        timeout: _p1SearchTimeout,
      );
      final rawList = json['data'] as List? ?? const [];
      final total = (json['total'] as num?)?.toInt() ?? rawList.length;
      for (final row in rawList) {
        if (row is! Map) continue;
        final rawSub = row['subject'] is Map ? row['subject'] as Map : row;
        final item = BangumiPersonCastItem.fromP1Subject(
          Map<String, dynamic>.from(rawSub),
        ).item;
        if (item.id <= 0 || item.nsfw) continue;
        if (seen.add(item.id)) items.add(item);
      }
      return (items: items, total: total, consumed: rawList.length);
    }

    const p1PageSize = 24;
    final page = (offset ~/ p1PageSize) + 1;
    final now = DateTime.now();
    final yearParam = (windowDays > 0 && windowDays <= 365)
        ? '&year=${now.year}'
        : '';
    final json = await _getP1JsonMap(
      '/p1/subjects?type=2&sort=rank$yearParam&page=$page',
      timeout: _p1SearchTimeout,
    );
    final rawList = json['data'] as List? ?? const [];
    final totalPages = (json['total'] as num?)?.toInt() ?? 1;
    final total = totalPages > 0 ? totalPages * p1PageSize : rawList.length;
    for (final raw in rawList) {
      if (raw is! Map) continue;
      final item = BangumiPersonCastItem.fromP1Subject(
        Map<String, dynamic>.from(raw),
      ).item;
      if (item.id <= 0 || item.nsfw) continue;
      if (seen.add(item.id)) items.add(item);
    }
    if (sort == 'score') {
      items.sort((a, b) => (b.rating ?? 0).compareTo(a.rating ?? 0));
    }
    return (items: items, total: total, consumed: rawList.length);
  }

  /// Mirror- & domestic-resilient fallback for `searchSubjects` when POST
  /// `/v0/search/subjects` is unavailable (e.g. `api.bgm.lat` returns 404 or
  /// official `api.bgm.tv` times out).
  Future<({List<DiscoveryAnimeItem> items, int total, int consumed})>
  _searchFallbackViaMirrorOrP1({
    required String keyword,
    required List<String> tags,
    required List<int> years,
    String? dateStart,
    String? dateEnd,
    required String sort,
    double? minRating,
    required bool rankedOnly,
    required int limit,
    required int offset,
  }) async {
    if (keyword.isNotEmpty) {
      if (offset > 0) {
        return (items: const <DiscoveryAnimeItem>[], total: 0, consumed: 0);
      }
      final rawItems = await _searchLegacy(keyword, maxResults: 25);
      final filtered = _filterLocalSearchItems(
        rawItems,
        years: years,
        dateStart: dateStart,
        dateEnd: dateEnd,
        minRating: minRating,
        sort: sort,
      );
      return (
        items: filtered,
        total: filtered.length,
        consumed: filtered.length,
      );
    }

    const p1PageSize = 24;
    final page = (offset ~/ p1PageSize) + 1;
    final browseSort = switch (sort) {
      'rank' || 'score' => 'rank',
      _ => 'trends',
    };
    int? year;
    if (years.length == 1) {
      year = years.first;
    } else if (dateStart != null &&
        dateEnd != null &&
        dateStart.length >= 4 &&
        dateEnd.length >= 4 &&
        dateStart.substring(0, 4) == dateEnd.substring(0, 4)) {
      year = int.tryParse(dateStart.substring(0, 4));
    }
    final yearParam = year != null ? '&year=$year' : '';
    final json = await _getP1JsonMap(
      '/p1/subjects?type=2&sort=$browseSort$yearParam&page=$page',
      timeout: _p1SearchTimeout,
    );
    final rawList = json['data'] as List? ?? const [];
    final totalPages = (json['total'] as num?)?.toInt() ?? 1;
    final total = totalPages > 0 ? totalPages * p1PageSize : rawList.length;
    final parsed = <BangumiPersonCastItem>[];
    for (final raw in rawList) {
      if (raw is! Map) continue;
      final p = BangumiPersonCastItem.fromP1Subject(
        Map<String, dynamic>.from(raw),
      );
      if (p.item.id <= 0 || p.item.nsfw) continue;
      if (tags.isNotEmpty) {
        final lowerMeta = p.metaTags.map((t) => t.toLowerCase()).toSet();
        final allMatch = tags.every(
          (t) =>
              lowerMeta.contains(t.toLowerCase()) ||
              p.item.displayTitle.toLowerCase().contains(t.toLowerCase()),
        );
        if (!allMatch) continue;
      }
      parsed.add(p);
    }
    final filtered = _filterLocalSearchItems(
      parsed.map((e) => e.item).toList(),
      years: years,
      dateStart: dateStart,
      dateEnd: dateEnd,
      minRating: minRating,
      sort: sort,
    );
    return (items: filtered, total: total, consumed: rawList.length);
  }

  List<DiscoveryAnimeItem> _filterLocalSearchItems(
    List<DiscoveryAnimeItem> source, {
    required List<int> years,
    String? dateStart,
    String? dateEnd,
    double? minRating,
    required String sort,
  }) {
    final seen = <int>{};
    final out = <DiscoveryAnimeItem>[];
    for (final it in source) {
      if (it.nsfw || !seen.add(it.id)) continue;
      if (minRating != null && minRating > 0 && (it.rating ?? 0) < minRating) {
        continue;
      }
      if (years.isNotEmpty && it.airDate.length >= 4) {
        final y = int.tryParse(it.airDate.substring(0, 4));
        if (y != null && !years.contains(y)) continue;
      }
      if (dateStart != null &&
          dateStart.isNotEmpty &&
          it.airDate.isNotEmpty &&
          it.airDate.compareTo(dateStart) < 0) {
        continue;
      }
      if (dateEnd != null &&
          dateEnd.isNotEmpty &&
          it.airDate.isNotEmpty &&
          it.airDate.compareTo(dateEnd) > 0) {
        continue;
      }
      out.add(it);
    }
    if (sort == 'score' || sort == 'rank') {
      out.sort((a, b) => (b.rating ?? 0).compareTo(a.rating ?? 0));
    }
    return out;
  }

  Future<List<DiscoveryAnimeItem>> _searchLegacy(
    String keyword, {
    int maxResults = 25,
  }) async {
    final encoded = Uri.encodeComponent(keyword);
    final json = await _getJsonMap(
      '/search/subject/$encoded?type=2&responseGroup=large&max_results=$maxResults',
    );
    final list = json['list'] as List? ?? const [];
    return [
      for (final raw in list)
        if (raw is Map)
          DiscoveryAnimeItem.fromCalendarJson(Map<String, dynamic>.from(raw)),
    ];
  }

  /// Syncs the user's Bangumi anime collection statuses (`1:想看`, `2:看过`, `3:在看`).
  /// Supports both OAuth login and Personal Access Token. Never sends credentials
  /// to a reverse-proxy mirror.
  Future<Map<int, int>?> fetchUserCollections() async {
    final token = await _readActiveAuthToken();
    if (token == null || token.isEmpty) return null;

    if (_cachedUsernameToken != token) {
      _cachedUsername = null;
      _cachedUsernameToken = token;
    }

    var username = _cachedUsername;
    if (username == null || username.isEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final savedUser = (prefs.getString('bangumi_username') ?? '').trim();
        if (savedUser.isNotEmpty) username = savedUser;
      } catch (_) {}
    }
    if (username == null || username.isEmpty) {
      final me = await _getJsonMap(
        '/v0/me',
        bearerToken: token,
        forceOfficial: true,
      );
      username = (me['username'] as String? ?? '').trim();
      if (username.isEmpty) return null;
    }
    _cachedUsername = username;

    final collections = <int, int>{};
    const limit = 50;
    const maxPages = 10;
    var offset = 0;

    for (var page = 0; page < maxPages; page++) {
      final encodedUser = Uri.encodeComponent(username);
      final json = await _getJsonMap(
        '/v0/users/$encodedUser/collections?subject_type=2&limit=$limit&offset=$offset',
        bearerToken: token,
        forceOfficial: true,
      );
      final data = json['data'] as List? ?? const [];
      final total = (json['total'] as num?)?.toInt() ?? 0;
      for (final row in data) {
        if (row is! Map) continue;
        final subjectId = (row['subject_id'] as num?)?.toInt();
        final type = (row['type'] as num?)?.toInt();
        if (subjectId != null && type != null) {
          collections[subjectId] = type;
        }
      }
      offset += data.length;
      if (data.length < limit || (total > 0 && offset >= total)) {
        break;
      }
      // Polite delay between paginated calls to avoid rate-limit pressure.
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    unawaited(
      _updateCache((root) {
        root['collections'] = {
          'updated_at_ms': nowMs,
          'username': username,
          'map': {
            for (final entry in collections.entries)
              '${entry.key}': entry.value,
          },
        };
      }),
    );

    return collections;
  }

  /// Fetches full Bangumi subject metadata and maps it to [Anime] so the
  /// shared [CoverHeaderHero] / [CoverHeaderBody] widgets can render it.
  /// Checks RAM -> disk (7-day TTL) -> fast `p1` primary -> `v0` fallback.
  Future<Anime> fetchSubjectDetail(
    int subjectId, {
    int collection = 0,
    bool forceRefresh = false,
    BangumiCancelToken? cancelToken,
  }) async {
    if (!forceRefresh) {
      final mem = peekSubjectDetail(subjectId, collection: collection);
      if (mem != null) return mem;

      final disk = await _ensureSubjectDiskCache();
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
      final entry = disk['$subjectId'] as Map<String, dynamic>?;
      final detailMap = entry?['detail'] as Map<String, dynamic>?;
      final updatedAt = (entry?['detail_updated_at_ms'] as num?)?.toInt() ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (detailMap != null && (nowMs - updatedAt) < _subjectCacheTtlMs) {
        final parsed = _animeFromCacheMap(detailMap, collection: collection);
        _detailMemCache[subjectId] = parsed;
        unawaited(
          syncCachedSubjectRating(
            subjectId: subjectId,
            rating: parsed.rating,
            ratingTotal: parsed.ratingTotal,
          ),
        );
        return parsed;
      }
    }

    final mirror = BangumiMirrorService.instance;
    Anime? anime;

    try {
      final p1 = await _getP1JsonMap(
        '/p1/subjects/$subjectId',
        timeout: _p1SearchTimeout,
        cancelToken: cancelToken,
      );
      anime = _animeFromP1Detail(p1, subjectId: subjectId, collection: collection);
    } on BangumiCancelledException {
      rethrow;
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
      // Fall through to v0 endpoint (also handles NSFW with token).
    }

    if (anime == null) {
      String? token;
      if (!mirror.enabled) {
        token = await _readActiveAuthToken();
      }
      final json = await _getJsonMap(
        '/v0/subjects/$subjectId',
        bearerToken: token,
        cancelToken: cancelToken,
      );
      anime = _animeFromV0Detail(
        json,
        subjectId: subjectId,
        collection: collection,
      );
    }

    _detailMemCache[subjectId] = anime;
    unawaited(
      syncCachedSubjectRating(
        subjectId: subjectId,
        rating: anime.rating,
        ratingTotal: anime.ratingTotal,
      ),
    );
    _persistSubjectEntry(subjectId, (entry) {
      entry['detail'] = _animeToCacheMap(anime!);
      entry['detail_updated_at_ms'] = DateTime.now().millisecondsSinceEpoch;
    });
    return anime;
  }

  Anime _animeFromP1Detail(
    Map<String, dynamic> json, {
    required int subjectId,
    required int collection,
  }) {
    final name = (json['name'] as String? ?? '').trim();
    final nameCn = (json['nameCN'] as String? ?? '').trim();
    final summary = (json['summary'] as String? ?? '').trim();
    final airtime = json['airtime'] as Map?;
    final date = (airtime?['date'] as String? ?? '').trim();
    final weekday = (airtime?['weekday'] as num?)?.toInt();
    final parsedDate = DateTime.tryParse(date);
    final totalEps = (json['eps'] as num?)?.toInt() ?? 0;

    final ratingMap = json['rating'] as Map?;
    final rawScore = (ratingMap?['score'] as num?)?.toDouble();
    final score = (rawScore != null && rawScore > 0) ? rawScore : null;
    final totalVotes = (ratingMap?['total'] as num?)?.toInt() ?? 0;
    final rank = (ratingMap?['rank'] as num?)?.toInt() ?? 0;
    String? ratingCounts;
    final rawCount = ratingMap?['count'];
    if (rawCount is List && rawCount.length >= 10) {
      final nums = [
        for (var i = 0; i < 10; i++) (rawCount[i] as num?)?.toInt() ?? 0,
      ];
      if (nums.any((n) => n > 0)) ratingCounts = nums.join(',');
    }

    final images = json['images'] as Map?;
    final cover = DiscoveryAnimeItem._pickCoverUrl(
      images == null ? null : Map<String, dynamic>.from(images),
    );

    final rawTags = json['tags'] as List? ?? const [];
    final tagNames = <String>[];
    final tagCountList = <Map<String, dynamic>>[];
    for (final raw in rawTags) {
      if (raw is! Map) continue;
      final tName = (raw['name'] as String? ?? '').trim();
      final tCount = (raw['count'] as num?)?.toInt() ?? 0;
      if (tName.isEmpty) continue;
      tagNames.add(tName);
      tagCountList.add({'name': tName, 'count': tCount});
      if (tagNames.length >= 10) break;
    }

    return Anime(
      id: subjectId,
      titleRaw: nameCn.isNotEmpty
          ? nameCn
          : (name.isNotEmpty ? name : '条目 #$subjectId'),
      bangumiId: subjectId,
      name: name.isNotEmpty ? name : null,
      nameCn: nameCn.isNotEmpty ? nameCn : null,
      summary: summary.isNotEmpty ? summary : null,
      coverUrl: cover,
      airDate: date.isNotEmpty ? date : null,
      airWeekday: (weekday != null && weekday >= 1 && weekday <= 7)
          ? weekday
          : parsedDate?.weekday,
      totalEps: totalEps > 0 ? totalEps : null,
      rating: score,
      ratingTotal: totalVotes > 0 ? totalVotes : null,
      ratingRank: rank > 0 ? rank : null,
      ratingCounts: ratingCounts,
      tags: tagNames.isNotEmpty ? tagNames.join(',') : null,
      tagCounts: tagCountList.isNotEmpty ? jsonEncode(tagCountList) : null,
      hasNewFiles: false,
      collection: collection,
      matchConfidence: 'high',
      corrected: false,
      episodeCount: 0,
      watchedCount: 0,
      specialCount: 0,
    );
  }

  Anime _animeFromV0Detail(
    Map<String, dynamic> json, {
    required int subjectId,
    required int collection,
  }) {
    final name = (json['name'] as String? ?? '').trim();
    final nameCn = (json['name_cn'] as String? ?? '').trim();
    final summary = (json['summary'] as String? ?? '').trim();
    final date = (json['date'] as String? ?? '').trim();
    final parsedDate = DateTime.tryParse(date);
    final totalEps = (json['total_episodes'] as num?)?.toInt() ??
        (json['eps'] as num?)?.toInt() ??
        0;

    final ratingMap = json['rating'] as Map<String, dynamic>?;
    final score = (ratingMap?['score'] as num?)?.toDouble();
    final totalVotes = (ratingMap?['total'] as num?)?.toInt() ?? 0;
    final rank = (ratingMap?['rank'] as num?)?.toInt() ?? 0;
    final countMap = ratingMap?['count'] as Map<String, dynamic>?;
    String? ratingCounts;
    if (countMap != null) {
      final nums = [
        for (var i = 1; i <= 10; i++) (countMap['$i'] as num?)?.toInt() ?? 0,
      ];
      if (nums.any((n) => n > 0)) {
        ratingCounts = nums.join(',');
      }
    }

    final images = json['images'] as Map<String, dynamic>?;
    final cover = DiscoveryAnimeItem._pickCoverUrl(images);

    final rawTags = json['tags'] as List? ?? const [];
    final tagNames = <String>[];
    final tagCountList = <Map<String, dynamic>>[];
    for (final raw in rawTags) {
      if (raw is! Map) continue;
      final tName = (raw['name'] as String? ?? '').trim();
      final tCount = (raw['count'] as num?)?.toInt() ?? 0;
      if (tName.isEmpty) continue;
      tagNames.add(tName);
      tagCountList.add({'name': tName, 'count': tCount});
      if (tagNames.length >= 10) break;
    }

    return Anime(
      id: subjectId,
      titleRaw: nameCn.isNotEmpty
          ? nameCn
          : (name.isNotEmpty ? name : '条目 #$subjectId'),
      bangumiId: subjectId,
      name: name.isNotEmpty ? name : null,
      nameCn: nameCn.isNotEmpty ? nameCn : null,
      summary: summary.isNotEmpty ? summary : null,
      coverUrl: cover,
      airDate: date.isNotEmpty ? date : null,
      airWeekday: parsedDate?.weekday,
      totalEps: totalEps > 0 ? totalEps : null,
      rating: score,
      ratingTotal: totalVotes > 0 ? totalVotes : null,
      ratingRank: rank > 0 ? rank : null,
      ratingCounts: ratingCounts,
      tags: tagNames.isNotEmpty ? tagNames.join(',') : null,
      tagCounts: tagCountList.isNotEmpty ? jsonEncode(tagCountList) : null,
      hasNewFiles: false,
      collection: collection,
      matchConfidence: 'high',
      corrected: false,
      episodeCount: 0,
      watchedCount: 0,
      specialCount: 0,
    );
  }

  /// Silently prefetches characters & relations right after opening a poster
  /// detail page. Hits local RAM/disk cache first (0 network if already cached)
  /// and aborts in-flight sockets immediately when [cancelToken] is cancelled.
  Future<void> prefetchSubjectTabs(
    int subjectId, {
    required BangumiCancelToken cancelToken,
  }) async {
    if (subjectId <= 0 || cancelToken.isCancelled) return;
    await Future.wait([
      fetchSubjectCharacters(
        subjectId,
        cancelToken: cancelToken,
      ).catchError((_) => const <BangumiCharacterItem>[]),
      fetchSubjectRelations(
        subjectId,
        cancelToken: cancelToken,
      ).catchError((_) => const <BangumiRelationItem>[]),
    ]);
  }

  /// Fetches characters for a Bangumi subject with RAM + 7-day disk cache,
  /// in-flight deduplication, and dual-engine (`next.bgm.tv/p1` fast primary
  /// + `api.bgm.tv/v0` retry fallback).
  Future<List<BangumiCharacterItem>> fetchSubjectCharacters(
    int subjectId, {
    bool forceRefresh = false,
    BangumiCancelToken? cancelToken,
  }) async {
    if (!forceRefresh) {
      final mem = _charactersMemCache[subjectId];
      if (mem != null) return mem;

      final disk = await _ensureSubjectDiskCache();
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
      final entry = disk['$subjectId'] as Map<String, dynamic>?;
      final rawList = entry?['characters'] as List?;
      final updatedAt =
          (entry?['characters_updated_at_ms'] as num?)?.toInt() ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (rawList != null && (nowMs - updatedAt) < _subjectCacheTtlMs) {
        final parsed = [
          for (final item in rawList)
            if (item is Map)
              BangumiCharacterItem.fromJson(Map<String, dynamic>.from(item)),
        ];
        final missingActorId = parsed.any(
          (c) => c.actorName.isNotEmpty && c.actorId == 0,
        );
        if (!missingActorId) {
          _charactersMemCache[subjectId] = parsed;
          return parsed;
        }
      }

      final existing = _inFlightCharacters[subjectId];
      if (existing != null) return existing;
    }

    final future = _fetchSubjectCharactersNetwork(
      subjectId,
      cancelToken: cancelToken,
    );
    _inFlightCharacters[subjectId] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightCharacters[subjectId], future)) {
        _inFlightCharacters.remove(subjectId);
      }
    }
  }

  Future<List<BangumiCharacterItem>> _fetchSubjectCharactersNetwork(
    int subjectId, {
    BangumiCancelToken? cancelToken,
  }) async {
    List<BangumiCharacterItem>? list;
    try {
      final json = await _getP1JsonMap(
        '/p1/subjects/$subjectId/characters?limit=100&offset=0',
        timeout: _p1SearchTimeout,
        cancelToken: cancelToken,
      );
      final data = json['data'] as List? ?? const [];
      list = [
        for (final item in data)
          if (item is Map)
            BangumiCharacterItem.fromP1Json(Map<String, dynamic>.from(item)),
      ];
    } on BangumiCancelledException {
      rethrow;
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
    }

    if (list == null) {
      final raw = await _getJsonList(
        '/v0/subjects/$subjectId/characters',
        cancelToken: cancelToken,
      );
      list = [
        for (final item in raw)
          if (item is Map)
            BangumiCharacterItem.fromApiJson(Map<String, dynamic>.from(item)),
      ];
    }

    int roleRank(String rel) => switch (rel) {
      '主角' => 0,
      '配角' => 1,
      '客串' => 2,
      _ => 3,
    };
    list.sort((a, b) => roleRank(a.relation).compareTo(roleRank(b.relation)));

    _charactersMemCache[subjectId] = list;
    _persistSubjectEntry(subjectId, (entry) {
      entry['characters'] = [for (final c in list!) c.toJson()];
      entry['characters_updated_at_ms'] = DateTime.now().millisecondsSinceEpoch;
    });
    return list;
  }

  /// Fetches related subjects for a Bangumi subject with RAM + 7-day disk cache,
  /// in-flight deduplication, and dual-engine (`next.bgm.tv/p1` fast primary
  /// + `api.bgm.tv/v0` retry fallback).
  Future<List<BangumiRelationItem>> fetchSubjectRelations(
    int subjectId, {
    bool forceRefresh = false,
    BangumiCancelToken? cancelToken,
  }) async {
    if (!forceRefresh) {
      final mem = _relationsMemCache[subjectId];
      if (mem != null) return mem;

      final disk = await _ensureSubjectDiskCache();
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
      final entry = disk['$subjectId'] as Map<String, dynamic>?;
      final rawList = entry?['relations'] as List?;
      final updatedAt =
          (entry?['relations_updated_at_ms'] as num?)?.toInt() ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (rawList != null && (nowMs - updatedAt) < _subjectCacheTtlMs) {
        final parsed = [
          for (final item in rawList)
            if (item is Map)
              BangumiRelationItem.fromJson(Map<String, dynamic>.from(item)),
        ];
        _relationsMemCache[subjectId] = parsed;
        return parsed;
      }

      final existing = _inFlightRelations[subjectId];
      if (existing != null) return existing;
    }

    final future = _fetchSubjectRelationsNetwork(
      subjectId,
      cancelToken: cancelToken,
    );
    _inFlightRelations[subjectId] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightRelations[subjectId], future)) {
        _inFlightRelations.remove(subjectId);
      }
    }
  }

  Future<List<BangumiRelationItem>> _fetchSubjectRelationsNetwork(
    int subjectId, {
    BangumiCancelToken? cancelToken,
  }) async {
    List<BangumiRelationItem>? list;
    try {
      final json = await _getP1JsonMap(
        '/p1/subjects/$subjectId/relations?limit=100&offset=0',
        timeout: _p1SearchTimeout,
        cancelToken: cancelToken,
      );
      final data = json['data'] as List? ?? const [];
      list = [
        for (final item in data)
          if (item is Map)
            BangumiRelationItem.fromP1Json(Map<String, dynamic>.from(item)),
      ];
    } on BangumiCancelledException {
      rethrow;
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
    }

    if (list == null) {
      final raw = await _getJsonList(
        '/v0/subjects/$subjectId/subjects',
        cancelToken: cancelToken,
      );
      list = [
        for (final item in raw)
          if (item is Map)
            BangumiRelationItem.fromApiJson(Map<String, dynamic>.from(item)),
      ];
    }

    int relPriority(BangumiRelationItem item) {
      if (!item.isAnime) return 100 + item.type;
      return switch (item.relation) {
        '前传' => 0,
        '续集' => 1,
        '剧场版' => 2,
        '番外篇' => 3,
        '主线故事' => 4,
        '衍生' => 5,
        _ => 10,
      };
    }

    list.sort((a, b) => relPriority(a).compareTo(relPriority(b)));

    _relationsMemCache[subjectId] = list;
    _persistSubjectEntry(subjectId, (entry) {
      entry['relations'] = [for (final r in list!) r.toJson()];
      entry['relations_updated_at_ms'] = DateTime.now().millisecondsSinceEpoch;
    });
    return list;
  }

  /// Fetches full Bangumi character profile with RAM + 7-day disk cache and
  /// dual-engine (`next.bgm.tv/p1/characters/{id}` primary + `v0` fallback).
  Future<BangumiCharacterDetail> fetchCharacterDetail(
    int characterId, {
    bool forceRefresh = false,
    BangumiCancelToken? cancelToken,
  }) async {
    if (!forceRefresh) {
      final mem = _characterDetailMemCache[characterId];
      if (mem != null) return mem;

      final disk = await _ensureCharacterDiskCache();
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
      final entry = disk['$characterId'] as Map<String, dynamic>?;
      final rawDetail = entry?['detail'] as Map<String, dynamic>?;
      final updatedAt =
          (entry?['detail_updated_at_ms'] as num?)?.toInt() ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (rawDetail != null && (nowMs - updatedAt) < _subjectCacheTtlMs) {
        final parsed = BangumiCharacterDetail.fromJson(rawDetail);
        _characterDetailMemCache[characterId] = parsed;
        return parsed;
      }
    }

    BangumiCharacterDetail? detail;
    try {
      final p1 = await _getP1JsonMap(
        '/p1/characters/$characterId',
        timeout: _p1SearchTimeout,
        cancelToken: cancelToken,
      );
      detail = BangumiCharacterDetail.fromP1Json(p1);
    } on BangumiCancelledException {
      rethrow;
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
    }

    if (detail == null) {
      final json = await _getJsonMap(
        '/v0/characters/$characterId',
        cancelToken: cancelToken,
      );
      detail = BangumiCharacterDetail.fromApiJson(json);
    }

    _characterDetailMemCache[characterId] = detail;
    _persistCharacterEntry(characterId, (entry) {
      entry['detail'] = detail!.toJson();
      entry['detail_updated_at_ms'] = DateTime.now().millisecondsSinceEpoch;
    });
    return detail;
  }

  /// Fetches subjects where the character appears with RAM + 7-day disk cache
  /// and dual-engine (`next.bgm.tv/p1/characters/{id}/casts` primary + `v0` fallback).
  Future<List<BangumiCharacterSubjectItem>> fetchCharacterSubjects(
    int characterId, {
    bool forceRefresh = false,
    BangumiCancelToken? cancelToken,
  }) async {
    if (!forceRefresh) {
      final mem = _characterSubjectsMemCache[characterId];
      if (mem != null) return mem;

      final disk = await _ensureCharacterDiskCache();
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
      final entry = disk['$characterId'] as Map<String, dynamic>?;
      final rawList = entry?['subjects'] as List?;
      final updatedAt =
          (entry?['subjects_updated_at_ms'] as num?)?.toInt() ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (rawList != null && (nowMs - updatedAt) < _subjectCacheTtlMs) {
        final parsed = [
          for (final item in rawList)
            if (item is Map)
              BangumiCharacterSubjectItem.fromJson(
                Map<String, dynamic>.from(item),
              ),
        ];
        _characterSubjectsMemCache[characterId] = parsed;
        return parsed;
      }
    }

    List<BangumiCharacterSubjectItem>? list;
    try {
      final p1 = await _getP1JsonMap(
        '/p1/characters/$characterId/casts?limit=100&offset=0',
        timeout: _p1SearchTimeout,
        cancelToken: cancelToken,
      );
      final data = p1['data'] as List? ?? const [];
      list = [
        for (final item in data)
          if (item is Map)
            BangumiCharacterSubjectItem.fromP1Json(
              Map<String, dynamic>.from(item),
            ),
      ];
    } on BangumiCancelledException {
      rethrow;
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
    }

    if (list == null) {
      final raw = await _getJsonList(
        '/v0/characters/$characterId/subjects',
        cancelToken: cancelToken,
      );
      list = [
        for (final item in raw)
          if (item is Map)
            BangumiCharacterSubjectItem.fromApiJson(
              Map<String, dynamic>.from(item),
            ),
      ];
    }

    // Sort anime entries first, then 主角 -> 配角 -> 客串 -> others.
    int priority(BangumiCharacterSubjectItem s) {
      final typeScore = s.isAnime ? 0 : 10 + s.type;
      final staffScore = switch (s.staff) {
        '主角' => 0,
        '配角' => 1,
        '客串' => 2,
        _ => 3,
      };
      return typeScore * 10 + staffScore;
    }

    list.sort((a, b) => priority(a).compareTo(priority(b)));
    _characterSubjectsMemCache[characterId] = list;
    _persistCharacterEntry(characterId, (entry) {
      entry['subjects'] = [for (final s in list!) s.toJson()];
      entry['subjects_updated_at_ms'] = DateTime.now().millisecondsSinceEpoch;
    });
    return list;
  }

  /// Fetches all anime voiced by a voice actor via Bangumi's official
  /// `next.bgm.tv/p1/persons/{id}/casts?subjectType=2` endpoint, deduplicated
  /// by subject ID and cached in RAM + 7-day disk LRU.
  Future<List<BangumiPersonCastItem>> fetchPersonCastAnime(
    int personId, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      final mem = _personCastMemCache[personId];
      if (mem != null) return mem;

      final disk = await _ensurePersonDiskCache();
      final entry = disk['$personId'] as Map<String, dynamic>?;
      final rawList = entry?['casts'] as List?;
      final updatedAt = (entry?['updated_at_ms'] as num?)?.toInt() ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (rawList != null && (nowMs - updatedAt) < _subjectCacheTtlMs) {
        final parsed = [
          for (final item in rawList)
            if (item is Map)
              BangumiPersonCastItem.fromJson(Map<String, dynamic>.from(item)),
        ];
        _personCastMemCache[personId] = parsed;
        return parsed;
      }
    }

    const pageSize = 100;
    const maxPages = 5;
    final bySubjectId = <int, BangumiPersonCastItem>{};
    var offset = 0;

    for (var page = 0; page < maxPages; page++) {
      final json = await _getP1JsonMap(
        '/p1/persons/$personId/casts'
        '?subjectType=2&limit=$pageSize&offset=$offset',
      );
      final data = json['data'] as List? ?? const [];
      final total = (json['total'] as num?)?.toInt() ?? 0;

      for (final row in data) {
        if (row is! Map) continue;
        final relations = row['relations'] as List? ?? const [];
        for (final rel in relations) {
          if (rel is! Map) continue;
          final subject = rel['subject'];
          if (subject is! Map) continue;
          final type = (subject['type'] as num?)?.toInt() ?? 0;
          if (type != 2) continue;
          final roleType = (rel['type'] as num?)?.toInt() ?? 0;
          final parsed = BangumiPersonCastItem.fromP1Subject(
            Map<String, dynamic>.from(subject),
            roleType: roleType,
          );
          if (parsed.item.id <= 0) continue;
          final existing = bySubjectId[parsed.item.id];
          // Prefer 主角 (1) over 配角 (2) when the same CV voices multiple
          // characters in one anime.
          if (existing == null ||
              (roleType > 0 &&
                  (existing.roleType == 0 || roleType < existing.roleType))) {
            bySubjectId[parsed.item.id] = parsed;
          }
        }
      }

      offset += data.length;
      if (data.length < pageSize || (total > 0 && offset >= total)) {
        break;
      }
    }

    final list = bySubjectId.values.toList();
    _personCastMemCache[personId] = list;
    _persistPersonEntry(personId, (entry) {
      entry['casts'] = [for (final c in list) c.toJson()];
      entry['updated_at_ms'] = DateTime.now().millisecondsSinceEpoch;
    });
    return list;
  }

  /// Queries a public, unauthenticated Bangumi `p1` endpoint with automatic
  /// multi-route failover between `next.bgm.tv` (official, ~0.4s overseas) and
  /// `next.bgm.lat` (community reverse proxy, ~1.4s domestically).
  Future<Map<String, dynamic>> _getP1JsonMap(
    String p1Path, {
    Duration? timeout,
    BangumiCancelToken? cancelToken,
  }) async {
    final mirrorEnabled = BangumiMirrorService.instance.enabled;
    final origins = mirrorEnabled
        ? const [_mirrorP1Origin]
        : _isOfficialApiDegraded
        ? const [_mirrorP1Origin, _officialP1Origin]
        : const [_officialP1Origin, _mirrorP1Origin];

    Object? lastError;
    for (var i = 0; i < origins.length; i++) {
      final origin = origins[i];
      final isOfficial = origin == _officialP1Origin;
      try {
        final data = await _getExternalJsonMap(
          '$origin$p1Path',
          timeout: timeout ?? _p1SearchTimeout,
          cancelToken: cancelToken,
          maxAttempts: origins.length > 1 ? 1 : 2,
        );
        if (isOfficial) _clearOfficialApiDegraded();
        return data;
      } on BangumiCancelledException {
        rethrow;
      } catch (e) {
        lastError = e;
        if (isOfficial &&
            (e is TimeoutException ||
                e is SocketException ||
                e is HandshakeException)) {
          _markOfficialApiDegraded();
        }
        // On a definite 404 from the official server, don't retry the same
        // path on the mirror.
        if (isOfficial && e is HttpException && e.message.contains('404')) {
          rethrow;
        }
      }
    }
    throw lastError ?? TimeoutException('请求超时', timeout ?? _p1SearchTimeout);
  }

  Future<Map<String, dynamic>> _getExternalJsonMap(
    String url, {
    Duration? timeout,
    BangumiCancelToken? cancelToken,
    int maxAttempts = 2,
  }) async {
    final uri = Uri.parse(url);
    final effectiveTimeout = timeout ?? _timeout;
    Object? lastError;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (cancelToken?.isCancelled ?? false) {
        throw const BangumiCancelledException();
      }
      final ownsClient = cancelToken != null;
      final client = ownsClient
          ? (HttpClient()..connectionTimeout = effectiveTimeout)
          : _sharedClient;
      if (ownsClient) cancelToken.attach(client);
      try {
        final req = await client.getUrl(uri).timeout(effectiveTimeout);
        req.headers.set(HttpHeaders.userAgentHeader, 'Kurako/1.0');
        req.headers.set(HttpHeaders.acceptHeader, 'application/json');
        final resp = await req.close().timeout(effectiveTimeout);
        final text = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(effectiveTimeout);
        if (cancelToken?.isCancelled ?? false) {
          throw const BangumiCancelledException();
        }
        if (resp.statusCode >= 500 && attempt + 1 < maxAttempts) {
          lastError = HttpException(
            'Bangumi API 错误 (HTTP ${resp.statusCode})',
            uri: uri,
          );
          continue;
        }
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          throw HttpException(
            'Bangumi API 错误 (HTTP ${resp.statusCode})',
            uri: uri,
          );
        }
        final decoded = jsonDecode(text);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('Bangumi 返回格式异常');
        }
        return decoded;
      } on BangumiCancelledException {
        rethrow;
      } on TimeoutException catch (e) {
        if (cancelToken?.isCancelled ?? false) {
          throw const BangumiCancelledException();
        }
        lastError = e;
        if (attempt + 1 >= maxAttempts) rethrow;
      } on SocketException catch (e) {
        if (cancelToken?.isCancelled ?? false) {
          throw const BangumiCancelledException();
        }
        lastError = e;
        if (attempt + 1 >= maxAttempts) rethrow;
      } catch (e) {
        if (cancelToken?.isCancelled ?? false) {
          throw const BangumiCancelledException();
        }
        rethrow;
      } finally {
        if (ownsClient) {
          cancelToken.detach(client);
          client.close(force: true);
        }
      }
    }
    throw lastError ?? TimeoutException('请求超时', effectiveTimeout);
  }

  /// Updates the user's collection status on Bangumi (`1..5`) and updates the
  /// local discovery cache so badges stay in sync immediately.
  /// Works with both OAuth login and Personal Access Token, always writing
  /// directly to official `api.bgm.tv` so credentials never touch a mirror.
  Future<void> updateUserCollection(int subjectId, int collectionType) async {
    final token = await _readActiveAuthToken();
    if (token == null || token.isEmpty) {
      throw const BangumiAuthRequiredException('登录后即可同步追番状态到 Bangumi');
    }

    await _postNoContent(
      '/v0/users/-/collections/$subjectId',
      {'type': collectionType},
      bearerToken: token,
      forceOfficial: true,
    );
    await _updateCache((root) {
      final col = (root['collections'] as Map<String, dynamic>?) ?? {};
      final map = (col['map'] as Map<String, dynamic>?) ?? {};
      map['$subjectId'] = collectionType;
      col['map'] = map;
      root['collections'] = col;
    });
  }

  /// Removes a collection entry from the local discovery cache only.
  /// (Bangumi's API does not provide an un-collect endpoint.)
  Future<void> removeLocalCollectionCache(int subjectId) async {
    await _updateCache((root) {
      final col = root['collections'] as Map<String, dynamic>?;
      final map = col?['map'] as Map<String, dynamic>?;
      map?.remove('$subjectId');
    });
  }

  Future<void> _postNoContent(
    String pathAndQuery,
    Map<String, dynamic> body, {
    required String bearerToken,
    bool forceOfficial = false,
  }) async {
    final mirror = BangumiMirrorService.instance;
    final origin = forceOfficial ? _officialApiOrigin : mirror.apiOrigin;
    final uri = Uri.parse('$origin$pathAndQuery');
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final payload = utf8.encode(jsonEncode(body));
      final req = await client.postUrl(uri).timeout(_timeout);
      if (forceOfficial) {
        req.headers.set(HttpHeaders.userAgentHeader, 'Kurako/1.0');
        req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      } else {
        _applyHeaders(req, uri.toString(), mirror);
      }
      req.headers.contentType = ContentType.json;
      req.contentLength = payload.length;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
      req.add(payload);
      final resp = await req.close().timeout(_timeout);
      await resp.drain<void>().timeout(_timeout);
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        throw const BangumiAuthRequiredException(
          'Bangumi 登录状态已失效，请在「设置」中重新登录',
        );
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException(
          '更新追番状态失败 (HTTP ${resp.statusCode})',
          uri: uri,
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  void _putSearchCache(
    String key, {
    required List<DiscoveryAnimeItem> items,
    required int total,
    required int consumed,
    required bool mergedMultiYear,
  }) {
    if (_searchMemCache.length >= _searchCacheMaxEntries &&
        !_searchMemCache.containsKey(key)) {
      _searchMemCache.remove(_searchMemCache.keys.first);
    }
    _searchMemCache[key] = (
      savedAtMs: DateTime.now().millisecondsSinceEpoch,
      items: List.unmodifiable(items),
      total: total,
      consumed: consumed,
      mergedMultiYear: mergedMultiYear,
    );
  }

  Future<({List<DiscoveryAnimeItem> items, int total, int consumed})>
  _searchP1Subjects({
    required String keyword,
    required List<String> tags,
    required String sort,
    required int? minRating,
    required bool useRankFilter,
    required int limit,
    required int offset,
  }) async {
    final filter = <String, dynamic>{
      'type': const [2],
      'nsfw': false,
      if (tags.isNotEmpty) 'tags': tags,
      if (minRating != null) 'rating': ['>=$minRating'],
      if (useRankFilter) 'rank': const ['>0'],
    };
    final body = <String, dynamic>{
      'keyword': keyword,
      'sort': sort,
      'filter': filter,
    };
    final uri = Uri.parse(
      'https://next.bgm.tv/p1/search/subjects?limit=$limit&offset=$offset',
    );
    final payload = utf8.encode(jsonEncode(body));
    final req = await _sharedClient.postUrl(uri).timeout(_p1SearchTimeout);
    req.headers.set(HttpHeaders.userAgentHeader, 'Kurako/1.0');
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    req.headers.contentType = ContentType.json;
    req.contentLength = payload.length;
    req.add(payload);
    final resp = await req.close().timeout(_p1SearchTimeout);
    final text = await resp
        .transform(utf8.decoder)
        .join()
        .timeout(_p1SearchTimeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw HttpException('Bangumi p1 错误 (HTTP ${resp.statusCode})', uri: uri);
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Bangumi p1 返回格式异常');
    }
    final rawList = decoded['data'] as List? ?? const [];
    final total = (decoded['total'] as num?)?.toInt() ?? rawList.length;
    final items = <DiscoveryAnimeItem>[];
    final seen = <int>{};
    for (final raw in rawList) {
      if (raw is! Map) continue;
      final parsed = BangumiPersonCastItem.fromP1Subject(
        Map<String, dynamic>.from(raw),
      ).item;
      if (parsed.nsfw || parsed.id <= 0) continue;
      if (seen.add(parsed.id)) items.add(parsed);
    }
    return (items: items, total: total, consumed: rawList.length);
  }

  Future<Map<String, dynamic>> _postJson(
    String pathAndQuery,
    Map<String, dynamic> body, {
    Duration? timeout,
    int maxAttempts = 2,
    bool forceOfficial = false,
  }) async {
    final mirror = BangumiMirrorService.instance;
    final effectiveTimeout = timeout ?? _timeout;
    final origin = forceOfficial ? _officialApiOrigin : mirror.apiOrigin;
    final uri = Uri.parse('$origin$pathAndQuery');
    final payload = utf8.encode(jsonEncode(body));
    String? token;
    if (forceOfficial || !mirror.enabled) {
      token = await _readActiveAuthToken();
    }

    Object? lastError;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final req = await _sharedClient.postUrl(uri).timeout(effectiveTimeout);
        if (forceOfficial) {
          req.headers.set(HttpHeaders.userAgentHeader, 'Kurako/1.0');
          req.headers.set(HttpHeaders.acceptHeader, 'application/json');
        } else {
          _applyHeaders(req, uri.toString(), mirror);
        }
        req.headers.contentType = ContentType.json;
        req.contentLength = payload.length;
        if (token != null) {
          req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        req.add(payload);
        final resp = await req.close().timeout(effectiveTimeout);
        final text = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(effectiveTimeout);
        if (resp.statusCode >= 500 && attempt + 1 < maxAttempts) {
          lastError = HttpException(
            'Bangumi API 错误 (HTTP ${resp.statusCode})',
            uri: uri,
          );
          continue;
        }
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          throw HttpException(
            'Bangumi API 错误 (HTTP ${resp.statusCode})',
            uri: uri,
          );
        }
        final decoded = jsonDecode(text);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('Bangumi 返回格式异常');
        }
        return decoded;
      } on TimeoutException catch (e) {
        lastError = e;
        if (attempt + 1 >= maxAttempts) rethrow;
      } on SocketException catch (e) {
        lastError = e;
        if (attempt + 1 >= maxAttempts) rethrow;
      }
    }
    throw lastError ?? TimeoutException('请求超时', effectiveTimeout);
  }

  Future<Map<String, dynamic>> _getJsonMap(
    String pathAndQuery, {
    String? bearerToken,
    BangumiCancelToken? cancelToken,
    bool forceOfficial = false,
  }) async {
    final mirror = BangumiMirrorService.instance;
    final hasAuth = bearerToken != null && bearerToken.isNotEmpty;
    final canAutoFallbackToMirror = !forceOfficial && !mirror.enabled && !hasAuth;
    final origins = forceOfficial
        ? const [_officialApiOrigin]
        : mirror.enabled
        ? [mirror.apiOrigin]
        : _isOfficialApiDegraded && canAutoFallbackToMirror
        ? const ['https://$bangumiMirrorApiHost', _officialApiOrigin]
        : canAutoFallbackToMirror
        ? const [_officialApiOrigin, 'https://$bangumiMirrorApiHost']
        : const [_officialApiOrigin];

    Object? lastError;
    for (final origin in origins) {
      final isOfficial = origin == _officialApiOrigin;
      final uri = Uri.parse('$origin$pathAndQuery');
      final maxAttempts = origins.length > 1 ? 1 : 2;
      for (var attempt = 0; attempt < maxAttempts; attempt++) {
        if (cancelToken?.isCancelled ?? false) {
          throw const BangumiCancelledException();
        }
        final ownsClient = cancelToken != null;
        final client = ownsClient
            ? (HttpClient()..connectionTimeout = _timeout)
            : _sharedClient;
        if (ownsClient) cancelToken.attach(client);
        try {
          final req = await client.getUrl(uri).timeout(_timeout);
          if (isOfficial) {
            req.headers.set(HttpHeaders.userAgentHeader, 'Kurako/1.0');
            req.headers.set(HttpHeaders.acceptHeader, 'application/json');
          } else {
            _applyHeaders(req, uri.toString(), mirror);
          }
          if (hasAuth && isOfficial) {
            req.headers.set(
              HttpHeaders.authorizationHeader,
              'Bearer $bearerToken',
            );
          }
          final resp = await req.close().timeout(_timeout);
          final text = await resp
              .transform(utf8.decoder)
              .join()
              .timeout(_timeout);
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          if (resp.statusCode >= 500 && attempt + 1 < maxAttempts) {
            lastError = HttpException(
              'Bangumi API 错误 (HTTP ${resp.statusCode})',
              uri: uri,
            );
            continue;
          }
          if (resp.statusCode < 200 || resp.statusCode >= 300) {
            throw HttpException(
              'Bangumi API 错误 (HTTP ${resp.statusCode})',
              uri: uri,
            );
          }
          final decoded = jsonDecode(text);
          if (decoded is! Map<String, dynamic>) {
            throw const FormatException('Bangumi 返回格式异常');
          }
          if (isOfficial) _clearOfficialApiDegraded();
          return decoded;
        } on BangumiCancelledException {
          rethrow;
        } on TimeoutException catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          lastError = e;
          if (isOfficial) _markOfficialApiDegraded();
        } on SocketException catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          lastError = e;
          if (isOfficial) _markOfficialApiDegraded();
        } on HandshakeException catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          lastError = e;
          if (isOfficial) _markOfficialApiDegraded();
        } catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          lastError = e;
          if (isOfficial && e is HttpException && e.message.contains('404')) {
            rethrow;
          }
          break;
        } finally {
          if (ownsClient) {
            cancelToken.detach(client);
            client.close(force: true);
          }
        }
      }
    }
    throw lastError ?? TimeoutException('请求超时', _timeout);
  }

  Future<List<dynamic>> _getJsonList(
    String pathAndQuery, {
    BangumiCancelToken? cancelToken,
  }) async {
    final mirror = BangumiMirrorService.instance;
    String? token;
    if (!mirror.enabled) {
      token = await _readActiveAuthToken();
    }
    final origins = mirror.enabled
        ? [mirror.apiOrigin]
        : _isOfficialApiDegraded
        ? const ['https://$bangumiMirrorApiHost', _officialApiOrigin]
        : const [_officialApiOrigin, 'https://$bangumiMirrorApiHost'];

    Object? lastError;
    for (final origin in origins) {
      final isOfficial = origin == _officialApiOrigin;
      final uri = Uri.parse('$origin$pathAndQuery');
      final maxAttempts = origins.length > 1 ? 1 : 2;
      for (var attempt = 0; attempt < maxAttempts; attempt++) {
        if (cancelToken?.isCancelled ?? false) {
          throw const BangumiCancelledException();
        }
        final ownsClient = cancelToken != null;
        final client = ownsClient
            ? (HttpClient()..connectionTimeout = _timeout)
            : _sharedClient;
        if (ownsClient) cancelToken.attach(client);
        try {
          final req = await client.getUrl(uri).timeout(_timeout);
          if (isOfficial) {
            req.headers.set(HttpHeaders.userAgentHeader, 'Kurako/1.0');
            req.headers.set(HttpHeaders.acceptHeader, 'application/json');
          } else {
            _applyHeaders(req, uri.toString(), mirror);
          }
          if (token != null && isOfficial) {
            req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
          }
          final resp = await req.close().timeout(_timeout);
          final text = await resp
              .transform(utf8.decoder)
              .join()
              .timeout(_timeout);
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          if (resp.statusCode >= 500 && attempt + 1 < maxAttempts) {
            lastError = HttpException(
              'Bangumi API 错误 (HTTP ${resp.statusCode})',
              uri: uri,
            );
            continue;
          }
          if (resp.statusCode < 200 || resp.statusCode >= 300) {
            throw HttpException(
              'Bangumi API 错误 (HTTP ${resp.statusCode})',
              uri: uri,
            );
          }
          final decoded = jsonDecode(text);
          if (decoded is! List) {
            throw const FormatException('Bangumi 列表返回格式异常');
          }
          if (isOfficial) _clearOfficialApiDegraded();
          return decoded;
        } on BangumiCancelledException {
          rethrow;
        } on TimeoutException catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          lastError = e;
          if (isOfficial) _markOfficialApiDegraded();
        } on SocketException catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          lastError = e;
          if (isOfficial) _markOfficialApiDegraded();
        } on HandshakeException catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          lastError = e;
          if (isOfficial) _markOfficialApiDegraded();
        } catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw const BangumiCancelledException();
          }
          lastError = e;
          if (isOfficial && e is HttpException && e.message.contains('404')) {
            rethrow;
          }
          break;
        } finally {
          if (ownsClient) {
            cancelToken.detach(client);
            client.close(force: true);
          }
        }
      }
    }
    throw lastError ?? TimeoutException('请求超时', _timeout);
  }

  void _applyHeaders(
    HttpClientRequest req,
    String url,
    BangumiMirrorService mirror,
  ) {
    final headers = mirror.headersForApi(url);
    headers.forEach((k, v) => req.headers.set(k, v));
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
  }
}

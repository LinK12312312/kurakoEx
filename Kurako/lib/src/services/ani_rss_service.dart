import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class AniRssConfig {
  const AniRssConfig({
    this.baseUrl = '',
    this.username = '',
    this.password = '',
  });

  final String baseUrl;
  final String username;
  final String password;

  bool get isConfigured => baseUrl.trim().isNotEmpty;

  String get normalizedBaseUrl {
    var u = baseUrl.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (u.isNotEmpty &&
        !u.startsWith('http://') &&
        !u.startsWith('https://')) {
      u = 'http://$u';
    }
    return u;
  }
}

class AniRssSubscription {
  const AniRssSubscription({
    required this.id,
    required this.title,
    required this.subgroup,
    required this.week,
    required this.weekLabel,
    required this.season,
    required this.cover,
    required this.image,
    required this.enable,
    required this.currentEpisodeNumber,
    required this.totalEpisodeNumber,
    required this.bgmUrl,
    required this.downloadPath,
    required this.lastDownloadTime,
    required this.completed,
    required this.score,
    required this.rssUrl,
    required this.rawJson,
  });

  final String id;
  final String title;
  final String subgroup;

  /// Bangumi/Ani-RSS day of week: 1=周一 .. 7=周日 (0 if unknown).
  final int week;
  final String weekLabel;
  final int season;

  /// Local cover filename on Ani-RSS server (served via `/api/file?filename=base64`).
  final String cover;

  /// Original remote image URL (often Bangumi `lain.bgm.tv/...`).
  final String image;
  final bool enable;
  final int currentEpisodeNumber;
  final int totalEpisodeNumber;
  final String bgmUrl;
  final String downloadPath;
  final int lastDownloadTime;
  final bool completed;
  final double score;
  final String rssUrl;
  final Map<String, dynamic> rawJson;

  int? get bgmSubjectId {
    final m = RegExp(r'/subject/(\d+)').firstMatch(bgmUrl);
    if (m == null) return null;
    return int.tryParse(m.group(1)!);
  }

  String get weekdayDisplay {
    if (weekLabel.trim().isNotEmpty) {
      final clean = weekLabel.trim();
      if (clean.startsWith('周') || clean.startsWith('星期')) {
        return clean.replaceFirst('星期', '周');
      }
      return clean;
    }
    const labels = ['', '周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    if (week >= 1 && week <= 7) return labels[week];
    return '';
  }

  String get episodeProgressLabel {
    if (totalEpisodeNumber > 0) {
      return '$currentEpisodeNumber / $totalEpisodeNumber 集';
    }
    if (currentEpisodeNumber > 0) {
      return '已更至 $currentEpisodeNumber 集';
    }
    return '等待更新';
  }

  String get lastDownloadLabel {
    if (lastDownloadTime <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(lastDownloadTime);
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return '刚刚更新';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    if (diff.inDays < 30) return '${diff.inDays} 天前';
    return '${dt.month}月${dt.day}日';
  }

  AniRssSubscription copyWith({bool? enable}) => AniRssSubscription(
    id: id,
    title: title,
    subgroup: subgroup,
    week: week,
    weekLabel: weekLabel,
    season: season,
    cover: cover,
    image: image,
    enable: enable ?? this.enable,
    currentEpisodeNumber: currentEpisodeNumber,
    totalEpisodeNumber: totalEpisodeNumber,
    bgmUrl: bgmUrl,
    downloadPath: downloadPath,
    lastDownloadTime: lastDownloadTime,
    completed: completed,
    score: score,
    rssUrl: rssUrl,
    rawJson: {...rawJson, 'enable': ?enable},
  );

  factory AniRssSubscription.fromJson(
    Map<String, dynamic> json, {
    String weekLabelFallback = '',
  }) {
    final customPath = (json['customDownloadPathTemplate'] as String? ?? '')
        .trim();
    final uploadTarget = (json['customUploadPathTarget'] as String? ?? '')
        .trim();
    final path = uploadTarget.isNotEmpty
        ? uploadTarget
        : (customPath.isNotEmpty
              ? customPath
              : (json['downloadPath'] as String? ?? '').trim());

    // Ani-RSS uses 1=周日, 2=周一 ... 7=周六 (Java Calendar) or 1=周一..7=周日
    // depending on version; prefer weekLabel from weekList when present.
    final rawWeek = (json['week'] as num?)?.toInt() ?? 0;
    return AniRssSubscription(
      id: '${json['id'] ?? ''}'.trim(),
      title: (json['title'] as String? ?? '').trim(),
      subgroup: (json['subgroup'] as String? ?? '').trim(),
      week: rawWeek,
      weekLabel: weekLabelFallback,
      season: (json['season'] as num?)?.toInt() ?? 1,
      cover: (json['cover'] as String? ?? '').trim(),
      image: (json['image'] as String? ?? '').trim(),
      enable: json['enable'] as bool? ?? true,
      currentEpisodeNumber:
          (json['currentEpisodeNumber'] as num?)?.toInt() ?? 0,
      totalEpisodeNumber: (json['totalEpisodeNumber'] as num?)?.toInt() ?? 0,
      bgmUrl: (json['bgmUrl'] as String? ?? '').trim(),
      downloadPath: path,
      lastDownloadTime: (json['lastDownloadTime'] as num?)?.toInt() ?? 0,
      completed: json['completed'] as bool? ?? false,
      score: (json['score'] as num?)?.toDouble() ?? 0,
      rssUrl: (json['url'] as String? ?? '').trim(),
      rawJson: Map<String, dynamic>.from(json),
    );
  }

  Map<String, dynamic> toCacheJson() => {
    ...rawJson,
    '_weekLabel': weekLabel,
  };
}

@visibleForTesting
int? extractBgmSubjectIdFromUrl(String url) {
  final m = RegExp(r'/subject/(\d+)').firstMatch(url);
  if (m == null) return null;
  return int.tryParse(m.group(1)!);
}

class AniRssSourceGroupItem {
  const AniRssSourceGroupItem({
    required this.title,
    required this.size,
    required this.torrentUrl,
    required this.magnet,
    required this.pubDate,
  });

  final String title;
  final String size;
  final String torrentUrl;
  final String magnet;
  final String pubDate;

  static String _formatSizeBytes(num bytes) {
    if (bytes <= 0) return '';
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  factory AniRssSourceGroupItem.fromJson(Map<String, dynamic> json) {
    final formatSize = (json['formatSize'] as String? ?? '').trim();
    final sizeStr = (json['sizeStr'] as String? ?? '').trim();
    final rawSize = json['size'];
    final resolvedSize = formatSize.isNotEmpty
        ? formatSize
        : sizeStr.isNotEmpty
        ? sizeStr
        : rawSize is String
        ? rawSize.trim()
        : rawSize is num
        ? _formatSizeBytes(rawSize)
        : '';

    return AniRssSourceGroupItem(
      title: (json['title'] as String? ?? json['name'] as String? ?? '').trim(),
      size: resolvedSize,
      torrentUrl: (json['torrent'] as String? ?? '').trim(),
      magnet: (json['magnet'] as String? ?? '').trim(),
      pubDate:
          (json['createdAt'] as String? ??
                  json['date'] as String? ??
                  json['pubDate'] as String? ??
                  '')
              .trim(),
    );
  }
}

class AniRssSourceGroup {
  const AniRssSourceGroup({
    required this.id,
    required this.name,
    required this.rss,
    required this.updateDay,
    required this.bgmUrl,
    required this.items,
    this.sourceType = 'mikan',
  });

  final String id;
  final String name;
  final String rss;
  final String updateDay;
  final String bgmUrl;
  final List<AniRssSourceGroupItem> items;
  final String sourceType;

  String get sourceLabel =>
      sourceType == 'animeGarden' ? 'AnimeGarden 兜底' : '蜜柑计划';

  factory AniRssSourceGroup.fromJson(
    Map<String, dynamic> json, {
    String sourceType = 'mikan',
  }) {
    final rawItems = json['items'] as List? ?? const [];
    final rawLabel = (json['label'] as String? ?? '').trim();
    final rawName = (json['name'] as String? ?? '').trim();
    final rawBgmUrl = (json['bgmUrl'] as String? ?? '').trim();
    final rawBgmId = '${json['bgmId'] ?? ''}'.trim();
    final resolvedBgmUrl = rawBgmUrl.isNotEmpty
        ? rawBgmUrl
        : (rawBgmId.isNotEmpty ? 'https://bgm.tv/subject/$rawBgmId' : '');
    final rawUpdateDay = (json['updateDay'] as String? ?? '').trim();
    final rawLastUpdated = (json['lastUpdatedAt'] as String? ?? '').trim();
    return AniRssSourceGroup(
      id: '${json['id'] ?? ''}'.trim(),
      name: rawLabel.isNotEmpty ? rawLabel : rawName,
      rss: (json['rss'] as String? ?? '').trim(),
      updateDay: rawUpdateDay.isNotEmpty ? rawUpdateDay : rawLastUpdated,
      bgmUrl: resolvedBgmUrl,
      items: [
        for (final it in rawItems)
          if (it is Map)
            AniRssSourceGroupItem.fromJson(Map<String, dynamic>.from(it)),
      ],
      sourceType: sourceType,
    );
  }
}

/// Official REST API client for self-hosted `wushuo894/ani-rss`.
class AniRssService extends ChangeNotifier {
  AniRssService._();

  static final AniRssService instance = AniRssService._();

  static const _keyBaseUrl = 'ani_rss_base_url_v1';
  static const _keyUsername = 'ani_rss_username_v1';
  static const _keyPassword = 'ani_rss_password_v1';
  static const _keyToken = 'ani_rss_token_v1';
  static const _timeout = Duration(seconds: 12);

  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  late final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = _timeout
    ..idleTimeout = const Duration(seconds: 30);

  AniRssConfig _config = const AniRssConfig();
  bool _configLoaded = false;
  String _token = '';
  List<AniRssSubscription>? _cachedSubs;
  int _lastFetchedMs = 0;

  AniRssConfig get config => _config;
  String get currentToken => _token;
  List<AniRssSubscription>? get cachedSubscriptions => _cachedSubs;
  int get lastFetchedMs => _lastFetchedMs;

  Future<AniRssConfig> loadConfig() async {
    if (_configLoaded) return _config;
    try {
      final results = await Future.wait([
        _storage.read(key: _keyBaseUrl),
        _storage.read(key: _keyUsername),
        _storage.read(key: _keyPassword),
        _storage.read(key: _keyToken),
      ]);
      _config = AniRssConfig(
        baseUrl: (results[0] ?? '').trim(),
        username: (results[1] ?? '').trim(),
        password: results[2] ?? '',
      );
      _token = (results[3] ?? '').trim();
      _configLoaded = true;
    } catch (_) {
      _configLoaded = true;
    }
    return _config;
  }

  Future<void> saveConfig(AniRssConfig config) async {
    _config = config;
    _configLoaded = true;
    _token = '';
    await Future.wait([
      _storage.write(key: _keyBaseUrl, value: config.normalizedBaseUrl),
      _storage.write(key: _keyUsername, value: config.username.trim()),
      _storage.write(key: _keyPassword, value: config.password),
      _storage.delete(key: _keyToken),
    ]);
    notifyListeners();
  }

  Future<void> clearConfig() async {
    _config = const AniRssConfig();
    _configLoaded = true;
    _token = '';
    _cachedSubs = null;
    await Future.wait([
      _storage.delete(key: _keyBaseUrl),
      _storage.delete(key: _keyUsername),
      _storage.delete(key: _keyPassword),
      _storage.delete(key: _keyToken),
    ]);
    notifyListeners();
  }

  /// Resolves the best cover URL for an Ani-RSS subscription:
  /// prefers Bangumi CDN URL (`lain.bgm.tv`) for native CoverImage caching,
  /// otherwise falls back to Ani-RSS's `/api/file?filename=<base64(cover)>`.
  ({String url, Map<String, String> headers, bool isBangumiCover})
  resolveCover(AniRssSubscription sub) {
    final img = sub.image.trim();
    if (img.startsWith('http://') || img.startsWith('https://')) {
      final normalized = img.startsWith('http://')
          ? 'https://${img.substring(7)}'
          : img;
      final host = Uri.tryParse(normalized)?.host ?? '';
      final isBgm =
          host == 'lain.bgm.tv' ||
          host == 'lain.bgm.lat' ||
          host == 'bgmimg.anibt.net';
      return (url: normalized, headers: const {}, isBangumiCover: isBgm);
    }
    final cover = sub.cover.trim();
    final base = _config.normalizedBaseUrl;
    if (cover.isNotEmpty && base.isNotEmpty) {
      final encoded = Uri.encodeQueryComponent(
        base64Encode(utf8.encode(cover)),
      );
      return (
        url: '$base/api/file?filename=$encoded',
        headers: {
          if (_token.isNotEmpty) 'Authorization': _token,
        },
        isBangumiCover: false,
      );
    }
    return (url: '', headers: const {}, isBangumiCover: false);
  }

  /// Checks whether a Bangumi subject is already subscribed in cached Ani-RSS list.
  AniRssSubscription? findSubscribedBySubject({
    required int subjectId,
    required String title,
  }) {
    final list = _cachedSubs;
    if (list == null) return null;
    for (final s in list) {
      if (s.bgmSubjectId == subjectId) return s;
    }
    final norm = title.trim().toLowerCase();
    if (norm.isNotEmpty) {
      for (final s in list) {
        if (s.title.trim().toLowerCase() == norm) return s;
      }
    }
    return null;
  }

  Future<File> _diskCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'ani_rss_cache_v1.json'));
  }

  Future<List<AniRssSubscription>?> loadDiskCache() async {
    if (_cachedSubs != null) return _cachedSubs;
    try {
      final file = await _diskCacheFile();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      final rawItems = decoded['items'] as List? ?? const [];
      final list = [
        for (final it in rawItems)
          if (it is Map)
            AniRssSubscription.fromJson(
              Map<String, dynamic>.from(it),
              weekLabelFallback: (it['_weekLabel'] as String? ?? '').trim(),
            ),
      ];
      _cachedSubs = list;
      _lastFetchedMs = (decoded['updated_at_ms'] as num?)?.toInt() ?? 0;
      return list;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveDiskCache(List<AniRssSubscription> list) async {
    try {
      final file = await _diskCacheFile();
      await file.writeAsString(
        jsonEncode({
          'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
          'items': [for (final s in list) s.toCacheJson()],
        }),
      );
    } catch (_) {}
  }

  /// Logs in to Ani-RSS (`POST /api/login` with MD5-hashed password, or IP
  /// whitelist fallback via `POST /api/testIpWhitelist`).
  Future<String> login({AniRssConfig? overrideConfig}) async {
    final cfg = overrideConfig ?? await loadConfig();
    final base = cfg.normalizedBaseUrl;
    if (base.isEmpty) {
      throw const HttpException('请先配置路由器 Ani-RSS 地址');
    }

    // Check LAN IP whitelist first if username/password are blank.
    if (cfg.username.trim().isEmpty && cfg.password.isEmpty) {
      final wl = await _rawJsonRequest(
        base: base,
        method: 'POST',
        path: '/api/testIpWhitelist',
        useAuth: false,
      );
      if ((wl['code'] as num?)?.toInt() == 200) {
        final pseudo = '${DateTime.now().millisecondsSinceEpoch}';
        if (overrideConfig == null) {
          _token = pseudo;
          unawaited(_storage.write(key: _keyToken, value: pseudo));
        }
        return pseudo;
      }
      throw const HttpException('当前设备不在 Ani-RSS 白名单中，请填写账号和密码');
    }

    final passwordMd5 = md5.convert(utf8.encode(cfg.password)).toString();
    final res = await _rawJsonRequest(
      base: base,
      method: 'POST',
      path: '/api/login',
      body: {'username': cfg.username.trim(), 'password': passwordMd5},
      useAuth: false,
    );
    final code = (res['code'] as num?)?.toInt() ?? 0;
    if (code < 200 || code >= 300) {
      throw HttpException(
        (res['message'] as String?)?.trim().isNotEmpty == true
            ? (res['message'] as String).trim()
            : 'Ani-RSS 登录失败 (code $code)',
      );
    }
    final token = '${res['data'] ?? ''}'.trim();
    if (token.isEmpty) {
      throw const HttpException('Ani-RSS 登录未返回有效凭据');
    }
    if (overrideConfig == null) {
      _token = token;
      unawaited(_storage.write(key: _keyToken, value: token));
    }
    return token;
  }

  /// Tests connectivity & credentials without modifying saved config.
  Future<({int subscriptionCount, String message})> testConnection(
    AniRssConfig candidate,
  ) async {
    final token = await login(overrideConfig: candidate);
    final res = await _rawJsonRequest(
      base: candidate.normalizedBaseUrl,
      method: 'POST',
      path: '/api/listAni',
      tokenOverride: token,
    );
    final code = (res['code'] as num?)?.toInt() ?? 0;
    if (code < 200 || code >= 300) {
      throw HttpException(
        (res['message'] as String?) ?? '获取订阅列表失败 (code $code)',
      );
    }
    final list = parseListAniPayload(res['data']);
    return (
      subscriptionCount: list.length,
      message: '连接成功，当前共有 ${list.length} 部订阅',
    );
  }

  /// Parses both newer `{total, weekList: [{weekLabel, items}]}` and legacy
  /// flat `List<Ani>` responses from `/api/listAni`.
  @visibleForTesting
  static List<AniRssSubscription> parseListAniPayload(Object? data) {
    final result = <AniRssSubscription>[];
    if (data is Map) {
      final weekList = data['weekList'] as List? ?? const [];
      for (final group in weekList) {
        if (group is! Map) continue;
        final label = (group['weekLabel'] as String? ?? '').trim();
        final items = group['items'] as List? ?? const [];
        for (final item in items) {
          if (item is Map) {
            result.add(
              AniRssSubscription.fromJson(
                Map<String, dynamic>.from(item),
                weekLabelFallback: label,
              ),
            );
          }
        }
      }
    } else if (data is List) {
      for (final item in data) {
        if (item is Map) {
          result.add(
            AniRssSubscription.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return result;
  }

  Future<List<AniRssSubscription>> fetchSubscriptions() async {
    await loadConfig();
    if (!_config.isConfigured) {
      throw const HttpException('尚未配置 Ani-RSS 连接信息');
    }
    final res = await _authedRequest('POST', '/api/listAni');
    final list = parseListAniPayload(res['data']);
    _cachedSubs = list;
    _lastFetchedMs = DateTime.now().millisecondsSinceEpoch;
    unawaited(_saveDiskCache(list));
    notifyListeners();
    return list;
  }

  Future<void> setSubscriptionEnabled(String id, bool enable) async {
    await _authedRequest('POST', '/api/batchEnable?value=$enable', body: [id]);
    if (_cachedSubs != null) {
      _cachedSubs = [
        for (final s in _cachedSubs!)
          s.id == id ? s.copyWith(enable: enable) : s,
      ];
      unawaited(_saveDiskCache(_cachedSubs!));
      notifyListeners();
    }
  }

  Future<void> refreshSubscription(String id) async {
    await _authedRequest('POST', '/api/refreshAni', body: {'id': id});
  }

  Future<void> refreshAllSubscriptions() async {
    await _authedRequest('POST', '/api/refreshAll');
  }

  Future<void> deleteSubscription(
    String id, {
    bool deleteFiles = false,
  }) async {
    await _authedRequest(
      'POST',
      '/api/deleteAni?deleteFiles=$deleteFiles',
      body: [id],
    );
    if (_cachedSubs != null) {
      _cachedSubs = _cachedSubs!.where((s) => s.id != id).toList();
      unawaited(_saveDiskCache(_cachedSubs!));
      notifyListeners();
    }
  }

  static String _normalizeSearchTitle(String raw) => raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[\s　!！?？:：·\-—_（）()]+'), '');

  static String _stripSeasonSuffix(String raw) => raw
      .replaceAll(
        RegExp(
          r'\s*(?:第[一二三四五六七八九十\d]+[季期部]|Season\s*\d+|\d+(?:nd|rd|th)\s*Season|S\d+)\s*$',
          caseSensitive: false,
        ),
        '',
      )
      .trim();

  static final RegExp _seasonKeywordRe = RegExp(
    r'第[一二三四五六七八九十\d]+[季期部]|Season\s*\d+|\d+(?:nd|rd|th)\s*Season|\bS\d+\b',
    caseSensitive: false,
  );

  /// Queries Mikan subtitle groups for a Bangumi subject via the user's
  /// self-hosted Ani-RSS 3.3.4 endpoints (`/api/mikan` -> `/api/mikanGroup`),
  /// automatically falling back to `/api/animeGardenGroup` when Mikan has no
  /// match (and legacy `/api/rssSource/*` if running an older server).
  Future<List<AniRssSourceGroup>> fetchMikanGroupsForSubject({
    required int bgmSubjectId,
    required String title,
    String originalTitle = '',
  }) async {
    await loadConfig();
    if (!_config.isConfigured) {
      throw const HttpException('请先在「Ani-RSS」页面配置路由器地址与账号');
    }

    final cleanTitle = title.trim();
    final cleanOriginal = originalTitle.trim();
    final baseTitle = _stripSeasonSuffix(cleanTitle);
    final keywords = <String>[];
    final seenKw = <String>{};
    for (final raw in [cleanTitle, baseTitle, cleanOriginal]) {
      final kw = raw.trim();
      if (kw.isNotEmpty && seenKw.add(kw.toLowerCase())) {
        keywords.add(kw);
      }
    }

    Object? mikanErr;
    bool mikanNotFound = false;
    bool mikanAnySucceeded = false;

    // Step A: Ani-RSS 3.3.4 Mikan endpoints (/api/mikan -> /api/mikanGroup)
    final candidateMap = <String, ({String url, String title})>{};
    for (final kw in keywords) {
      try {
        final enc = Uri.encodeQueryComponent(kw);
        final res = await _authedRequest(
          'POST',
          '/api/mikan?text=$enc',
          body: const <String, dynamic>{},
        );
        mikanAnySucceeded = true;
        final data = res['data'];
        if (data is Map) {
          final weeks = data['weeks'] as List? ?? const [];
          for (final w in weeks) {
            if (w is! Map) continue;
            final items = w['items'] as List? ?? const [];
            for (final it in items) {
              if (it is! Map) continue;
              final url = (it['url'] as String? ?? '').trim();
              final itTitle = (it['title'] as String? ?? '').trim();
              if (url.isNotEmpty) {
                candidateMap.putIfAbsent(
                  url,
                  () => (url: url, title: itTitle),
                );
              }
            }
          }
        }
        if (candidateMap.isNotEmpty) break;
      } catch (e) {
        mikanErr ??= e;
        if (e.toString().contains('404')) mikanNotFound = true;
      }
    }

    if (candidateMap.isNotEmpty) {
      final normTitle = _normalizeSearchTitle(cleanTitle);
      final normOriginal = _normalizeSearchTitle(cleanOriginal);
      final targetSeason = _seasonKeywordRe.firstMatch(cleanTitle)?.group(0)?.toLowerCase();

      int rankCandidate(({String url, String title}) c) {
        final normCand = _normalizeSearchTitle(c.title);
        if (normCand.isNotEmpty &&
            (normCand == normTitle ||
                (normOriginal.isNotEmpty && normCand == normOriginal))) {
          return 0;
        }
        final candSeason = _seasonKeywordRe.firstMatch(c.title)?.group(0)?.toLowerCase();
        if (targetSeason != null) {
          if (candSeason == targetSeason) return 1;
          if (candSeason == null) return 3;
          return 4;
        } else {
          if (candSeason == null) return 1;
          return 3;
        }
      }

      final ranked = candidateMap.values.toList()
        ..sort((a, b) => rankCandidate(a).compareTo(rankCandidate(b)));

      List<AniRssSourceGroup>? firstNonEmptyGroups;
      for (final cand in ranked.take(3)) {
        try {
          final encUrl = Uri.encodeQueryComponent(cand.url);
          final groupRes = await _authedRequest(
            'POST',
            '/api/mikanGroup?url=$encUrl',
            body: const <String, dynamic>{},
          );
          final rawGroups = groupRes['data'] as List? ?? const [];
          final parsed = [
            for (final g in rawGroups)
              if (g is Map)
                AniRssSourceGroup.fromJson(
                  Map<String, dynamic>.from(g),
                  sourceType: 'mikan',
                ),
          ].where((g) => g.rss.isNotEmpty).toList();
          if (parsed.isEmpty) continue;
          final exactMatch = parsed.any(
            (g) => extractBgmSubjectIdFromUrl(g.bgmUrl) == bgmSubjectId,
          );
          if (exactMatch) {
            return parsed;
          }
          firstNonEmptyGroups ??= parsed;
        } catch (e) {
          mikanErr ??= e;
        }
      }
      if (firstNonEmptyGroups != null && firstNonEmptyGroups.isNotEmpty) {
        return firstNonEmptyGroups;
      }
    }

    // Step B: Fallback to AnimeGarden via Ani-RSS 3.3.4 (/api/animeGardenGroup)
    Object? agErr;
    bool agNotFound = false;
    bool agSucceeded = false;
    try {
      final agRes = await _authedRequest(
        'POST',
        '/api/animeGardenGroup?bgmId=$bgmSubjectId',
        body: const <String, dynamic>{},
      );
      agSucceeded = true;
      final rawGroups = agRes['data'] as List? ?? const [];
      final parsed = [
        for (final g in rawGroups)
          if (g is Map)
            AniRssSourceGroup.fromJson(
              Map<String, dynamic>.from(g),
              sourceType: 'animeGarden',
            ),
      ].where((g) => g.rss.isNotEmpty).toList();
      if (parsed.isNotEmpty) {
        return parsed;
      }
    } catch (e) {
      agErr = e;
      if (e.toString().contains('404')) agNotFound = true;
    }

    // Step C: Legacy /api/rssSource/* fallback only if both 3.3.4 routes returned 404.
    if (mikanNotFound && agNotFound) {
      final bgmUrl = 'https://bgm.tv/subject/$bgmSubjectId';
      Map<String, dynamic> catalogRes;
      try {
        catalogRes = await _authedRequest(
          'POST',
          '/api/rssSource/list',
          body: {'source': 'mikan', 'bgmUrl': bgmUrl, 'text': cleanTitle},
        );
      } catch (_) {
        catalogRes = await _authedRequest(
          'POST',
          '/api/rssSource/list',
          body: {'source': 'mikan', 'text': cleanTitle},
        );
      }

      final catalog = catalogRes['data'];
      String? matchedSourceId;
      if (catalog is Map) {
        final weeks = catalog['weeks'] as List? ?? const [];
        for (final w in weeks) {
          if (w is! Map) continue;
          final items = w['items'] as List? ?? const [];
          for (final it in items) {
            if (it is! Map) continue;
            final itBgmId = '${it['bgmId'] ?? ''}'.trim();
            final itId = '${it['id'] ?? ''}'.trim();
            if (itId.isEmpty) continue;
            if (itBgmId == '$bgmSubjectId') {
              matchedSourceId = itId;
              break;
            }
            matchedSourceId ??= itId;
          }
          if (matchedSourceId != null) break;
        }
      }
      if (matchedSourceId == null || matchedSourceId.isEmpty) {
        return const [];
      }
      final groupRes = await _authedRequest(
        'POST',
        '/api/rssSource/groups',
        body: {'source': 'mikan', 'id': matchedSourceId},
      );
      final rawGroups = groupRes['data'] as List? ?? const [];
      return [
        for (final g in rawGroups)
          if (g is Map)
            AniRssSourceGroup.fromJson(
              Map<String, dynamic>.from(g),
              sourceType: 'mikan',
            ),
      ].where((g) => g.rss.isNotEmpty).toList();
    }

    if (!mikanAnySucceeded && !agSucceeded && (mikanErr ?? agErr) != null) {
      throw (mikanErr ?? agErr)!;
    }
    return const [];
  }

  /// Converts a selected Mikan or AnimeGarden RSS group into an Ani-RSS
  /// subscription (`/api/rssToAni` -> `/api/addAni`) and refreshes cache.
  Future<void> subscribeMikanGroup({
    required AniRssSourceGroup group,
    required int bgmSubjectId,
    bool enable = true,
  }) async {
    final bgmUrl = group.bgmUrl.isNotEmpty
        ? group.bgmUrl
        : 'https://bgm.tv/subject/$bgmSubjectId';
    final parsedRes = await _authedRequest(
      'POST',
      '/api/rssToAni',
      body: {
        'url': group.rss,
        'type': group.sourceType,
        'bgmUrl': bgmUrl,
        'subgroup': group.name,
        'enable': enable,
      },
    );
    final aniMap = parsedRes['data'];
    if (aniMap is! Map<String, dynamic>) {
      throw const HttpException('Ani-RSS 解析字幕组 RSS 失败');
    }
    final parsedSubgroup = (aniMap['subgroup'] as String? ?? '').trim();
    if (group.name.isNotEmpty &&
        (parsedSubgroup.isEmpty || parsedSubgroup == '未知字幕组')) {
      aniMap['subgroup'] = group.name;
    }
    await _authedRequest('POST', '/api/addAni?override=false', body: aniMap);
    unawaited(fetchSubscriptions().catchError((_) => <AniRssSubscription>[]));
  }

  Future<Map<String, dynamic>> _authedRequest(
    String method,
    String path, {
    Object? body,
  }) async {
    await loadConfig();
    final base = _config.normalizedBaseUrl;
    if (base.isEmpty) {
      throw const HttpException('请先在「Ani-RSS」页面配置连接信息');
    }
    if (_token.isEmpty) {
      await login();
    }

    var res = await _rawJsonRequest(
      base: base,
      method: method,
      path: path,
      body: body,
    );
    var code = (res['code'] as num?)?.toInt() ?? 0;
    if (code == 403 || code == 401) {
      // Session expired: re-login once and retry.
      _token = '';
      await login();
      res = await _rawJsonRequest(
        base: base,
        method: method,
        path: path,
        body: body,
      );
      code = (res['code'] as num?)?.toInt() ?? 0;
    }
    if (code < 200 || code >= 300) {
      final msg = (res['message'] as String?)?.trim() ?? '';
      throw HttpException(msg.isNotEmpty ? msg : 'Ani-RSS 请求失败 (code $code)');
    }
    return res;
  }

  Future<Map<String, dynamic>> _rawJsonRequest({
    required String base,
    required String method,
    required String path,
    Object? body,
    bool useAuth = true,
    String? tokenOverride,
  }) async {
    final uri = Uri.parse('$base$path');
    try {
      final req = await _httpClient.openUrl(method, uri).timeout(_timeout);
      req.headers.set(HttpHeaders.userAgentHeader, 'Kurako/1.0');
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final effectiveToken = tokenOverride ?? (useAuth ? _token : '');
      if (effectiveToken.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, effectiveToken);
      }
      if (body != null) {
        final payload = utf8.encode(jsonEncode(body));
        req.headers.contentType = ContentType.json;
        req.contentLength = payload.length;
        req.add(payload);
      }
      final resp = await req.close().timeout(_timeout);
      final text = await resp.transform(utf8.decoder).join().timeout(_timeout);
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Ani-RSS 返回格式异常');
      }
      return decoded;
    } on TimeoutException {
      throw const HttpException('连接路由器 Ani-RSS 超时，请检查地址与局域网连接');
    } on SocketException {
      throw const HttpException('无法连接到 Ani-RSS，请检查地址、端口及局域网状态');
    }
  }
}

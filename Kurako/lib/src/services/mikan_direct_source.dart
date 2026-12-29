import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'magnet_offline_settings.dart';
import 'magnet_search_service.dart';

// ---------------------------------------------------------------------------
// Models
// ---------------------------------------------------------------------------

class MikanBangumiCandidate {
  const MikanBangumiCandidate({
    required this.bangumiId,
    required this.title,
    this.coverUrl = '',
    this.bgmSubjectId,
  });

  final String bangumiId;
  final String title;
  final String coverUrl;
  final int? bgmSubjectId;
}

class MikanSubgroupFeed {
  const MikanSubgroupFeed({
    required this.subgroupId,
    required this.subgroupName,
    required this.rssUrl,
    this.updateDate = '',
    this.sourceType = 'mikan',
    this.items = const [],
  });

  final String subgroupId;
  final String subgroupName;
  final String rssUrl;
  final String updateDate;
  final String sourceType; // 'mikan' | 'animeGarden' | 'customRss'
  final List<MagnetSearchItem> items;

  int get singleCount => items.where((i) => !i.isCollection).length;
  int get collectionCount => items.where((i) => i.isCollection).length;
  bool get hasChineseSub => items.any((i) => i.hasChineseSubtitle);
  Set<String> get resolutions =>
      items.map((i) => i.resolution.trim()).where((r) => r.isNotEmpty).toSet();
}

class MikanBangumiDetail {
  const MikanBangumiDetail({
    required this.bangumiId,
    this.bgmSubjectId,
    required this.groups,
  });

  final String bangumiId;
  final int? bgmSubjectId;
  final List<MikanSubgroupFeed> groups;
}

class MikanBangumiDiscoveryResult {
  const MikanBangumiDiscoveryResult({
    this.candidates = const [],
    this.selectedCandidate,
    this.exactBgmMatch = false,
    this.sourceType = 'mikan',
    this.usedBaseUrl = '',
    this.groups = const [],
  });

  final List<MikanBangumiCandidate> candidates;
  final MikanBangumiCandidate? selectedCandidate;
  final bool exactBgmMatch;
  final String sourceType; // 'mikan' | 'animeGarden'
  final String usedBaseUrl;
  final List<MikanSubgroupFeed> groups;
}

// ---------------------------------------------------------------------------
// Pure HTML / Entity / RSS Parsers (unit-testable)
// ---------------------------------------------------------------------------

String decodeHtmlEntities(String input) {
  if (input.isEmpty) return '';
  var out = input;
  for (var pass = 0; pass < 2; pass++) {
    out = out
        .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
          final code = int.tryParse(m.group(1)!, radix: 16);
          return code != null ? String.fromCharCode(code) : m.group(0)!;
        })
        .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
          final code = int.tryParse(m.group(1)!);
          return code != null ? String.fromCharCode(code) : m.group(0)!;
        })
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'");
  }
  return out.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _stripHtmlTags(String html) =>
    decodeHtmlEntities(html.replaceAll(RegExp(r'<[^>]*>'), ' '));

/// Rejects date prefixes, pure numbers, and technical tags that are often
/// mistakenly parsed from leading `[...]` brackets on generic torrent trackers.
bool isLikelyFakeSubgroupName(String name) {
  final t = name.trim();
  if (t.isEmpty) return true;
  if (RegExp(r'^\d{4,}$').hasMatch(t)) return true;
  if (RegExp(r'^\d{2,4}[./_-]\d{1,2}[./_-]\d{1,2}$').hasMatch(t)) return true;
  if (RegExp(r'^\d{1,2}[./_-]\d{1,2}$').hasMatch(t)) return true;
  if (RegExp(
    r'^(?:2160p|1080p|720p|480p|4k|8k|hevc|avc|x264|x265|h\.?264|h\.?265|10bit|8bit|bdrip|bdremux|webrip|web-dl|raw|mp4|mkv|flac|aac|wav|mp3|chs|cht|sc|tc|new|fin|end|ova|oad|sp|tv|movie|hdr|hdr10|dv|hi-?res|ost|cd|cds|single|album|music|音乐|音樂|专辑|專輯|单曲|單曲|漫画|漫畫|manga|comic|小说|小說|轻小说|輕小說|novel|scans|book|books|杂志|雜誌)$',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  return false;
}

bool _isNonAnimeNoiseItem(MagnetSearchItem item) {
  final title = item.title;
  final hasVideoHint = RegExp(
    r'2160p|1080p|720p|480p|4K|WebRip|WEB-DL|BDRip|BDRemux|HEVC|AVC|\.mkv|\.mp4',
    caseSensitive: false,
  ).hasMatch(title);
  if (hasVideoHint) return false;
  return RegExp(
    r'\[(?:Hi-Res|FLAC|MP3|漫画|漫畫|电子书|電子書|单行本|單行本|OST|Album|Single)\]|\b(?:Hi-Res|24bit|96kHz|48kHz|FLAC|MP3)\b',
    caseSensitive: false,
  ).hasMatch(title);
}

String _resolveUrl(String baseUrl, String raw) {
  final u = raw.trim();
  if (u.isEmpty) return '';
  if (u.startsWith('http://') || u.startsWith('https://')) return u;
  if (u.startsWith('//')) return 'https:$u';
  if (u.startsWith('/')) return '$baseUrl$u';
  return '$baseUrl/$u';
}

DateTime? _parseMikanTableDate(String raw) {
  final clean = raw.trim();
  if (clean.isEmpty) return null;
  final m = RegExp(
    r'^(\d{4})[/-](\d{1,2})[/-](\d{1,2})(?:\s+(\d{1,2}):(\d{1,2})(?::(\d{1,2}))?)?',
  ).firstMatch(clean);
  if (m != null) {
    final y = int.tryParse(m.group(1)!);
    final mo = int.tryParse(m.group(2)!);
    final d = int.tryParse(m.group(3)!);
    final h = int.tryParse(m.group(4) ?? '0') ?? 0;
    final mi = int.tryParse(m.group(5) ?? '0') ?? 0;
    final s = int.tryParse(m.group(6) ?? '0') ?? 0;
    if (y != null && mo != null && d != null) {
      return DateTime(y, mo, d, h, mi, s);
    }
  }
  return DateTime.tryParse(clean);
}

List<MikanBangumiCandidate> parseMikanSearchHtml(
  String html, {
  required String baseUrl,
}) {
  final result = <MikanBangumiCandidate>[];
  final seen = <String>{};
  final cardRe = RegExp(
    r'<a\b[^>]*href="/Home/Bangumi/(\d+)"[^>]*>(.*?)</a>',
    dotAll: true,
    caseSensitive: false,
  );
  for (final m in cardRe.allMatches(html)) {
    final id = m.group(1)!;
    if (!seen.add(id)) continue;
    final body = m.group(2)!;
    final titleMatch = RegExp(
      r'class="an-text"[^>]*title="([^"]+)"',
      caseSensitive: false,
    ).firstMatch(body);
    final altMatch = RegExp(
      r'class="an-text"[^>]*>(.*?)</div>',
      dotAll: true,
      caseSensitive: false,
    ).firstMatch(body);
    final rawTitle = titleMatch?.group(1) ?? altMatch?.group(1) ?? '';
    final title = decodeHtmlEntities(_stripHtmlTags(rawTitle));
    final imgMatch = RegExp(
      r'data-src="([^"]+)"',
      caseSensitive: false,
    ).firstMatch(body);
    final cover = imgMatch != null
        ? _resolveUrl(baseUrl, decodeHtmlEntities(imgMatch.group(1)!))
        : '';
    result.add(
      MikanBangumiCandidate(
        bangumiId: id,
        title: title.isNotEmpty ? title : '蜜柑条目 #$id',
        coverUrl: cover,
      ),
    );
  }
  return result;
}

MikanBangumiDetail parseMikanBangumiPageHtml(
  String html, {
  required String bangumiId,
  required String baseUrl,
}) {
  final bgmMatch = RegExp(
    r'(?:bgm\.tv|bangumi\.tv)/subject/(\d+)',
    caseSensitive: false,
  ).firstMatch(html);
  final bgmSubjectId = bgmMatch != null ? int.tryParse(bgmMatch.group(1)!) : null;

  final updateDateBySubgroup = <String, String>{};
  final leftbarRe = RegExp(
    r'<li\b[^>]*class="leftbar-item"[^>]*>(.*?)</li>',
    dotAll: true,
    caseSensitive: false,
  );
  for (final lm in leftbarRe.allMatches(html)) {
    final body = lm.group(1)!;
    final sgMatch = RegExp(
      r'class="[^"]*\bsubgroup-(\d+)\b[^"]*"',
      caseSensitive: false,
    ).firstMatch(body);
    final dateMatch = RegExp(
      r'<span\b[^>]*class="date"[^>]*>\s*([^<]+?)\s*</span>',
      caseSensitive: false,
    ).firstMatch(body);
    if (sgMatch != null && dateMatch != null) {
      updateDateBySubgroup[sgMatch.group(1)!] = decodeHtmlEntities(
        dateMatch.group(1)!,
      );
    }
  }

  final groups = <MikanSubgroupFeed>[];
  final sgBlockRe = RegExp(
    r'<div\b[^>]*class="subgroup-text"[^>]*id="(\d+)"[^>]*>(.*?)</div>\s*<table[^>]*>(.*?)</table>',
    dotAll: true,
    caseSensitive: false,
  );

  for (final bm in sgBlockRe.allMatches(html)) {
    final subgroupId = bm.group(1)!;
    final headerHtml = bm.group(2)!;
    final tableHtml = bm.group(3)!;

    String subgroupName = '';
    final pgLink = RegExp(
      r'<a\b[^>]*href="/Home/PublishGroup/\d+"[^>]*>(.*?)</a>',
      dotAll: true,
      caseSensitive: false,
    ).firstMatch(headerHtml);
    if (pgLink != null) {
      subgroupName = _stripHtmlTags(pgLink.group(1)!);
    } else {
      final beforeRss = headerHtml.split(RegExp(r'<a\b[^>]*href="/RSS/Bangumi', caseSensitive: false)).first;
      subgroupName = _stripHtmlTags(beforeRss);
    }
    if (subgroupName.isEmpty) {
      subgroupName = '字幕组 #$subgroupId';
    }

    final rssUrl =
        '$baseUrl/RSS/Bangumi?bangumiId=$bangumiId&subgroupid=$subgroupId';

    final tbodyMatch = RegExp(
      r'<tbody\b[^>]*>(.*?)</tbody>',
      dotAll: true,
      caseSensitive: false,
    ).firstMatch(tableHtml);
    final rowsHtml = tbodyMatch?.group(1) ?? tableHtml;
    final items = <MagnetSearchItem>[];
    final seenHashes = <String>{};

    final trRe = RegExp(
      r'<tr\b[^>]*>(.*?)</tr>',
      dotAll: true,
      caseSensitive: false,
    );
    for (final tm in trRe.allMatches(rowsHtml)) {
      final row = tm.group(1)!;
      final titleMatch = RegExp(
        r'<a\b[^>]*class="[^"]*\bmagnet-link-wrap\b[^"]*"[^>]*>(.*?)</a>',
        dotAll: true,
        caseSensitive: false,
      ).firstMatch(row);
      if (titleMatch == null) continue;
      final title = _stripHtmlTags(titleMatch.group(1)!);
      if (title.isEmpty) continue;

      final magnetMatch =
          RegExp(
            r'data-magnet="([^"]+)"',
            caseSensitive: false,
          ).firstMatch(row) ??
          RegExp(
            r'data-clipboard-text="([^"]+)"',
            caseSensitive: false,
          ).firstMatch(row);
      final rawMagnet = magnetMatch != null
          ? decodeHtmlEntities(magnetMatch.group(1)!)
          : '';
      final hash = extractInfoHashFromText(rawMagnet) ??
          extractInfoHashFromText(row);
      if (hash == null || !seenHashes.add(hash)) continue;
      final magnetUri = rawMagnet.startsWith('magnet:')
          ? rawMagnet
          : 'magnet:?xt=urn:btih:$hash';

      final tds = RegExp(
        r'<td\b[^>]*>(.*?)</td>',
        dotAll: true,
        caseSensitive: false,
      ).allMatches(row).map((m) => _stripHtmlTags(m.group(1)!)).toList();

      String sizeLabel = '';
      DateTime? pubDate;
      if (tds.length >= 4) {
        sizeLabel = tds[2].trim();
        pubDate = _parseMikanTableDate(tds[3]);
      } else {
        for (final cell in tds) {
          if (sizeLabel.isEmpty &&
              RegExp(r'^\d+(?:\.\d+)?\s*(?:KB|MB|GB|TB|KiB|MiB|GiB|TiB)$', caseSensitive: false).hasMatch(cell)) {
            sizeLabel = cell;
          } else if (pubDate == null &&
              RegExp(r'^\d{4}[/-]\d{1,2}[/-]\d{1,2}').hasMatch(cell)) {
            pubDate = _parseMikanTableDate(cell);
          }
        }
      }

      final sizeBytes = parseSizeToBytes(sizeLabel);
      final meta = parseMagnetTitleMeta(title, sizeBytes);

      items.add(
        MagnetSearchItem(
          infoHash: hash,
          magnetUri: magnetUri,
          title: title,
          subgroup: subgroupName,
          sizeBytes: sizeBytes,
          sizeLabel: sizeLabel,
          seeders: null,
          publishedAt: pubDate,
          sources: const ['蜜柑计划'],
          isCollection: meta.isCollection,
          isMultiSeason: meta.isMultiSeason,
          includesMovieOrOva: meta.includesMovieOrOva,
          resolution: meta.resolution,
          subtitleHint: meta.subtitleHint,
          episodeNo: meta.episodeNo,
        ),
      );
    }

    groups.add(
      MikanSubgroupFeed(
        subgroupId: subgroupId,
        subgroupName: subgroupName,
        rssUrl: rssUrl,
        updateDate: updateDateBySubgroup[subgroupId] ?? '',
        sourceType: 'mikan',
        items: items,
      ),
    );
  }

  // Put real Chinese subtitle groups before "生肉/不明字幕", then sort by item count desc.
  groups.sort((a, b) {
    final aRaw = a.subgroupId == '202' || a.subgroupName.contains('生肉');
    final bRaw = b.subgroupId == '202' || b.subgroupName.contains('生肉');
    if (aRaw != bRaw) return aRaw ? 1 : -1;
    final aZh = a.hasChineseSub;
    final bZh = b.hasChineseSub;
    if (aZh != bZh) return aZh ? -1 : 1;
    return b.items.length.compareTo(a.items.length);
  });

  if (groups.length > 1) {
    final allByHash = <String, MagnetSearchItem>{};
    for (final g in groups) {
      for (final it in g.items) {
        allByHash.putIfAbsent(it.infoHash, () => it);
      }
    }
    final allItems = allByHash.values.toList()
      ..sort((a, b) {
        final dA = a.publishedAt?.millisecondsSinceEpoch ?? 0;
        final dB = b.publishedAt?.millisecondsSinceEpoch ?? 0;
        return dB.compareTo(dA);
      });
    groups.add(
      MikanSubgroupFeed(
        subgroupId: 'all',
        subgroupName: '全部字幕组（聚合 RSS）',
        rssUrl: '$baseUrl/RSS/Bangumi?bangumiId=$bangumiId',
        updateDate: groups.first.updateDate,
        sourceType: 'mikan',
        items: allItems,
      ),
    );
  }

  return MikanBangumiDetail(
    bangumiId: bangumiId,
    bgmSubjectId: bgmSubjectId,
    groups: groups,
  );
}

List<MagnetSearchItem> parseMikanOrGenericRss(
  String xml, {
  String sourceLabel = '蜜柑计划',
  String fallbackSubgroup = '',
}) {
  final parsed = parseRssItems(xml, sourceLabel: sourceLabel);
  if (parsed.isEmpty) return const [];

  // Build hash -> <torrent> pubDate/contentLength map for Mikan RSS feeds
  // where standard <pubDate> sits inside <torrent xmlns="...">.
  final extraDateByHash = <String, DateTime>{};
  final extraSizeByHash = <String, int>{};
  final itemRe = RegExp(
    r'<item\b[^>]*>(.*?)</item>',
    dotAll: true,
    caseSensitive: false,
  );
  for (final m in itemRe.allMatches(xml)) {
    final body = m.group(1)!;
    final hash = extractInfoHashFromText(body);
    if (hash == null) continue;
    final pubMatch = RegExp(
      r'<pubDate>\s*([^<]+?)\s*</pubDate>',
      caseSensitive: false,
    ).firstMatch(body);
    if (pubMatch != null) {
      final rawDate = pubMatch.group(1)!.trim();
      final dt = DateTime.tryParse(rawDate);
      if (dt != null) {
        extraDateByHash.putIfAbsent(hash, () => dt);
      }
    }
    final lenMatch = RegExp(
      r'<contentLength>\s*(\d+)\s*</contentLength>',
      caseSensitive: false,
    ).firstMatch(body);
    if (lenMatch != null) {
      final sz = int.tryParse(lenMatch.group(1)!);
      if (sz != null && sz > 0) {
        extraSizeByHash.putIfAbsent(hash, () => sz);
      }
    }
  }

  return [
    for (final it in parsed)
      MagnetSearchItem(
        infoHash: it.infoHash,
        magnetUri: it.magnetUri,
        title: it.title,
        subgroup:
            (it.subgroup.trim().isNotEmpty &&
                    !isLikelyFakeSubgroupName(it.subgroup))
                ? it.subgroup
                : (fallbackSubgroup.trim().isNotEmpty
                      ? fallbackSubgroup.trim()
                      : it.subgroup),
        sizeBytes: it.sizeBytes ?? extraSizeByHash[it.infoHash],
        sizeLabel: it.sizeLabel.isNotEmpty
            ? it.sizeLabel
            : formatBytes(extraSizeByHash[it.infoHash]),
        seeders: it.seeders,
        publishedAt: it.publishedAt ?? extraDateByHash[it.infoHash],
        sources: it.sources,
        isCollection: it.isCollection,
        isMultiSeason: it.isMultiSeason,
        includesMovieOrOva: it.includesMovieOrOva,
        resolution: it.resolution,
        subtitleHint: it.subtitleHint,
        episodeNo: it.episodeNo,
      ),
  ];
}

// ---------------------------------------------------------------------------
// Direct Mikanani Service (with mirror failover & AnimeGarden fallback)
// ---------------------------------------------------------------------------

List<String> resolveMikanHosts(String? customMirrorHost) {
  final out = <String>[];
  final seen = <String>{};
  void addHost(String raw) {
    final norm = MagnetOfflineConfig.normalizeMikanHost(raw);
    if (norm.isNotEmpty && seen.add(norm.toLowerCase())) {
      out.add(norm);
    }
  }

  if (customMirrorHost != null && customMirrorHost.trim().isNotEmpty) {
    addHost(customMirrorHost);
  }
  addHost('https://mikanani.me');
  addHost('https://mikanime.tv');
  return out;
}

class MikanDirectSource {
  MikanDirectSource._();

  static final MikanDirectSource instance = MikanDirectSource._();

  static const Duration _defaultTimeout = Duration(seconds: 9);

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

  Future<String> _httpGet(String url, {Duration timeout = _defaultTimeout}) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(Uri.parse(url)).timeout(timeout);
      req.headers.set(
        'User-Agent',
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
      );
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != 200) {
        throw HttpException('HTTP ${resp.statusCode}');
      }
      final bytes = await resp.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      return utf8.decode(bytes, allowMalformed: true);
    } finally {
      client.close(force: true);
    }
  }

  Future<MikanBangumiDiscoveryResult> discoverForSubject({
    required int bgmSubjectId,
    required String title,
    String originalTitle = '',
    String customMirrorHost = '',
    String? forceBangumiId,
  }) async {
    final hosts = resolveMikanHosts(customMirrorHost);
    final cleanTitle = title.trim();
    final cleanOriginal = originalTitle.trim();
    final baseTitle = _stripSeasonSuffix(cleanTitle);

    // Direct entry switch (user picked another Mikan candidate in dropdown)
    if (forceBangumiId != null && forceBangumiId.trim().isNotEmpty) {
      final bid = forceBangumiId.trim();
      for (final host in hosts) {
        try {
          final html = await _httpGet('$host/Home/Bangumi/$bid');
          final detail = parseMikanBangumiPageHtml(
            html,
            bangumiId: bid,
            baseUrl: host,
          );
          if (detail.groups.isNotEmpty) {
            return MikanBangumiDiscoveryResult(
              candidates: [
                MikanBangumiCandidate(
                  bangumiId: bid,
                  title: cleanTitle,
                  bgmSubjectId: detail.bgmSubjectId,
                ),
              ],
              selectedCandidate: MikanBangumiCandidate(
                bangumiId: bid,
                title: cleanTitle,
                bgmSubjectId: detail.bgmSubjectId,
              ),
              exactBgmMatch:
                  bgmSubjectId > 0 && detail.bgmSubjectId == bgmSubjectId,
              sourceType: 'mikan',
              usedBaseUrl: host,
              groups: detail.groups,
            );
          }
        } catch (_) {}
      }
    }

    final keywords = <String>[];
    final seenKw = <String>{};
    for (final raw in [cleanTitle, baseTitle, cleanOriginal]) {
      final kw = raw.trim();
      if (kw.isNotEmpty && seenKw.add(kw.toLowerCase())) {
        keywords.add(kw);
      }
    }

    // Step 1: Try Mikanani hosts in failover order
    for (final host in hosts) {
      List<MikanBangumiCandidate> candidates = const [];
      for (final kw in keywords) {
        try {
          final enc = Uri.encodeQueryComponent(kw);
          final html = await _httpGet('$host/Home/Search?searchstr=$enc');
          final found = parseMikanSearchHtml(html, baseUrl: host);
          if (found.isNotEmpty) {
            candidates = found;
            break;
          }
        } catch (_) {
          // If this host failed completely on the first keyword, move to next host.
          break;
        }
      }
      if (candidates.isEmpty) continue;

      final normTitle = _normalizeSearchTitle(cleanTitle);
      final normOrig = _normalizeSearchTitle(cleanOriginal);
      final targetSeason = _seasonKeywordRe
          .firstMatch(cleanTitle)
          ?.group(0)
          ?.toLowerCase();

      int rank(MikanBangumiCandidate c) {
        final nc = _normalizeSearchTitle(c.title);
        if (nc.isNotEmpty &&
            (nc == normTitle || (normOrig.isNotEmpty && nc == normOrig))) {
          return 0;
        }
        final cs = _seasonKeywordRe
            .firstMatch(c.title)
            ?.group(0)
            ?.toLowerCase();
        if (targetSeason != null) {
          if (cs == targetSeason) return 1;
          if (cs == null) return 3;
          return 4;
        }
        return cs == null ? 1 : 3;
      }

      final ranked = List<MikanBangumiCandidate>.of(candidates)
        ..sort((a, b) => rank(a).compareTo(rank(b)));

      MikanBangumiDiscoveryResult? firstFallback;
      for (final cand in ranked.take(3)) {
        try {
          final html = await _httpGet('$host/Home/Bangumi/${cand.bangumiId}');
          final detail = parseMikanBangumiPageHtml(
            html,
            bangumiId: cand.bangumiId,
            baseUrl: host,
          );
          if (detail.groups.isEmpty) continue;
          final enrichedCand = MikanBangumiCandidate(
            bangumiId: cand.bangumiId,
            title: cand.title,
            coverUrl: cand.coverUrl,
            bgmSubjectId: detail.bgmSubjectId,
          );
          final exact =
              bgmSubjectId > 0 && detail.bgmSubjectId == bgmSubjectId;
          final res = MikanBangumiDiscoveryResult(
            candidates: ranked,
            selectedCandidate: enrichedCand,
            exactBgmMatch: exact,
            sourceType: 'mikan',
            usedBaseUrl: host,
            groups: detail.groups,
          );
          if (exact) return res;
          firstFallback ??= res;
        } catch (_) {}
      }
      if (firstFallback != null) return firstFallback;
    }

    // Step 2: AnimeGarden fallback (filtering out fake date/numeric subgroups)
    final primaryKw = cleanTitle.isNotEmpty ? cleanTitle : cleanOriginal;
    final agEnc = Uri.encodeQueryComponent(primaryKw);
    final agUrl = 'https://api.animes.garden/resources?search=$agEnc&pageSize=60';
    try {
      final rawJson = await _httpGet(agUrl);
      final items = parseAnimeGardenJson(rawJson);
      final byGroup = <String, List<MagnetSearchItem>>{};
      final displayByKey = <String, String>{};
      for (final it in items) {
        if (_isNonAnimeNoiseItem(it)) continue;
        final sg = it.subgroup.trim();
        if (isLikelyFakeSubgroupName(sg)) continue;
        final key = sg.toLowerCase();
        displayByKey.putIfAbsent(key, () => sg);
        byGroup.putIfAbsent(key, () => []).add(it);
      }
      final feeds = <MikanSubgroupFeed>[
        for (final entry in byGroup.entries)
          MikanSubgroupFeed(
            subgroupId: 'ag_${entry.key.hashCode.abs()}',
            subgroupName: displayByKey[entry.key]!,
            rssUrl: agUrl,
            updateDate: entry.value.first.publishedAt != null
                ? '${entry.value.first.publishedAt!.month}/${entry.value.first.publishedAt!.day}/${entry.value.first.publishedAt!.year}'
                : '',
            sourceType: 'animeGarden',
            items: entry.value,
          ),
      ]..sort((a, b) => b.items.length.compareTo(a.items.length));

      return MikanBangumiDiscoveryResult(
        exactBgmMatch: false,
        sourceType: 'animeGarden',
        usedBaseUrl: 'https://api.animes.garden',
        groups: feeds,
      );
    } catch (_) {
      return const MikanBangumiDiscoveryResult(
        exactBgmMatch: false,
        sourceType: 'animeGarden',
      );
    }
  }

  Future<List<MagnetSearchItem>> fetchFeedItems({
    required String rssUrl,
    String sourceType = 'mikan',
    String customMirrorHost = '',
    String fallbackSubgroup = '',
  }) async {
    final trimmed = rssUrl.trim();
    if (trimmed.isEmpty) return const [];

    if (sourceType == 'animeGarden' ||
        trimmed.contains('api.animes.garden/resources')) {
      final raw = await _httpGet(trimmed);
      final items = parseAnimeGardenJson(raw);
      if (fallbackSubgroup.trim().isEmpty) return items;
      return [
        for (final it in items)
          MagnetSearchItem(
            infoHash: it.infoHash,
            magnetUri: it.magnetUri,
            title: it.title,
            subgroup: it.subgroup.trim().isNotEmpty &&
                    !isLikelyFakeSubgroupName(it.subgroup)
                ? it.subgroup
                : fallbackSubgroup.trim(),
            sizeBytes: it.sizeBytes,
            sizeLabel: it.sizeLabel,
            seeders: it.seeders,
            publishedAt: it.publishedAt,
            sources: it.sources,
            isCollection: it.isCollection,
            isMultiSeason: it.isMultiSeason,
            includesMovieOrOva: it.includesMovieOrOva,
            resolution: it.resolution,
            subtitleHint: it.subtitleHint,
            episodeNo: it.episodeNo,
          ),
      ];
    }

    final uri = Uri.tryParse(trimmed);
    final isMikanUrl =
        uri != null &&
        (uri.host.contains('mikanani.me') ||
            uri.host.contains('mikanime.tv') ||
            (customMirrorHost.trim().isNotEmpty &&
                trimmed.startsWith(
                  MagnetOfflineConfig.normalizeMikanHost(customMirrorHost),
                )));

    if (isMikanUrl) {
      final pathAndQuery = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
      final hosts = resolveMikanHosts(customMirrorHost);
      Object? lastErr;
      for (final host in hosts) {
        try {
          final xml = await _httpGet('$host$pathAndQuery');
          return parseMikanOrGenericRss(
            xml,
            sourceLabel: '蜜柑计划',
            fallbackSubgroup: fallbackSubgroup,
          );
        } catch (e) {
          lastErr = e;
        }
      }
      if (lastErr != null) throw lastErr;
    }

    final xml = await _httpGet(trimmed);
    return parseMikanOrGenericRss(
      xml,
      sourceLabel: sourceType == 'customRss' ? '自定义 RSS' : '蜜柑计划',
      fallbackSubgroup: fallbackSubgroup,
    );
  }
}

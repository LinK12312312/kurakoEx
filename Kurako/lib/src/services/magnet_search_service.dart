import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

class MagnetSourceInfo {
  const MagnetSourceInfo({
    required this.id,
    required this.label,
    required this.description,
    this.isNsfw = false,
  });

  final String id;
  final String label;
  final String description;
  final bool isNsfw;
}

class MagnetSourceTestResult {
  const MagnetSourceTestResult({
    required this.sourceId,
    required this.ok,
    required this.latencyMs,
    this.sampleCount = 0,
    this.error,
  });

  final String sourceId;
  final bool ok;
  final int latencyMs;
  final int sampleCount;
  final String? error;
}

@visibleForTesting
bool hasChineseSubtitleInMagnet({
  required String title,
  String subtitleHint = '',
}) {
  final combined = '$subtitleHint $title';
  if (RegExp(
    r'简繁|簡繁|简日|簡日|繁日|简体|簡體|繁体|繁體|简中|簡中|繁中|中字|中文|双语|雙語|简英|繁英',
  ).hasMatch(combined)) {
    return true;
  }
  if (RegExp(
    r'(?<![a-z0-9])(?:chs|cht|jpsc|jptc|scjp|tcjp|big5|zh-cn|zh-tw|zh-hans|zh-hant)(?![a-z0-9])',
    caseSensitive: false,
  ).hasMatch(combined)) {
    return true;
  }
  return RegExp(
    r'(?<=[\[\(【（_\-\.&])(?:sc|tc|gb)(?=[\]\)】）_\-\.&]|$)',
    caseSensitive: false,
  ).hasMatch(combined);
}

class MagnetSearchItem {
  const MagnetSearchItem({
    required this.infoHash,
    required this.magnetUri,
    required this.title,
    required this.subgroup,
    required this.sizeBytes,
    required this.sizeLabel,
    required this.seeders,
    required this.publishedAt,
    required this.sources,
    required this.isCollection,
    this.isMultiSeason = false,
    this.includesMovieOrOva = false,
    required this.resolution,
    required this.subtitleHint,
    this.episodeNo,
  });

  final String infoHash;
  final String magnetUri;
  final String title;
  final String subgroup;
  final int? sizeBytes;
  final String sizeLabel;
  final int? seeders;
  final DateTime? publishedAt;
  final List<String> sources;
  final bool isCollection;
  final bool isMultiSeason;
  final bool includesMovieOrOva;
  final String resolution;
  final String subtitleHint;
  final int? episodeNo;

  bool get hasChineseSubtitle =>
      hasChineseSubtitleInMagnet(title: title, subtitleHint: subtitleHint);

  MagnetSearchItem mergeWith(MagnetSearchItem other) {
    final mergedSources = <String>{...sources, ...other.sources}.toList();
    final bestSize = (sizeBytes ?? 0) >= (other.sizeBytes ?? 0)
        ? sizeBytes
        : other.sizeBytes;
    final bestSizeLabel = (sizeBytes ?? 0) >= (other.sizeBytes ?? 0)
        ? (sizeLabel.isNotEmpty ? sizeLabel : other.sizeLabel)
        : (other.sizeLabel.isNotEmpty ? other.sizeLabel : sizeLabel);
    final bestSeeders = switch ((seeders, other.seeders)) {
      (final a?, final b?) => a >= b ? a : b,
      (final a?, null) => a,
      (null, final b?) => b,
      (null, null) => null,
    };
    final bestMagnet = magnetUri.length >= other.magnetUri.length
        ? magnetUri
        : other.magnetUri;
    final bestDate = switch ((publishedAt, other.publishedAt)) {
      (final a?, final b?) => a.isAfter(b) ? a : b,
      (final a?, null) => a,
      (null, final b?) => b,
      (null, null) => null,
    };
    return MagnetSearchItem(
      infoHash: infoHash,
      magnetUri: bestMagnet,
      title: title.length >= other.title.length ? title : other.title,
      subgroup: subgroup.isNotEmpty ? subgroup : other.subgroup,
      sizeBytes: bestSize,
      sizeLabel: bestSizeLabel,
      seeders: bestSeeders,
      publishedAt: bestDate,
      sources: mergedSources,
      isCollection: isCollection || other.isCollection,
      isMultiSeason: isMultiSeason || other.isMultiSeason,
      includesMovieOrOva: includesMovieOrOva || other.includesMovieOrOva,
      resolution: resolution.isNotEmpty ? resolution : other.resolution,
      subtitleHint: subtitleHint.isNotEmpty ? subtitleHint : other.subtitleHint,
      episodeNo: episodeNo ?? other.episodeNo,
    );
  }
}

class MagnetSearchResponse {
  const MagnetSearchResponse({
    required this.items,
    required this.sourceHits,
    required this.sourceErrors,
  });

  final List<MagnetSearchItem> items;
  final Map<String, int> sourceHits;
  final Map<String, String> sourceErrors;
}

// ---------------------------------------------------------------------------
// Pure helpers (unit-testable)
// ---------------------------------------------------------------------------

const _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

@visibleForTesting
String? normalizeInfoHash(String? raw) {
  if (raw == null) return null;
  final cleaned = raw.trim().replaceAll(RegExp(r'\s+'), '');
  if (RegExp(r'^[a-fA-F0-9]{40}$').hasMatch(cleaned)) {
    return cleaned.toLowerCase();
  }
  if (RegExp(r'^[a-zA-Z2-7]{32}$').hasMatch(cleaned)) {
    final upper = cleaned.toUpperCase();
    var bits = 0;
    var value = 0;
    final out = <int>[];
    for (var i = 0; i < upper.length; i++) {
      final idx = _base32Alphabet.indexOf(upper[i]);
      if (idx < 0) return null;
      value = (value << 5) | idx;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        out.add((value >> bits) & 0xff);
      }
    }
    if (out.length != 20) return null;
    return out.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
  return null;
}

@visibleForTesting
String? extractInfoHashFromText(String text) {
  if (text.isEmpty) return null;
  for (final pattern in [
    RegExp(r'btih:([a-zA-Z0-9]{32,40})', caseSensitive: false),
    RegExp(r'hash=([a-fA-F0-9]{40})', caseSensitive: false),
    RegExp(r'/Episode/([a-fA-F0-9]{40})', caseSensitive: false),
    RegExp(r'/show-([a-fA-F0-9]{40})', caseSensitive: false),
    RegExp(r'([a-fA-F0-9]{40})\.torrent', caseSensitive: false),
  ]) {
    final m = pattern.firstMatch(text);
    if (m != null) {
      final h = normalizeInfoHash(m.group(1));
      if (h != null) return h;
    }
  }
  return null;
}

@visibleForTesting
String unescapeXmlEntities(String input) {
  var out = input;
  // Some trackers (Kisssub/Comicat) double-escape entities (&amp;amp;).
  for (var i = 0; i < 2; i++) {
    out = out
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#34;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'");
  }
  return out.trim();
}

@visibleForTesting
int? parseSizeToBytes(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final m = RegExp(
    r'([\d.]+)\s*(KiB|MiB|GiB|TiB|KB|MB|GB|TB|B)',
    caseSensitive: false,
  ).firstMatch(raw.trim());
  if (m == null) return null;
  final val = double.tryParse(m.group(1)!);
  if (val == null || val <= 0) return null;
  final unit = m.group(2)!.toUpperCase();
  final mult = switch (unit) {
    'B' => 1.0,
    'KB' => 1000.0,
    'KIB' => 1024.0,
    'MB' => 1000.0 * 1000.0,
    'MIB' => 1024.0 * 1024.0,
    'GB' => 1000.0 * 1000.0 * 1000.0,
    'GIB' => 1024.0 * 1024.0 * 1024.0,
    'TB' => 1000.0 * 1000.0 * 1000.0 * 1000.0,
    'TIB' => 1024.0 * 1024.0 * 1024.0 * 1024.0,
    _ => 1.0,
  };
  return (val * mult).round();
}

String formatBytes(int? bytes) {
  if (bytes == null || bytes <= 0) return '';
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024).toStringAsFixed(0)} KB';
}

@visibleForTesting
({
  String subgroup,
  bool isCollection,
  bool isMultiSeason,
  bool includesMovieOrOva,
  String resolution,
  String subtitleHint,
  int? episodeNo,
})
parseMagnetTitleMeta(String title, int? sizeBytes) {
  var subgroup = '';
  final sgMatch = RegExp(r'^[\[【]([^\]】]{1,28})[\]】]').firstMatch(title.trim());
  if (sgMatch != null) {
    subgroup = sgMatch.group(1)!.trim();
  }

  String resolution = '';
  if (RegExp(r'2160p|4K', caseSensitive: false).hasMatch(title)) {
    resolution = '4K';
  } else if (RegExp(r'1080p|1920x1080', caseSensitive: false).hasMatch(title)) {
    resolution = '1080p';
  } else if (RegExp(r'720p|1280x720', caseSensitive: false).hasMatch(title)) {
    resolution = '720p';
  }

  final hints = <String>[];
  final lower = title.toLowerCase();
  final hasGbTag = RegExp(
    r'(?<=[\[\(【（_\-\.&])gb(?=[\]\)】）_\-\.&]|$)',
    caseSensitive: false,
  ).hasMatch(title);
  final hasScTag = RegExp(
    r'(?<=[\[\(【（_\-\.&])sc(?=[\]\)】）_\-\.&]|$)',
    caseSensitive: false,
  ).hasMatch(title);
  final hasTcTag = RegExp(
    r'(?<=[\[\(【（_\-\.&])tc(?=[\]\)】）_\-\.&]|$)',
    caseSensitive: false,
  ).hasMatch(title);

  if (RegExp(r'简繁|簡繁').hasMatch(title) ||
      (RegExp(r'(?<![a-z0-9])chs(?![a-z0-9])', caseSensitive: false).hasMatch(title) &&
          RegExp(r'(?<![a-z0-9])cht(?![a-z0-9])', caseSensitive: false).hasMatch(title))) {
    hints.add('简繁');
  } else if (RegExp(r'简日|簡日').hasMatch(title) ||
      lower.contains('chs_jp') ||
      lower.contains('jpsc') ||
      lower.contains('scjp')) {
    hints.add('简日');
  } else if (RegExp(r'繁日').hasMatch(title) ||
      lower.contains('cht_jp') ||
      lower.contains('jptc') ||
      lower.contains('tcjp')) {
    hints.add('繁日');
  } else if (RegExp(r'简体|簡體|简中|簡中').hasMatch(title) ||
      RegExp(r'(?<![a-z0-9])chs(?![a-z0-9])', caseSensitive: false).hasMatch(title) ||
      hasGbTag ||
      hasScTag) {
    hints.add('简中');
  } else if (RegExp(r'繁体|繁體|繁中').hasMatch(title) ||
      RegExp(r'(?<![a-z0-9])cht(?![a-z0-9])', caseSensitive: false).hasMatch(title) ||
      lower.contains('big5') ||
      hasTcTag) {
    hints.add('繁中');
  } else if (RegExp(r'中字|中文').hasMatch(title)) {
    hints.add('中字');
  }
  if (title.contains('外挂')) {
    hints.add('外挂');
  } else if (title.contains('内封')) {
    hints.add('内封');
  } else if (title.contains('内嵌')) {
    hints.add('内嵌');
  }
  final subtitleHint = hints.join(' ');

  final isMultiSeason = RegExp(
    r'S0?1\s*[+&\-~]\s*S?0?[2-9]|Season\s*1\s*[+&\-~]\s*(?:Season\s*)?[2-9]|(?:第?\s*[1一]\s*[-~+至到]\s*[2-9二三四五]\s*[季期]|全[两二三四五2-9]季|一二季|1-2季)|1st\s*[+&]\s*2nd',
    caseSensitive: false,
  ).hasMatch(title);

  final includesMovieOrOva = RegExp(
    r'(?:\+|&|含|附|with\s+)(?:Movie|剧场版|劇場版|OVA|OAD)|(?:S\d.*(?:\+|&|/).*(?:Movie|剧场版|劇場版|OVA|OAD))',
    caseSensitive: false,
  ).hasMatch(title);

  final isCollection =
      isMultiSeason ||
      RegExp(
        r'合集|全集|全\s*\d+\s*[话集話]|BDRip|BD-BOX|BDBOX|Complete|Batch|\[\d{2}\s*[-~]\s*\d{2}\]|\d{2}-\d{2}\s*(?:合集|全|FIN|END|Fin)',
        caseSensitive: false,
      ).hasMatch(title) ||
      (sizeBytes != null && sizeBytes >= 2 * 1024 * 1024 * 1024);

  int? episodeNo;
  if (!isCollection) {
    final epMatch = RegExp(
      r'(?:S\d{1,2}E(\d{1,3})|[Ee][Pp]?\.?\s*(\d{1,3})|-\s*(\d{1,3})\s*[\[\(]|\[(\d{1,3})(?:v\d)?\]|第\s*(\d{1,3})\s*[话集話])',
    ).firstMatch(title);
    if (epMatch != null) {
      for (var g = 1; g <= epMatch.groupCount; g++) {
        final v = epMatch.group(g);
        if (v != null) {
          episodeNo = int.tryParse(v);
          break;
        }
      }
    }
  }

  return (
    subgroup: subgroup,
    isCollection: isCollection,
    isMultiSeason: isMultiSeason,
    includesMovieOrOva: includesMovieOrOva,
    resolution: resolution,
    subtitleHint: subtitleHint,
    episodeNo: episodeNo,
  );
}

String _stripCdata(String s) {
  var out = s.trim();
  if (out.startsWith('<![CDATA[') && out.endsWith(']]>')) {
    out = out.substring(9, out.length - 3);
  }
  return unescapeXmlEntities(out);
}

String? _xmlTagText(String itemXml, String tagName) {
  final m = RegExp(
    '<$tagName(?:\\s[^>]*)?>(.*?)</$tagName>',
    dotAll: true,
    caseSensitive: false,
  ).firstMatch(itemXml);
  return m == null ? null : _stripCdata(m.group(1)!);
}

String? _xmlAttr(String itemXml, String tagName, String attrName) {
  final tagMatch = RegExp(
    '<$tagName\\b([^>]*)>',
    caseSensitive: false,
  ).firstMatch(itemXml);
  if (tagMatch == null) return null;
  final attrs = tagMatch.group(1)!;
  final am = RegExp(
    '$attrName\\s*=\\s*["\']([^"\']*)["\']',
    caseSensitive: false,
  ).firstMatch(attrs);
  return am == null ? null : unescapeXmlEntities(am.group(1)!);
}

DateTime? _parseRssDate(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final iso = DateTime.tryParse(raw.trim());
  if (iso != null) return iso;
  try {
    return HttpDate.parse(raw.trim());
  } catch (_) {
    return null;
  }
}

@visibleForTesting
List<MagnetSearchItem> parseAnimeGardenJson(String rawJson) {
  final decoded = jsonDecode(rawJson);
  final list = decoded is Map ? decoded['resources'] : null;
  if (list is! List) return const [];
  final out = <MagnetSearchItem>[];
  for (final raw in list) {
    if (raw is! Map) continue;
    final title = (raw['title']?.toString() ?? '').trim();
    final magnetRaw = raw['magnet']?.toString() ?? '';
    final hash = extractInfoHashFromText(magnetRaw) ?? normalizeInfoHash(magnetRaw);
    if (title.isEmpty || hash == null) continue;
    final size = (raw['size'] as num?)?.toInt();
    final provider = raw['provider']?.toString() ?? '';
    final sourceLabel = switch (provider.toLowerCase()) {
      'dmhy' => '动漫花园',
      'mikan' => '蜜柑',
      'nyaa' => 'Nyaa',
      'acgrip' => 'ACG.RIP',
      'bangumi' => '萌番组',
      _ => 'AnimeGarden',
    };
    final meta = parseMagnetTitleMeta(title, size);
    final pub = raw['publisher'];
    final pubName = pub is Map ? (pub['name']?.toString() ?? '') : '';
    out.add(
      MagnetSearchItem(
        infoHash: hash,
        magnetUri: magnetRaw.startsWith('magnet:')
            ? magnetRaw
            : 'magnet:?xt=urn:btih:$hash',
        title: title,
        subgroup: meta.subgroup.isNotEmpty ? meta.subgroup : pubName,
        sizeBytes: size,
        sizeLabel: formatBytes(size),
        seeders: null,
        publishedAt: _parseRssDate(raw['createdAt']?.toString()),
        sources: [sourceLabel],
        isCollection: meta.isCollection,
        isMultiSeason: meta.isMultiSeason,
        includesMovieOrOva: meta.includesMovieOrOva,
        resolution: meta.resolution,
        subtitleHint: meta.subtitleHint,
        episodeNo: meta.episodeNo,
      ),
    );
  }
  return out;
}

@visibleForTesting
List<MagnetSearchItem> parseRssItems(
  String xml, {
  required String sourceLabel,
}) {
  final out = <MagnetSearchItem>[];
  final itemRe = RegExp(r'<item\b[^>]*>(.*?)</item>', dotAll: true, caseSensitive: false);
  for (final m in itemRe.allMatches(xml)) {
    final body = m.group(1)!;
    final title = _xmlTagText(body, 'title') ?? '';
    if (title.isEmpty) continue;
    final encUrl = _xmlAttr(body, 'enclosure', 'url') ?? '';
    final encLen = int.tryParse(_xmlAttr(body, 'enclosure', 'length') ?? '');
    final link = _xmlTagText(body, 'link') ?? '';
    final nyaaHash = _xmlTagText(body, 'nyaa:infoHash');
    final nyaaSize = _xmlTagText(body, 'nyaa:size');
    final nyaaSeeders = int.tryParse(_xmlTagText(body, 'nyaa:seeders') ?? '');
    final pubDate = _parseRssDate(_xmlTagText(body, 'pubDate'));
    final author = _xmlTagText(body, 'author') ?? '';

    final hash = normalizeInfoHash(nyaaHash) ??
        extractInfoHashFromText(encUrl) ??
        extractInfoHashFromText(link) ??
        extractInfoHashFromText(body);
    if (hash == null) continue;

    final magnetUri = encUrl.startsWith('magnet:')
        ? encUrl
        : 'magnet:?xt=urn:btih:$hash';
    final sizeBytes = (encLen != null && encLen > 1000)
        ? encLen
        : parseSizeToBytes(nyaaSize);
    final sizeLabel = (nyaaSize != null && nyaaSize.isNotEmpty)
        ? nyaaSize
        : formatBytes(sizeBytes);
    final meta = parseMagnetTitleMeta(title, sizeBytes);

    out.add(
      MagnetSearchItem(
        infoHash: hash,
        magnetUri: magnetUri,
        title: title,
        subgroup: meta.subgroup.isNotEmpty ? meta.subgroup : author,
        sizeBytes: sizeBytes,
        sizeLabel: sizeLabel,
        seeders: nyaaSeeders,
        publishedAt: pubDate,
        sources: [sourceLabel],
        isCollection: meta.isCollection,
        isMultiSeason: meta.isMultiSeason,
        includesMovieOrOva: meta.includesMovieOrOva,
        resolution: meta.resolution,
        subtitleHint: meta.subtitleHint,
        episodeNo: meta.episodeNo,
      ),
    );
  }
  return out;
}

// ---------------------------------------------------------------------------
// Magnet Search Service (Pure magnet search — zero Ani-RSS dependency)
// ---------------------------------------------------------------------------

class MagnetSearchService {
  MagnetSearchService._();

  static final MagnetSearchService instance = MagnetSearchService._();

  static const List<MagnetSourceInfo> allSources = [
    MagnetSourceInfo(
      id: 'animegarden',
      label: 'AnimeGarden 聚合',
      description: 'JSON 高速聚合（涵盖 DMHY / 蜜柑 / Nyaa / ACG.RIP）',
    ),
    MagnetSourceInfo(
      id: 'mikan',
      label: '蜜柑公开磁力',
      description: '仅调用公开检索 RSS 获取磁力，不涉及订阅托管',
    ),
    MagnetSourceInfo(
      id: 'dmhy',
      label: '动漫花园 DMHY',
      description: '资源最全的老牌中文动画 BT 站',
    ),
    MagnetSourceInfo(
      id: 'kisssub',
      label: '爱恋动漫 BT',
      description: '老牌中文动画站点（支持 HTTPS/HTTP 自动回退）',
    ),
    MagnetSourceInfo(
      id: 'comicat',
      label: '漫猫动漫 BT',
      description: '爱恋姐妹站，合集与新番覆盖齐全',
    ),
    MagnetSourceInfo(
      id: 'acgnx',
      label: '末日动漫（亚洲）',
      description: 'AcgnX 亚洲节点 RSS，返回直链磁力',
    ),
    MagnetSourceInfo(
      id: 'acgnx_global',
      label: '末日动漫（国际）',
      description: 'AcgnX 国际镜像站 RSS，同步 Nyaa 资源',
    ),
    MagnetSourceInfo(
      id: 'nyaa',
      label: 'Nyaa 国际站',
      description: '全球最大动漫 BT 站，含做种数与精确体积',
    ),
    MagnetSourceInfo(
      id: 'sukebei',
      label: 'Sukebei 里番',
      description: '仅在首页「里」模式下启用搜索',
      isNsfw: true,
    ),
  ];

  static String _shortLabel(String sourceId) => switch (sourceId) {
    'animegarden' => 'AnimeGarden',
    'mikan' => '蜜柑',
    'dmhy' => '动漫花园',
    'kisssub' => '爱恋',
    'comicat' => '漫猫',
    'acgnx' => '末日亚洲',
    'acgnx_global' => '末日国际',
    'nyaa' => 'Nyaa',
    'sukebei' => 'Sukebei',
    _ => sourceId,
  };

  Future<String> _httpGet(
    String url, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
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

  Future<List<MagnetSearchItem>> _querySingleSource(
    String sourceId,
    String keyword, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final enc = Uri.encodeQueryComponent(keyword);
    switch (sourceId) {
      case 'animegarden':
        final raw = await _httpGet(
          'https://api.animes.garden/resources?search=$enc&pageSize=60',
          timeout: timeout,
        );
        return parseAnimeGardenJson(raw);
      case 'mikan':
        try {
          final raw = await _httpGet(
            'https://mikanani.me/RSS/Search?searchstr=$enc',
            timeout: timeout,
          );
          return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
        } catch (_) {
          final raw = await _httpGet(
            'https://mikanime.tv/RSS/Search?searchstr=$enc',
            timeout: timeout,
          );
          return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
        }
      case 'dmhy':
        final raw = await _httpGet(
          'https://share.dmhy.org/topics/rss/rss.xml?keyword=$enc',
          timeout: timeout,
        );
        return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
      case 'kisssub':
        try {
          final raw = await _httpGet(
            'https://www.kisssub.org/rss-$enc.xml',
            timeout: timeout,
          );
          return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
        } catch (_) {
          final raw = await _httpGet(
            'http://www.kisssub.org/rss-$enc.xml',
            timeout: timeout,
          );
          return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
        }
      case 'comicat':
        final raw = await _httpGet(
          'https://www.comicat.org/rss-$enc.xml',
          timeout: timeout,
        );
        return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
      case 'acgnx':
        final raw = await _httpGet(
          'https://share.acgnx.se/rss.xml?keyword=$enc',
          timeout: timeout,
        );
        return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
      case 'acgnx_global':
        final raw = await _httpGet(
          'https://www.acgnx.se/rss.xml?keyword=$enc',
          timeout: timeout,
        );
        return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
      case 'nyaa':
        final raw = await _httpGet(
          'https://nyaa.si/?page=rss&q=$enc&c=1_0&f=0',
          timeout: timeout,
        );
        return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
      case 'sukebei':
        final raw = await _httpGet(
          'https://sukebei.nyaa.si/?page=rss&q=$enc&c=1_1&f=0',
          timeout: timeout,
        );
        return parseRssItems(raw, sourceLabel: _shortLabel(sourceId));
      default:
        return const [];
    }
  }

  Future<MagnetSearchResponse> search({
    required String query,
    required bool nsfwMode,
    required Map<String, bool> enabledSources,
  }) => searchMultiple(
    queries: [query],
    nsfwMode: nsfwMode,
    enabledSources: enabledSources,
  );

  Future<MagnetSearchResponse> searchMultiple({
    required List<String> queries,
    required bool nsfwMode,
    required Map<String, bool> enabledSources,
  }) async {
    final seen = <String>{};
    final cleanQueries = <String>[];
    for (final raw in queries) {
      final q = raw.trim();
      if (q.isEmpty) continue;
      if (seen.add(q.toLowerCase())) {
        cleanQueries.add(q);
      }
    }
    if (cleanQueries.isEmpty) {
      return const MagnetSearchResponse(
        items: [],
        sourceHits: {},
        sourceErrors: {},
      );
    }

    final activeSources = allSources.where((s) {
      if (s.isNsfw && !nsfwMode) return false;
      return enabledSources[s.id] ?? true;
    }).toList();

    final byHash = <String, MagnetSearchItem>{};
    final sourceSuccess = <String, bool>{};
    final sourceErrorsRaw = <String, String>{};
    final sourceItemHashes = <String, Set<String>>{};

    final jobs = <Future<void>>[];
    for (final src in activeSources) {
      sourceSuccess[src.label] = false;
      sourceItemHashes[src.label] = <String>{};
      for (final q in cleanQueries) {
        jobs.add(() async {
          try {
            final items = await _querySingleSource(src.id, q);
            sourceSuccess[src.label] = true;
            final hashSet = sourceItemHashes[src.label]!;
            for (final item in items) {
              hashSet.add(item.infoHash);
              final existing = byHash[item.infoHash];
              if (existing == null) {
                byHash[item.infoHash] = item;
              } else {
                byHash[item.infoHash] = existing.mergeWith(item);
              }
            }
          } catch (e) {
            sourceErrorsRaw.putIfAbsent(
              src.label,
              () => e.toString().replaceFirst('HttpException: ', ''),
            );
          }
        }());
      }
    }

    await Future.wait(jobs);

    final hits = <String, int>{
      for (final src in activeSources)
        if (sourceSuccess[src.label] == true)
          src.label: sourceItemHashes[src.label]!.length,
    };
    final errors = <String, String>{
      for (final src in activeSources)
        if (sourceSuccess[src.label] != true &&
            sourceErrorsRaw.containsKey(src.label))
          src.label: sourceErrorsRaw[src.label]!,
    };

    final sorted = byHash.values.toList()
      ..sort((a, b) {
        if (a.isCollection != b.isCollection) {
          return a.isCollection ? -1 : 1;
        }
        final sA = a.seeders ?? -1;
        final sB = b.seeders ?? -1;
        if (sA != sB) return sB.compareTo(sA);
        final dA = a.publishedAt?.millisecondsSinceEpoch ?? 0;
        final dB = b.publishedAt?.millisecondsSinceEpoch ?? 0;
        return dB.compareTo(dA);
      });

    return MagnetSearchResponse(
      items: sorted,
      sourceHits: hits,
      sourceErrors: errors,
    );
  }

  Future<List<MagnetSourceTestResult>> testAllSources({
    String sampleQuery = '更衣人偶',
  }) async {
    return Future.wait(
      allSources.map((src) async {
        final sw = Stopwatch()..start();
        try {
          final items = await _querySingleSource(
            src.id,
            sampleQuery,
            timeout: const Duration(seconds: 8),
          );
          sw.stop();
          return MagnetSourceTestResult(
            sourceId: src.id,
            ok: true,
            latencyMs: sw.elapsedMilliseconds,
            sampleCount: items.length,
          );
        } catch (e) {
          sw.stop();
          return MagnetSourceTestResult(
            sourceId: src.id,
            ok: false,
            latencyMs: sw.elapsedMilliseconds,
            error: e.toString().replaceFirst('HttpException: ', ''),
          );
        }
      }),
    );
  }
}

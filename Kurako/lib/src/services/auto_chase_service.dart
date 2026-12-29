import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'magnet_offline_organizer.dart';
import 'magnet_offline_settings.dart';
import 'magnet_search_service.dart';
import 'mikan_direct_source.dart';
import 'native_115_client.dart';

// ---------------------------------------------------------------------------
// Models
// ---------------------------------------------------------------------------

enum AutoChaseSubtitleMode {
  simplifiedOnly('simplified', '仅简体'),
  traditionalOnly('traditional', '仅繁体'),
  anyChinese('anyChinese', '简繁不限'),
  any('any', '不限（含生肉）');

  const AutoChaseSubtitleMode(this.id, this.label);
  final String id;
  final String label;

  static AutoChaseSubtitleMode fromId(
    String? id, {
    bool legacyChineseSubOnly = true,
  }) => switch (id) {
    'simplified' => AutoChaseSubtitleMode.simplifiedOnly,
    'traditional' => AutoChaseSubtitleMode.traditionalOnly,
    'anyChinese' => AutoChaseSubtitleMode.anyChinese,
    'any' => AutoChaseSubtitleMode.any,
    _ => legacyChineseSubOnly
        ? AutoChaseSubtitleMode.simplifiedOnly
        : AutoChaseSubtitleMode.any,
  };
}

class AutoChaseSubscription {
  const AutoChaseSubscription({
    required this.id,
    required this.subjectId,
    required this.title,
    this.originalTitle = '',
    this.coverUrl = '',
    this.airDate = '',
    this.airWeekday,
    this.totalEps = 0,
    this.season = 1,
    this.subgroup = '',
    this.rssUrl = '',
    this.sourceType = 'mikan',
    this.mikanBangumiId = '',
    this.mikanSubgroupId = '',
    AutoChaseSubtitleMode? subtitleMode,
    bool? chineseSubOnly,
    this.preferredResolution = '',
    this.singleEpisodeOnly = true,
    this.includeKeywords = const [],
    this.excludeKeywords = const [],
    this.episodeOffset = 0,
    this.startAfterEpisode = 0,
    this.downloadedEpisodes = const {},
    this.downloadedHashes = const {},
    this.skippedEpisodes = const {},
    this.skippedHashes = const {},
    this.enabled = true,
    this.lastCheckedAt,
    this.lastStatus = '',
    required this.createdAt,
  }) : subtitleMode =
           subtitleMode ??
           (chineseSubOnly == false
               ? AutoChaseSubtitleMode.any
               : AutoChaseSubtitleMode.simplifiedOnly);

  final String id;
  final int subjectId;
  final String title;
  final String originalTitle;
  final String coverUrl;
  final String airDate;
  final int? airWeekday;
  final int totalEps;
  final int season;
  final String subgroup;
  final String rssUrl;
  final String sourceType; // 'mikan' | 'animeGarden' | 'customRss'
  final String mikanBangumiId;
  final String mikanSubgroupId;
  final AutoChaseSubtitleMode subtitleMode;
  final String preferredResolution;
  final bool singleEpisodeOnly;
  final List<String> includeKeywords;
  final List<String> excludeKeywords;
  final int episodeOffset;
  final int startAfterEpisode;
  final Set<int> downloadedEpisodes;
  final Set<String> downloadedHashes;
  final Set<int> skippedEpisodes;
  final Set<String> skippedHashes;
  final bool enabled;
  final DateTime? lastCheckedAt;
  final String lastStatus;
  final DateTime createdAt;

  bool get chineseSubOnly => subtitleMode != AutoChaseSubtitleMode.any;

  static const _weekdays = ['', '周一', '周二', '周三', '周四', '周五', '周六', '周日'];

  String get weekdayDisplay {
    final w = airWeekday;
    if (w == null || w < 1 || w > 7) return '';
    return _weekdays[w];
  }

  String get progressLabel {
    if (totalEps > 0) {
      return '已追 ${downloadedEpisodes.length} / $totalEps 集';
    }
    return '已追 ${downloadedEpisodes.length} 集';
  }

  AutoChaseSubscription copyWith({
    String? title,
    String? originalTitle,
    String? coverUrl,
    String? airDate,
    int? airWeekday,
    int? totalEps,
    int? season,
    String? subgroup,
    String? rssUrl,
    String? sourceType,
    String? mikanBangumiId,
    String? mikanSubgroupId,
    AutoChaseSubtitleMode? subtitleMode,
    bool? chineseSubOnly,
    String? preferredResolution,
    bool? singleEpisodeOnly,
    List<String>? includeKeywords,
    List<String>? excludeKeywords,
    int? episodeOffset,
    int? startAfterEpisode,
    Set<int>? downloadedEpisodes,
    Set<String>? downloadedHashes,
    Set<int>? skippedEpisodes,
    Set<String>? skippedHashes,
    bool? enabled,
    DateTime? lastCheckedAt,
    String? lastStatus,
  }) => AutoChaseSubscription(
    id: id,
    subjectId: subjectId,
    title: title ?? this.title,
    originalTitle: originalTitle ?? this.originalTitle,
    coverUrl: coverUrl ?? this.coverUrl,
    airDate: airDate ?? this.airDate,
    airWeekday: airWeekday ?? this.airWeekday,
    totalEps: totalEps ?? this.totalEps,
    season: season ?? this.season,
    subgroup: subgroup ?? this.subgroup,
    rssUrl: rssUrl ?? this.rssUrl,
    sourceType: sourceType ?? this.sourceType,
    mikanBangumiId: mikanBangumiId ?? this.mikanBangumiId,
    mikanSubgroupId: mikanSubgroupId ?? this.mikanSubgroupId,
    subtitleMode:
        subtitleMode ??
        (chineseSubOnly != null
            ? (chineseSubOnly
                  ? AutoChaseSubtitleMode.simplifiedOnly
                  : AutoChaseSubtitleMode.any)
            : this.subtitleMode),
    preferredResolution: preferredResolution ?? this.preferredResolution,
    singleEpisodeOnly: singleEpisodeOnly ?? this.singleEpisodeOnly,
    includeKeywords: includeKeywords ?? this.includeKeywords,
    excludeKeywords: excludeKeywords ?? this.excludeKeywords,
    episodeOffset: episodeOffset ?? this.episodeOffset,
    startAfterEpisode: startAfterEpisode ?? this.startAfterEpisode,
    downloadedEpisodes: downloadedEpisodes ?? this.downloadedEpisodes,
    downloadedHashes: downloadedHashes ?? this.downloadedHashes,
    skippedEpisodes: skippedEpisodes ?? this.skippedEpisodes,
    skippedHashes: skippedHashes ?? this.skippedHashes,
    enabled: enabled ?? this.enabled,
    lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    lastStatus: lastStatus ?? this.lastStatus,
    createdAt: createdAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'subjectId': subjectId,
    'title': title,
    'originalTitle': originalTitle,
    'coverUrl': coverUrl,
    'airDate': airDate,
    if (airWeekday != null) 'airWeekday': airWeekday,
    'totalEps': totalEps,
    'season': season,
    'subgroup': subgroup,
    'rssUrl': rssUrl,
    'sourceType': sourceType,
    'mikanBangumiId': mikanBangumiId,
    'mikanSubgroupId': mikanSubgroupId,
    'subtitleMode': subtitleMode.id,
    'chineseSubOnly': chineseSubOnly,
    'preferredResolution': preferredResolution,
    'singleEpisodeOnly': singleEpisodeOnly,
    'includeKeywords': includeKeywords,
    'excludeKeywords': excludeKeywords,
    'episodeOffset': episodeOffset,
    'startAfterEpisode': startAfterEpisode,
    'downloadedEpisodes': (downloadedEpisodes.toList()..sort()),
    'downloadedHashes': (downloadedHashes.toList()..sort()),
    'skippedEpisodes': (skippedEpisodes.toList()..sort()),
    'skippedHashes': (skippedHashes.toList()..sort()),
    'enabled': enabled,
    if (lastCheckedAt != null) 'lastCheckedAt': lastCheckedAt!.toIso8601String(),
    'lastStatus': lastStatus,
    'createdAt': createdAt.toIso8601String(),
  };

  factory AutoChaseSubscription.fromJson(Map<String, dynamic> j) {
    final epList = j['downloadedEpisodes'];
    final hashList = j['downloadedHashes'];
    final skipEpList = j['skippedEpisodes'];
    final skipHashList = j['skippedHashes'];
    final incList = j['includeKeywords'];
    final excList = j['excludeKeywords'];
    final legacyChineseSubOnly = j['chineseSubOnly'] as bool? ?? true;
    return AutoChaseSubscription(
      id: j['id']?.toString() ?? '',
      subjectId: (j['subjectId'] as num?)?.toInt() ?? 0,
      title: j['title']?.toString() ?? '',
      originalTitle: j['originalTitle']?.toString() ?? '',
      coverUrl: j['coverUrl']?.toString() ?? '',
      airDate: j['airDate']?.toString() ?? '',
      airWeekday: (j['airWeekday'] as num?)?.toInt(),
      totalEps: (j['totalEps'] as num?)?.toInt() ?? 0,
      season: (j['season'] as num?)?.toInt() ?? 1,
      subgroup: j['subgroup']?.toString() ?? '',
      rssUrl: j['rssUrl']?.toString() ?? '',
      sourceType: j['sourceType']?.toString() ?? 'mikan',
      mikanBangumiId: j['mikanBangumiId']?.toString() ?? '',
      mikanSubgroupId: j['mikanSubgroupId']?.toString() ?? '',
      subtitleMode: AutoChaseSubtitleMode.fromId(
        j['subtitleMode']?.toString(),
        legacyChineseSubOnly: legacyChineseSubOnly,
      ),
      preferredResolution: j['preferredResolution']?.toString() ?? '',
      singleEpisodeOnly: j['singleEpisodeOnly'] as bool? ?? true,
      includeKeywords: incList is List
          ? incList.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList()
          : const [],
      excludeKeywords: excList is List
          ? excList.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList()
          : const [],
      episodeOffset: (j['episodeOffset'] as num?)?.toInt() ?? 0,
      startAfterEpisode: (j['startAfterEpisode'] as num?)?.toInt() ?? 0,
      downloadedEpisodes: epList is List
          ? epList
                .whereType<num>()
                .map((e) => e.toInt())
                .where((e) => e > 0)
                .toSet()
          : const {},
      downloadedHashes: hashList is List
          ? hashList
                .map((e) => e.toString().trim().toLowerCase())
                .where((s) => s.isNotEmpty)
                .toSet()
          : const {},
      skippedEpisodes: skipEpList is List
          ? skipEpList
                .whereType<num>()
                .map((e) => e.toInt())
                .where((e) => e > 0)
                .toSet()
          : const {},
      skippedHashes: skipHashList is List
          ? skipHashList
                .map((e) => e.toString().trim().toLowerCase())
                .where((s) => s.isNotEmpty)
                .toSet()
          : const {},
      enabled: j['enabled'] as bool? ?? true,
      lastCheckedAt: DateTime.tryParse(j['lastCheckedAt']?.toString() ?? ''),
      lastStatus: j['lastStatus']?.toString() ?? '',
      createdAt:
          DateTime.tryParse(j['createdAt']?.toString() ?? '') ?? DateTime.now(),
    );
  }
}

class AutoChaseSubgroupOption {
  const AutoChaseSubgroupOption({
    required this.subgroup,
    required this.episodeCount,
    this.latestEpisode,
    this.resolutions = const {},
    this.hasChineseSub = false,
    this.sampleTitle = '',
  });

  final String subgroup;
  final int episodeCount;
  final int? latestEpisode;
  final Set<String> resolutions;
  final bool hasChineseSub;
  final String sampleTitle;
}

class AutoChaseMatchedEpisode {
  const AutoChaseMatchedEpisode({required this.episodeNo, required this.item});

  final int? episodeNo;
  final MagnetSearchItem item;
}

class AutoChasePreviewItem {
  const AutoChasePreviewItem({
    required this.item,
    required this.parsedEpisode,
    required this.willDownload,
    required this.statusLabel,
  });

  final MagnetSearchItem item;
  final int? parsedEpisode;
  final bool willDownload;
  final String statusLabel;
}

class AutoChaseCheckReport {
  const AutoChaseCheckReport({
    this.checkedCount = 0,
    this.submittedCount = 0,
    this.completedCount = 0,
    this.skippedCooldown = false,
    this.errors = const [],
  });

  final int checkedCount;
  final int submittedCount;
  final int completedCount;
  final bool skippedCooldown;
  final List<String> errors;
}

// ---------------------------------------------------------------------------
// Pure matching & subgroup discovery helpers (unit-testable)
// ---------------------------------------------------------------------------

bool _matchesKeywordToken(String title, String keyword) {
  final kw = keyword.trim();
  if (kw.isEmpty) return false;
  if (RegExp(r'^[a-zA-Z0-9]+$').hasMatch(kw)) {
    return RegExp(
      '(?<![a-zA-Z0-9])${RegExp.escape(kw)}(?![a-zA-Z0-9])',
      caseSensitive: false,
    ).hasMatch(title);
  }
  return title.toLowerCase().contains(kw.toLowerCase());
}

bool _matchesSubgroup(MagnetSearchItem item, String wanted) {
  final normWanted = wanted.trim().toLowerCase();
  if (normWanted.isEmpty) return true;
  final itemGroup = item.subgroup.trim().toLowerCase();
  if (itemGroup == normWanted ||
      (itemGroup.isNotEmpty && itemGroup.contains(normWanted))) {
    return true;
  }
  final leadMatch = RegExp(
    r'^\s*[\[【(（]([^\]】)）]{1,40})[\]】)）]',
  ).firstMatch(item.title);
  if (leadMatch != null) {
    final lead = leadMatch.group(1)!.trim().toLowerCase();
    if (lead == normWanted || lead.contains(normWanted)) {
      return true;
    }
  }
  return false;
}

int _extractRevisionVersion(String title) {
  final m1 = RegExp(
    r'(?:[Ee]\d{1,3}|[\[\(【（]\d{1,3}|-\s*\d{1,3})\s*[vV]([2-9])',
  ).firstMatch(title);
  if (m1 != null) return int.tryParse(m1.group(1)!) ?? 1;
  final m2 = RegExp(r'(?<![a-zA-Z0-9])[vV]([2-9])(?![a-zA-Z0-9])').firstMatch(
    title,
  );
  if (m2 != null) return int.tryParse(m2.group(1)!) ?? 1;
  return 1;
}

int _resolutionScore(MagnetSearchItem item, String preferred) {
  final pref = preferred.trim().toLowerCase();
  final res = item.resolution.trim().toLowerCase();
  final lowerTitle = item.title.toLowerCase();
  if (pref.isNotEmpty) {
    if (res == pref || lowerTitle.contains(pref)) return 10;
    return 0;
  }
  if (res == '2160p' || res == '4k' || lowerTitle.contains('2160p')) return 3;
  if (res == '1080p' || lowerTitle.contains('1080p')) return 4;
  if (res == '720p' || lowerTitle.contains('720p')) return 2;
  return 1;
}

({bool hasSimplified, bool hasTraditional, bool hasGenericChinese})
classifySubtitleLanguage(MagnetSearchItem item) {
  final combined = '${item.subtitleHint} ${item.title}';
  final hasDual = RegExp(r'简繁|簡繁').hasMatch(combined);
  final hasChsToken = RegExp(
    r'(?<![a-z0-9])(?:chs|jpsc|scjp|zh-cn|zh-hans)(?![a-z0-9])',
    caseSensitive: false,
  ).hasMatch(combined);
  final hasChtToken = RegExp(
    r'(?<![a-z0-9])(?:cht|jptc|tcjp|big5|zh-tw|zh-hant)(?![a-z0-9])',
    caseSensitive: false,
  ).hasMatch(combined);
  final hasScBracket = RegExp(
    r'(?<=[\[\(【（_\-\.&])(?:sc|gb)(?=[\]\)】）_\-\.&]|$)',
    caseSensitive: false,
  ).hasMatch(combined);
  final hasTcBracket = RegExp(
    r'(?<=[\[\(【（_\-\.&])(?:tc)(?=[\]\)】）_\-\.&]|$)',
    caseSensitive: false,
  ).hasMatch(combined);

  final explicitSimplified =
      hasDual ||
      RegExp(r'简日|簡日|简体|簡體|简中|簡中|简英').hasMatch(combined) ||
      hasChsToken ||
      hasScBracket;
  final explicitTraditional =
      hasDual ||
      RegExp(r'繁日|繁体|繁體|繁中|繁英').hasMatch(combined) ||
      hasChtToken ||
      hasTcBracket;
  final genericChinese =
      !explicitSimplified &&
      !explicitTraditional &&
      RegExp(r'中字|中文|中文字幕').hasMatch(combined);

  return (
    hasSimplified: explicitSimplified || genericChinese,
    hasTraditional: explicitTraditional || genericChinese,
    hasGenericChinese: genericChinese,
  );
}

int _subtitlePreferenceScore(
  MagnetSearchItem item,
  AutoChaseSubtitleMode mode,
) {
  final cls = classifySubtitleLanguage(item);
  if (mode == AutoChaseSubtitleMode.traditionalOnly) {
    if (cls.hasTraditional && !cls.hasGenericChinese) return 3;
    if (cls.hasTraditional) return 2;
    if (cls.hasSimplified) return 1;
    return 0;
  }
  // Simplified-first for simplifiedOnly, anyChinese, and any.
  if (cls.hasSimplified && !cls.hasGenericChinese) return 3;
  if (cls.hasSimplified) return 2;
  if (cls.hasTraditional) return 1;
  return 0;
}

int _compareCandidateQuality(
  MagnetSearchItem a,
  MagnetSearchItem b,
  String preferredResolution,
  AutoChaseSubtitleMode subtitleMode,
) {
  final revDiff = _extractRevisionVersion(b.title)
      .compareTo(_extractRevisionVersion(a.title));
  if (revDiff != 0) return revDiff;

  final subDiff = _subtitlePreferenceScore(b, subtitleMode)
      .compareTo(_subtitlePreferenceScore(a, subtitleMode));
  if (subDiff != 0) return subDiff;

  final resDiff = _resolutionScore(b, preferredResolution)
      .compareTo(_resolutionScore(a, preferredResolution));
  if (resDiff != 0) return resDiff;

  final seedDiff = (b.seeders ?? -1).compareTo(a.seeders ?? -1);
  if (seedDiff != 0) return seedDiff;

  final dateA = a.publishedAt?.millisecondsSinceEpoch ?? 0;
  final dateB = b.publishedAt?.millisecondsSinceEpoch ?? 0;
  return dateB.compareTo(dateA);
}

List<AutoChaseSubgroupOption> extractAutoChaseSubgroups(
  List<MagnetSearchItem> items,
) {
  final singles = items.where((i) => !i.isCollection).toList();
  final pool = singles.isNotEmpty ? singles : items;

  final grouped = <String, _SubgroupAcc>{};
  for (final item in pool) {
    final rawGroup = item.subgroup.trim();
    if (isLikelyFakeSubgroupName(rawGroup)) continue;
    final key = rawGroup.toLowerCase();
    final acc = grouped.putIfAbsent(key, () => _SubgroupAcc(rawGroup));
    acc.itemCount++;
    final ep = item.episodeNo ?? extractEpisodeNumberFromFileName(item.title);
    if (ep != null && ep > 0) {
      acc.episodes.add(ep);
      if (acc.latestEpisode == null || ep > acc.latestEpisode!) {
        acc.latestEpisode = ep;
      }
    }
    if (item.resolution.trim().isNotEmpty) {
      acc.resolutions.add(item.resolution.trim());
    }
    if (item.hasChineseSubtitle) {
      acc.hasChineseSub = true;
    }
    final dt = item.publishedAt;
    if (acc.sampleTitle.isEmpty ||
        (dt != null && (acc.latestDate == null || dt.isAfter(acc.latestDate!)))) {
      acc.sampleTitle = item.title;
      acc.latestDate = dt;
    }
  }

  final result = grouped.values
      .map(
        (acc) => AutoChaseSubgroupOption(
          subgroup: acc.displayName,
          episodeCount: acc.episodes.isNotEmpty ? acc.episodes.length : acc.itemCount,
          latestEpisode: acc.latestEpisode,
          resolutions: acc.resolutions,
          hasChineseSub: acc.hasChineseSub,
          sampleTitle: acc.sampleTitle,
        ),
      )
      .toList();

  result.sort((a, b) {
    final cntDiff = b.episodeCount.compareTo(a.episodeCount);
    if (cntDiff != 0) return cntDiff;
    if (a.hasChineseSub != b.hasChineseSub) {
      return a.hasChineseSub ? -1 : 1;
    }
    return (b.latestEpisode ?? 0).compareTo(a.latestEpisode ?? 0);
  });
  return result;
}

class _SubgroupAcc {
  _SubgroupAcc(this.displayName);

  final String displayName;
  int itemCount = 0;
  final Set<int> episodes = {};
  int? latestEpisode;
  final Set<String> resolutions = {};
  bool hasChineseSub = false;
  String sampleTitle = '';
  DateTime? latestDate;
}

List<AutoChasePreviewItem> evaluateAutoChasePreview({
  required AutoChaseSubscription sub,
  required List<MagnetSearchItem> items,
}) {
  final prefRes = sub.preferredResolution.trim().toLowerCase();
  final bestSingleByEp = <int, MagnetSearchItem>{};
  final rawEval =
      <
        ({
          MagnetSearchItem item,
          int? ep,
          String? skipReason,
          bool isAllowedCollection,
        })
      >[];

  for (final item in items) {
    final normHash = item.infoHash.trim().toLowerCase();
    final isColl = item.isCollection;
    final rawEp = isColl
        ? null
        : (item.episodeNo ?? extractEpisodeNumberFromFileName(item.title));
    final ep = rawEp != null ? rawEp + sub.episodeOffset : null;

    if (isColl && sub.singleEpisodeOnly) {
      rawEval.add((
        item: item,
        ep: null,
        skipReason: '合集（已按仅单集跳过）',
        isAllowedCollection: false,
      ));
      continue;
    }

    if (!isColl && ep == null) {
      rawEval.add((
        item: item,
        ep: null,
        skipReason: '未识别集数',
        isAllowedCollection: false,
      ));
      continue;
    }

    if (!isColl && ep != null && (ep <= 0 || ep <= sub.startAfterEpisode)) {
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: ep <= 0 ? '集数无效' : '≤起始集',
        isAllowedCollection: false,
      ));
      continue;
    }

    if ((ep != null && sub.downloadedEpisodes.contains(ep)) ||
        (normHash.isNotEmpty && sub.downloadedHashes.contains(normHash))) {
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: '已入库',
        isAllowedCollection: false,
      ));
      continue;
    }

    if ((ep != null && sub.skippedEpisodes.contains(ep)) ||
        (normHash.isNotEmpty && sub.skippedHashes.contains(normHash))) {
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: '已手动跳过',
        isAllowedCollection: false,
      ));
      continue;
    }

    if (sub.rssUrl.trim().isEmpty && !_matchesSubgroup(item, sub.subgroup)) {
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: '非目标字幕组',
        isAllowedCollection: false,
      ));
      continue;
    }

    final subCls = classifySubtitleLanguage(item);
    if (sub.subtitleMode == AutoChaseSubtitleMode.simplifiedOnly &&
        !subCls.hasSimplified) {
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: subCls.hasTraditional ? '纯繁体字幕（已按仅简体跳过）' : '非简体中文字幕',
        isAllowedCollection: false,
      ));
      continue;
    }
    if (sub.subtitleMode == AutoChaseSubtitleMode.traditionalOnly &&
        !subCls.hasTraditional) {
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: subCls.hasSimplified ? '纯简体字幕（已按仅繁体跳过）' : '非繁体中文字幕',
        isAllowedCollection: false,
      ));
      continue;
    }
    if (sub.subtitleMode == AutoChaseSubtitleMode.anyChinese &&
        !subCls.hasSimplified &&
        !subCls.hasTraditional) {
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: '非中文字幕',
        isAllowedCollection: false,
      ));
      continue;
    }

    if (prefRes.isNotEmpty) {
      final resMatch =
          item.resolution.trim().toLowerCase() == prefRes ||
          item.title.toLowerCase().contains(prefRes);
      if (!resMatch) {
        rawEval.add((
          item: item,
          ep: ep,
          skipReason: '画质不符',
          isAllowedCollection: false,
        ));
        continue;
      }
    }

    var missingInc = false;
    for (final kw in sub.includeKeywords) {
      final clean = kw.trim();
      if (clean.isEmpty) continue;
      if (!item.title.toLowerCase().contains(clean.toLowerCase())) {
        missingInc = true;
        break;
      }
    }
    if (missingInc) {
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: '未含关键词',
        isAllowedCollection: false,
      ));
      continue;
    }

    String? hitExc;
    for (final kw in sub.excludeKeywords) {
      if (_matchesKeywordToken(item.title, kw)) {
        hitExc = kw.trim();
        break;
      }
    }
    if (hitExc != null) {
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: '命中排除词「$hitExc」',
        isAllowedCollection: false,
      ));
      continue;
    }

    if (isColl) {
      rawEval.add((
        item: item,
        ep: null,
        skipReason: null,
        isAllowedCollection: true,
      ));
    } else {
      final existing = bestSingleByEp[ep!];
      if (existing == null ||
          _compareCandidateQuality(
                item,
                existing,
                sub.preferredResolution,
                sub.subtitleMode,
              ) <
              0) {
        bestSingleByEp[ep] = item;
      }
      rawEval.add((
        item: item,
        ep: ep,
        skipReason: null,
        isAllowedCollection: false,
      ));
    }
  }

  final winningHashes = {
    for (final w in bestSingleByEp.values) w.infoHash.trim().toLowerCase(),
  };

  return [
    for (final r in rawEval)
      if (r.skipReason != null)
        AutoChasePreviewItem(
          item: r.item,
          parsedEpisode: r.ep,
          willDownload: false,
          statusLabel: r.skipReason!,
        )
      else if (r.isAllowedCollection)
        AutoChasePreviewItem(
          item: r.item,
          parsedEpisode: null,
          willDownload: true,
          statusLabel: '命中 · 将自动下载合集',
        )
      else if (winningHashes.contains(r.item.infoHash.trim().toLowerCase()))
        AutoChasePreviewItem(
          item: r.item,
          parsedEpisode: r.ep,
          willDownload: true,
          statusLabel: '命中 · 将自动下载',
        )
      else
        AutoChasePreviewItem(
          item: r.item,
          parsedEpisode: r.ep,
          willDownload: false,
          statusLabel: '同集已有更优版本',
        ),
  ];
}

List<AutoChaseMatchedEpisode> matchAutoChaseCandidates({
  required AutoChaseSubscription sub,
  required List<MagnetSearchItem> searchItems,
}) {
  final evaluated = evaluateAutoChasePreview(sub: sub, items: searchItems);
  final seenHashes = <String>{};
  final out = <AutoChaseMatchedEpisode>[];
  for (final e in evaluated) {
    if (!e.willDownload) continue;
    final h = e.item.infoHash.trim().toLowerCase();
    if (h.isNotEmpty && !seenHashes.add(h)) continue;
    out.add(
      AutoChaseMatchedEpisode(episodeNo: e.parsedEpisode, item: e.item),
    );
  }
  out.sort((a, b) {
    if (a.episodeNo == null && b.episodeNo == null) return 0;
    if (a.episodeNo == null) return 1;
    if (b.episodeNo == null) return -1;
    return a.episodeNo!.compareTo(b.episodeNo!);
  });
  return out;
}

// ---------------------------------------------------------------------------
// Built-in Zero-Deployment Auto-Chase Service
// ---------------------------------------------------------------------------

class AutoChaseService extends ChangeNotifier {
  AutoChaseService._();

  static final AutoChaseService instance = AutoChaseService._();
  static const String _storeFileName = 'auto_chase_subscriptions_v1.json';
  static const Duration _autoCheckMinInterval = Duration(minutes: 30);

  final List<AutoChaseSubscription> _subscriptions = [];
  bool _loaded = false;
  bool _autoCheckOnLaunch = true;
  DateTime? _lastAutoCheckAt;
  bool _checkingAll = false;
  final Set<String> _checkingIds = {};
  bool _launchCheckTriggered = false;

  List<AutoChaseSubscription> get subscriptions =>
      List.unmodifiable(_subscriptions);
  bool get autoCheckOnLaunch => _autoCheckOnLaunch;
  DateTime? get lastAutoCheckAt => _lastAutoCheckAt;
  bool get checkingAll => _checkingAll;
  bool isChecking(String id) => _checkingIds.contains(id);

  Future<File> _storeFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, _storeFileName));
  }

  Future<void> load() async {
    if (_loaded) return;
    try {
      final file = await _storeFile();
      if (await file.exists()) {
        final raw = await file.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _autoCheckOnLaunch = decoded['autoCheckOnLaunch'] as bool? ?? true;
          _lastAutoCheckAt = DateTime.tryParse(
            decoded['lastAutoCheckAt']?.toString() ?? '',
          );
          final list = decoded['subscriptions'];
          if (list is List) {
            _subscriptions
              ..clear()
              ..addAll(
                list.whereType<Map>().map(
                  (m) => AutoChaseSubscription.fromJson(
                    Map<String, dynamic>.from(m),
                  ),
                ),
              );
          }
        }
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> _persist() async {
    try {
      final file = await _storeFile();
      await file.parent.create(recursive: true);
      final payload = {
        'version': 1,
        'autoCheckOnLaunch': _autoCheckOnLaunch,
        if (_lastAutoCheckAt != null)
          'lastAutoCheckAt': _lastAutoCheckAt!.toIso8601String(),
        'subscriptions': [for (final s in _subscriptions) s.toJson()],
      };
      await file.writeAsString(jsonEncode(payload));
    } catch (_) {}
  }

  Future<void> setAutoCheckOnLaunch(bool value) async {
    await load();
    if (_autoCheckOnLaunch == value) return;
    _autoCheckOnLaunch = value;
    notifyListeners();
    await _persist();
  }

  AutoChaseSubscription? findBySubject({
    required int subjectId,
    String? title,
  }) {
    for (final s in _subscriptions) {
      if (subjectId > 0 && s.subjectId == subjectId) return s;
    }
    if (title != null && title.trim().isNotEmpty) {
      final norm = title.trim().toLowerCase();
      for (final s in _subscriptions) {
        if (s.title.trim().toLowerCase() == norm) return s;
      }
    }
    return null;
  }

  Future<AutoChaseSubscription> upsertSubscription(
    AutoChaseSubscription sub,
  ) async {
    await load();
    final idx = _subscriptions.indexWhere(
      (s) =>
          s.id == sub.id ||
          (sub.subjectId > 0 && s.subjectId == sub.subjectId),
    );
    if (idx >= 0) {
      final existing = _subscriptions[idx];
      final updated = sub.copyWith(
        downloadedEpisodes: {
          ...existing.downloadedEpisodes,
          ...sub.downloadedEpisodes,
        },
        downloadedHashes: {
          ...existing.downloadedHashes,
          ...sub.downloadedHashes.map((h) => h.toLowerCase()),
        },
      );
      _subscriptions[idx] = AutoChaseSubscription(
        id: existing.id,
        subjectId: updated.subjectId,
        title: updated.title,
        originalTitle: updated.originalTitle,
        coverUrl: updated.coverUrl.isNotEmpty
            ? updated.coverUrl
            : existing.coverUrl,
        airDate: updated.airDate,
        airWeekday: updated.airWeekday ?? existing.airWeekday,
        totalEps: updated.totalEps,
        season: updated.season,
        subgroup: updated.subgroup,
        rssUrl: updated.rssUrl.isNotEmpty ? updated.rssUrl : existing.rssUrl,
        sourceType: updated.sourceType,
        mikanBangumiId: updated.mikanBangumiId.isNotEmpty
            ? updated.mikanBangumiId
            : existing.mikanBangumiId,
        mikanSubgroupId: updated.mikanSubgroupId.isNotEmpty
            ? updated.mikanSubgroupId
            : existing.mikanSubgroupId,
        subtitleMode: updated.subtitleMode,
        preferredResolution: updated.preferredResolution,
        singleEpisodeOnly: updated.singleEpisodeOnly,
        includeKeywords: updated.includeKeywords,
        excludeKeywords: updated.excludeKeywords,
        episodeOffset: updated.episodeOffset,
        startAfterEpisode: updated.startAfterEpisode,
        downloadedEpisodes: updated.downloadedEpisodes,
        downloadedHashes: updated.downloadedHashes,
        skippedEpisodes: updated.skippedEpisodes,
        skippedHashes: updated.skippedHashes,
        enabled: updated.enabled,
        lastCheckedAt: updated.lastCheckedAt ?? existing.lastCheckedAt,
        lastStatus: updated.lastStatus.isNotEmpty
            ? updated.lastStatus
            : existing.lastStatus,
        createdAt: existing.createdAt,
      );
      notifyListeners();
      await _persist();
      return _subscriptions[idx];
    }

    _subscriptions.insert(0, sub);
    notifyListeners();
    await _persist();
    return sub;
  }

  Future<void> setEnabled(String id, bool enabled) async {
    await load();
    final idx = _subscriptions.indexWhere((s) => s.id == id);
    if (idx < 0) return;
    _subscriptions[idx] = _subscriptions[idx].copyWith(enabled: enabled);
    notifyListeners();
    await _persist();
  }

  Future<void> deleteSubscription(String id) async {
    await load();
    _subscriptions.removeWhere((s) => s.id == id);
    _checkingIds.remove(id);
    notifyListeners();
    await _persist();
  }

  void _updateLocal(String id, AutoChaseSubscription Function(AutoChaseSubscription) fn) {
    final idx = _subscriptions.indexWhere((s) => s.id == id);
    if (idx < 0) return;
    _subscriptions[idx] = fn(_subscriptions[idx]);
    notifyListeners();
  }

  Future<List<AutoChaseSubgroupOption>> discoverSubgroups({
    required String title,
    String originalTitle = '',
    bool nsfwMode = false,
  }) async {
    final settings = MagnetOfflineSettingsService.instance;
    await settings.load();
    final queries = <String>[
      title.trim(),
      if (originalTitle.trim().isNotEmpty &&
          originalTitle.trim().toLowerCase() != title.trim().toLowerCase())
        originalTitle.trim(),
    ];
    final resp = await MagnetSearchService.instance.searchMultiple(
      queries: queries,
      nsfwMode: nsfwMode,
      enabledSources: settings.config.enabledSources,
    );
    return extractAutoChaseSubgroups(resp.items);
  }

  Future<AutoChaseCheckReport> submitSelectedItems(
    String id,
    List<AutoChaseMatchedEpisode> selected, {
    Future<void> Function()? onOrganizeCompleted,
  }) async {
    await load();
    final idx = _subscriptions.indexWhere((s) => s.id == id);
    if (idx < 0 || selected.isEmpty) {
      return const AutoChaseCheckReport();
    }
    if (!_checkingIds.add(id)) {
      return const AutoChaseCheckReport();
    }
    notifyListeners();

    var submitted = 0;
    var completed = 0;
    var skippedCooldown = false;
    final errors = <String>[];

    try {
      final settings = MagnetOfflineSettingsService.instance;
      await settings.load();
      final cfg = settings.config;

      if (!cfg.isActiveChannelConfigured) {
        final msg = '尚未配置 115 / 网盘离线通道';
        _updateLocal(
          id,
          (s) => s.copyWith(lastCheckedAt: DateTime.now(), lastStatus: msg),
        );
        await _persist();
        return AutoChaseCheckReport(checkedCount: 1, errors: [msg]);
      }

      final limiter = Native115RateLimiter.instance;
      for (var i = 0; i < selected.length; i++) {
        if (limiter.isCoolingDown) {
          skippedCooldown = true;
          final mins = (limiter.remainingCooldown.inSeconds / 60)
              .ceil()
              .clamp(1, 60);
          errors.add('触发 115 风控冷却，暂停剩余提交（约 $mins 分钟后恢复）');
          break;
        }
        final m = selected[i];
        final latestSub = _subscriptions.firstWhere((s) => s.id == id);
        final task = await MagnetOfflineOrganizer.instance.submitAndOrganize(
          config: cfg,
          subjectId: latestSub.subjectId,
          animeTitle: latestSub.title,
          originalTitle: latestSub.originalTitle,
          airDate: latestSub.airDate.isEmpty ? null : latestSub.airDate,
          mediaKind: OfflineMediaKind.tv,
          totalEps: latestSub.totalEps > 0 ? latestSub.totalEps : null,
          season: latestSub.season,
          magnetUri: m.item.magnetUri,
          infoHash: m.item.infoHash,
          magnetTitle: m.item.title,
          subgroup: m.item.subgroup.isNotEmpty
              ? m.item.subgroup
              : latestSub.subgroup,
          resolution: m.item.resolution,
          onOrganizeCompleted: onOrganizeCompleted,
        );

        final epLabel = m.episodeNo != null
            ? '第 ${m.episodeNo!.toString().padLeft(2, '0')} 集'
            : '合集';
        if (task.status == OfflineQueueStatus.completed ||
            task.status == OfflineQueueStatus.downloading) {
          submitted++;
          if (task.status == OfflineQueueStatus.completed) completed++;
          _updateLocal(
            id,
            (s) => s.copyWith(
              downloadedEpisodes: m.episodeNo != null
                  ? {...s.downloadedEpisodes, m.episodeNo!}
                  : s.downloadedEpisodes,
              downloadedHashes: {
                ...s.downloadedHashes,
                m.item.infoHash.toLowerCase(),
              },
              lastCheckedAt: DateTime.now(),
              lastStatus: task.status == OfflineQueueStatus.completed
                  ? '已自动入库$epLabel'
                  : '已推送离线$epLabel（队列整理中）',
            ),
          );
          await _persist();
        } else {
          final err = '$epLabel失败：${task.statusMessage}';
          errors.add(err);
          _updateLocal(
            id,
            (s) => s.copyWith(lastCheckedAt: DateTime.now(), lastStatus: err),
          );
          await _persist();
          if (limiter.isCoolingDown) {
            skippedCooldown = true;
            break;
          }
        }
        if (i + 1 < selected.length) {
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }
    } finally {
      _checkingIds.remove(id);
      notifyListeners();
    }

    return AutoChaseCheckReport(
      checkedCount: 1,
      submittedCount: submitted,
      completedCount: completed,
      skippedCooldown: skippedCooldown,
      errors: errors,
    );
  }

  Future<AutoChaseCheckReport> checkSubscription(
    String id, {
    int maxSubmit = 6,
    Future<void> Function()? onOrganizeCompleted,
  }) async {
    await load();
    final idx = _subscriptions.indexWhere((s) => s.id == id);
    if (idx < 0) {
      return const AutoChaseCheckReport(errors: ['订阅不存在']);
    }
    if (!_checkingIds.add(id)) {
      return const AutoChaseCheckReport();
    }
    notifyListeners();

    var submitted = 0;
    var completed = 0;
    var skippedCooldown = false;
    final errors = <String>[];

    try {
      final settings = MagnetOfflineSettingsService.instance;
      await settings.load();
      final cfg = settings.config;

      if (!cfg.isActiveChannelConfigured) {
        final msg = '尚未配置 115 / 网盘离线通道';
        _updateLocal(
          id,
          (s) => s.copyWith(lastCheckedAt: DateTime.now(), lastStatus: msg),
        );
        await _persist();
        return AutoChaseCheckReport(checkedCount: 1, errors: [msg]);
      }

      final limiter = Native115RateLimiter.instance;
      if (limiter.isCoolingDown) {
        final mins = (limiter.remainingCooldown.inSeconds / 60)
            .ceil()
            .clamp(1, 60);
        final msg = '115 风控冷却中，约 $mins 分钟后恢复';
        _updateLocal(
          id,
          (s) => s.copyWith(lastCheckedAt: DateTime.now(), lastStatus: msg),
        );
        await _persist();
        return AutoChaseCheckReport(
          checkedCount: 1,
          skippedCooldown: true,
          errors: [msg],
        );
      }

      final currentSub = _subscriptions.firstWhere((s) => s.id == id);

      // Zero 115 API cost: poll dedicated Mikanani RSS (preferred) or fallback search.
      final List<MagnetSearchItem> feedItems;
      if (currentSub.rssUrl.trim().isNotEmpty) {
        feedItems = await MikanDirectSource.instance.fetchFeedItems(
          rssUrl: currentSub.rssUrl,
          sourceType: currentSub.sourceType,
          customMirrorHost: cfg.mikanMirrorHost,
          fallbackSubgroup: currentSub.subgroup,
        );
      } else {
        final queries = <String>[
          currentSub.title.trim(),
          if (currentSub.originalTitle.trim().isNotEmpty &&
              currentSub.originalTitle.trim().toLowerCase() !=
                  currentSub.title.trim().toLowerCase())
            currentSub.originalTitle.trim(),
        ];
        final resp = await MagnetSearchService.instance.searchMultiple(
          queries: queries,
          nsfwMode: false,
          enabledSources: cfg.enabledSources,
        );
        feedItems = resp.items;
      }

      final matches = matchAutoChaseCandidates(
        sub: currentSub,
        searchItems: feedItems,
      );

      if (matches.isEmpty) {
        _updateLocal(
          id,
          (s) => s.copyWith(
            lastCheckedAt: DateTime.now(),
            lastStatus: '已是最新，暂无新剧集',
          ),
        );
        await _persist();
        return const AutoChaseCheckReport(checkedCount: 1);
      }

      final batch = matches.take(maxSubmit).toList();
      for (var i = 0; i < batch.length; i++) {
        if (limiter.isCoolingDown) {
          skippedCooldown = true;
          final mins = (limiter.remainingCooldown.inSeconds / 60)
              .ceil()
              .clamp(1, 60);
          errors.add('触发 115 风控冷却，暂停剩余提交（约 $mins 分钟后恢复）');
          break;
        }

        final m = batch[i];
        final latestSub = _subscriptions.firstWhere((s) => s.id == id);
        final task = await MagnetOfflineOrganizer.instance.submitAndOrganize(
          config: cfg,
          subjectId: latestSub.subjectId,
          animeTitle: latestSub.title,
          originalTitle: latestSub.originalTitle,
          airDate: latestSub.airDate.isEmpty ? null : latestSub.airDate,
          mediaKind: OfflineMediaKind.tv,
          totalEps: latestSub.totalEps > 0 ? latestSub.totalEps : null,
          season: latestSub.season,
          magnetUri: m.item.magnetUri,
          infoHash: m.item.infoHash,
          magnetTitle: m.item.title,
          subgroup: m.item.subgroup.isNotEmpty
              ? m.item.subgroup
              : latestSub.subgroup,
          resolution: m.item.resolution,
          onOrganizeCompleted: onOrganizeCompleted,
        );

        final epLabel = m.episodeNo != null
            ? '第 ${m.episodeNo!.toString().padLeft(2, '0')} 集'
            : '合集';
        if (task.status == OfflineQueueStatus.completed ||
            task.status == OfflineQueueStatus.downloading) {
          submitted++;
          if (task.status == OfflineQueueStatus.completed) {
            completed++;
          }
          _updateLocal(
            id,
            (s) => s.copyWith(
              downloadedEpisodes: m.episodeNo != null
                  ? {...s.downloadedEpisodes, m.episodeNo!}
                  : s.downloadedEpisodes,
              downloadedHashes: {
                ...s.downloadedHashes,
                m.item.infoHash.toLowerCase(),
              },
              lastCheckedAt: DateTime.now(),
              lastStatus: task.status == OfflineQueueStatus.completed
                  ? '已自动入库$epLabel'
                  : '已推送离线$epLabel（队列整理中）',
            ),
          );
          await _persist();
        } else {
          final err = '$epLabel失败：${task.statusMessage}';
          errors.add(err);
          _updateLocal(
            id,
            (s) => s.copyWith(lastCheckedAt: DateTime.now(), lastStatus: err),
          );
          await _persist();
          if (limiter.isCoolingDown) {
            skippedCooldown = true;
            break;
          }
        }

        if (i + 1 < batch.length) {
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }

      if (matches.length > batch.length && !skippedCooldown) {
        _updateLocal(
          id,
          (s) => s.copyWith(
            lastStatus:
                '${s.lastStatus}（另有 ${matches.length - batch.length} 集待下次检查）',
          ),
        );
        await _persist();
      }
    } catch (e) {
      final msg = '检查失败：${e.toString().replaceFirst('HttpException: ', '')}';
      errors.add(msg);
      _updateLocal(
        id,
        (s) => s.copyWith(lastCheckedAt: DateTime.now(), lastStatus: msg),
      );
      await _persist();
    } finally {
      _checkingIds.remove(id);
      notifyListeners();
    }

    return AutoChaseCheckReport(
      checkedCount: 1,
      submittedCount: submitted,
      completedCount: completed,
      skippedCooldown: skippedCooldown,
      errors: errors,
    );
  }

  Future<AutoChaseCheckReport> checkAllEnabled({
    bool autoTrigger = false,
    Future<void> Function()? onOrganizeCompleted,
  }) async {
    if (_checkingAll) return const AutoChaseCheckReport();
    await load();

    final settings = MagnetOfflineSettingsService.instance;
    await settings.load();
    final cfg = settings.config;

    final enabledSubs = _subscriptions.where((s) => s.enabled).toList();
    if (autoTrigger) {
      if (!_autoCheckOnLaunch) return const AutoChaseCheckReport();
      if (!cfg.isActiveChannelConfigured) return const AutoChaseCheckReport();
      if (enabledSubs.isEmpty) return const AutoChaseCheckReport();
      if (_lastAutoCheckAt != null &&
          DateTime.now().difference(_lastAutoCheckAt!) <
              _autoCheckMinInterval) {
        return const AutoChaseCheckReport();
      }
    }

    _checkingAll = true;
    notifyListeners();

    var checked = 0;
    var submitted = 0;
    var completed = 0;
    var skippedCooldown = false;
    final errors = <String>[];

    try {
      for (var i = 0; i < enabledSubs.length; i++) {
        final rep = await checkSubscription(
          enabledSubs[i].id,
          onOrganizeCompleted: onOrganizeCompleted,
        );
        checked += rep.checkedCount;
        submitted += rep.submittedCount;
        completed += rep.completedCount;
        errors.addAll(rep.errors);
        if (rep.skippedCooldown) {
          skippedCooldown = true;
          break;
        }
        if (i + 1 < enabledSubs.length) {
          await Future<void>.delayed(const Duration(milliseconds: 1200));
        }
      }
      _lastAutoCheckAt = DateTime.now();
      await _persist();
    } finally {
      _checkingAll = false;
      notifyListeners();
    }

    return AutoChaseCheckReport(
      checkedCount: checked,
      submittedCount: submitted,
      completedCount: completed,
      skippedCooldown: skippedCooldown,
      errors: errors,
    );
  }

  void maybeAutoCheckOnLaunch({
    Future<void> Function()? onOrganizeCompleted,
  }) {
    if (_launchCheckTriggered) return;
    _launchCheckTriggered = true;
    unawaited(() async {
      await Future<void>.delayed(const Duration(seconds: 3));
      await checkAllEnabled(
        autoTrigger: true,
        onOrganizeCompleted: onOrganizeCompleted,
      );
    }());
  }
}

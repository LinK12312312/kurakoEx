import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'bangumi_discovery_service.dart';
import 'cloud_offline_client.dart';
import 'magnet_offline_settings.dart';
import 'media_source.dart';

const Set<String> kVideoExtensions = {
  '.mkv',
  '.mp4',
  '.avi',
  '.mov',
  '.wmv',
  '.flv',
  '.ts',
  '.m2ts',
  '.webm',
  '.rmvb',
};

const Set<String> kSubtitleExtensions = {
  '.ass',
  '.ssa',
  '.srt',
  '.sup',
  '.vtt',
  '.sub',
  '.idx',
};

const Set<String> kFontArchiveExtensions = {
  '.zip',
  '.rar',
  '.7z',
  '.ttf',
  '.otf',
  '.ttc',
};

bool isVideoFileName(String name) =>
    kVideoExtensions.contains(p.extension(name).toLowerCase());

bool isSubtitleFileName(String name) =>
    kSubtitleExtensions.contains(p.extension(name).toLowerCase());

bool isFontOrArchiveFileName(String name) =>
    kFontArchiveExtensions.contains(p.extension(name).toLowerCase());

enum OfflineMediaKind {
  tv('TV 番剧'),
  movie('剧场版 / OVA');

  const OfflineMediaKind(this.label);
  final String label;

  static OfflineMediaKind fromName(String? name) => switch (name) {
    'movie' || 'ova' => OfflineMediaKind.movie,
    _ => OfflineMediaKind.tv,
  };
}

OfflineMediaKind detectMediaKind({
  required String title,
  String originalTitle = '',
  String? tags,
  String magnetTitle = '',
}) {
  if (tags != null && tags.trim().isNotEmpty) {
    final tagSet = tags
        .split(RegExp(r'[,，]'))
        .map((t) => t.trim().toLowerCase())
        .where((t) => t.isNotEmpty)
        .toSet();
    if (tagSet.contains('剧场版') ||
        tagSet.contains('电影') ||
        tagSet.contains('动画电影') ||
        tagSet.contains('movie') ||
        tagSet.contains('ova') ||
        tagSet.contains('oad')) {
      return OfflineMediaKind.movie;
    }
  }

  for (final raw in [title, originalTitle, magnetTitle]) {
    final s = raw.trim();
    if (s.isEmpty) continue;
    if (RegExp(
      r'剧场版|劇場版|\[Movie(?:\s*v\d+)?\]|\bmovie\b|\btheatrical\b|(?:^|[\s\[\(\._-])(OVA|OAD)(?:[\s\]\)\._-]|$)',
      caseSensitive: false,
    ).hasMatch(s)) {
      return OfflineMediaKind.movie;
    }
  }
  return OfflineMediaKind.tv;
}

String sanitizeCloudFolderName(String raw, {bool stripYearAndIds = true}) {
  var name = raw.trim();
  if (stripYearAndIds) {
    name = name
        .replaceAll(RegExp(r'\s*\[tmdbid=\d+\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s*[\(\[（](19|20)\d{2}[\)\]）]\s*$'), '')
        .trim();
  }
  name = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (name.isEmpty) return 'Untitled';
  return name;
}

const Map<String, int> _chineseSeasonDigits = {
  '一': 1,
  '二': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
  '十': 10,
};

const Map<String, int> _romanSeasonDigits = {
  'II': 2,
  'III': 3,
  'IV': 4,
  'V': 5,
  'Ⅱ': 2,
  'Ⅲ': 3,
  'Ⅳ': 4,
  'Ⅴ': 5,
};

int? _parseChineseSeasonNumber(String token) {
  final t = token.trim();
  if (t.isEmpty) return null;
  final direct = int.tryParse(t);
  if (direct != null && direct >= 1) return direct;
  final single = _chineseSeasonDigits[t];
  if (single != null) return single;
  if (t.length == 2 && t.startsWith('十')) {
    final ones = _chineseSeasonDigits[t[1]];
    if (ones != null && ones >= 1 && ones <= 9) return 10 + ones;
  }
  if (t.length == 2 && t.endsWith('十')) {
    final tens = _chineseSeasonDigits[t[0]];
    if (tens != null && tens >= 2 && tens <= 9) return tens * 10;
  }
  if (t.length == 3 && t[1] == '十') {
    final tens = _chineseSeasonDigits[t[0]];
    final ones = _chineseSeasonDigits[t[2]];
    if (tens != null &&
        tens >= 2 &&
        tens <= 9 &&
        ones != null &&
        ones >= 1 &&
        ones <= 9) {
      return tens * 10 + ones;
    }
  }
  return null;
}

int detectSeasonFromTitles(String title, [String originalTitle = '']) {
  for (final raw in [title, originalTitle]) {
    final s = raw.trim();
    if (s.isEmpty) continue;

    final zhMatch = RegExp(r'第\s*([一二三四五六七八九十\d]+)\s*[季期部]').firstMatch(s);
    if (zhMatch != null) {
      final n = _parseChineseSeasonNumber(zhMatch.group(1)!);
      if (n != null && n >= 1) return n.clamp(1, 99);
    }

    final seasonMatch = RegExp(
      r'Season\s*(\d{1,2})',
      caseSensitive: false,
    ).firstMatch(s);
    if (seasonMatch != null) {
      final n = int.tryParse(seasonMatch.group(1)!);
      if (n != null && n >= 1) return n.clamp(1, 99);
    }

    final ordinalMatch = RegExp(
      r'(\d{1,2})(?:st|nd|rd|th)\s*Season',
      caseSensitive: false,
    ).firstMatch(s);
    if (ordinalMatch != null) {
      final n = int.tryParse(ordinalMatch.group(1)!);
      if (n != null && n >= 1) return n.clamp(1, 99);
    }

    final shortMatch = RegExp(
      r'\bS(\d{1,2})\b',
      caseSensitive: false,
    ).firstMatch(s);
    if (shortMatch != null) {
      final n = int.tryParse(shortMatch.group(1)!);
      if (n != null && n >= 1) return n.clamp(1, 99);
    }

    final romanMatch = RegExp(r'\s+(II|III|IV|V|Ⅱ|Ⅲ|Ⅳ|Ⅴ)\s*$').firstMatch(s);
    if (romanMatch != null) {
      final n = _romanSeasonDigits[romanMatch.group(1)!];
      if (n != null) return n;
    }
  }
  return 1;
}

({String year, String quarter}) parseAirDateMeta(String? airDate) {
  final s = (airDate ?? '').trim();
  if (s.isEmpty) return (year: '', quarter: '');
  final m = RegExp(r'^(\d{4})(?:[-/.](\d{1,2}))?').firstMatch(s);
  if (m == null) return (year: '', quarter: '');
  final year = m.group(1)!;
  final monthRaw = m.group(2);
  if (monthRaw == null) return (year: year, quarter: '');
  final month = int.tryParse(monthRaw);
  if (month == null || month < 1 || month > 12) {
    return (year: year, quarter: '');
  }
  final qMonth = switch (month) {
    <= 3 => '01',
    <= 6 => '04',
    <= 9 => '07',
    _ => '10',
  };
  return (year: year, quarter: '$year-$qMonth');
}

String renderFolderNameTemplate({
  required String template,
  required String title,
  String originalTitle = '',
  required int season,
  String year = '',
  String quarter = '',
  String subgroup = '',
  String resolution = '',
  int maxSegmentLength = 100,
}) {
  final seasonStr = '$season';
  final seasonFmt = season.toString().padLeft(2, '0');
  final rawTemplate = template.trim().isEmpty ? r'${title}' : template.trim();
  final rawSegments = rawTemplate.replaceAll('\\', '/').split('/');
  final segments = <String>[];

  for (final rawSeg in rawSegments) {
    var seg = rawSeg
        .replaceAll(r'${title}', title)
        .replaceAll(r'${anime_name}', title)
        .replaceAll(r'${originalTitle}', originalTitle.trim())
        .replaceAll(r'${year}', year.trim())
        .replaceAll(r'${quarter}', quarter.trim())
        .replaceAll(r'${season}', seasonStr)
        .replaceAll(r'${seasonFormat}', seasonFmt)
        .replaceAll(r'${subgroup}', subgroup.trim())
        .replaceAll(r'${resolution}', resolution.trim());

    seg = seg
        .replaceAll(RegExp(r'\[\s*\]'), '')
        .replaceAll(RegExp(r'\(\s*\)'), '')
        .replaceAll(RegExp(r'（\s*）'), '')
        .replaceAll(RegExp(r'【\s*】'), '')
        .replaceAll(RegExp(r'[\\:*?"<>|]'), ' ')
        .replaceAll(RegExp(r'\s+-\s+-\s+'), ' - ')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .replaceAll(RegExp(r'^[\s\-—·\.]+|[\s\-—·\.]+$'), '')
        .trim();
    if (seg.isEmpty || seg == '.' || seg == '..') continue;
    if (seg.length > maxSegmentLength) {
      seg = seg.substring(0, maxSegmentLength).replaceAll(RegExp(r'[\.\s]+$'), '');
    }
    if (seg.isNotEmpty) segments.add(seg);
  }

  return segments.isEmpty ? title : segments.join('/');
}

@visibleForTesting
String cloudMountRootOf(String path) => cloudMountRootPath(path);

@visibleForTesting
Future<bool> addOfflineDownloadWithDuplicateRetry({
  required CloudOfflineClient client,
  required String magnetUri,
  required String toFolder,
  required String infoHash,
  Duration retryDelay = const Duration(milliseconds: 600),
  void Function(String statusMessage)? onDuplicateClearing,
}) async {
  try {
    await client.addOfflineDownload(magnetUri: magnetUri, toFolder: toFolder);
    return false;
  } catch (e) {
    final normalizedHash = infoHash.trim().toLowerCase();
    if (!isDuplicateOfflineTaskError(e) || normalizedHash.isEmpty) {
      rethrow;
    }
    onDuplicateClearing?.call('检测到 115 已有同名旧离线记录，正在清理旧记录并重新提交...');
    await client.removeOfflineTasks(
      path: cloudMountRootOf(toFolder),
      infoHashes: [normalizedHash],
      deleteFiles: false,
    );
    if (retryDelay > Duration.zero) {
      await Future<void>.delayed(retryDelay);
    }
    await client.addOfflineDownload(magnetUri: magnetUri, toFolder: toFolder);
    return true;
  }
}

@visibleForTesting
bool shouldSkipScanDirectory(String dirName, MagnetOfflineConfig config) {
  if (!config.stripExtrasAndAds) return false;
  final name = dirName.trim();
  if (name.isEmpty) return false;
  // Never skip Fonts/Subs because some releases place .sc/.tc .ass subtitles there.
  if (RegExp(
    r'^(scans?|cds?|bk|booklets?|menus?|artwork|artbooks?)$',
    caseSensitive: false,
  ).hasMatch(name)) {
    return true;
  }
  if (!config.keepSpAndOva &&
      RegExp(
        r'^(extras?|sps?|specials?|bonus|ova|oad)$',
        caseSensitive: false,
      ).hasMatch(name)) {
    return true;
  }
  return false;
}

bool _matchesExcludeKeyword(String fileName, String cleanKw) {
  if (RegExp(r'^[a-z0-9]+$').hasMatch(cleanKw)) {
    return RegExp(
      '(?<![a-z0-9])${RegExp.escape(cleanKw)}(?:\\d+)?(?![a-z])',
      caseSensitive: false,
    ).hasMatch(fileName);
  }
  return fileName.toLowerCase().contains(cleanKw);
}

@visibleForTesting
String? shouldStripCloudFile(CloudFileEntry file, MagnetOfflineConfig config) {
  if (file.isDirectory) return null;
  final name = file.name;
  final isVideo = isVideoFileName(name);
  final isSub = isSubtitleFileName(name);
  final isFont = isFontOrArchiveFileName(name);

  if (config.keepOnlyVideoAndSubtitle && !isVideo && !isSub) {
    if (config.keepFontArchives && isFont) {
      return null;
    }
    return '非视频/字幕文件';
  }

  if (config.stripExtrasAndAds) {
    final normalizedPath = MagnetOfflineConfig.normalizeCloudPath(file.fullPath);
    final segments = normalizedPath.split('/');
    final parentSegments = segments.length > 2
        ? segments.sublist(1, segments.length - 1)
        : const <String>[];
    final isInBonusFolder = parentSegments.any(
      (seg) => RegExp(
        r'^(sps?|specials?|extras?|bonus|ova|oad)$',
        caseSensitive: false,
      ).hasMatch(seg.trim()),
    );
    if (!config.keepSpAndOva && isInBonusFolder) {
      return '非正片目录（SP/OVA/特典）';
    }

    final isSpOva = RegExp(
      r'(?:^|[\s\[\(\._-])(SP\d*|OVA\d*|OAD\d*|Special)(?:[\s\]\)\._-]|$)',
      caseSensitive: false,
    ).hasMatch(name);
    if (!config.keepSpAndOva && isSpOva) {
      return '非正片（SP/OVA）';
    }
    if (RegExp(
      r'[\[\(【（]\s*(?:IV|Interview|CM\d*|PV\d*|NCOP\d*|NCED\d*|Menu\d*|Preview\d*)\s*[\]\)】）]|\bInterview\b',
      caseSensitive: false,
    ).hasMatch(name)) {
      return '非正片/访谈特典';
    }
    for (final kw in config.excludeKeywords) {
      final cleanKw = kw.trim().toLowerCase();
      if (cleanKw.isEmpty) continue;
      if (cleanKw == 'fonts' && (isSub || (config.keepFontArchives && isFont))) {
        continue;
      }
      final hitFolder =
          !isSub && parentSegments.any((seg) => seg.trim().toLowerCase() == cleanKw);
      if (hitFolder || _matchesExcludeKeyword(name, cleanKw)) {
        return '命中排除词「$kw」';
      }
    }
  }

  // IMPORTANT: minVideoSizeMb ONLY applies to video files — NEVER drop small
  // external subtitles (.ass/.srt/.ssa).
  if (isVideo && config.minVideoSizeMb > 0) {
    final minBytes = config.minVideoSizeMb * 1024 * 1024;
    if (file.size > 0 && file.size < minBytes) {
      return '视频小于 ${config.minVideoSizeMb} MB';
    }
  }

  if (config.skipHalfEpisodes && isVideo) {
    if (RegExp(r'(?:E\d+\.5|\[\d+\.5\]|\s\d+\.5(?:\s|$|\[))').hasMatch(name)) {
      return '总集篇（.5 集）';
    }
  }

  return null;
}

int? extractEpisodeNumberFromFileName(String fileName) {
  final stem = p.basenameWithoutExtension(fileName);
  // Strip resolution / codec / bit-depth / audio / year / CRC noise using
  // non-alphanumeric boundaries (so `_` in `[Ma10p_1080p]` does not block).
  final cleaned = stem
      .replaceAll(
        RegExp(
          r'(?<![a-zA-Z0-9])(?:2160|1080|720|480)[pP](?![a-zA-Z0-9])',
        ),
        ' ',
      )
      .replaceAll(
        RegExp(
          r'(?<![a-zA-Z0-9])(?:x264|x265|H\.?264|H\.?265|HEVC|AVC|Ma10p|10-?bit|8-?bit|HDR10\+?|DDP\d(?:\.\d)?|AC3|LPCM|PCM|AAC|FLAC|BDRip|BDRemux|WebRip|WEB-DL|(?:5|7|2)\.1|2\.0)(?![a-zA-Z0-9])',
          caseSensitive: false,
        ),
        ' ',
      )
      .replaceAll(RegExp(r'[\(\[（](?:19|20)\d{2}[\)\]）]'), ' ')
      .replaceAll(RegExp(r'\[[0-9A-Fa-f]{8}\]'), ' ')
      .replaceAll(
        RegExp(
          r'\.(?:jpsc|jptc|scjp|tcjp|sc|tc|chs|cht|jpn|jap|eng|gb|big5|zh-cn|zh-tw|zh)(?:[&_-][a-z]+)?$',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(RegExp(r'\s{2,}'), ' ')
      .trim();

  // Do not mis-classify half episodes (e.g. S01E01.5) as episode 1.
  if (RegExp(
    r'(?:[Ss]\d{1,2}[Ee]\d{1,3}|[Ee][Pp]\d{1,3}|\[\d{1,3}|-\s*\d{1,3}|(?:^|\s)\d{2,3})\.5(?:\s|\]|\)|$)',
  ).hasMatch(cleaned)) {
    return null;
  }

  for (final re in [
    RegExp(r'[Ss]\d{1,2}[Ee](\d{1,3})(?!\.\d)'),
    RegExp(r'[Ee][Pp](\d{1,3})(?!\.\d)'),
    RegExp(r'第\s*(\d{1,3})(?!\.\d)\s*[话集話]'),
    RegExp(r'\[(\d{1,3})(?!\.\d)(?:v\d)?\]'),
    RegExp(r'-\s*(\d{1,3})(?!\.\d)(?:v\d)?(?:\s|\[|\(|$)'),
  ]) {
    final m = re.firstMatch(cleaned);
    if (m != null) {
      final n = int.tryParse(m.group(1)!);
      if (n != null && n >= 0 && n <= 999) return n;
    }
  }

  final fallback = RegExp(
    r'(?:(?<=^)|(?<=[\s._]))(\d{2,3})(?!\.\d)(?:v\d)?(?=$|[\s._\[])',
  ).allMatches(cleaned).lastOrNull;
  if (fallback != null) {
    final n = int.tryParse(fallback.group(1)!);
    if (n != null && n >= 0 && n <= 999) return n;
  }
  return null;
}

@visibleForTesting
String extractSubtitleLanguageSuffix(String fileName) {
  final stem = p.basenameWithoutExtension(fileName);
  final m = RegExp(
    r'\.((?:jpsc|jptc|scjp|tcjp|sc|tc|chs|cht|gb|big5|jpn|jap|eng|zh-cn|zh-tw|zh)(?:(?:&|_|-)(?:jpn|jap|eng|chs|cht|sc|tc))?)$',
    caseSensitive: false,
  ).firstMatch(stem);
  if (m != null) {
    final raw = m.group(1)!.toLowerCase();
    return switch (raw) {
      'jpsc' || 'scjp' || 'chs&jpn' || 'chs_jpn' || 'chs-jpn' || 'sc_jpn' || 'sc-jpn' =>
        '.sc&jpn',
      'jptc' || 'tcjp' || 'cht&jpn' || 'cht_jpn' || 'cht-jpn' || 'tc_jpn' || 'tc-jpn' =>
        '.tc&jpn',
      'chs' || 'gb' => '.sc',
      'cht' || 'big5' => '.tc',
      _ => '.$raw',
    };
  }
  final lower = stem.toLowerCase();
  if (lower.contains('简繁')) return '.sc&tc';
  if (lower.contains('chs&jpn') ||
      lower.contains('chs_jpn') ||
      lower.contains('scjp') ||
      lower.contains('jpsc') ||
      lower.contains('简日')) {
    return '.sc&jpn';
  }
  if (lower.contains('cht&jpn') ||
      lower.contains('cht_jpn') ||
      lower.contains('tcjp') ||
      lower.contains('jptc') ||
      lower.contains('繁日')) {
    return '.tc&jpn';
  }
  if (lower.contains('简中') ||
      lower.contains('简体') ||
      RegExp(r'(?:^|[\.\[\(_\-\s])(?:sc|chs)(?:[\.\]\)_\-\s]|$)').hasMatch(lower)) {
    return '.sc';
  }
  if (lower.contains('繁中') ||
      lower.contains('繁体') ||
      RegExp(r'(?:^|[\.\[\(_\-\s])(?:tc|cht)(?:[\.\]\)_\-\s]|$)').hasMatch(lower)) {
    return '.tc';
  }
  return '';
}

String _applyRenameTemplate({
  required String template,
  required String title,
  required String originalTitle,
  required String year,
  required String quarter,
  required int season,
  required int? episode,
  required String subgroup,
  required String resolution,
}) {
  final seasonStr = '$season';
  final seasonFmt = season.toString().padLeft(2, '0');
  final epStr = episode == null ? '' : '$episode';
  final epFmt = episode == null ? '' : episode.toString().padLeft(2, '0');

  var out = template
      .replaceAll(r'${title}', title)
      .replaceAll(r'${anime_name}', title)
      .replaceAll(r'${originalTitle}', originalTitle.trim())
      .replaceAll(r'${year}', year.trim())
      .replaceAll(r'${quarter}', quarter.trim())
      .replaceAll(r'${season}', seasonStr)
      .replaceAll(r'${seasonFormat}', seasonFmt)
      .replaceAll(r'${episode}', epStr)
      .replaceAll(r'${episodeFormat}', epFmt)
      .replaceAll(r'${subgroup}', subgroup.trim())
      .replaceAll(r'${resolution}', resolution.trim());

  // Clean up empty brackets and stray separators when optional variables are blank.
  out = out
      .replaceAll(RegExp(r'\[\s*\]'), '')
      .replaceAll(RegExp(r'\(\s*\)'), '')
      .replaceAll(RegExp(r'（\s*）'), '')
      .replaceAll(RegExp(r'【\s*】'), '')
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ')
      .replaceAll(RegExp(r'\s+-\s+-\s+'), ' - ')
      .replaceAll(RegExp(r'\s{2,}'), ' ')
      .replaceAll(RegExp(r'^[\s\-—·]+|[\s\-—·]+$'), '')
      .trim();
  return out;
}

String renderRenameTemplate({
  required String template,
  required String title,
  String originalTitle = '',
  String year = '',
  String quarter = '',
  required int season,
  required int? episode,
  required String subgroup,
  required String resolution,
  required int maxLength,
}) {
  var safeTitle = title;
  var safeOrig = originalTitle.trim();
  var out = _applyRenameTemplate(
    template: template,
    title: safeTitle,
    originalTitle: safeOrig,
    year: year,
    quarter: quarter,
    season: season,
    episode: episode,
    subgroup: subgroup,
    resolution: resolution,
  );

  // When exceeding maxLength, shrink title/originalTitle first so trailing
  // episode markers like S01E01 are never chopped off.
  if (out.length > maxLength && maxLength > 0) {
    final excess = out.length - maxLength;
    if (template.contains(r'${originalTitle}') && safeOrig.isNotEmpty) {
      final targetOrigLen = (safeOrig.length - excess).clamp(0, safeOrig.length);
      safeOrig = safeOrig.substring(0, targetOrigLen).trim();
      out = _applyRenameTemplate(
        template: template,
        title: safeTitle,
        originalTitle: safeOrig,
        year: year,
        quarter: quarter,
        season: season,
        episode: episode,
        subgroup: subgroup,
        resolution: resolution,
      );
    }
    if (out.length > maxLength &&
        (template.contains(r'${title}') || template.contains(r'${anime_name}')) &&
        safeTitle.isNotEmpty) {
      final remExcess = out.length - maxLength;
      final targetTitleLen = (safeTitle.length - remExcess).clamp(1, safeTitle.length);
      safeTitle = safeTitle.substring(0, targetTitleLen).trim();
      out = _applyRenameTemplate(
        template: template,
        title: safeTitle,
        originalTitle: safeOrig,
        year: year,
        quarter: quarter,
        season: season,
        episode: episode,
        subgroup: subgroup,
        resolution: resolution,
      );
    }
    if (out.length > maxLength) {
      out = out.substring(0, maxLength).trim();
    }
  }
  return out.isEmpty ? title : out;
}

class PlannedFileAction {
  const PlannedFileAction({
    required this.source,
    required this.targetName,
    required this.targetDir,
    required this.isSubtitle,
  });

  final CloudFileEntry source;
  final String targetName;
  final String targetDir;
  final bool isSubtitle;
}

class StrippedFileEntry {
  const StrippedFileEntry({required this.file, required this.reason});

  final CloudFileEntry file;
  final String reason;
}

class OrganizationPlan {
  const OrganizationPlan({
    required this.keepActions,
    required this.strippedFiles,
  });

  final List<PlannedFileAction> keepActions;
  final List<StrippedFileEntry> strippedFiles;

  int get videoCount => keepActions.where((a) => !a.isSubtitle).length;
  int get subtitleCount => keepActions.where((a) => a.isSubtitle).length;
}

@visibleForTesting
OrganizationPlan planOrganization({
  required List<CloudFileEntry> files,
  required String animeTitle,
  String originalTitle = '',
  String? airDate,
  OfflineMediaKind mediaKind = OfflineMediaKind.tv,
  required int season,
  required String subgroup,
  required String resolution,
  required String targetFolder,
  String? sourceRoot,
  required MagnetOfflineConfig config,
}) {
  final safeTitle = sanitizeCloudFolderName(
    animeTitle,
    stripYearAndIds: config.stripYearAndIdsFromTitle,
  );
  final safeOrigTitle = originalTitle.trim().isEmpty
      ? ''
      : sanitizeCloudFolderName(
          originalTitle,
          stripYearAndIds: config.stripYearAndIdsFromTitle,
        );
  final airMeta = parseAirDateMeta(airDate);
  final destFolder = MagnetOfflineConfig.normalizeCloudPath(targetFolder);
  final keptFiles = <CloudFileEntry>[];
  final stripped = <StrippedFileEntry>[];
  final usedNames = <String>{};

  for (final file in files) {
    if (file.isDirectory) continue;
    final reason = shouldStripCloudFile(file, config);
    if (reason != null) {
      stripped.add(StrippedFileEntry(file: file, reason: reason));
      continue;
    }
    keptFiles.add(file);
  }

  final keptVideoCount = keptFiles.where((f) => isVideoFileName(f.name)).length;
  final keep = <PlannedFileAction>[];

  for (final file in keptFiles) {
    final ext = p.extension(file.name).toLowerCase();
    final isSub = isSubtitleFileName(file.name);
    final ep = extractEpisodeNumberFromFileName(file.name);
    var targetName = file.name;

    final isMultiEpisodeMovieOrOva =
        mediaKind == OfflineMediaKind.movie && keptVideoCount > 1;
    final useMovieTemplate =
        mediaKind == OfflineMediaKind.movie &&
        (!isMultiEpisodeMovieOrOva || ep == null);
    final shouldRename =
        config.enableAutoRename &&
        (!isSub || config.renameSubtitlesWithVideo) &&
        (useMovieTemplate || ep != null);

    if (shouldRename) {
      final langSuffix = isSub ? extractSubtitleLanguageSuffix(file.name) : '';
      final stem = renderRenameTemplate(
        template: useMovieTemplate
            ? config.movieRenameTemplate
            : config.renameTemplate,
        title: safeTitle,
        originalTitle: safeOrigTitle,
        year: airMeta.year,
        quarter: airMeta.quarter,
        season: season,
        episode: useMovieTemplate ? null : ep,
        subgroup: config.resolveEffectiveSubgroup(subgroup),
        resolution: resolution,
        maxLength: config.maxFileNameLength,
      );
      targetName = '$stem$langSuffix$ext';
    }

    // Avoid colliding two distinct files in the same batch.
    if (usedNames.contains(targetName.toLowerCase())) {
      final base = p.basenameWithoutExtension(targetName);
      var seq = 2;
      while (usedNames.contains('$base ($seq)$ext'.toLowerCase())) {
        seq++;
      }
      targetName = '$base ($seq)$ext';
    }
    usedNames.add(targetName.toLowerCase());

    final parent = p.posix.dirname(MagnetOfflineConfig.normalizeCloudPath(file.fullPath));
    final String itemTargetDir;
    if (config.flattenCollection) {
      itemTargetDir = destFolder;
    } else if (sourceRoot != null && sourceRoot.trim().isNotEmpty) {
      final normRoot = MagnetOfflineConfig.normalizeCloudPath(sourceRoot);
      if (parent == normRoot) {
        itemTargetDir = destFolder;
      } else if (parent.startsWith('$normRoot/')) {
        final relSub = parent.substring(normRoot.length + 1);
        itemTargetDir = MagnetOfflineConfig.normalizeCloudPath('$destFolder/$relSub');
      } else {
        itemTargetDir = destFolder;
      }
    } else {
      itemTargetDir = parent;
    }
    keep.add(
      PlannedFileAction(
        source: file,
        targetName: targetName,
        targetDir: itemTargetDir,
        isSubtitle: isSub,
      ),
    );
  }

  return OrganizationPlan(keepActions: keep, strippedFiles: stripped);
}

// ---------------------------------------------------------------------------
// Multi-Season / Movie Collection Auto-Splitting
// ---------------------------------------------------------------------------

class RelatedSubjectCandidate {
  const RelatedSubjectCandidate({
    required this.subjectId,
    required this.title,
    this.originalTitle = '',
    this.airDate,
    this.totalEps,
    this.mediaKind = OfflineMediaKind.tv,
    this.season = 1,
    this.relation = '',
  });

  final int subjectId;
  final String title;
  final String originalTitle;
  final String? airDate;
  final int? totalEps;
  final OfflineMediaKind mediaKind;
  final int season;
  final String relation;

  String get year => parseAirDateMeta(airDate).year;

  String get displayLabel {
    final yr = year.isNotEmpty ? ' ($year)' : '';
    final kindPrefix = mediaKind == OfflineMediaKind.movie
        ? '剧场版 · '
        : '第$season季 · ';
    return '$kindPrefix$title$yr';
  }
}

class MultiSeasonBucketDraft {
  const MultiSeasonBucketDraft({
    required this.id,
    required this.folderLabel,
    required this.files,
    required this.videoCount,
    required this.subtitleCount,
    this.matchedSubject,
    required this.highConfidence,
    required this.included,
    required this.mediaKind,
    required this.season,
    required this.animeTitle,
    required this.originalTitle,
    this.airDate,
    required this.targetDir,
  });

  final String id;
  final String folderLabel;
  final List<CloudFileEntry> files;
  final int videoCount;
  final int subtitleCount;
  final RelatedSubjectCandidate? matchedSubject;
  final bool highConfidence;
  final bool included;
  final OfflineMediaKind mediaKind;
  final int season;
  final String animeTitle;
  final String originalTitle;
  final String? airDate;
  final String targetDir;

  MultiSeasonBucketDraft copyWith({
    RelatedSubjectCandidate? matchedSubject,
    bool? highConfidence,
    bool? included,
    OfflineMediaKind? mediaKind,
    int? season,
    String? animeTitle,
    String? originalTitle,
    String? airDate,
    String? targetDir,
  }) => MultiSeasonBucketDraft(
    id: id,
    folderLabel: folderLabel,
    files: files,
    videoCount: videoCount,
    subtitleCount: subtitleCount,
    matchedSubject: matchedSubject ?? this.matchedSubject,
    highConfidence: highConfidence ?? this.highConfidence,
    included: included ?? this.included,
    mediaKind: mediaKind ?? this.mediaKind,
    season: season ?? this.season,
    animeTitle: animeTitle ?? this.animeTitle,
    originalTitle: originalTitle ?? this.originalTitle,
    airDate: airDate ?? this.airDate,
    targetDir: targetDir ?? this.targetDir,
  );
}

typedef MultiSeasonConfirmCallback =
    Future<List<MultiSeasonBucketDraft>?> Function(
      List<MultiSeasonBucketDraft> buckets,
      List<RelatedSubjectCandidate> candidates, {
      MultiSeasonBucketDraft? mergeSingleDraft,
    });

String _normalizeMatchText(String raw) => raw
    .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
    .replaceAll(RegExp(r'\([^\)]*\)'), ' ')
    .replaceAll(RegExp(r'【[^】]*】'), ' ')
    .replaceAll(
      RegExp(
        r'\b(?:1080p|2160p|720p|480p|4k|bdrip|bdremux|webrip|hevc|avc|x264|x265|flac|aac|10bit|ma10p|fin|end|complete|batch)\b',
        caseSensitive: false,
      ),
      ' ',
    )
    .toLowerCase()
    .replaceAll(RegExp(r'[\s　\-_—·.,!！?？:：/\\]+'), ' ')
    .trim();

int? _explicitSeasonFromLabel(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final m = RegExp(
    r'第\s*([一二三四五六七八九十\d]+)\s*[季期部]|Season\s*(\d{1,2})|(\d{1,2})(?:st|nd|rd|th)\s*Season|(?:^|[\s\[\(\._-])S(\d{1,2})(?:E\d+|[\s\]\)\._-]|$)',
    caseSensitive: false,
  ).firstMatch(s);
  if (m != null) {
    final g1 = m.group(1);
    if (g1 != null) {
      return _parseChineseSeasonNumber(g1);
    }
    for (var i = 2; i <= 4; i++) {
      final g = m.group(i);
      if (g != null) return int.tryParse(g);
    }
  }
  final roman = RegExp(r'(?:^|\s)(II|III|IV|V|Ⅱ|Ⅲ|Ⅳ|Ⅴ)(?:\s|$)').firstMatch(s);
  if (roman != null) return _romanSeasonDigits[roman.group(1)!];
  return null;
}

@visibleForTesting
List<({String bucketKey, String label, List<CloudFileEntry> files})>
splitCloudFilesIntoBuckets(List<CloudFileEntry> keptFiles, String workDir) {
  final normWork = MagnetOfflineConfig.normalizeCloudPath(workDir);
  final videos = keptFiles.where((f) => isVideoFileName(f.name)).toList();
  final nonVideos = keptFiles.where((f) => !isVideoFileName(f.name)).toList();

  final videoDirs = <String>{
    for (final v in videos)
      p.posix.dirname(MagnetOfflineConfig.normalizeCloudPath(v.fullPath)),
  };

  if (videoDirs.length <= 1) {
    // Same folder: check if videos carry >= 2 distinct explicit SxxExx markers.
    final explicitBySeason = <int, List<CloudFileEntry>>{};
    final unmarked = <CloudFileEntry>[];
    for (final f in keptFiles) {
      final sm = RegExp(r'[Ss](\d{1,2})[Ee]\d{1,3}').firstMatch(f.name);
      if (sm != null) {
        final sn = int.tryParse(sm.group(1)!);
        if (sn != null && sn >= 1) {
          explicitBySeason.putIfAbsent(sn, () => []).add(f);
          continue;
        }
      }
      unmarked.add(f);
    }
    if (explicitBySeason.length >= 2) {
      final sortedSeasons = explicitBySeason.keys.toList()..sort();
      return [
        for (var i = 0; i < sortedSeasons.length; i++)
          (
            bucketKey: 'season-${sortedSeasons[i]}',
            label: 'Season ${sortedSeasons[i].toString().padLeft(2, '0')}',
            files: [
              ...explicitBySeason[sortedSeasons[i]]!,
              if (i == 0) ...unmarked,
            ],
          ),
      ];
    }
    return [
      (
        bucketKey: 'single',
        label: p.posix.basename(normWork),
        files: keptFiles,
      ),
    ];
  }

  // Multiple video directories: attach each non-video file to the deepest
  // matching videoDir prefix, or nearest shared ancestor.
  final sortedDirs = videoDirs.toList()..sort();
  final grouped = <String, List<CloudFileEntry>>{
    for (final d in sortedDirs) d: [],
  };
  for (final v in videos) {
    final dir = p.posix.dirname(MagnetOfflineConfig.normalizeCloudPath(v.fullPath));
    grouped[dir]!.add(v);
  }
  for (final nv in nonVideos) {
    final nvDir = p.posix.dirname(MagnetOfflineConfig.normalizeCloudPath(nv.fullPath));
    String? bestDir;
    for (final vd in sortedDirs) {
      if (nvDir == vd || nvDir.startsWith('$vd/')) {
        if (bestDir == null || vd.length > bestDir.length) {
          bestDir = vd;
        }
      }
    }
    if (bestDir == null) {
      // Find videoDir with longest common path prefix.
      final nvSegs = nvDir.split('/');
      var bestCommon = -1;
      for (final vd in sortedDirs) {
        final vdSegs = vd.split('/');
        var common = 0;
        while (common < nvSegs.length &&
            common < vdSegs.length &&
            nvSegs[common] == vdSegs[common]) {
          common++;
        }
        if (common > bestCommon) {
          bestCommon = common;
          bestDir = vd;
        }
      }
    }
    grouped[bestDir ?? sortedDirs.first]!.add(nv);
  }

  String relativeLabel(String dir) {
    if (dir == normWork) return p.posix.basename(dir);
    if (dir.startsWith('$normWork/')) {
      return dir.substring(normWork.length + 1);
    }
    return p.posix.basename(dir);
  }

  return [
    for (final d in sortedDirs)
      (
        bucketKey: d,
        label: relativeLabel(d),
        files: grouped[d]!,
      ),
  ];
}

@visibleForTesting
List<MultiSeasonBucketDraft> buildMultiSeasonBuckets({
  required List<({String bucketKey, String label, List<CloudFileEntry> files})>
  rawBuckets,
  required List<RelatedSubjectCandidate> candidates,
  required MagnetOfflineConfig config,
  required String subgroup,
  required String resolution,
}) {
  final drafts = <MultiSeasonBucketDraft>[];
  final usedCandidateIds = <int>{};

  for (var idx = 0; idx < rawBuckets.length; idx++) {
    final raw = rawBuckets[idx];
    final sampleVideo = raw.files.where((f) => isVideoFileName(f.name)).firstOrNull;
    final videoCount = raw.files.where((f) => isVideoFileName(f.name)).length;
    final subCount = raw.files.where((f) => isSubtitleFileName(f.name)).length;

    final folderBase = raw.label.split('/').last;
    final probeText = '$folderBase ${sampleVideo?.name ?? ''}';
    final inferredKind = detectMediaKind(
      title: folderBase,
      magnetTitle: sampleVideo?.name ?? '',
    );
    final seasonHint =
        _explicitSeasonFromLabel(folderBase) ??
        _explicitSeasonFromLabel(sampleVideo?.name ?? '');

    final normBucket = _normalizeMatchText(folderBase);
    final normProbe = _normalizeMatchText(probeText);

    RelatedSubjectCandidate? best;
    var bestScore = -999;
    var secondScore = -999;

    for (final cand in candidates) {
      var score = cand.mediaKind == inferredKind ? 20 : -40;

      var bestTitleBonus = 0;
      for (final rawName in [cand.title, cand.originalTitle]) {
        final normCand = _normalizeMatchText(rawName);
        if (normCand.isEmpty) continue;
        if (normBucket == normCand) {
          final bonus = 65 + (normCand.length > 35 ? 35 : normCand.length);
          if (bonus > bestTitleBonus) bestTitleBonus = bonus;
        } else if (normCand.length >= 3 &&
            RegExp(
              '(?:^|\\s)${RegExp.escape(normCand)}(?:\\s|\$)',
            ).hasMatch(normBucket)) {
          final bonus = 30 + (normCand.length > 40 ? 40 : normCand.length);
          if (bonus > bestTitleBonus) bestTitleBonus = bonus;
        } else if (normCand.length >= 3 &&
            RegExp(
              '(?:^|\\s)${RegExp.escape(normCand)}(?:\\s|\$)',
            ).hasMatch(normProbe)) {
          final bonus = 15 + (normCand.length > 30 ? 30 : normCand.length);
          if (bonus > bestTitleBonus) bestTitleBonus = bonus;
        }
      }
      score += bestTitleBonus;

      if (inferredKind == OfflineMediaKind.tv && seasonHint != null) {
        score += (cand.season == seasonHint) ? 35 : -25;
      }
      if (usedCandidateIds.contains(cand.subjectId)) {
        score -= 10;
      }

      if (score > bestScore) {
        secondScore = bestScore;
        bestScore = score;
        best = cand;
      } else if (score > secondScore) {
        secondScore = score;
      }
    }

    var highConfidence = best != null && bestScore >= 45 && bestScore > secondScore;
    if (best == null) {
      final fallback = candidates.where((c) => c.mediaKind == inferredKind).firstOrNull ??
          candidates.firstOrNull;
      best = fallback;
      highConfidence = false;
    }
    if (best != null && highConfidence) {
      usedCandidateIds.add(best.subjectId);
    }

    final finalKind = best?.mediaKind ?? inferredKind;
    final finalSeason = finalKind == OfflineMediaKind.movie
        ? 1
        : (best?.season ?? seasonHint ?? (idx + 1));
    final finalTitle = best?.title ?? folderBase;
    final finalOriginal = best?.originalTitle ?? '';
    final finalAirDate = best?.airDate;

    final targetDir = MagnetOfflineOrganizer.instance.computeTargetFolder(
      config: config,
      animeTitle: finalTitle,
      originalTitle: finalOriginal,
      airDate: finalAirDate,
      mediaKind: finalKind,
      season: finalSeason,
      subgroup: subgroup,
      resolution: resolution,
    );

    drafts.add(
      MultiSeasonBucketDraft(
        id: raw.bucketKey,
        folderLabel: raw.label,
        files: raw.files,
        videoCount: videoCount,
        subtitleCount: subCount,
        matchedSubject: best,
        highConfidence: highConfidence,
        included: true,
        mediaKind: finalKind,
        season: finalSeason,
        animeTitle: finalTitle,
        originalTitle: finalOriginal,
        airDate: finalAirDate,
        targetDir: targetDir,
      ),
    );
  }

  return drafts;
}

const Set<String> _kMainlineRelations = {'当前条目', '前传', '续集', '主线故事', ''};

String _sortableAirDate(String? raw) {
  final trimmed = (raw ?? '').trim();
  if (trimmed.isEmpty ||
      trimmed.startsWith('0000') ||
      parseAirDateMeta(trimmed).year.isEmpty) {
    return '9999-99-99';
  }
  return trimmed;
}

/// Detects split-cour packs (e.g. Re:Zero S4 where Part 1 = 11 eps and
/// Part 2 = 8 eps live flat in one folder as 19 videos `67..85`) by matching
/// the video count against a contiguous window of chronologically ordered
/// related TV Bangumi entries. Returns `null` when no split applies.
@visibleForTesting
List<MultiSeasonBucketDraft>? tryBuildSplitCourBuckets({
  required List<CloudFileEntry> keptFiles,
  required int currentSubjectId,
  required List<RelatedSubjectCandidate> candidates,
  required MagnetOfflineConfig config,
  required String subgroup,
  required String resolution,
}) {
  final videoFiles = keptFiles.where((f) => isVideoFileName(f.name)).toList();
  final nonVideoFiles = keptFiles
      .where((f) => !isVideoFileName(f.name))
      .toList();
  if (videoFiles.length < 2) return null;

  final tvParts =
      candidates
          .where(
            (c) =>
                c.mediaKind == OfflineMediaKind.tv &&
                c.totalEps != null &&
                c.totalEps! > 0 &&
                _kMainlineRelations.contains(c.relation.trim()),
          )
          .toList()
        ..sort((a, b) {
          final cmp = _sortableAirDate(a.airDate)
              .compareTo(_sortableAirDate(b.airDate));
          return cmp != 0 ? cmp : a.subjectId.compareTo(b.subjectId);
        });
  if (tvParts.length < 2) return null;

  final curIdx = tvParts.indexWhere((c) => c.subjectId == currentSubjectId);
  if (curIdx < 0) return null;
  if (videoFiles.length <= tvParts[curIdx].totalEps!) return null;

  // Find the best contiguous window of length >= 2 containing curIdx whose
  // totalEps sum equals (preferred) or is within +/-1 of videoFiles.length.
  ({int start, int end, bool exact})? bestWindow;
  var bestDiff = 999;
  for (var start = 0; start <= curIdx; start++) {
    var sum = 0;
    for (var end = start; end < tvParts.length; end++) {
      sum += tvParts[end].totalEps!;
      if (end < curIdx || end - start < 1) continue;
      final diff = (sum - videoFiles.length).abs();
      if (diff <= 1) {
        final isExact = diff == 0;
        if (bestWindow == null ||
            (isExact && !bestWindow.exact) ||
            (isExact == bestWindow.exact && diff < bestDiff) ||
            (isExact == bestWindow.exact &&
                diff == bestDiff &&
                (end - start) < (bestWindow.end - bestWindow.start))) {
          bestWindow = (start: start, end: end, exact: isExact);
          bestDiff = diff;
        }
      }
      if (sum > videoFiles.length + 1) break;
    }
  }
  if (bestWindow == null) return null;

  final withEp = [
    for (final v in videoFiles)
      (file: v, ep: extractEpisodeNumberFromFileName(v.name)),
  ];
  final parsedCount = withEp.where((e) => e.ep != null).length;
  if (parsedCount < videoFiles.length - 1) return null;

  withEp.sort((a, b) {
    final ea = a.ep ?? 999999;
    final eb = b.ep ?? 999999;
    final cmp = ea.compareTo(eb);
    return cmp != 0 ? cmp : a.file.name.compareTo(b.file.name);
  });

  final parts = tvParts.sublist(bestWindow.start, bestWindow.end + 1);
  final drafts = <MultiSeasonBucketDraft>[];
  final epSets = <int, Set<int>>{};
  var cursor = 0;

  for (var i = 0; i < parts.length; i++) {
    final part = parts[i];
    final isLast = i == parts.length - 1;
    final takeCount = isLast
        ? (withEp.length - cursor)
        : part.totalEps!.clamp(0, withEp.length - cursor);
    final slice = withEp.sublist(cursor, cursor + takeCount);
    cursor += takeCount;
    if (slice.isEmpty) continue;

    final eps = slice.map((e) => e.ep).whereType<int>().toList();
    epSets[i] = eps.toSet();
    final epRange = eps.isNotEmpty
        ? '第 ${eps.first}~${eps.last} 集'
        : '${slice.length} 集';
    final targetDir = MagnetOfflineOrganizer.instance.computeTargetFolder(
      config: config,
      animeTitle: part.title,
      originalTitle: part.originalTitle,
      airDate: part.airDate,
      mediaKind: OfflineMediaKind.tv,
      season: part.season,
      subgroup: subgroup,
      resolution: resolution,
    );

    drafts.add(
      MultiSeasonBucketDraft(
        id: 'split-cour-${part.subjectId}',
        folderLabel: '上下部拆分 · $epRange',
        files: slice.map((e) => e.file).toList(),
        videoCount: slice.length,
        subtitleCount: 0,
        matchedSubject: part,
        highConfidence: bestWindow.exact,
        included: true,
        mediaKind: OfflineMediaKind.tv,
        season: part.season,
        animeTitle: part.title,
        originalTitle: part.originalTitle,
        airDate: part.airDate,
        targetDir: targetDir,
      ),
    );
  }
  if (drafts.length < 2) return null;

  // Attach non-video files (external subtitles/fonts) to matching episode slice.
  final attached = <int, List<CloudFileEntry>>{
    for (var i = 0; i < drafts.length; i++) i: [],
  };
  for (final nv in nonVideoFiles) {
    final ep = extractEpisodeNumberFromFileName(nv.name);
    var targetIdx = 0;
    if (ep != null) {
      for (var i = 0; i < drafts.length; i++) {
        if (epSets[i]?.contains(ep) ?? false) {
          targetIdx = i;
          break;
        }
      }
    }
    attached[targetIdx]!.add(nv);
  }

  return [
    for (var i = 0; i < drafts.length; i++)
      () {
        final combined = [...drafts[i].files, ...attached[i]!];
        final subs = combined.where((f) => isSubtitleFileName(f.name)).length;
        return MultiSeasonBucketDraft(
          id: drafts[i].id,
          folderLabel: drafts[i].folderLabel,
          files: combined,
          videoCount: drafts[i].videoCount,
          subtitleCount: subs,
          matchedSubject: drafts[i].matchedSubject,
          highConfidence: drafts[i].highConfidence,
          included: drafts[i].included,
          mediaKind: drafts[i].mediaKind,
          season: drafts[i].season,
          animeTitle: drafts[i].animeTitle,
          originalTitle: drafts[i].originalTitle,
          airDate: drafts[i].airDate,
          targetDir: drafts[i].targetDir,
        );
      }(),
  ];
}

// ---------------------------------------------------------------------------
// Persisted Offline Queue & Organizer Executor
// ---------------------------------------------------------------------------

enum OfflineQueueStatus {
  submitting,
  downloading,
  organizing,
  completed,
  failed;

  String get label => switch (this) {
    OfflineQueueStatus.submitting => '提交中',
    OfflineQueueStatus.downloading => '云端离线中',
    OfflineQueueStatus.organizing => '剥离整理中',
    OfflineQueueStatus.completed => '已入库',
    OfflineQueueStatus.failed => '失败',
  };

  static OfflineQueueStatus fromName(String? name) => OfflineQueueStatus.values
      .firstWhere((e) => e.name == name, orElse: () => OfflineQueueStatus.failed);
}

class OfflineQueueTask {
  const OfflineQueueTask({
    required this.id,
    required this.subjectId,
    required this.animeTitle,
    this.originalTitle = '',
    this.airDate,
    this.mediaKind = OfflineMediaKind.tv,
    this.totalEps,
    required this.season,
    required this.magnetUri,
    required this.infoHash,
    required this.magnetTitle,
    required this.subgroup,
    required this.resolution,
    required this.workDir,
    required this.targetDir,
    required this.useStaging,
    required this.status,
    required this.statusMessage,
    this.progress = 0,
    this.keptVideos = 0,
    this.keptSubtitles = 0,
    this.strippedCount = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final int subjectId;
  final String animeTitle;
  final String originalTitle;
  final String? airDate;
  final OfflineMediaKind mediaKind;
  final int? totalEps;
  final int season;
  final String magnetUri;
  final String infoHash;
  final String magnetTitle;
  final String subgroup;
  final String resolution;
  final String workDir;
  final String targetDir;
  final bool useStaging;
  final OfflineQueueStatus status;
  final String statusMessage;
  final double progress;
  final int keptVideos;
  final int keptSubtitles;
  final int strippedCount;
  final DateTime createdAt;
  final DateTime updatedAt;

  OfflineQueueTask copyWith({
    String? targetDir,
    OfflineQueueStatus? status,
    String? statusMessage,
    double? progress,
    int? keptVideos,
    int? keptSubtitles,
    int? strippedCount,
    DateTime? updatedAt,
  }) => OfflineQueueTask(
    id: id,
    subjectId: subjectId,
    animeTitle: animeTitle,
    originalTitle: originalTitle,
    airDate: airDate,
    mediaKind: mediaKind,
    totalEps: totalEps,
    season: season,
    magnetUri: magnetUri,
    infoHash: infoHash,
    magnetTitle: magnetTitle,
    subgroup: subgroup,
    resolution: resolution,
    workDir: workDir,
    targetDir: targetDir ?? this.targetDir,
    useStaging: useStaging,
    status: status ?? this.status,
    statusMessage: statusMessage ?? this.statusMessage,
    progress: progress ?? this.progress,
    keptVideos: keptVideos ?? this.keptVideos,
    keptSubtitles: keptSubtitles ?? this.keptSubtitles,
    strippedCount: strippedCount ?? this.strippedCount,
    createdAt: createdAt,
    updatedAt: updatedAt ?? DateTime.now(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'subjectId': subjectId,
    'animeTitle': animeTitle,
    'originalTitle': originalTitle,
    if (airDate != null) 'airDate': airDate,
    'mediaKind': mediaKind.name,
    if (totalEps != null) 'totalEps': totalEps,
    'season': season,
    'magnetUri': magnetUri,
    'infoHash': infoHash,
    'magnetTitle': magnetTitle,
    'subgroup': subgroup,
    'resolution': resolution,
    'workDir': workDir,
    'targetDir': targetDir,
    'useStaging': useStaging,
    'status': status.name,
    'statusMessage': statusMessage,
    'progress': progress,
    'keptVideos': keptVideos,
    'keptSubtitles': keptSubtitles,
    'strippedCount': strippedCount,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory OfflineQueueTask.fromJson(Map<String, dynamic> j) => OfflineQueueTask(
    id: j['id']?.toString() ?? '',
    subjectId: (j['subjectId'] as num?)?.toInt() ?? 0,
    animeTitle: j['animeTitle']?.toString() ?? '',
    originalTitle: j['originalTitle']?.toString() ?? '',
    airDate: j['airDate']?.toString(),
    mediaKind: OfflineMediaKind.fromName(j['mediaKind']?.toString()),
    totalEps: (j['totalEps'] as num?)?.toInt(),
    season: (j['season'] as num?)?.toInt() ?? 1,
    magnetUri: j['magnetUri']?.toString() ?? '',
    infoHash: j['infoHash']?.toString() ?? '',
    magnetTitle: j['magnetTitle']?.toString() ?? '',
    subgroup: j['subgroup']?.toString() ?? '',
    resolution: j['resolution']?.toString() ?? '',
    workDir: j['workDir']?.toString() ?? '',
    targetDir: j['targetDir']?.toString() ?? '',
    useStaging: j['useStaging'] as bool? ?? true,
    status: OfflineQueueStatus.fromName(j['status']?.toString()),
    statusMessage: j['statusMessage']?.toString() ?? '',
    progress: (j['progress'] as num?)?.toDouble() ?? 0,
    keptVideos: (j['keptVideos'] as num?)?.toInt() ?? 0,
    keptSubtitles: (j['keptSubtitles'] as num?)?.toInt() ?? 0,
    strippedCount: (j['strippedCount'] as num?)?.toInt() ?? 0,
    createdAt: DateTime.tryParse(j['createdAt']?.toString() ?? '') ?? DateTime.now(),
    updatedAt: DateTime.tryParse(j['updatedAt']?.toString() ?? '') ?? DateTime.now(),
  );
}

class MagnetOfflineOrganizer extends ChangeNotifier {
  MagnetOfflineOrganizer._();

  static final MagnetOfflineOrganizer instance = MagnetOfflineOrganizer._();
  static const _queuePrefsKey = 'kurako_offline_queue_v1';

  final List<OfflineQueueTask> _tasks = [];
  bool _loaded = false;

  List<OfflineQueueTask> get tasks => List.unmodifiable(_tasks);
  int get pendingCount => _tasks
      .where(
        (t) =>
            t.status == OfflineQueueStatus.downloading ||
            t.status == OfflineQueueStatus.submitting ||
            t.status == OfflineQueueStatus.organizing,
      )
      .length;

  Future<void> loadQueue() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_queuePrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw);
        if (list is List) {
          _tasks
            ..clear()
            ..addAll(
              list
                  .whereType<Map>()
                  .map((e) => OfflineQueueTask.fromJson(Map<String, dynamic>.from(e))),
            );
        }
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> _persistQueue() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _queuePrefsKey,
      jsonEncode([for (final t in _tasks) t.toJson()]),
    );
  }

  final Set<String> _removedTaskIds = <String>{};

  bool _isTaskRemoved(String id) =>
      _removedTaskIds.contains(id) || !_tasks.any((t) => t.id == id);

  @visibleForTesting
  void debugInsertTaskForTest(OfflineQueueTask task) => _insertNewTask(task);

  @visibleForTesting
  void debugUpsertTaskForTest(OfflineQueueTask task) => _upsertTask(task);

  @visibleForTesting
  bool debugIsTaskRemovedForTest(String id) => _isTaskRemoved(id);

  void _insertNewTask(OfflineQueueTask task) {
    _removedTaskIds.remove(task.id);
    final idx = _tasks.indexWhere((t) => t.id == task.id);
    if (idx >= 0) {
      _tasks[idx] = task;
    } else {
      _tasks.insert(0, task);
    }
    notifyListeners();
    unawaited(_persistQueue());
  }

  void _upsertTask(OfflineQueueTask task) {
    if (_removedTaskIds.contains(task.id)) return;
    final idx = _tasks.indexWhere((t) => t.id == task.id);
    if (idx < 0) return;
    _tasks[idx] = task;
    notifyListeners();
    unawaited(_persistQueue());
  }

  Future<void> removeQueueTask(String id) async {
    _removedTaskIds.add(id);
    _tasks.removeWhere((t) => t.id == id);
    notifyListeners();
    await _persistQueue();
  }

  Future<void> clearFinishedTasks() async {
    for (final t in _tasks) {
      if (t.status == OfflineQueueStatus.completed ||
          t.status == OfflineQueueStatus.failed) {
        _removedTaskIds.add(t.id);
      }
    }
    _tasks.removeWhere(
      (t) =>
          t.status == OfflineQueueStatus.completed ||
          t.status == OfflineQueueStatus.failed,
    );
    notifyListeners();
    await _persistQueue();
  }

  String computeTargetFolder({
    required MagnetOfflineConfig config,
    required String animeTitle,
    String originalTitle = '',
    String? airDate,
    OfflineMediaKind mediaKind = OfflineMediaKind.tv,
    int? totalEps,
    required int season,
    String subgroup = '',
    String resolution = '',
  }) {
    final safe = sanitizeCloudFolderName(
      animeTitle,
      stripYearAndIds: config.stripYearAndIdsFromTitle,
    );
    final safeOrig = originalTitle.trim().isEmpty
        ? ''
        : sanitizeCloudFolderName(
            originalTitle,
            stripYearAndIds: config.stripYearAndIdsFromTitle,
          );
    final airMeta = parseAirDateMeta(airDate);
    var effectiveTemplate = config.folderNameTemplate.trim().isEmpty
        ? r'${title}'
        : config.folderNameTemplate.trim();
    if (mediaKind != OfflineMediaKind.tv) {
      // Movies and OVAs do not nest under Season XX subfolders.
      final keptSegs = effectiveTemplate
          .replaceAll('\\', '/')
          .split('/')
          .where(
            (seg) => !RegExp(
              r'^\s*season\s*\$\{season',
              caseSensitive: false,
            ).hasMatch(seg),
          )
          .toList();
      effectiveTemplate = keptSegs.isEmpty ? r'${title}' : keptSegs.join('/');
    }
    final relative = renderFolderNameTemplate(
      template: effectiveTemplate,
      title: safe,
      originalTitle: safeOrig,
      season: season,
      year: airMeta.year,
      quarter: airMeta.quarter,
      subgroup: config.resolveEffectiveSubgroup(subgroup),
      resolution: resolution,
    );
    final base = mediaKind != OfflineMediaKind.tv
        ? config.effectiveMovieRootPath
        : config.effectiveTvRootPath;
    return MagnetOfflineConfig.normalizeCloudPath('$base/$relative');
  }

  Future<List<CloudFileEntry>> _listRecursively(
    CloudOfflineClient client,
    String rootDir, {
    required MagnetOfflineConfig config,
    int maxDepth = 4,
  }) async {
    final files = <CloudFileEntry>[];
    Future<void> walk(String dir, int depth) async {
      final entries = await client.listFiles(dir, forceRefresh: true);
      for (final e in entries) {
        if (e.isDirectory) {
          if (shouldSkipScanDirectory(e.name, config)) continue;
          if (depth < maxDepth) {
            await Future<void>.delayed(const Duration(milliseconds: 150));
            await walk(e.fullPath, depth + 1);
          }
        } else {
          files.add(e);
        }
      }
    }

    await walk(rootDir, 0);
    return files;
  }

  Future<List<RelatedSubjectCandidate>> _fetchRelatedSubjectCandidates(
    OfflineQueueTask task,
  ) async {
    final service = BangumiDiscoveryService.instance;
    var currentTotalEps = task.totalEps;
    if (currentTotalEps == null) {
      try {
        final curDetail = await service
            .fetchSubjectDetail(task.subjectId)
            .timeout(const Duration(seconds: 6));
        currentTotalEps = curDetail.totalEps?.toInt();
      } catch (_) {}
    }

    final results = <int, RelatedSubjectCandidate>{};
    results[task.subjectId] = RelatedSubjectCandidate(
      subjectId: task.subjectId,
      title: task.animeTitle,
      originalTitle: task.originalTitle,
      airDate: task.airDate,
      totalEps: currentTotalEps,
      mediaKind: task.mediaKind,
      season: task.season,
      relation: '当前条目',
    );

    const mainlineChain = {'续集', '前传'};
    const allowedRelations = {'续集', '前传', '剧场版', '番外篇', '主线故事'};
    final relationById = <int, String>{};
    final visited = <int>{task.subjectId};
    final queue = <int>[task.subjectId];
    var hops = 0;

    while (queue.isNotEmpty && hops < 6 && relationById.length < 12) {
      final currentId = queue.removeAt(0);
      List<BangumiRelationItem> rels = const [];
      try {
        rels = await service
            .fetchSubjectRelations(currentId)
            .timeout(const Duration(seconds: 8));
      } catch (_) {}
      for (final r in rels) {
        if (!r.isAnime || !allowedRelations.contains(r.relation)) continue;
        if (visited.add(r.id)) {
          relationById[r.id] = r.relation;
          if (mainlineChain.contains(r.relation)) {
            queue.add(r.id);
          }
          if (relationById.length >= 12) break;
        }
      }
      hops++;
    }

    if (relationById.isNotEmpty) {
      await Future.wait(
        relationById.entries.map((entry) async {
          try {
            final detail = await service
                .fetchSubjectDetail(entry.key)
                .timeout(const Duration(seconds: 6));
            final display = (detail.nameCn?.trim().isNotEmpty == true)
                ? detail.nameCn!.trim()
                : (detail.name?.trim().isNotEmpty == true
                      ? detail.name!.trim()
                      : detail.titleRaw);
            final orig = detail.name?.trim() ?? '';
            final isMovieRel = entry.value == '剧场版' || entry.value == '番外篇';
            final kind = isMovieRel
                ? OfflineMediaKind.movie
                : detectMediaKind(
                    title: display,
                    originalTitle: orig,
                    tags: detail.tags,
                  );
            final detectedSeason = kind == OfflineMediaKind.movie
                ? 1
                : detectSeasonFromTitles(display, orig);
            results[entry.key] = RelatedSubjectCandidate(
              subjectId: entry.key,
              title: display,
              originalTitle: orig,
              airDate: detail.airDate,
              totalEps: detail.totalEps?.toInt(),
              mediaKind: kind,
              season: detectedSeason,
              relation: entry.value,
            );
          } catch (_) {}
        }),
      );
    }

    // Sort TV entries chronologically and fill sequential season numbers when
    // sequels omit explicit "Season 2" text (e.g. "小林家的龙女仆S (2021)").
    final tvList =
        results.values.where((c) => c.mediaKind == OfflineMediaKind.tv).toList()
          ..sort((a, b) {
            final cmp = _sortableAirDate(a.airDate)
                .compareTo(_sortableAirDate(b.airDate));
            return cmp != 0 ? cmp : a.subjectId.compareTo(b.subjectId);
          });
    final movieList =
        results.values
            .where((c) => c.mediaKind == OfflineMediaKind.movie)
            .toList()
          ..sort((a, b) {
            final cmp = _sortableAirDate(a.airDate)
                .compareTo(_sortableAirDate(b.airDate));
            return cmp != 0 ? cmp : a.subjectId.compareTo(b.subjectId);
          });

    final normalizedTv = <RelatedSubjectCandidate>[];
    var datedIdx = 0;
    for (final c in tvList) {
      final isTba = _sortableAirDate(c.airDate) == '9999-99-99';
      final assignedSeason = (!isTba && c.season == 1 && datedIdx > 0)
          ? (datedIdx + 1)
          : c.season;
      if (!isTba) datedIdx++;
      normalizedTv.add(
        RelatedSubjectCandidate(
          subjectId: c.subjectId,
          title: c.title,
          originalTitle: c.originalTitle,
          airDate: c.airDate,
          totalEps: c.totalEps,
          mediaKind: c.mediaKind,
          season: assignedSeason,
          relation: c.relation,
        ),
      );
    }

    return [...normalizedTv, ...movieList];
  }

  Future<OfflineQueueTask> submitAndOrganize({
    required MagnetOfflineConfig config,
    required int subjectId,
    required String animeTitle,
    String originalTitle = '',
    String? airDate,
    OfflineMediaKind mediaKind = OfflineMediaKind.tv,
    int? totalEps,
    required int season,
    required String magnetUri,
    required String infoHash,
    required String magnetTitle,
    required String subgroup,
    required String resolution,
    void Function(OfflineQueueTask task)? onProgress,
    Future<void> Function()? onOrganizeCompleted,
    MultiSeasonConfirmCallback? onConfirmMultiSeason,
  }) async {
    await loadQueue();
    final now = DateTime.now();
    final ts = now.millisecondsSinceEpoch;
    final targetDir = computeTargetFolder(
      config: config,
      animeTitle: animeTitle,
      originalTitle: originalTitle,
      airDate: airDate,
      mediaKind: mediaKind,
      totalEps: totalEps,
      season: season,
      subgroup: subgroup,
      resolution: resolution,
    );
    final workDir = config.useStagingFolder
        ? MagnetOfflineConfig.normalizeCloudPath(
            '${config.activeStagingPath}/_kurako_${subjectId}_$ts',
          )
        : targetDir;
    var task = OfflineQueueTask(
      id: '${subjectId}_$ts',
      subjectId: subjectId,
      animeTitle: animeTitle,
      originalTitle: originalTitle,
      airDate: airDate,
      mediaKind: mediaKind,
      totalEps: totalEps,
      season: season,
      magnetUri: magnetUri,
      infoHash: infoHash.toLowerCase(),
      magnetTitle: magnetTitle,
      subgroup: subgroup,
      resolution: resolution,
      workDir: workDir,
      targetDir: targetDir,
      useStaging: config.useStagingFolder,
      status: OfflineQueueStatus.submitting,
      statusMessage: config.useStagingFolder
          ? '正在创建隔离暂存目录并提交 115 离线...'
          : '正在创建目标目录并提交 115 离线...',
      createdAt: now,
      updatedAt: now,
    );
    _insertNewTask(task);
    onProgress?.call(task);

    final client = createCloudOfflineClient(config);
    try {
      await client.ensureDirectory(workDir);
      if (_isTaskRemoved(task.id)) return task;
      await addOfflineDownloadWithDuplicateRetry(
        client: client,
        magnetUri: magnetUri,
        toFolder: workDir,
        infoHash: infoHash,
        onDuplicateClearing: (statusMessage) {
          if (_isTaskRemoved(task.id)) return;
          task = task.copyWith(
            status: OfflineQueueStatus.submitting,
            statusMessage: statusMessage,
          );
          _upsertTask(task);
          onProgress?.call(task);
        },
      );
      if (_isTaskRemoved(task.id)) return task;
      task = task.copyWith(
        status: OfflineQueueStatus.downloading,
        statusMessage: '已提交至 ${config.channelLabel}，等待云端离线完成（最多轮询 60 秒）...',
      );
      _upsertTask(task);
      onProgress?.call(task);

      return await _pollAndOrganize(
        client: client,
        config: config,
        task: task,
        maxWait: const Duration(seconds: 60),
        onProgress: onProgress,
        onOrganizeCompleted: onOrganizeCompleted,
        onConfirmMultiSeason: onConfirmMultiSeason,
      );
    } catch (e) {
      task = task.copyWith(
        status: OfflineQueueStatus.failed,
        statusMessage: e.toString(),
      );
      _upsertTask(task);
      onProgress?.call(task);
      return task;
    }
  }

  Future<void> clearCloudOfflineRecords(MagnetOfflineConfig config) async {
    if (!config.isActiveChannelConfigured) {
      throw StateError('请先在磁力与离线入库设置中配置云端连接');
    }
    final candidates = <String>[
      if (config.useStagingFolder) config.activeStagingPath,
      config.activeTargetRootPath,
      config.effectiveTvRootPath,
      config.effectiveMovieRootPath,
    ];
    final samplePath = candidates.firstWhere(
      (p) => p.trim().isNotEmpty,
      orElse: () => '/',
    );
    final mountRoot = cloudMountRootOf(samplePath);
    final client = createCloudOfflineClient(config);
    await client.clearOfflineTasks(
      path: mountRoot,
      filter: CloudOfflineClearFilter.finished,
      deleteFiles: false,
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await client.clearOfflineTasks(
      path: mountRoot,
      filter: CloudOfflineClearFilter.error,
      deleteFiles: false,
    );
  }

  Future<OfflineQueueTask> resumeTask(
    String taskId, {
    required MagnetOfflineConfig config,
    void Function(OfflineQueueTask task)? onProgress,
    Future<void> Function()? onOrganizeCompleted,
    MultiSeasonConfirmCallback? onConfirmMultiSeason,
  }) async {
    await loadQueue();
    final idx = _tasks.indexWhere((t) => t.id == taskId);
    if (idx < 0) {
      throw StateError('离线队列任务不存在');
    }
    final existing = _tasks[idx];
    final freshTargetDir = computeTargetFolder(
      config: config,
      animeTitle: existing.animeTitle,
      originalTitle: existing.originalTitle,
      airDate: existing.airDate,
      mediaKind: existing.mediaKind,
      totalEps: existing.totalEps,
      season: existing.season,
      subgroup: existing.subgroup,
      resolution: existing.resolution,
    );
    final refreshed = freshTargetDir == existing.targetDir
        ? existing
        : existing.copyWith(targetDir: freshTargetDir);
    if (!identical(refreshed, existing)) {
      _upsertTask(refreshed);
    }
    final client = createCloudOfflineClient(config);
    return _pollAndOrganize(
      client: client,
      config: config,
      task: refreshed,
      maxWait: const Duration(seconds: 20),
      onProgress: onProgress,
      onOrganizeCompleted: onOrganizeCompleted,
      onConfirmMultiSeason: onConfirmMultiSeason,
    );
  }

  Future<OfflineQueueTask> _pollAndOrganize({
    required CloudOfflineClient client,
    required MagnetOfflineConfig config,
    required OfflineQueueTask task,
    required Duration maxWait,
    void Function(OfflineQueueTask task)? onProgress,
    Future<void> Function()? onOrganizeCompleted,
    MultiSeasonConfirmCallback? onConfirmMultiSeason,
  }) async {
    var current = task;
    final pollDelay = Duration(seconds: config.pollIntervalSeconds.clamp(3, 30));
    final deadline = DateTime.now().add(maxWait);
    final mountRoot = cloudMountRootOf(current.workDir);

    while (true) {
      if (_isTaskRemoved(current.id)) return current;
      // Check 115 offline task status FIRST (from mount root) so partially
      // flushed large batches never trigger premature organization/cleanup.
      CloudOfflineTask? match;
      try {
        var offlineRes = await client.listOfflineTasks(
          mountRoot,
          forceRefresh: true,
        );
        if (offlineRes.tasks.isEmpty && mountRoot != current.workDir) {
          offlineRes = await client.listOfflineTasks(
            current.workDir,
            forceRefresh: true,
          );
        }
        match = offlineRes.tasks.where((t) {
          if (current.infoHash.isNotEmpty && t.infoHash.isNotEmpty) {
            return t.infoHash.toLowerCase() == current.infoHash.toLowerCase();
          }
          return t.name.isNotEmpty &&
              current.magnetTitle.toLowerCase().contains(t.name.toLowerCase());
        }).firstOrNull;
      } catch (_) {
        if (mountRoot != current.workDir) {
          try {
            final fallbackRes = await client.listOfflineTasks(
              current.workDir,
              forceRefresh: true,
            );
            match = fallbackRes.tasks.where((t) {
              if (current.infoHash.isNotEmpty && t.infoHash.isNotEmpty) {
                return t.infoHash.toLowerCase() ==
                    current.infoHash.toLowerCase();
              }
              return t.name.isNotEmpty &&
                  current.magnetTitle.toLowerCase().contains(
                    t.name.toLowerCase(),
                  );
            }).firstOrNull;
          } catch (_) {}
        }
      }

      if (match != null) {
        if (match.status == CloudOfflineTaskStatus.error) {
          current = current.copyWith(
            status: OfflineQueueStatus.failed,
            statusMessage: '115 离线下载失败（${match.name}）',
          );
          _upsertTask(current);
          onProgress?.call(current);
          return current;
        }
        final stillDownloading =
            match.status == CloudOfflineTaskStatus.init ||
            match.status == CloudOfflineTaskStatus.downloading ||
            (match.status != CloudOfflineTaskStatus.finished &&
                match.percentDone < 100);
        if (stillDownloading) {
          if (_isTaskRemoved(current.id)) return current;
          current = current.copyWith(
            status: OfflineQueueStatus.downloading,
            progress: match.percentDone,
            statusMessage:
                '云端离线中 ${match.percentDone.toStringAsFixed(1)}% · 如为冷门资源可先关闭窗口稍后继续整理',
          );
          _upsertTask(current);
          onProgress?.call(current);
          if (DateTime.now().isAfter(deadline)) {
            current = current.copyWith(
              status: OfflineQueueStatus.downloading,
              statusMessage: '仍在云端离线中，已保存至「离线队列」，完成后点击「继续整理」',
            );
            _upsertTask(current);
            onProgress?.call(current);
            return current;
          }
          await Future<void>.delayed(pollDelay);
          if (_isTaskRemoved(current.id)) return current;
          continue;
        }
      }

      if (_isTaskRemoved(current.id)) return current;
      List<CloudFileEntry> entries = const [];
      try {
        entries = await client.listFiles(current.workDir, forceRefresh: true);
      } catch (_) {}
      if (_isTaskRemoved(current.id)) return current;

      if (entries.isNotEmpty) {
        break;
      }

      if (DateTime.now().isAfter(deadline)) {
        current = current.copyWith(
          status: OfflineQueueStatus.downloading,
          statusMessage: '仍在云端离线中，已保存至「离线队列」，完成后点击「继续整理」',
        );
        _upsertTask(current);
        onProgress?.call(current);
        return current;
      }
      await Future<void>.delayed(pollDelay);
      if (_isTaskRemoved(current.id)) return current;
    }

    try {
      if (_isTaskRemoved(current.id)) return current;
      current = current.copyWith(
        status: OfflineQueueStatus.organizing,
        statusMessage: '云端离线已完成，正在确认全部文件同步稳定...',
      );
      _upsertTask(current);
      onProgress?.call(current);

      var allFiles = await _listRecursively(
        client,
        current.workDir,
        config: config,
      );
      if (_isTaskRemoved(current.id)) return current;
      if (allFiles.isEmpty) {
        current = current.copyWith(
          status: OfflineQueueStatus.downloading,
          statusMessage: '暂存目录尚未刷出文件，请稍后在队列中重试整理',
        );
        _upsertTask(current);
        onProgress?.call(current);
        return current;
      }

      // Verify file count and total size remain stable across 3-second gaps
      // before moving files or deleting the staging directory.
      var stable = false;
      for (var pass = 0; pass < 3; pass++) {
        if (_isTaskRemoved(current.id)) return current;
        final count1 = allFiles.length;
        final bytes1 = allFiles.fold<int>(0, (sum, f) => sum + f.size);
        await Future<void>.delayed(const Duration(seconds: 3));
        if (_isTaskRemoved(current.id)) return current;
        final snapshot2 = await _listRecursively(
          client,
          current.workDir,
          config: config,
        );
        if (_isTaskRemoved(current.id)) return current;
        final count2 = snapshot2.length;
        final bytes2 = snapshot2.fold<int>(0, (sum, f) => sum + f.size);
        allFiles = snapshot2;
        if (count2 == count1 && bytes2 == bytes1) {
          stable = true;
          break;
        }
      }
      if (!stable) {
        current = current.copyWith(
          status: OfflineQueueStatus.downloading,
          statusMessage:
              '云端仍在陆续写入文件（当前 ${allFiles.length} 个），请稍后在离线队列中点击「继续整理」',
        );
        _upsertTask(current);
        onProgress?.call(current);
        return current;
      }

      current = current.copyWith(
        status: OfflineQueueStatus.organizing,
        statusMessage: '正在扫描云端文件并按规则剥离与重命名...',
      );
      _upsertTask(current);
      onProgress?.call(current);

      final keptFiles = <CloudFileEntry>[];
      final strippedAll = <StrippedFileEntry>[];
      for (final file in allFiles) {
        if (file.isDirectory) continue;
        final reason = shouldStripCloudFile(file, config);
        if (reason != null) {
          strippedAll.add(StrippedFileEntry(file: file, reason: reason));
        } else {
          keptFiles.add(file);
        }
      }

      final rawBuckets = splitCloudFilesIntoBuckets(keptFiles, current.workDir);
      var isMultiBucket = rawBuckets.length > 1;
      List<MultiSeasonBucketDraft>? drafts;
      List<RelatedSubjectCandidate> candidates = const [];
      MultiSeasonBucketDraft? mergeSingleDraft;

      if (isMultiBucket) {
        current = current.copyWith(
          status: OfflineQueueStatus.organizing,
          statusMessage:
              '检测到多季/混合合集（${rawBuckets.length} 组），正在查询 Bangumi 各季年份...',
        );
        _upsertTask(current);
        onProgress?.call(current);

        candidates = await _fetchRelatedSubjectCandidates(current);
        if (_isTaskRemoved(current.id)) return current;
        drafts = buildMultiSeasonBuckets(
          rawBuckets: rawBuckets,
          candidates: candidates,
          config: config,
          subgroup: current.subgroup,
          resolution: current.resolution,
        );
      } else if (current.mediaKind == OfflineMediaKind.tv) {
        final keptVideoCount = keptFiles
            .where((f) => isVideoFileName(f.name))
            .length;
        if (keptVideoCount >= 2 &&
            (current.totalEps == null || keptVideoCount > current.totalEps!)) {
          current = current.copyWith(
            status: OfflineQueueStatus.organizing,
            statusMessage: '检测到视频集数较多（$keptVideoCount 集），正在核对 Bangumi 上下部信息...',
          );
          _upsertTask(current);
          onProgress?.call(current);

          candidates = await _fetchRelatedSubjectCandidates(current);
        if (_isTaskRemoved(current.id)) return current;
          final splitDrafts = tryBuildSplitCourBuckets(
            keptFiles: keptFiles,
            currentSubjectId: current.subjectId,
            candidates: candidates,
            config: config,
            subgroup: current.subgroup,
            resolution: current.resolution,
          );
          if (splitDrafts != null && splitDrafts.length >= 2) {
            isMultiBucket = true;
            drafts = splitDrafts;
            mergeSingleDraft = MultiSeasonBucketDraft(
              id: 'merged-${current.subjectId}',
              folderLabel: '不拆分，全部合并入库',
              files: keptFiles,
              videoCount: keptVideoCount,
              subtitleCount: keptFiles
                  .where((f) => isSubtitleFileName(f.name))
                  .length,
              matchedSubject: candidates
                  .where((c) => c.subjectId == current.subjectId)
                  .firstOrNull,
              highConfidence: true,
              included: true,
              mediaKind: current.mediaKind,
              season: current.season,
              animeTitle: current.animeTitle,
              originalTitle: current.originalTitle,
              airDate: current.airDate,
              targetDir: current.targetDir,
            );
          }
        }
      }

      List<MultiSeasonBucketDraft>? chosenBuckets;
      if (isMultiBucket && drafts != null) {
        final needsConfirm =
            config.confirmMultiSeasonOrganize ||
            drafts.any((b) => !b.highConfidence);
        if (needsConfirm) {
          if (onConfirmMultiSeason == null) {
            current = current.copyWith(
              status: OfflineQueueStatus.downloading,
              statusMessage: mergeSingleDraft != null
                  ? '检测到分割放送上下部合集（${drafts.length} 部），请在离线队列中点击「继续整理」确认拆分'
                  : '检测到多季/混合合集（${drafts.length} 组），请在搜索弹窗的离线队列中点击「继续整理」确认分拣',
            );
            _upsertTask(current);
            onProgress?.call(current);
            return current;
          }
          final confirmed = await onConfirmMultiSeason(
            drafts,
            candidates,
            mergeSingleDraft: mergeSingleDraft,
          );
          if (_isTaskRemoved(current.id)) return current;
          if (confirmed == null) {
            current = current.copyWith(
              status: OfflineQueueStatus.downloading,
              statusMessage: '已保留暂存区文件，稍后可在「离线队列 → 继续整理」中分拣入库',
            );
            _upsertTask(current);
            onProgress?.call(current);
            return current;
          }
          chosenBuckets = confirmed.where((b) => b.included).toList();
        } else {
          chosenBuckets = drafts.where((b) => b.included).toList();
        }
      }

      var totalVideos = 0;
      var totalSubtitles = 0;
      final archivedSummaries = <String>[];

      if (isMultiBucket && chosenBuckets != null) {
        for (final bucket in chosenBuckets) {
          if (_isTaskRemoved(current.id)) return current;
          current = current.copyWith(
            status: OfflineQueueStatus.organizing,
            statusMessage: '正在入库：${bucket.animeTitle}...',
          );
          _upsertTask(current);
          onProgress?.call(current);

          final plan = planOrganization(
            files: bucket.files,
            animeTitle: bucket.animeTitle,
            originalTitle: bucket.originalTitle,
            airDate: bucket.airDate,
            mediaKind: bucket.mediaKind,
            season: bucket.season,
            subgroup: current.subgroup,
            resolution: current.resolution,
            targetFolder: bucket.targetDir,
            sourceRoot: current.useStaging ? current.workDir : null,
            config: config,
          );
          if (_isTaskRemoved(current.id)) return current;
          await _executeOrganizationPlan(
            client: client,
            config: config,
            plan: plan,
            targetDir: bucket.targetDir,
          );
          totalVideos += plan.videoCount;
          totalSubtitles += plan.subtitleCount;
          final yr = parseAirDateMeta(bucket.airDate).year;
          final yrLabel = yr.isNotEmpty ? ' ($yr)' : '';
          final prefix = bucket.mediaKind == OfflineMediaKind.movie
              ? '剧场版'
              : '第${bucket.season}季';
          archivedSummaries.add('$prefix ${bucket.animeTitle}$yrLabel');
        }
      } else {
        final plan = planOrganization(
          files: keptFiles,
          animeTitle: current.animeTitle,
          originalTitle: current.originalTitle,
          airDate: current.airDate,
          mediaKind: current.mediaKind,
          season: current.season,
          subgroup: current.subgroup,
          resolution: current.resolution,
          targetFolder: current.targetDir,
          sourceRoot: current.useStaging ? current.workDir : null,
          config: config,
        );
        if (_isTaskRemoved(current.id)) return current;
        await _executeOrganizationPlan(
          client: client,
          config: config,
          plan: plan,
          targetDir: current.targetDir,
        );
        totalVideos = plan.videoCount;
        totalSubtitles = plan.subtitleCount;
      }

      // Step 3: Clean up staging folder or delete stripped files.
      final chosenFileCount = chosenBuckets == null
          ? keptFiles.length
          : chosenBuckets.fold<int>(0, (sum, b) => sum + b.files.length);
      final shouldCleanStaging =
          current.useStaging &&
          config.cleanStagingAfterOrganize &&
          (!isMultiBucket || chosenFileCount >= keptFiles.length);
      if (shouldCleanStaging) {
        try {
          await client.deleteFiles([current.workDir]);
        } catch (_) {}
      } else if (!current.useStaging && strippedAll.isNotEmpty) {
        final paths = strippedAll.map((s) => s.file.fullPath).toList();
        try {
          await client.deleteFiles(paths);
        } catch (_) {}
      }

      // Step 4: Optionally remove completed offline task record (using mount root,
      // never the just-deleted staging workDir).
      String? offlineRecordWarning;
      if (config.removeCompletedOfflineTask && current.infoHash.isNotEmpty) {
        try {
          await client.removeOfflineTasks(
            path: mountRoot,
            infoHashes: [current.infoHash],
            deleteFiles: false,
          );
        } catch (e) {
          offlineRecordWarning = e.toString();
        }
      }

      final partialNote =
          (isMultiBucket && current.useStaging && chosenFileCount < keptFiles.length)
          ? '（未勾选分卷已保留在暂存目录中）'
          : '';
      final baseMsg = archivedSummaries.isNotEmpty
          ? '多季分拣入库完成（${archivedSummaries.join('、')}）：保留视频 $totalVideos 个、字幕 $totalSubtitles 个，剥离杂项 ${strippedAll.length} 个$partialNote'
          : '入库完成：保留视频 $totalVideos 个、字幕 $totalSubtitles 个，剥离杂项 ${strippedAll.length} 个';
      final msg = offlineRecordWarning == null
          ? baseMsg
          : '$baseMsg（注：云端离线记录未清除成功）';
      current = current.copyWith(
        status: OfflineQueueStatus.completed,
        progress: 100,
        keptVideos: totalVideos,
        keptSubtitles: totalSubtitles,
        strippedCount: strippedAll.length,
        statusMessage: msg,
      );
      _upsertTask(current);
      onProgress?.call(current);

      final organizedDirs = (chosenBuckets != null && chosenBuckets.isNotEmpty)
          ? chosenBuckets.map((b) => b.targetDir).toList()
          : <String>[current.targetDir];
      await Cloud115MediaSource.invalidateDirScanCacheForPaths(organizedDirs);

      if (config.autoScanLibraryAfterOrganize && onOrganizeCompleted != null) {
        unawaited(onOrganizeCompleted());
      }
      return current;
    } catch (e) {
      current = current.copyWith(
        status: OfflineQueueStatus.failed,
        statusMessage: '整理失败：$e',
      );
      _upsertTask(current);
      onProgress?.call(current);
      return current;
    }
  }

  Future<void> _executeOrganizationPlan({
    required CloudOfflineClient client,
    required MagnetOfflineConfig config,
    required OrganizationPlan plan,
    required String targetDir,
  }) async {
    await client.ensureDirectory(targetDir);
    final toMoveByDest = <String, List<String>>{};
    for (final action in plan.keepActions) {
      var finalPath = action.source.fullPath;
      if (action.targetName != action.source.name) {
        await client.renameFile(
          filePath: action.source.fullPath,
          newName: action.targetName,
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
        final parent = p.posix.dirname(
          MagnetOfflineConfig.normalizeCloudPath(action.source.fullPath),
        );
        finalPath = parent == '/'
            ? '/${action.targetName}'
            : '$parent/${action.targetName}';
      }
      final currentParent = p.posix.dirname(
        MagnetOfflineConfig.normalizeCloudPath(finalPath),
      );
      if (currentParent != action.targetDir) {
        toMoveByDest.putIfAbsent(action.targetDir, () => []).add(finalPath);
      }
    }

    for (final entry in toMoveByDest.entries) {
      await client.ensureDirectory(entry.key);
      await client.moveFiles(
        filePaths: entry.value,
        destPath: entry.key,
        conflictPolicy: config.conflictPolicy,
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }
}

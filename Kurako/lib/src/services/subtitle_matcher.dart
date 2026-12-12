import 'dart:async' show unawaited;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../rust/models.dart';

const Set<String> kSubtitleExtensions = {
  'ass',
  'ssa',
  'srt',
  'vtt',
  'smi',
  'sami',
  'lrc',
  'sub',
  'mpl',
  'mpl2',
  'sup',
};

bool isSubtitleFileName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot >= name.length - 1) return false;
  return kSubtitleExtensions.contains(name.substring(dot + 1).toLowerCase());
}

class SubtitleMatchConfig {
  const SubtitleMatchConfig({
    this.autoLoadEnabled = true,
    this.exactStemMatch = true,
    this.prefixMatch = true,
    this.titleAndEpisodeMatch = true,
    this.trailingEpisodeOnlyMatch = false,
    this.singleVideoFallback = false,
    this.scriptPreference = 'auto',
  });

  final bool autoLoadEnabled;
  final bool exactStemMatch;
  final bool prefixMatch;
  final bool titleAndEpisodeMatch;
  final bool trailingEpisodeOnlyMatch;
  final bool singleVideoFallback;
  final String scriptPreference; // 'auto' | 'sc' | 'tc'

  SubtitleMatchConfig copyWith({
    bool? autoLoadEnabled,
    bool? exactStemMatch,
    bool? prefixMatch,
    bool? titleAndEpisodeMatch,
    bool? trailingEpisodeOnlyMatch,
    bool? singleVideoFallback,
    String? scriptPreference,
  }) {
    return SubtitleMatchConfig(
      autoLoadEnabled: autoLoadEnabled ?? this.autoLoadEnabled,
      exactStemMatch: exactStemMatch ?? this.exactStemMatch,
      prefixMatch: prefixMatch ?? this.prefixMatch,
      titleAndEpisodeMatch: titleAndEpisodeMatch ?? this.titleAndEpisodeMatch,
      trailingEpisodeOnlyMatch:
          trailingEpisodeOnlyMatch ?? this.trailingEpisodeOnlyMatch,
      singleVideoFallback: singleVideoFallback ?? this.singleVideoFallback,
      scriptPreference: scriptPreference ?? this.scriptPreference,
    );
  }

  static const _kAutoLoad = 'sub_match_auto_load';
  static const _kExactStem = 'sub_match_exact_stem';
  static const _kPrefix = 'sub_match_prefix';
  static const _kTitleEpisode = 'sub_match_title_episode';
  static const _kTrailingEpisode = 'sub_match_trailing_episode';
  static const _kSingleVideo = 'sub_match_single_video';
  static const _kScriptPref = 'sub_match_script_pref';

  static Future<SubtitleMatchConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    final script = prefs.getString(_kScriptPref) ?? 'auto';
    return SubtitleMatchConfig(
      autoLoadEnabled: prefs.getBool(_kAutoLoad) ?? true,
      exactStemMatch: prefs.getBool(_kExactStem) ?? true,
      prefixMatch: prefs.getBool(_kPrefix) ?? true,
      titleAndEpisodeMatch: prefs.getBool(_kTitleEpisode) ?? true,
      trailingEpisodeOnlyMatch: prefs.getBool(_kTrailingEpisode) ?? false,
      singleVideoFallback: prefs.getBool(_kSingleVideo) ?? false,
      scriptPreference:
          (script == 'sc' || script == 'tc') ? script : 'auto',
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoLoad, autoLoadEnabled);
    await prefs.setBool(_kExactStem, exactStemMatch);
    await prefs.setBool(_kPrefix, prefixMatch);
    await prefs.setBool(_kTitleEpisode, titleAndEpisodeMatch);
    await prefs.setBool(_kTrailingEpisode, trailingEpisodeOnlyMatch);
    await prefs.setBool(_kSingleVideo, singleVideoFallback);
    await prefs.setString(_kScriptPref, scriptPreference);
  }
}

final subtitleMatchConfigProvider =
    NotifierProvider<SubtitleMatchConfigNotifier, SubtitleMatchConfig>(
      SubtitleMatchConfigNotifier.new,
    );

class SubtitleMatchConfigNotifier extends Notifier<SubtitleMatchConfig> {
  @override
  SubtitleMatchConfig build() {
    unawaited(_load());
    return const SubtitleMatchConfig();
  }

  Future<void> _load() async {
    final loaded = await SubtitleMatchConfig.load();
    if (ref.mounted) state = loaded;
  }

  Future<void> update(SubtitleMatchConfig next) async {
    state = next;
    await next.save();
  }
}

class SubtitleMatcher {
  static const List<String> _kSimplifiedCjkMarkers = [
    '简体',
    '简中',
    '简日',
    '简英',
    '简',
  ];
  static const List<String> _kTraditionalCjkMarkers = [
    '繁体',
    '繁中',
    '繁日',
    '繁英',
    '繁',
  ];
  static const List<String> _kGenericChineseCjkMarkers = [
    '中文',
    '中字',
    '中日',
    '中英',
    '双语',
  ];
  static final RegExp _reSimplifiedAscii = RegExp(
    r'(?:^|[^a-z0-9])(sc|chs|gb|gbk|hans|zh[-_]?cn|zh[-_]?hans|jpsc|scjp|chsjp|simplified)(?:$|[^a-z0-9])',
  );
  static final RegExp _reTraditionalAscii = RegExp(
    r'(?:^|[^a-z0-9])(tc|cht|big5|hant|zh[-_]?tw|zh[-_]?hk|zh[-_]?hant|jptc|tcjp|chtjp|traditional)(?:$|[^a-z0-9])',
  );
  static final RegExp _reGenericChineseAscii = RegExp(
    r'(?:^|[^a-z0-9])(zh|chi|zho|cmn)(?:$|[^a-z0-9])',
  );
  static const Set<String> _kBoundaryChars = {'.', ' ', '[', '(', '_', '-'};
  static const Set<String> _kWeakTitles = {
    'ep',
    'episode',
    'video',
    'subtitle',
    'sub',
  };

  static final RegExp _reAmbiguousEpisode = RegExp(
    r'(?:^|[^0-9])(?:ep(?:isode)?\s*)?\d{1,4}\s*(?:[-~～]|\.)\s*\d{1,4}(?:[^0-9]|$)',
    caseSensitive: false,
  );
  static final RegExp _reBracketBlock = RegExp(r'\[[^\]]*\]|\([^\)]*\)|【[^】]*】');
  static final RegExp _reTechOrLangToken = RegExp(
    r'^(ma10p|ma|hi10p|hi10|10bit|8bit|yuv420p10|x264|x265|h264|h265|hevc|avc|av1|vc-1|aac|aacx?\d?|ac3|eac3|flac|flacx?\d?|dts|dtshd|truehd|opus|mp3|bdrip|bd|bdbox|bdmv|bluray|blu-ray|web|webrip|web-dl|webdl|dvd|dvdrip|hdtv|remux|big5|gb|gbk|chs|cht|jpsc|jptc|jpn|jp|sc|tc|hans|hant|simplified|traditional|简|繁|日|简体|繁体|简中|繁中|简日|繁日|简繁|中日|内封|外挂|内嵌|字幕|双语|repack|v\d+|1080p|720p|480p|2160p|1440p|4k|\d{3,4}x\d{3,4})$',
    caseSensitive: false,
  );
  static final RegExp _reTrailingBracketTechOrLang = RegExp(
    r'\s*[\[\(【][^\]\)】]{1,96}[\]\)】]$',
  );
  static final RegExp _reTrailingLangDot = RegExp(
    r'(?:[\._\-\s]+(?:sc|tc|chs|cht|jpsc|jptc|gb|big5|jp|jpn|hans|hant|simplified|traditional|简体|繁体|简中|繁中|简日|繁日|简繁|简|繁))+$',
    caseSensitive: false,
  );
  static final RegExp _reTrailingTechTail = RegExp(
    r'(?:[\s._\-]+(?:1080p|720p|480p|2160p|1440p|4k|\d{3,4}x\d{3,4}|bdrip|bdmv|bd|web-?dl|webrip|bluray|blu-?ray|remux|raws|hevc|avc|x264|x265|h264|h265|ma10p|hi10p?|10bit|8bit|aacx?\d?|flacx?\d?|ac3|eac3|dts|opus|mp3))+$',
    caseSensitive: false,
  );
  static final RegExp _reMidEpisodeBeforeBracket = RegExp(
    r'(?:[Ss]\d{1,2}[Ee](\d{1,4})|(?:^|[\s._\-\[\(【])(?:[Ee][Pp]?|第)\s*(\d{1,4})(?:[话話集])?|[\s._\-](\d{1,3}))(?:[vV]\d+)?(?=\s*[\[\(【])',
  );

  static final RegExp _reEndSxxExx = RegExp(
    r'[Ss]\d{1,2}[Ee](\d{1,4})(?:[vV]\d+)?$',
  );
  static final RegExp _reEndExplicitEp = RegExp(
    r'(?:^|[\s._\-\[\(【])(?:[Ee][Pp]?|第)\s*(\d{1,4})(?:[话話集])?(?:[vV]\d+)?[\]\)】]?$',
  );
  static final RegExp _reEndSeparatedNum = RegExp(
    r'[\s._\-\[\(【](\d{1,3})(?:[vV]\d+)?[\]\)】]?$',
  );
  static final RegExp _rePureNum = RegExp(r'^(\d{1,3})(?:[vV]\d+)?$');
  static final RegExp _reCopyMarker = RegExp(r'\s*\(\d+\)$');
  static final RegExp _reYearParen = RegExp(r'\s*[\(\[]?(19|20)\d{2}[\)\]]?$');

  static List<SubtitleCandidate> match({
    required String videoFileName,
    required List<SubtitleCandidate> allDirSubtitles,
    required SubtitleMatchConfig config,
    int videoCountInDir = 0,
  }) {
    if (!config.autoLoadEnabled || allDirSubtitles.isEmpty) {
      return const [];
    }

    final videoStem = _stemOf(videoFileName);
    final videoLower = videoStem.toLowerCase();
    final videoAmbiguous = _reAmbiguousEpisode.hasMatch(videoStem);
    final videoTitleEp = _parseTitleAndEpisode(videoStem);
    final videoTrailingEp = extractTrailingEpisode(videoStem);

    final matched = <SubtitleCandidate>[];
    final seenUris = <String>{};

    void addCandidate(SubtitleCandidate c) {
      if (seenUris.add(c.uri)) matched.add(c);
    }

    for (final sub in allDirSubtitles) {
      if (!isSubtitleFileName(sub.fileName) || sub.fileName == videoFileName) {
        continue;
      }
      final subStem = _stemOf(sub.fileName);
      final subLower = subStem.toLowerCase();

      // 1. Exact stem match
      if (config.exactStemMatch && subLower == videoLower) {
        addCandidate(sub);
        continue;
      }

      final subAmbiguous =
          _reAmbiguousEpisode.hasMatch(subStem) && subLower != videoLower;
      if (subAmbiguous) continue;

      // 2. Prefix + separator match
      if (config.prefixMatch && subLower.startsWith(videoLower)) {
        final suffix = subLower.substring(videoLower.length);
        if (suffix.isEmpty || _kBoundaryChars.contains(suffix[0])) {
          addCandidate(sub);
          continue;
        }
      }

      if (videoAmbiguous) continue;

      // 3. Title key + episode match
      if (config.titleAndEpisodeMatch && videoTitleEp != null) {
        final subTitleEp = _parseTitleAndEpisode(subStem);
        if (subTitleEp != null &&
            subTitleEp.episode == videoTitleEp.episode &&
            subTitleEp.titleKey == videoTitleEp.titleKey) {
          addCandidate(sub);
          continue;
        }
      }

      // 4. Trailing episode number only match (ignores mid-title numbers)
      if (config.trailingEpisodeOnlyMatch && videoTrailingEp != null) {
        final subTrailingEp = extractTrailingEpisode(subStem);
        if (subTrailingEp != null && subTrailingEp == videoTrailingEp) {
          addCandidate(sub);
          continue;
        }
      }
    }

    // 5. Single-video directory fallback (movie / standalone OVA)
    if (matched.isEmpty && config.singleVideoFallback && videoCountInDir == 1) {
      for (final sub in allDirSubtitles) {
        if (isSubtitleFileName(sub.fileName) && sub.fileName != videoFileName) {
          addCandidate(sub);
        }
      }
    }

    final preferTraditional = _prefersTraditional(config.scriptPreference);
    matched.sort((a, b) {
      final scoreCmp = _scriptScore(
        b.fileName.toLowerCase(),
        preferTraditional,
      ).compareTo(_scriptScore(a.fileName.toLowerCase(), preferTraditional));
      if (scoreCmp != 0) return scoreCmp;
      return a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase());
    });
    return matched;
  }

  /// Extract episode number ONLY from the end of a filename stem (after stripping
  /// file extension and trailing language/tech tags/years). This avoids picking up
  /// numbers inside anime titles such as `86`, `Mob Psycho 100`, or `2077`.
  static int? extractTrailingEpisode(String stem) {
    var cleaned = stem.trim();
    if (cleaned.isEmpty) return null;

    // Iteratively strip trailing copy markers, unmatched closing brackets,
    // language tags, tech suffixes, and bracketed non-episode tags from the end.
    for (var i = 0; i < 8; i++) {
      final prev = cleaned;
      cleaned = _stripTrailingUnbalancedCloseBracket(cleaned);
      cleaned = cleaned.replaceFirst(_reCopyMarker, '').trim();
      cleaned = cleaned.replaceFirst(_reTrailingLangDot, '').trim();
      cleaned = cleaned.replaceFirst(_reTrailingTechTail, '').trim();

      final m = _reTrailingBracketTechOrLang.firstMatch(cleaned);
      if (m != null) {
        final trimmedTail = m.group(0)!.trim();
        // Only strip bracket block if it does NOT look like a standalone "[01]" episode.
        final inner = trimmedTail.substring(1, trimmedTail.length - 1).trim();
        final isPureSmallEp =
            RegExp(r'^\d{1,3}(?:[vV]\d+)?$').hasMatch(inner) &&
            !_isLikelyYearOrRes(inner);
        final isExplicitEpTag = RegExp(
          r'^(?:[Ee][Pp]?|第)?\d{1,3}[话話集]?$',
        ).hasMatch(inner);
        if (!isPureSmallEp && !isExplicitEpTag) {
          cleaned = cleaned.substring(0, m.start).trim();
        }
      }

      cleaned = cleaned.replaceFirst(_reYearParen, '').trim();
      if (cleaned == prev) break;
    }

    cleaned = cleaned.replaceAll(RegExp(r'[\s._\-]+$'), '').trim();
    if (cleaned.isEmpty) return null;

    for (final re in [
      _reEndSxxExx,
      _reEndExplicitEp,
      _rePureNum,
      _reEndSeparatedNum,
    ]) {
      final match = re.firstMatch(cleaned);
      if (match != null) {
        final raw = match.group(1)!;
        final ep = int.tryParse(raw);
        if (ep != null && ep > 0 && ep < 1900) {
          return ep;
        }
      }
    }

    // Secondary fallback: episode number placed immediately before a bracketed
    // technical tag block when trailing junk prevented normal tail stripping.
    final midMatches = _reMidEpisodeBeforeBracket.allMatches(cleaned).toList();
    for (final match in midMatches.reversed) {
      final raw = match.group(1) ?? match.group(2) ?? match.group(3);
      if (raw == null) continue;
      if (_isLikelyYearOrRes(raw)) continue;
      final ep = int.tryParse(raw);
      if (ep != null && ep > 0 && ep < 1900) {
        return ep;
      }
    }
    return null;
  }

  static String _stripTrailingUnbalancedCloseBracket(String input) {
    var s = input;
    while (s.isNotEmpty) {
      final last = s[s.length - 1];
      String? open;
      if (last == ']') {
        open = '[';
      } else if (last == ')') {
        open = '(';
      } else if (last == '】') {
        open = '【';
      }
      if (open == null) break;
      final openCount = open.allMatches(s).length;
      final closeCount = last.allMatches(s).length;
      if (closeCount > openCount) {
        s = s.substring(0, s.length - 1).trimRight();
      } else {
        break;
      }
    }
    return s;
  }

  static bool _isLikelyYearOrRes(String s) {
    final n = int.tryParse(s);
    if (n == null) return true;
    return n >= 1900 || n == 480 || n == 720 || n == 1080 || n == 1440 || n == 2160;
  }

  static _TitleEpisode? _parseTitleAndEpisode(String stem) {
    final ep = extractTrailingEpisode(stem);
    if (ep == null) return null;

    // Remove bracketed groups like fansub/codec tags, then tokenize remainder.
    var text = stem.replaceAll(_reBracketBlock, ' ').trim();
    if (text.isEmpty) {
      // Fallback: sometimes title itself is inside second bracket block.
      final blocks = _reBracketBlock
          .allMatches(stem)
          .map((m) => m.group(0)!)
          .map((b) => b.substring(1, b.length - 1).trim())
          .where((b) => !_reTechOrLangToken.hasMatch(b) && int.tryParse(b) == null)
          .toList();
      if (blocks.length >= 2) {
        text = blocks[1];
      } else if (blocks.isNotEmpty) {
        text = blocks.first;
      }
    }

    // Remove trailing episode / season marker from title portion.
    text = text
        .replaceFirst(
          RegExp(
            r'[\s._\-]*(?:[Ss]\d{1,2})?(?:[Ee][Pp]?|第)?\s*\d{1,4}(?:[话話集])?(?:[vV]\d+)?.*$',
          ),
          '',
        )
        .trim();

    final tokens = text
        .split(RegExp(r'[\s._\-]+'))
        .where((t) => t.isNotEmpty && !_reTechOrLangToken.hasMatch(t))
        .join(' ');
    final key = _groupKey(tokens);
    if (key.length < 3) return null;
    if (RegExp(r'^\d+$').hasMatch(key)) return null;
    if (_kWeakTitles.contains(key)) return null;
    return _TitleEpisode(key, ep);
  }

  static String _groupKey(String title) {
    return title
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
  }

  static String _stemOf(String fileName) {
    final dot = fileName.lastIndexOf('.');
    return dot > 0 ? fileName.substring(0, dot) : fileName;
  }

  static bool _prefersTraditional(String pref) {
    if (pref == 'tc') return true;
    if (pref == 'sc') return false;
    final locale = WidgetsBinding.instance.platformDispatcher.locale;
    if (locale.languageCode != 'zh') return false;
    switch (locale.scriptCode?.toLowerCase()) {
      case 'hant':
        return true;
      case 'hans':
        return false;
    }
    final region = locale.countryCode?.toUpperCase();
    return region == 'TW' || region == 'HK' || region == 'MO';
  }

  static int _scriptScore(String textLower, bool preferTraditional) {
    final matchesSimplified =
        _kSimplifiedCjkMarkers.any(textLower.contains) ||
        _reSimplifiedAscii.hasMatch(textLower);
    final matchesTraditional =
        _kTraditionalCjkMarkers.any(textLower.contains) ||
        _reTraditionalAscii.hasMatch(textLower);
    final matchesGenericChinese =
        _kGenericChineseCjkMarkers.any(textLower.contains) ||
        _reGenericChineseAscii.hasMatch(textLower);

    final preferredMatch =
        preferTraditional ? matchesTraditional : matchesSimplified;
    final secondaryMatch =
        preferTraditional ? matchesSimplified : matchesTraditional;
    if (preferredMatch) return 3;
    if (secondaryMatch) return 2;
    if (matchesGenericChinese) return 1;
    return 0;
  }
}

class _TitleEpisode {
  const _TitleEpisode(this.titleKey, this.episode);
  final String titleKey;
  final int episode;
}

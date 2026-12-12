import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

import '../rust/models.dart';
import 'subtitle_matcher.dart';

enum MatchConfidence { exact, fuzzy, none }

class AssrtQuotaResult {
  const AssrtQuotaResult({
    required this.ok,
    required this.quota,
    required this.message,
  });

  final bool ok;
  final int quota;
  final String message;
}

class AssrtSubSummary {
  const AssrtSubSummary({
    required this.id,
    required this.nativeName,
    required this.videoname,
    required this.subtype,
    required this.releaseSite,
    required this.uploadTime,
    required this.voteScore,
    required this.langDesc,
    required this.isChinese,
    required this.isSimplified,
    required this.isTraditional,
    required this.isLikelyCollection,
  });

  final int id;
  final String nativeName;
  final String videoname;
  final String subtype;
  final String releaseSite;
  final String uploadTime;
  final int voteScore;
  final String langDesc;
  final bool isChinese;
  final bool isSimplified;
  final bool isTraditional;
  final bool isLikelyCollection;

  String get displayTitle {
    if (nativeName.trim().isNotEmpty) return nativeName.trim();
    if (videoname.trim().isNotEmpty) return videoname.trim();
    return '字幕 #$id';
  }

  factory AssrtSubSummary.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as num?)?.toInt() ?? 0;
    final nativeName = (json['native_name'] as String? ?? '').trim();
    final videoname = (json['videoname'] as String? ?? '').trim();
    final subtype = (json['subtype'] as String? ?? '').trim();
    final releaseSite = (json['release_site'] as String? ?? '').trim();
    final uploadTime = '${json['upload_time'] ?? ''}'.trim();
    final voteScore = (json['vote_score'] as num?)?.toInt() ?? 0;

    final langMap = json['lang'] as Map<String, dynamic>?;
    final langDesc = (langMap?['desc'] as String? ?? '').trim();
    final rawLangList = langMap?['langlist'];

    final langTokens = <String>[];
    if (rawLangList is Map) {
      for (final entry in rawLangList.entries) {
        if (entry.value == true || entry.value == 1 || entry.value == '1') {
          langTokens.add(entry.key.toString().toLowerCase());
        }
      }
    } else if (rawLangList is List) {
      for (final item in rawLangList) {
        langTokens.add(item.toString().toLowerCase());
      }
    } else if (rawLangList is String) {
      langTokens.add(rawLangList.toLowerCase());
    }

    final combinedLower = [
      nativeName,
      videoname,
      langDesc,
      langTokens.join(' '),
    ].join(' ').toLowerCase();

    final hasChs = langTokens.contains('langchs') ||
        _reSimplifiedTag.hasMatch(combinedLower) ||
        combinedLower.contains('简体') ||
        combinedLower.contains('简中') ||
        combinedLower.contains('简日') ||
        combinedLower.contains('简英');
    final hasCht = langTokens.contains('langcht') ||
        _reTraditionalTag.hasMatch(combinedLower) ||
        combinedLower.contains('繁体') ||
        combinedLower.contains('繁中') ||
        combinedLower.contains('繁日') ||
        combinedLower.contains('繁英');
    final hasZh = hasChs ||
        hasCht ||
        langTokens.any(
          (t) =>
              t.contains('chi') ||
              t.contains('chs') ||
              t.contains('cht') ||
              t.contains('langdou') ||
              t == 'zh',
        ) ||
        combinedLower.contains('中文') ||
        combinedLower.contains('中字') ||
        combinedLower.contains('双语') ||
        combinedLower.contains('chinese');

    final filelist = json['filelist'] as List?;
    final hasRange = _reEpisodeRange.hasMatch(combinedLower);
    final likelyCollection = (filelist != null && filelist.length > 1) ||
        hasRange ||
        combinedLower.contains('合集') ||
        combinedLower.contains('全集') ||
        combinedLower.contains('全话') ||
        combinedLower.contains('complete') ||
        combinedLower.contains('batch') ||
        _reAllEps.hasMatch(combinedLower);

    return AssrtSubSummary(
      id: id,
      nativeName: nativeName,
      videoname: videoname,
      subtype: subtype,
      releaseSite: releaseSite,
      uploadTime: uploadTime,
      voteScore: voteScore,
      langDesc: langDesc,
      isChinese: hasZh,
      isSimplified: hasChs,
      isTraditional: hasCht,
      isLikelyCollection: likelyCollection,
    );
  }
}

class AssrtFileEntry {
  const AssrtFileEntry({
    required this.fileName,
    required this.sizeLabel,
  });

  final String fileName;
  final String sizeLabel;

  factory AssrtFileEntry.fromJson(Map<String, dynamic> json) {
    final name = (json['f'] as String? ?? json['name'] as String? ?? '').trim();
    final rawSize = json['s'] ?? json['size'];
    String sizeLabel = '';
    if (rawSize is num) {
      sizeLabel = _formatBytes(rawSize.toInt());
    } else if (rawSize is String) {
      sizeLabel = rawSize.trim();
    }
    return AssrtFileEntry(fileName: name, sizeLabel: sizeLabel);
  }
}

class AssrtSubDetail {
  const AssrtSubDetail({
    required this.id,
    required this.nativeName,
    required this.filename,
    required this.subtype,
    required this.downloadUrl,
    required this.filelist,
  });

  final int id;
  final String nativeName;
  final String filename;
  final String subtype;
  final String downloadUrl;
  final List<AssrtFileEntry> filelist;

  factory AssrtSubDetail.fromResponseJson(Map<String, dynamic> root) {
    final sub = root['sub'] as Map<String, dynamic>? ?? const {};
    Map<String, dynamic>? detail = sub['detail'] as Map<String, dynamic>?;
    if (detail == null) {
      final subs = sub['subs'] as List?;
      if (subs != null && subs.isNotEmpty && subs.first is Map) {
        detail = Map<String, dynamic>.from(subs.first as Map);
      }
    }
    if (detail == null) {
      throw const FormatException('Assrt 详情接口未返回字幕详情节点');
    }

    final filesRaw = detail['filelist'] as List? ?? const [];
    final filelist = <AssrtFileEntry>[
      for (final item in filesRaw)
        if (item is Map)
          AssrtFileEntry.fromJson(Map<String, dynamic>.from(item)),
    ];

    final url = (detail['url'] as String? ?? '').trim();
    if (url.isEmpty) {
      throw const FormatException('该字幕条目的下载链接为空（可能已失效）');
    }

    return AssrtSubDetail(
      id: (detail['id'] as num?)?.toInt() ?? 0,
      nativeName: (detail['native_name'] as String? ?? '').trim(),
      filename: (detail['filename'] as String? ?? '').trim(),
      subtype: (detail['subtype'] as String? ?? '').trim(),
      downloadUrl: url,
      filelist: filelist,
    );
  }
}

class ExtractedSubFile {
  const ExtractedSubFile({
    required this.relativePath,
    required this.localPath,
    required this.fileName,
    required this.sizeBytes,
    required this.folderGroup,
    required this.scriptTag,
    required this.seasonNo,
    required this.episodeNo,
  });

  final String relativePath;
  final String localPath;
  final String fileName;
  final int sizeBytes;
  final String folderGroup;
  final String scriptTag; // 'sc' | 'tc' | ''
  final int? seasonNo;
  final int? episodeNo;
}

class EpisodeSubtitleAssignment {
  const EpisodeSubtitleAssignment({
    required this.episode,
    required this.subtitle,
    required this.included,
    required this.confidence,
    required this.targetFileName,
  });

  final Episode episode;
  final ExtractedSubFile? subtitle;
  final bool included;
  final MatchConfidence confidence;
  final String targetFileName;

  EpisodeSubtitleAssignment copyWith({
    ExtractedSubFile? subtitle,
    bool clearSubtitle = false,
    bool? included,
    MatchConfidence? confidence,
    String? targetFileName,
  }) {
    return EpisodeSubtitleAssignment(
      episode: episode,
      subtitle: clearSubtitle ? null : (subtitle ?? this.subtitle),
      included: included ?? this.included,
      confidence: confidence ?? this.confidence,
      targetFileName: targetFileName ?? this.targetFileName,
    );
  }
}

final RegExp _reSimplifiedTag = RegExp(
  r'(?:^|[^a-z0-9])(sc|chs|gb|gbk|hans|zh[-_]?cn|zh[-_]?hans|jpsc|scjp|chsjp|simplified)(?:$|[^a-z0-9])',
);
final RegExp _reTraditionalTag = RegExp(
  r'(?:^|[^a-z0-9])(tc|cht|big5|hant|zh[-_]?tw|zh[-_]?hk|zh[-_]?hant|jptc|tcjp|chtjp|traditional)(?:$|[^a-z0-9])',
);
final RegExp _reEpisodeRange = RegExp(
  r'(?:^|[^0-9])0?1\s*[-~～]\s*(?:0?[6-9]|[1-9]\d)(?:[^0-9]|$)',
);
final RegExp _reAllEps = RegExp(r'全\s*\d{1,3}\s*[话話集]');
final RegExp _reSeasonMarker = RegExp(
  r'(?:^|[^a-z0-9])(?:s|season\s*)0?(\d{1,2})(?:[^a-z0-9]|$)',
  caseSensitive: false,
);
final RegExp _reCnSeasonMarker = RegExp(r'第\s*([1-9一二三四五六七八九十])\s*[季部]');
final RegExp _reExtraTrackMarker = RegExp(
  r'(?:^|[^a-z0-9])(ncop|nced|op\d*|ed\d*|pv\d*|cm\d*|menu\d*|creditless)(?:$|[^a-z0-9])',
  caseSensitive: false,
);

String _formatBytes(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class AssrtService {
  AssrtService._();

  static final AssrtService instance = AssrtService._();
  static const String _baseUrl = 'https://api.assrt.net';
  static const String _tokenStorageKey = 'kurako.assrt.api_token';
  static const Duration _apiTimeout = Duration(seconds: 15);
  static const Duration _downloadTimeout = Duration(seconds: 60);
  static const MethodChannel _channel = MethodChannel('kurako/mpvex');

  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  Future<String> loadToken() async {
    try {
      return (await _storage.read(key: _tokenStorageKey) ?? '').trim();
    } catch (_) {
      return '';
    }
  }

  Future<void> saveToken(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      await _storage.delete(key: _tokenStorageKey);
    } else {
      await _storage.write(key: _tokenStorageKey, value: trimmed);
    }
  }

  Future<AssrtQuotaResult> testQuota(String token) async {
    final clean = token.trim();
    if (clean.isEmpty) {
      return const AssrtQuotaResult(
        ok: false,
        quota: 0,
        message: '请先填写 API Token',
      );
    }
    try {
      final json = await _getJson('/v1/user/quota', {'token': clean});
      final user = json['user'] as Map<String, dynamic>? ?? const {};
      final quota = (user['quota'] as num?)?.toInt() ?? 0;
      return AssrtQuotaResult(
        ok: true,
        quota: quota,
        message: '连接成功，当前可用配额：$quota',
      );
    } catch (e) {
      return AssrtQuotaResult(
        ok: false,
        quota: 0,
        message: _friendlyError(e),
      );
    }
  }

  Future<List<AssrtSubSummary>> searchSubtitles({
    required String token,
    required String query,
    int count = 15,
  }) async {
    final cleanToken = token.trim();
    final cleanQuery = query.trim();
    if (cleanToken.isEmpty) {
      throw Exception('未配置射手网（伪）API Token');
    }
    if (cleanQuery.isEmpty) return const [];

    final json = await _getJson('/v1/sub/search', {
      'token': cleanToken,
      'q': cleanQuery,
      'cnt': '$count',
      'pos': '0',
      'is_file': '1',
    });
    final sub = json['sub'] as Map<String, dynamic>? ?? const {};
    final list = sub['subs'] as List? ?? const [];
    return [
      for (final item in list)
        if (item is Map)
          AssrtSubSummary.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  Future<List<AssrtSubSummary>> searchDual({
    required String token,
    required List<String> queries,
  }) async {
    final seenQueries = <String>{};
    final cleanQueries = <String>[];
    for (final raw in queries) {
      final q = raw.trim();
      if (q.isEmpty) continue;
      if (seenQueries.add(q.toLowerCase())) {
        cleanQueries.add(q);
      }
    }
    if (cleanQueries.isEmpty) return const [];

    final byId = <int, AssrtSubSummary>{};
    Object? lastError;
    var anySucceeded = false;

    for (final q in cleanQueries) {
      try {
        final items = await searchSubtitles(token: token, query: q);
        anySucceeded = true;
        for (final item in items) {
          if (item.id <= 0) continue;
          byId.putIfAbsent(item.id, () => item);
        }
      } catch (e) {
        lastError = e;
      }
    }

    if (!anySucceeded && lastError != null) {
      throw lastError;
    }

    final merged = byId.values.toList();
    merged.sort(compareSummaries);
    return merged;
  }

  static int compareSummaries(AssrtSubSummary a, AssrtSubSummary b) {
    int boolCmp(bool av, bool bv) => (bv ? 1 : 0).compareTo(av ? 1 : 0);

    var cmp = boolCmp(a.isChinese, b.isChinese);
    if (cmp != 0) return cmp;
    cmp = boolCmp(a.isLikelyCollection, b.isLikelyCollection);
    if (cmp != 0) return cmp;
    cmp = boolCmp(a.isSimplified, b.isSimplified);
    if (cmp != 0) return cmp;
    cmp = boolCmp(a.isTraditional, b.isTraditional);
    if (cmp != 0) return cmp;

    final aAss = a.subtype.toLowerCase().contains('ass') ||
        a.subtype.toLowerCase().contains('ssa');
    final bAss = b.subtype.toLowerCase().contains('ass') ||
        b.subtype.toLowerCase().contains('ssa');
    cmp = boolCmp(aAss, bAss);
    if (cmp != 0) return cmp;

    cmp = b.voteScore.compareTo(a.voteScore);
    if (cmp != 0) return cmp;
    return b.uploadTime.compareTo(a.uploadTime);
  }

  Future<AssrtSubDetail> fetchDetail({
    required String token,
    required int id,
  }) async {
    final json = await _getJson('/v1/sub/detail', {
      'token': token.trim(),
      'id': '$id',
    });
    return AssrtSubDetail.fromResponseJson(json);
  }

  /// Downloads [url] to a file under [destDir], returning the local path and
  /// suggested original filename (from URL or Content-Disposition header).
  Future<({String filePath, String fileName})> downloadArchive({
    required String url,
    required String destDir,
    String? fallbackFileName,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    bool Function()? isCancelled,
  }) async {
    await Directory(destDir).create(recursive: true);
    final client = HttpClient()..connectionTimeout = _apiTimeout;
    try {
      final uri = Uri.parse(url);
      final req = await client.getUrl(uri).timeout(_apiTimeout);
      final resp = await req.close().timeout(_downloadTimeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('下载失败 (HTTP ${resp.statusCode})', uri: uri);
      }

      var fileName = _fileNameFromHeadersOrUri(
        resp.headers.value('content-disposition'),
        uri,
        fallbackFileName,
      );
      if (fileName.isEmpty) fileName = 'subtitle_bundle.bin';

      final outPath = p.join(destDir, fileName);
      final outFile = File(outPath);
      final sink = outFile.openWrite();
      final total = resp.contentLength;
      var received = 0;

      try {
        await for (final chunk in resp.timeout(_downloadTimeout)) {
          if (isCancelled != null && isCancelled()) {
            throw const CancelledException();
          }
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      return (filePath: outPath, fileName: fileName);
    } finally {
      client.close(force: true);
    }
  }

  Future<List<ExtractedSubFile>> prepareExtractedSubtitles({
    required String downloadedPath,
    required String extractDir,
  }) async {
    await Directory(extractDir).create(recursive: true);
    final ext = p.extension(downloadedPath).toLowerCase().replaceFirst('.', '');
    final isArchiveMagic = await _looksLikeArchive(downloadedPath);

    if (!isArchiveMagic && kSubtitleExtensions.contains(ext)) {
      final file = File(downloadedPath);
      final size = await file.length();
      final fileName = p.basename(downloadedPath);
      return [parseExtractedEntry(relativePath: fileName, localPath: downloadedPath, sizeBytes: size)];
    }

    if (Platform.isAndroid) {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'extractArchive',
        {
          'archivePath': downloadedPath,
          'destDir': extractDir,
          'allowedExtensions': kSubtitleExtensions.toList(),
          'flatten': false,
          'skipExisting': false,
        },
      );
      final list = raw?['extracted'] as List? ?? const [];
      final items = <ExtractedSubFile>[];
      for (final item in list) {
        if (item is! Map) continue;
        final rel = item['relativePath']?.toString() ?? '';
        final local = item['localPath']?.toString() ?? '';
        final size = (item['size'] as num?)?.toInt() ?? 0;
        if (rel.isEmpty || local.isEmpty) continue;
        items.add(
          parseExtractedEntry(
            relativePath: rel,
            localPath: local,
            sizeBytes: size,
          ),
        );
      }
      items.sort(
        (a, b) => a.relativePath.toLowerCase().compareTo(
          b.relativePath.toLowerCase(),
        ),
      );
      return items;
    }

    throw UnsupportedError('当前平台暂不支持自动解压，请使用单字幕文件或 Android 端');
  }

  static ExtractedSubFile parseExtractedEntry({
    required String relativePath,
    required String localPath,
    required int sizeBytes,
  }) {
    final normalized = relativePath.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    final fileName = slash >= 0 ? normalized.substring(slash + 1) : normalized;
    final folderGroup = slash > 0 ? normalized.substring(0, slash) : '根目录';
    final lowerAll = normalized.toLowerCase();

    final scriptTag = detectScriptTag(lowerAll);
    final seasonNo = extractSeasonNumber(normalized);
    final stem = fileName.contains('.')
        ? fileName.substring(0, fileName.lastIndexOf('.'))
        : fileName;
    final epNo = _reExtraTrackMarker.hasMatch(fileName)
        ? null
        : SubtitleMatcher.extractTrailingEpisode(stem);

    return ExtractedSubFile(
      relativePath: normalized,
      localPath: localPath,
      fileName: fileName,
      sizeBytes: sizeBytes,
      folderGroup: folderGroup,
      scriptTag: scriptTag,
      seasonNo: seasonNo,
      episodeNo: epNo,
    );
  }

  static String detectScriptTag(String textLower) {
    final isSc = _reSimplifiedTag.hasMatch(textLower) ||
        textLower.contains('简体') ||
        textLower.contains('简中') ||
        textLower.contains('简日') ||
        textLower.contains('简英') ||
        textLower.contains('简');
    final isTc = _reTraditionalTag.hasMatch(textLower) ||
        textLower.contains('繁体') ||
        textLower.contains('繁中') ||
        textLower.contains('繁日') ||
        textLower.contains('繁英') ||
        textLower.contains('繁');
    if (isSc && !isTc) return 'sc';
    if (isTc && !isSc) return 'tc';
    if (isSc) return 'sc';
    return '';
  }

  static int? extractSeasonNumber(String text) {
    final m = _reSeasonMarker.firstMatch(text);
    if (m != null) {
      return int.tryParse(m.group(1)!);
    }
    final cn = _reCnSeasonMarker.firstMatch(text);
    if (cn != null) {
      return _cnDigitToInt(cn.group(1)!);
    }
    return null;
  }

  static int? _cnDigitToInt(String s) {
    const map = {
      '1': 1,
      '2': 2,
      '3': 3,
      '4': 4,
      '5': 5,
      '6': 6,
      '7': 7,
      '8': 8,
      '9': 9,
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
    return map[s];
  }

  static String buildRenamedFileName({
    required String videoFileName,
    required ExtractedSubFile subtitle,
  }) {
    final vDot = videoFileName.lastIndexOf('.');
    final videoStem = vDot > 0 ? videoFileName.substring(0, vDot) : videoFileName;
    final sDot = subtitle.fileName.lastIndexOf('.');
    final subExt = sDot > 0 && sDot < subtitle.fileName.length - 1
        ? subtitle.fileName.substring(sDot + 1).toLowerCase()
        : 'ass';
    if (subtitle.scriptTag == 'sc' || subtitle.scriptTag == 'tc') {
      return '$videoStem.${subtitle.scriptTag}.$subExt';
    }
    return '$videoStem.$subExt';
  }

  static List<EpisodeSubtitleAssignment> autoMapEpisodes({
    required List<Episode> episodes,
    required List<ExtractedSubFile> pool,
    bool preferTraditional = false,
  }) {
    final usedPaths = <String>{};
    final result = <EpisodeSubtitleAssignment>[];

    for (final ep in episodes) {
      final epNum = ep.episodeNo?.toInt() ??
          SubtitleMatcher.extractTrailingEpisode(
            ep.fileName.contains('.')
                ? ep.fileName.substring(0, ep.fileName.lastIndexOf('.'))
                : ep.fileName,
          );
      final epSeason = extractSeasonNumber(ep.filePath) ??
          extractSeasonNumber(ep.fileName);

      ExtractedSubFile? best;
      var bestScore = -1;
      var confidence = MatchConfidence.none;

      if (epNum != null) {
        for (final cand in pool) {
          if (usedPaths.contains(cand.localPath)) continue;
          if (_reExtraTrackMarker.hasMatch(cand.fileName)) continue;
          if (cand.episodeNo != epNum) continue;

          if (epSeason != null &&
              cand.seasonNo != null &&
              cand.seasonNo != epSeason) {
            continue;
          }

          var score = 100;
          if (epSeason != null && cand.seasonNo == epSeason) {
            score += 40;
          }
          if (cand.scriptTag == (preferTraditional ? 'tc' : 'sc')) {
            score += 20;
          } else if (cand.scriptTag == (preferTraditional ? 'sc' : 'tc')) {
            score += 10;
          }
          if (cand.fileName.toLowerCase().endsWith('.ass') ||
              cand.fileName.toLowerCase().endsWith('.ssa')) {
            score += 5;
          }
          if (score > bestScore) {
            bestScore = score;
            best = cand;
            confidence = (epSeason == null ||
                    cand.seasonNo == null ||
                    cand.seasonNo == epSeason)
                ? MatchConfidence.exact
                : MatchConfidence.fuzzy;
          }
        }
      } else if (episodes.length == 1 && pool.length == 1) {
        final only = pool.first;
        if (!usedPaths.contains(only.localPath)) {
          best = only;
          confidence = MatchConfidence.fuzzy;
        }
      }

      if (best != null) {
        usedPaths.add(best.localPath);
      }

      result.add(
        EpisodeSubtitleAssignment(
          episode: ep,
          subtitle: best,
          included: best != null,
          confidence: confidence,
          targetFileName: best == null
              ? ''
              : buildRenamedFileName(
                  videoFileName: ep.fileName,
                  subtitle: best,
                ),
        ),
      );
    }
    return result;
  }

  static String cleanSearchTitle(String title) {
    return title
        .replaceAll(RegExp(r'\s*第[一二三四五六七八九十\d]+[季部期]'), '')
        .replaceAll(
          RegExp(r'\s*Season\s*\d+', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'\s*S0?\d+$', caseSensitive: false), '')
        .trim();
  }

  Future<Map<String, dynamic>> _getJson(
    String path,
    Map<String, String> query,
  ) async {
    final uri = Uri.parse('$_baseUrl$path').replace(queryParameters: query);
    final client = HttpClient()..connectionTimeout = _apiTimeout;
    try {
      final req = await client.getUrl(uri).timeout(_apiTimeout);
      req.headers.set('Accept', 'application/json');
      final resp = await req.close().timeout(_apiTimeout);
      final body = await resp.transform(utf8.decoder).join().timeout(_apiTimeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException(
          'Assrt 接口请求失败 (HTTP ${resp.statusCode})',
          uri: uri,
        );
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('接口返回格式异常');
      }
      final status = (decoded['status'] as num?)?.toInt() ?? -1;
      if (status != 0) {
        final msg = (decoded['errmsg'] as String?) ??
            (decoded['msg'] as String?) ??
            '错误码 $status';
        throw AssrtApiException(status, msg);
      }
      return decoded;
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _looksLikeArchive(String filePath) async {
    try {
      final raf = await File(filePath).open();
      try {
        final header = await raf.read(8);
        if (header.length >= 2 && header[0] == 0x50 && header[1] == 0x4B) {
          return true; // ZIP (PK)
        }
        if (header.length >= 4 &&
            header[0] == 0x52 &&
            header[1] == 0x61 &&
            header[2] == 0x72 &&
            header[3] == 0x21) {
          return true; // RAR (Rar!)
        }
        if (header.length >= 6 &&
            header[0] == 0x37 &&
            header[1] == 0x7A &&
            header[2] == 0xBC &&
            header[3] == 0xAF &&
            header[4] == 0x27 &&
            header[5] == 0x1C) {
          return true; // 7Z
        }
        if (header.length >= 2 && header[0] == 0x1F && header[1] == 0x8B) {
          return true; // GZIP
        }
      } finally {
        await raf.close();
      }
    } catch (_) {}
    final ext = p.extension(filePath).toLowerCase();
    return ext == '.zip' ||
        ext == '.rar' ||
        ext == '.7z' ||
        ext == '.tar' ||
        ext == '.gz' ||
        ext == '.bz2' ||
        ext == '.xz';
  }

  String _fileNameFromHeadersOrUri(
    String? contentDisposition,
    Uri uri,
    String? fallback,
  ) {
    if (contentDisposition != null && contentDisposition.isNotEmpty) {
      final utf8Match = RegExp(
        r"filename\*=UTF-8''([^;]+)",
        caseSensitive: false,
      ).firstMatch(contentDisposition);
      if (utf8Match != null) {
        final decoded = Uri.decodeComponent(utf8Match.group(1)!.trim());
        if (decoded.isNotEmpty) return p.basename(decoded);
      }
      final plainMatch = RegExp(
        r'filename="?([^";]+)"?',
        caseSensitive: false,
      ).firstMatch(contentDisposition);
      if (plainMatch != null) {
        final name = plainMatch.group(1)!.trim();
        if (name.isNotEmpty) return p.basename(name);
      }
    }
    if (uri.pathSegments.isNotEmpty) {
      final last = Uri.decodeComponent(uri.pathSegments.last);
      if (last.contains('.')) return p.basename(last);
    }
    return fallback?.trim() ?? '';
  }

  String _friendlyError(Object e) {
    if (e is AssrtApiException) {
      return switch (e.status) {
        20000 => '缺少必要参数 (${e.message})',
        20001 => 'API Token 无效，请检查是否填写正确',
        20400 => '查询词过短',
        20900 => '字幕不存在或已被删除',
        30001 || 30002 || 30900 => '请求过于频繁或配额已用尽 (${e.message})',
        _ => 'Assrt 返回错误 ${e.status}: ${e.message}',
      };
    }
    if (e is TimeoutException) return '连接 Assrt 超时，请检查网络或重试';
    if (e is SocketException) return '网络连接失败: ${e.message}';
    return e.toString();
  }
}

class AssrtApiException implements Exception {
  const AssrtApiException(this.status, this.message);
  final int status;
  final String message;

  @override
  String toString() => 'AssrtApiException($status: $message)';
}

class CancelledException implements Exception {
  const CancelledException();
}

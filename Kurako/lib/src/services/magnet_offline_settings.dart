import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_115_client.dart' show hasRequired115CookieKeys, normalize115Cookie;

enum OfflineConflictPolicy {
  overwrite('overwrite', '覆盖同名文件'),
  skip('skip', '跳过同名文件');

  const OfflineConflictPolicy(this.id, this.label);
  final String id;
  final String label;

  static OfflineConflictPolicy fromId(String? id) => switch (id) {
    'skip' => OfflineConflictPolicy.skip,
    _ => OfflineConflictPolicy.overwrite,
  };
}

const List<String> kDefaultMagnetExcludeKeywords = [
  'NCOP',
  'NCED',
  'PV',
  'CM',
  'Menu',
  'Preview',
  'Sample',
  'CDs',
  'Scans',
  'BK',
  'Fonts',
  'Trailer',
  'Teaser',
];

const Map<String, bool> kDefaultEnabledMagnetSources = {
  'animegarden': true,
  'mikan': true,
  'dmhy': true,
  'kisssub': true,
  'comicat': true,
  'acgnx': true,
  'acgnx_global': true,
  'nyaa': true,
  'sukebei': true,
};

const List<({String label, String template})> kFolderNameTemplatePresets = [
  (label: '仅番名', template: r'${title}'),
  (label: '番名 + 年份', template: r'${title} (${year})'),
  (label: '按季分层', template: r'${title}/Season ${seasonFormat}'),
  (
    label: '年份 + 按季',
    template: r'${title} (${year})/Season ${seasonFormat}',
  ),
];

const List<({String label, String template})> kRenameTemplatePresets = [
  (label: '清爽标准', template: r'${title} S${seasonFormat}E${episodeFormat}'),
  (
    label: '保留字幕组与画质',
    template: r'[${subgroup}] ${title} - S${seasonFormat}E${episodeFormat} [${resolution}]',
  ),
  (label: '简洁集数', template: r'${title} - ${episodeFormat}'),
];

const List<({String label, String template})> kMovieRenameTemplatePresets = [
  (label: '番名 + 年份', template: r'${title} (${year})'),
  (label: '仅番名', template: r'${title}'),
  (
    label: '保留字幕组与画质',
    template: r'[${subgroup}] ${title} (${year}) [${resolution}]',
  ),
];

class MagnetOfflineConfig {
  const MagnetOfflineConfig({
    this.native115Cookie = '',
    this.native115AppType = 'tv',
    this.native115UserName = '',
    this.native115TargetRootPath = '/动画区/追番库',
    this.native115StagingPath = '/动画区/暂存区',
    this.useStagingFolder = true,
    this.seasonSubfolder = false,
    this.folderNameTemplate = r'${title}',
    this.separateOvaDir = false,
    this.tvSubPath = '',
    this.ovaRootPath = '',
    this.keepOnlyVideoAndSubtitle = true,
    this.keepFontArchives = false,
    this.stripExtrasAndAds = true,
    this.keepSpAndOva = false,
    this.excludeKeywords = kDefaultMagnetExcludeKeywords,
    this.minVideoSizeMb = 30,
    this.flattenCollection = true,
    this.confirmMultiSeasonOrganize = true,
    this.cleanStagingAfterOrganize = true,
    this.removeCompletedOfflineTask = false,
    this.enableAutoRename = true,
    this.renameTemplate = r'${title} S${seasonFormat}E${episodeFormat}',
    this.movieRenameTemplate = r'${title} (${year})',
    this.renameSubtitlesWithVideo = true,
    this.showUnknownSubgroup = true,
    this.stripYearAndIdsFromTitle = true,
    this.skipHalfEpisodes = false,
    this.maxFileNameLength = 120,
    this.conflictPolicy = OfflineConflictPolicy.overwrite,
    this.enabledSources = kDefaultEnabledMagnetSources,
    this.mikanMirrorHost = '',
    this.pollIntervalSeconds = 4,
    this.autoScanLibraryAfterOrganize = true,
  });

  // 115 Direct Connection
  final String native115Cookie;
  final String native115AppType;
  final String native115UserName;
  final String native115TargetRootPath;
  final String native115StagingPath;

  // Directory & staging
  final bool useStagingFolder;
  final bool seasonSubfolder;
  final String folderNameTemplate;
  final bool separateOvaDir;
  final String tvSubPath;
  final String ovaRootPath;

  // File stripping & retention
  final bool keepOnlyVideoAndSubtitle;
  final bool keepFontArchives;
  final bool stripExtrasAndAds;
  final bool keepSpAndOva;
  final List<String> excludeKeywords;
  final int minVideoSizeMb;
  final bool flattenCollection;
  final bool confirmMultiSeasonOrganize;
  final bool cleanStagingAfterOrganize;
  final bool removeCompletedOfflineTask;

  // Naming
  final bool enableAutoRename;
  final String renameTemplate;
  final String movieRenameTemplate;
  final bool renameSubtitlesWithVideo;
  final bool showUnknownSubgroup;
  final bool stripYearAndIdsFromTitle;
  final bool skipHalfEpisodes;
  final int maxFileNameLength;
  final OfflineConflictPolicy conflictPolicy;

  // Sources & polling
  final Map<String, bool> enabledSources;
  final String mikanMirrorHost;
  final int pollIntervalSeconds;
  final bool autoScanLibraryAfterOrganize;

  String get channelLabel => '115 网盘直连';
  String get activeBaseUrl => 'https://115.com';

  String get activeTargetRootPath => normalizeCloudPath(native115TargetRootPath);

  String get activeStagingPath => normalizeCloudPath(native115StagingPath);

  String get effectiveTvRootPath => separateOvaDir
      ? resolveCategoryDir(activeTargetRootPath, tvSubPath)
      : activeTargetRootPath;

  String get effectiveMovieRootPath => separateOvaDir
      ? resolveCategoryDir(activeTargetRootPath, ovaRootPath)
      : activeTargetRootPath;

  String resolveEffectiveSubgroup(String rawSubgroup) {
    final trimmed = rawSubgroup.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return showUnknownSubgroup ? '未知字幕组' : '';
  }

  static String stripLegacyCloudMountPrefix(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final norm = normalizeCloudPath(trimmed);
    final match = RegExp(r'^/(115open|115)(?:/(.*))?$', caseSensitive: false)
        .firstMatch(norm);
    if (match == null) return norm;
    final rest = (match.group(2) ?? '').trim();
    return rest.isEmpty ? '/' : normalizeCloudPath('/$rest');
  }

  static String resolveCategoryDir(String rootPath, String subOrAbs) {
    final normRoot = normalizeCloudPath(rootPath);
    final trimmed = subOrAbs.trim().replaceAll('\\', '/');
    if (trimmed.isEmpty) return normRoot;
    if (trimmed.startsWith('/')) {
      return normalizeCloudPath(trimmed);
    }
    return normalizeCloudPath('$normRoot/$trimmed');
  }

  bool get isActiveChannelConfigured =>
      hasRequired115CookieKeys(native115Cookie);

  bool isSourceEnabled(String id) => enabledSources[id] ?? true;

  static String normalizeMikanHost(String raw) {
    var u = raw.trim();
    if (u.isEmpty) return '';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    return u;
  }

  static String normalizeCloudPath(String raw) {
    var p = raw.trim().replaceAll('\\', '/');
    if (p.isEmpty) return '/';
    if (!p.startsWith('/')) p = '/$p';
    p = p.replaceAll(RegExp(r'/+'), '/');
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p;
  }

  MagnetOfflineConfig copyWith({
    String? native115Cookie,
    String? native115AppType,
    String? native115UserName,
    String? native115TargetRootPath,
    String? native115StagingPath,
    bool? useStagingFolder,
    bool? seasonSubfolder,
    String? folderNameTemplate,
    bool? separateOvaDir,
    String? tvSubPath,
    String? ovaRootPath,
    bool? keepOnlyVideoAndSubtitle,
    bool? keepFontArchives,
    bool? stripExtrasAndAds,
    bool? keepSpAndOva,
    List<String>? excludeKeywords,
    int? minVideoSizeMb,
    bool? flattenCollection,
    bool? confirmMultiSeasonOrganize,
    bool? cleanStagingAfterOrganize,
    bool? removeCompletedOfflineTask,
    bool? enableAutoRename,
    String? renameTemplate,
    String? movieRenameTemplate,
    bool? renameSubtitlesWithVideo,
    bool? showUnknownSubgroup,
    bool? stripYearAndIdsFromTitle,
    bool? skipHalfEpisodes,
    int? maxFileNameLength,
    OfflineConflictPolicy? conflictPolicy,
    Map<String, bool>? enabledSources,
    String? mikanMirrorHost,
    int? pollIntervalSeconds,
    bool? autoScanLibraryAfterOrganize,
  }) {
    return MagnetOfflineConfig(
      native115Cookie: native115Cookie ?? this.native115Cookie,
      native115AppType: native115AppType ?? this.native115AppType,
      native115UserName: native115UserName ?? this.native115UserName,
      native115TargetRootPath:
          native115TargetRootPath ?? this.native115TargetRootPath,
      native115StagingPath: native115StagingPath ?? this.native115StagingPath,
      useStagingFolder: useStagingFolder ?? this.useStagingFolder,
      seasonSubfolder: seasonSubfolder ?? this.seasonSubfolder,
      folderNameTemplate: folderNameTemplate ?? this.folderNameTemplate,
      separateOvaDir: separateOvaDir ?? this.separateOvaDir,
      tvSubPath: tvSubPath ?? this.tvSubPath,
      ovaRootPath: ovaRootPath ?? this.ovaRootPath,
      keepOnlyVideoAndSubtitle:
          keepOnlyVideoAndSubtitle ?? this.keepOnlyVideoAndSubtitle,
      keepFontArchives: keepFontArchives ?? this.keepFontArchives,
      stripExtrasAndAds: stripExtrasAndAds ?? this.stripExtrasAndAds,
      keepSpAndOva: keepSpAndOva ?? this.keepSpAndOva,
      excludeKeywords: excludeKeywords ?? this.excludeKeywords,
      minVideoSizeMb: minVideoSizeMb ?? this.minVideoSizeMb,
      flattenCollection: flattenCollection ?? this.flattenCollection,
      confirmMultiSeasonOrganize:
          confirmMultiSeasonOrganize ?? this.confirmMultiSeasonOrganize,
      cleanStagingAfterOrganize:
          cleanStagingAfterOrganize ?? this.cleanStagingAfterOrganize,
      removeCompletedOfflineTask:
          removeCompletedOfflineTask ?? this.removeCompletedOfflineTask,
      enableAutoRename: enableAutoRename ?? this.enableAutoRename,
      renameTemplate: renameTemplate ?? this.renameTemplate,
      movieRenameTemplate: movieRenameTemplate ?? this.movieRenameTemplate,
      renameSubtitlesWithVideo:
          renameSubtitlesWithVideo ?? this.renameSubtitlesWithVideo,
      showUnknownSubgroup: showUnknownSubgroup ?? this.showUnknownSubgroup,
      stripYearAndIdsFromTitle:
          stripYearAndIdsFromTitle ?? this.stripYearAndIdsFromTitle,
      skipHalfEpisodes: skipHalfEpisodes ?? this.skipHalfEpisodes,
      maxFileNameLength: maxFileNameLength ?? this.maxFileNameLength,
      conflictPolicy: conflictPolicy ?? this.conflictPolicy,
      enabledSources: enabledSources ?? this.enabledSources,
      mikanMirrorHost: mikanMirrorHost ?? this.mikanMirrorHost,
      pollIntervalSeconds: pollIntervalSeconds ?? this.pollIntervalSeconds,
      autoScanLibraryAfterOrganize:
          autoScanLibraryAfterOrganize ?? this.autoScanLibraryAfterOrganize,
    );
  }

  Map<String, dynamic> toPrefsJson() => {
    'native115AppType': native115AppType,
    'native115UserName': native115UserName,
    'native115TargetRootPath': native115TargetRootPath,
    'native115StagingPath': native115StagingPath,
    'useStagingFolder': useStagingFolder,
    'seasonSubfolder': false,
    'folderNameTemplate': folderNameTemplate,
    'separateOvaDir': separateOvaDir,
    'tvSubPath': tvSubPath,
    'ovaRootPath': ovaRootPath,
    'keepOnlyVideoAndSubtitle': keepOnlyVideoAndSubtitle,
    'keepFontArchives': keepFontArchives,
    'stripExtrasAndAds': stripExtrasAndAds,
    'keepSpAndOva': keepSpAndOva,
    'excludeKeywords': excludeKeywords,
    'minVideoSizeMb': minVideoSizeMb,
    'flattenCollection': flattenCollection,
    'confirmMultiSeasonOrganize': confirmMultiSeasonOrganize,
    'cleanStagingAfterOrganize': cleanStagingAfterOrganize,
    'removeCompletedOfflineTask': removeCompletedOfflineTask,
    'enableAutoRename': enableAutoRename,
    'renameTemplate': renameTemplate,
    'movieRenameTemplate': movieRenameTemplate,
    'renameSubtitlesWithVideo': renameSubtitlesWithVideo,
    'showUnknownSubgroup': showUnknownSubgroup,
    'stripYearAndIdsFromTitle': stripYearAndIdsFromTitle,
    'skipHalfEpisodes': skipHalfEpisodes,
    'maxFileNameLength': maxFileNameLength,
    'conflictPolicy': conflictPolicy.id,
    'enabledSources': enabledSources,
    'mikanMirrorHost': mikanMirrorHost,
    'pollIntervalSeconds': pollIntervalSeconds,
    'autoScanLibraryAfterOrganize': autoScanLibraryAfterOrganize,
  };

  factory MagnetOfflineConfig.fromPrefsJson(
    Map<String, dynamic> json, {
    String native115Cookie = '',
  }) {
    final rawKeywords = json['excludeKeywords'];
    final keywords = rawKeywords is List
        ? rawKeywords
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList()
        : List<String>.from(kDefaultMagnetExcludeKeywords);

    final rawSources = json['enabledSources'];
    final sources = Map<String, bool>.from(kDefaultEnabledMagnetSources);
    if (rawSources is Map) {
      for (final entry in rawSources.entries) {
        if (entry.value is bool) {
          sources[entry.key.toString()] = entry.value as bool;
        }
      }
    }

    final legacySeasonSubfolder = json['seasonSubfolder'] as bool? ?? false;
    final rawFolderTemplate = json['folderNameTemplate']?.toString().trim();
    final migratedFolderTemplate =
        (rawFolderTemplate != null && rawFolderTemplate.isNotEmpty)
        ? rawFolderTemplate
        : (legacySeasonSubfolder
              ? r'${title}/Season ${seasonFormat}'
              : r'${title}');

    final rawTarget = stripLegacyCloudMountPrefix(
      json['native115TargetRootPath']?.toString() ?? '/动画区/追番库',
    );
    final rawStaging = stripLegacyCloudMountPrefix(
      json['native115StagingPath']?.toString() ?? '/动画区/暂存区',
    );
    final rawOva = (json['ovaRootPath']?.toString() ?? '').trim();
    final cleanOva =
        rawOva.isEmpty ? '' : stripLegacyCloudMountPrefix(rawOva);
    final sep = json['separateOvaDir'] as bool? ?? false;

    var migratedTarget = rawTarget.isEmpty ? '/动画区/追番库' : rawTarget;
    var migratedTvSub = '';
    var migratedOva = cleanOva;

    if (!json.containsKey('tvSubPath')) {
      if (sep) {
        final segs = migratedTarget
            .split('/')
            .where((s) => s.isNotEmpty)
            .toList();
        if (segs.length >= 2 &&
            RegExp(
              r'^(tv|tv版|tv动画|连载|番剧)$',
              caseSensitive: false,
            ).hasMatch(segs.last)) {
          migratedTvSub = segs.removeLast();
          migratedTarget = '/${segs.join('/')}';
        }
        final targetPrefix = '${migratedTarget.toLowerCase()}/';
        if (migratedOva.toLowerCase().startsWith(targetPrefix)) {
          migratedOva = migratedOva.substring(targetPrefix.length).trim();
        }
      }
    } else {
      final rawTvSub = (json['tvSubPath']?.toString() ?? '').trim();
      migratedTvSub = rawTvSub.startsWith('/')
          ? stripLegacyCloudMountPrefix(rawTvSub)
          : rawTvSub;
      if (rawOva.startsWith('/')) {
        migratedOva = cleanOva;
      } else {
        migratedOva = rawOva;
      }
    }

    return MagnetOfflineConfig(
      native115Cookie: native115Cookie,
      native115AppType: json['native115AppType']?.toString() ?? 'tv',
      native115UserName: json['native115UserName']?.toString() ?? '',
      native115TargetRootPath: migratedTarget,
      native115StagingPath: rawStaging.isEmpty ? '/动画区/暂存区' : rawStaging,
      useStagingFolder: json['useStagingFolder'] as bool? ?? true,
      seasonSubfolder: false,
      folderNameTemplate: migratedFolderTemplate,
      separateOvaDir: sep,
      tvSubPath: migratedTvSub,
      ovaRootPath: migratedOva,
      keepOnlyVideoAndSubtitle:
          json['keepOnlyVideoAndSubtitle'] as bool? ?? true,
      keepFontArchives: json['keepFontArchives'] as bool? ?? false,
      stripExtrasAndAds: json['stripExtrasAndAds'] as bool? ?? true,
      keepSpAndOva: json['keepSpAndOva'] as bool? ?? false,
      excludeKeywords: keywords,
      minVideoSizeMb: ((json['minVideoSizeMb'] as num?)?.toInt() ?? 30).clamp(
        0,
        2000,
      ),
      flattenCollection: json['flattenCollection'] as bool? ?? true,
      confirmMultiSeasonOrganize:
          json['confirmMultiSeasonOrganize'] as bool? ?? true,
      cleanStagingAfterOrganize:
          json['cleanStagingAfterOrganize'] as bool? ?? true,
      removeCompletedOfflineTask:
          json['removeCompletedOfflineTask'] as bool? ?? false,
      enableAutoRename: json['enableAutoRename'] as bool? ?? true,
      renameTemplate:
          json['renameTemplate']?.toString() ??
          r'${title} S${seasonFormat}E${episodeFormat}',
      movieRenameTemplate:
          (json['movieRenameTemplate']?.toString().trim().isNotEmpty == true)
          ? json['movieRenameTemplate']!.toString()
          : r'${title} (${year})',
      renameSubtitlesWithVideo:
          json['renameSubtitlesWithVideo'] as bool? ?? true,
      showUnknownSubgroup: json['showUnknownSubgroup'] as bool? ?? true,
      stripYearAndIdsFromTitle:
          json['stripYearAndIdsFromTitle'] as bool? ?? true,
      skipHalfEpisodes: json['skipHalfEpisodes'] as bool? ?? false,
      maxFileNameLength: ((json['maxFileNameLength'] as num?)?.toInt() ?? 120)
          .clamp(40, 240),
      conflictPolicy: OfflineConflictPolicy.fromId(
        json['conflictPolicy']?.toString(),
      ),
      enabledSources: sources,
      mikanMirrorHost: json['mikanMirrorHost']?.toString().trim() ?? '',
      pollIntervalSeconds:
          ((json['pollIntervalSeconds'] as num?)?.toInt() ?? 4).clamp(3, 30),
      autoScanLibraryAfterOrganize:
          json['autoScanLibraryAfterOrganize'] as bool? ?? true,
    );
  }
}

class MagnetOfflineSettingsService extends ChangeNotifier {
  MagnetOfflineSettingsService._();

  static final MagnetOfflineSettingsService instance =
      MagnetOfflineSettingsService._();

  static const _prefsKey = 'kurako_magnet_offline_config_v1';
  static const _secNative115Cookie = 'kurako_native_115_cookie_v1';

  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  MagnetOfflineConfig _config = const MagnetOfflineConfig();
  bool _loaded = false;

  MagnetOfflineConfig get config => _config;
  bool get isLoaded => _loaded;

  Future<MagnetOfflineConfig> load({bool force = false}) async {
    if (_loaded && !force) return _config;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      String native115Cookie = '';
      try {
        native115Cookie = await _secure.read(key: _secNative115Cookie) ?? '';
      } catch (_) {}
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _config = MagnetOfflineConfig.fromPrefsJson(
            Map<String, dynamic>.from(decoded),
            native115Cookie: native115Cookie,
          );
        }
      } else {
        _config = _config.copyWith(native115Cookie: native115Cookie);
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
    return _config;
  }

  Future<void> save(MagnetOfflineConfig next) async {
    _config = next;
    _loaded = true;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(next.toPrefsJson()));
    try {
      final norm115Cookie = normalize115Cookie(next.native115Cookie);
      if (norm115Cookie.isEmpty) {
        await _secure.delete(key: _secNative115Cookie);
      } else {
        await _secure.write(key: _secNative115Cookie, value: norm115Cookie);
      }
    } catch (_) {}
  }

  Future<void> resetOrganizeDefaults() async {
    final defaults = const MagnetOfflineConfig();
    await save(
      _config.copyWith(
        useStagingFolder: defaults.useStagingFolder,
        seasonSubfolder: defaults.seasonSubfolder,
        folderNameTemplate: defaults.folderNameTemplate,
        separateOvaDir: defaults.separateOvaDir,
        keepOnlyVideoAndSubtitle: defaults.keepOnlyVideoAndSubtitle,
        keepFontArchives: defaults.keepFontArchives,
        stripExtrasAndAds: defaults.stripExtrasAndAds,
        keepSpAndOva: defaults.keepSpAndOva,
        excludeKeywords: defaults.excludeKeywords,
        minVideoSizeMb: defaults.minVideoSizeMb,
        flattenCollection: defaults.flattenCollection,
        confirmMultiSeasonOrganize: defaults.confirmMultiSeasonOrganize,
        cleanStagingAfterOrganize: defaults.cleanStagingAfterOrganize,
        removeCompletedOfflineTask: defaults.removeCompletedOfflineTask,
        enableAutoRename: defaults.enableAutoRename,
        renameTemplate: defaults.renameTemplate,
        movieRenameTemplate: defaults.movieRenameTemplate,
        renameSubtitlesWithVideo: defaults.renameSubtitlesWithVideo,
        showUnknownSubgroup: defaults.showUnknownSubgroup,
        stripYearAndIdsFromTitle: defaults.stripYearAndIdsFromTitle,
        skipHalfEpisodes: defaults.skipHalfEpisodes,
        maxFileNameLength: defaults.maxFileNameLength,
        conflictPolicy: defaults.conflictPolicy,
        pollIntervalSeconds: defaults.pollIntervalSeconds,
        autoScanLibraryAfterOrganize: defaults.autoScanLibraryAfterOrganize,
      ),
    );
  }
}

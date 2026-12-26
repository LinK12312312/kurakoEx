import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum OfflineChannel {
  cd2('cd2', 'CloudDrive2（优先）'),
  openList('openlist', 'OpenList（备选）');

  const OfflineChannel(this.id, this.label);
  final String id;
  final String label;

  static OfflineChannel fromId(String? id) => switch (id) {
    'openlist' => OfflineChannel.openList,
    _ => OfflineChannel.cd2,
  };
}

enum Cd2AuthMode {
  password('password', '账号密码'),
  token('token', 'API Token');

  const Cd2AuthMode(this.id, this.label);
  final String id;
  final String label;

  static Cd2AuthMode fromId(String? id) => switch (id) {
    'token' => Cd2AuthMode.token,
    _ => Cd2AuthMode.password,
  };
}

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
    this.channel = OfflineChannel.cd2,
    this.cd2BaseUrl = '',
    this.cd2AuthMode = Cd2AuthMode.password,
    this.cd2Username = '',
    this.cd2Password = '',
    this.cd2Token = '',
    this.cd2TargetRootPath = '/115open/动画区/追番库',
    this.cd2StagingPath = '/115open/动画区/暂存区',
    this.openListBaseUrl = '',
    this.openListToken = '',
    this.openListTool = '115 Cloud',
    this.openListTargetRootPath = '/115/动画区/追番库',
    this.openListStagingPath = '/115/动画区/暂存区',
    this.useStagingFolder = true,
    this.seasonSubfolder = false,
    this.folderNameTemplate = r'${title}',
    this.separateOvaDir = false,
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
    this.stripYearAndIdsFromTitle = true,
    this.skipHalfEpisodes = false,
    this.maxFileNameLength = 120,
    this.conflictPolicy = OfflineConflictPolicy.overwrite,
    this.enabledSources = kDefaultEnabledMagnetSources,
    this.pollIntervalSeconds = 4,
    this.autoScanLibraryAfterOrganize = true,
  });

  // Connection
  final OfflineChannel channel;
  final String cd2BaseUrl;
  final Cd2AuthMode cd2AuthMode;
  final String cd2Username;
  final String cd2Password;
  final String cd2Token;
  final String cd2TargetRootPath;
  final String cd2StagingPath;

  final String openListBaseUrl;
  final String openListToken;
  final String openListTool;
  final String openListTargetRootPath;
  final String openListStagingPath;

  // Directory & staging
  final bool useStagingFolder;
  final bool seasonSubfolder;
  final String folderNameTemplate;
  final bool separateOvaDir;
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
  final bool stripYearAndIdsFromTitle;
  final bool skipHalfEpisodes;
  final int maxFileNameLength;
  final OfflineConflictPolicy conflictPolicy;

  // Sources & polling
  final Map<String, bool> enabledSources;
  final int pollIntervalSeconds;
  final bool autoScanLibraryAfterOrganize;

  String get activeBaseUrl =>
      normalizeCloudBaseUrl(channel == OfflineChannel.cd2 ? cd2BaseUrl : openListBaseUrl);

  String get activeTargetRootPath => normalizeCloudPath(
    channel == OfflineChannel.cd2 ? cd2TargetRootPath : openListTargetRootPath,
  );

  String get activeStagingPath => normalizeCloudPath(
    channel == OfflineChannel.cd2 ? cd2StagingPath : openListStagingPath,
  );

  bool get isActiveChannelConfigured {
    if (channel == OfflineChannel.cd2) {
      if (cd2BaseUrl.trim().isEmpty) return false;
      if (cd2AuthMode == Cd2AuthMode.token) {
        return cd2Token.trim().isNotEmpty;
      }
      return cd2Username.trim().isNotEmpty && cd2Password.isNotEmpty;
    }
    return openListBaseUrl.trim().isNotEmpty && openListToken.trim().isNotEmpty;
  }

  bool isSourceEnabled(String id) => enabledSources[id] ?? true;

  static String normalizeCloudBaseUrl(String raw) {
    var u = raw.trim();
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
    OfflineChannel? channel,
    String? cd2BaseUrl,
    Cd2AuthMode? cd2AuthMode,
    String? cd2Username,
    String? cd2Password,
    String? cd2Token,
    String? cd2TargetRootPath,
    String? cd2StagingPath,
    String? openListBaseUrl,
    String? openListToken,
    String? openListTool,
    String? openListTargetRootPath,
    String? openListStagingPath,
    bool? useStagingFolder,
    bool? seasonSubfolder,
    String? folderNameTemplate,
    bool? separateOvaDir,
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
    bool? stripYearAndIdsFromTitle,
    bool? skipHalfEpisodes,
    int? maxFileNameLength,
    OfflineConflictPolicy? conflictPolicy,
    Map<String, bool>? enabledSources,
    int? pollIntervalSeconds,
    bool? autoScanLibraryAfterOrganize,
  }) {
    return MagnetOfflineConfig(
      channel: channel ?? this.channel,
      cd2BaseUrl: cd2BaseUrl ?? this.cd2BaseUrl,
      cd2AuthMode: cd2AuthMode ?? this.cd2AuthMode,
      cd2Username: cd2Username ?? this.cd2Username,
      cd2Password: cd2Password ?? this.cd2Password,
      cd2Token: cd2Token ?? this.cd2Token,
      cd2TargetRootPath: cd2TargetRootPath ?? this.cd2TargetRootPath,
      cd2StagingPath: cd2StagingPath ?? this.cd2StagingPath,
      openListBaseUrl: openListBaseUrl ?? this.openListBaseUrl,
      openListToken: openListToken ?? this.openListToken,
      openListTool: openListTool ?? this.openListTool,
      openListTargetRootPath:
          openListTargetRootPath ?? this.openListTargetRootPath,
      openListStagingPath: openListStagingPath ?? this.openListStagingPath,
      useStagingFolder: useStagingFolder ?? this.useStagingFolder,
      seasonSubfolder: seasonSubfolder ?? this.seasonSubfolder,
      folderNameTemplate: folderNameTemplate ?? this.folderNameTemplate,
      separateOvaDir: separateOvaDir ?? this.separateOvaDir,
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
      stripYearAndIdsFromTitle:
          stripYearAndIdsFromTitle ?? this.stripYearAndIdsFromTitle,
      skipHalfEpisodes: skipHalfEpisodes ?? this.skipHalfEpisodes,
      maxFileNameLength: maxFileNameLength ?? this.maxFileNameLength,
      conflictPolicy: conflictPolicy ?? this.conflictPolicy,
      enabledSources: enabledSources ?? this.enabledSources,
      pollIntervalSeconds: pollIntervalSeconds ?? this.pollIntervalSeconds,
      autoScanLibraryAfterOrganize:
          autoScanLibraryAfterOrganize ?? this.autoScanLibraryAfterOrganize,
    );
  }

  Map<String, dynamic> toPrefsJson() => {
    'channel': channel.id,
    'cd2BaseUrl': cd2BaseUrl,
    'cd2AuthMode': cd2AuthMode.id,
    'cd2Username': cd2Username,
    'cd2TargetRootPath': cd2TargetRootPath,
    'cd2StagingPath': cd2StagingPath,
    'openListBaseUrl': openListBaseUrl,
    'openListTool': openListTool,
    'openListTargetRootPath': openListTargetRootPath,
    'openListStagingPath': openListStagingPath,
    'useStagingFolder': useStagingFolder,
    'seasonSubfolder': false,
    'folderNameTemplate': folderNameTemplate,
    'separateOvaDir': separateOvaDir,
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
    'stripYearAndIdsFromTitle': stripYearAndIdsFromTitle,
    'skipHalfEpisodes': skipHalfEpisodes,
    'maxFileNameLength': maxFileNameLength,
    'conflictPolicy': conflictPolicy.id,
    'enabledSources': enabledSources,
    'pollIntervalSeconds': pollIntervalSeconds,
    'autoScanLibraryAfterOrganize': autoScanLibraryAfterOrganize,
  };

  factory MagnetOfflineConfig.fromPrefsJson(
    Map<String, dynamic> json, {
    String cd2Password = '',
    String cd2Token = '',
    String openListToken = '',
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

    return MagnetOfflineConfig(
      channel: OfflineChannel.fromId(json['channel']?.toString()),
      cd2BaseUrl: json['cd2BaseUrl']?.toString() ?? '',
      cd2AuthMode: Cd2AuthMode.fromId(json['cd2AuthMode']?.toString()),
      cd2Username: json['cd2Username']?.toString() ?? '',
      cd2Password: cd2Password,
      cd2Token: cd2Token,
      cd2TargetRootPath:
          json['cd2TargetRootPath']?.toString() ?? '/115open/动画区/追番库',
      cd2StagingPath: json['cd2StagingPath']?.toString() ?? '/115open/动画区/暂存区',
      openListBaseUrl: json['openListBaseUrl']?.toString() ?? '',
      openListToken: openListToken,
      openListTool: json['openListTool']?.toString() ?? '115 Cloud',
      openListTargetRootPath:
          json['openListTargetRootPath']?.toString() ?? '/115/动画区/追番库',
      openListStagingPath:
          json['openListStagingPath']?.toString() ?? '/115/动画区/暂存区',
      useStagingFolder: json['useStagingFolder'] as bool? ?? true,
      seasonSubfolder: false,
      folderNameTemplate: migratedFolderTemplate,
      separateOvaDir: json['separateOvaDir'] as bool? ?? false,
      ovaRootPath: json['ovaRootPath']?.toString() ?? '',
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
      stripYearAndIdsFromTitle:
          json['stripYearAndIdsFromTitle'] as bool? ?? true,
      skipHalfEpisodes: json['skipHalfEpisodes'] as bool? ?? false,
      maxFileNameLength: ((json['maxFileNameLength'] as num?)?.toInt() ?? 120)
          .clamp(40, 240),
      conflictPolicy: OfflineConflictPolicy.fromId(
        json['conflictPolicy']?.toString(),
      ),
      enabledSources: sources,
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
  static const _secCd2Password = 'kurako_cd2_password_v1';
  static const _secCd2Token = 'kurako_cd2_token_v1';
  static const _secOpenListToken = 'kurako_openlist_token_v1';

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
      String cd2Password = '';
      String cd2Token = '';
      String openListToken = '';
      try {
        cd2Password = await _secure.read(key: _secCd2Password) ?? '';
        cd2Token = await _secure.read(key: _secCd2Token) ?? '';
        openListToken = await _secure.read(key: _secOpenListToken) ?? '';
      } catch (_) {}
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _config = MagnetOfflineConfig.fromPrefsJson(
            Map<String, dynamic>.from(decoded),
            cd2Password: cd2Password,
            cd2Token: cd2Token,
            openListToken: openListToken,
          );
        }
      } else {
        _config = _config.copyWith(
          cd2Password: cd2Password,
          cd2Token: cd2Token,
          openListToken: openListToken,
        );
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
      if (next.cd2Password.isEmpty) {
        await _secure.delete(key: _secCd2Password);
      } else {
        await _secure.write(key: _secCd2Password, value: next.cd2Password);
      }
      if (next.cd2Token.isEmpty) {
        await _secure.delete(key: _secCd2Token);
      } else {
        await _secure.write(key: _secCd2Token, value: next.cd2Token);
      }
      if (next.openListToken.isEmpty) {
        await _secure.delete(key: _secOpenListToken);
      } else {
        await _secure.write(key: _secOpenListToken, value: next.openListToken);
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

import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../state/providers.dart';

const List<String> kDefaultVideoExts = [
  'mkv',
  'mp4',
  'avi',
  'mov',
  'ts',
  'm2ts',
  'webm',
  'm4v',
  'flv',
  'rmvb',
];

const List<String> kDefaultExcludeKeywords = [
  'Sample',
  'NCOP',
  'NCED',
  'PV',
  'CM',
];

class WebDavScanRules {
  const WebDavScanRules({
    this.skipDotDirs = true,
    this.skipSystemDirs = true,
    this.minVideoSizeEnabled = false,
    this.minVideoSizeMb = 20,
    this.skipUnknownSize = false,
    this.customVideoExtsEnabled = false,
    this.allowedVideoExts = kDefaultVideoExts,
    this.excludeKeywordsEnabled = false,
    this.excludeKeywords = kDefaultExcludeKeywords,
    this.maxDepthEnabled = false,
    this.maxDepth = 5,
  });

  final bool skipDotDirs;
  final bool skipSystemDirs;
  final bool minVideoSizeEnabled;
  final int minVideoSizeMb;
  final bool skipUnknownSize;
  final bool customVideoExtsEnabled;
  final List<String> allowedVideoExts;
  final bool excludeKeywordsEnabled;
  final List<String> excludeKeywords;
  final bool maxDepthEnabled;
  final int maxDepth;

  WebDavScanRules copyWith({
    bool? skipDotDirs,
    bool? skipSystemDirs,
    bool? minVideoSizeEnabled,
    int? minVideoSizeMb,
    bool? skipUnknownSize,
    bool? customVideoExtsEnabled,
    List<String>? allowedVideoExts,
    bool? excludeKeywordsEnabled,
    List<String>? excludeKeywords,
    bool? maxDepthEnabled,
    int? maxDepth,
  }) {
    return WebDavScanRules(
      skipDotDirs: skipDotDirs ?? this.skipDotDirs,
      skipSystemDirs: skipSystemDirs ?? this.skipSystemDirs,
      minVideoSizeEnabled: minVideoSizeEnabled ?? this.minVideoSizeEnabled,
      minVideoSizeMb: minVideoSizeMb ?? this.minVideoSizeMb,
      skipUnknownSize: skipUnknownSize ?? this.skipUnknownSize,
      customVideoExtsEnabled:
          customVideoExtsEnabled ?? this.customVideoExtsEnabled,
      allowedVideoExts: allowedVideoExts ?? this.allowedVideoExts,
      excludeKeywordsEnabled:
          excludeKeywordsEnabled ?? this.excludeKeywordsEnabled,
      excludeKeywords: excludeKeywords ?? this.excludeKeywords,
      maxDepthEnabled: maxDepthEnabled ?? this.maxDepthEnabled,
      maxDepth: maxDepth ?? this.maxDepth,
    );
  }

  Map<String, dynamic> toJson() => {
    'skipDotDirs': skipDotDirs,
    'skipSystemDirs': skipSystemDirs,
    'minVideoSizeEnabled': minVideoSizeEnabled,
    'minVideoSizeMb': minVideoSizeMb,
    'skipUnknownSize': skipUnknownSize,
    'customVideoExtsEnabled': customVideoExtsEnabled,
    'allowedVideoExts': allowedVideoExts,
    'excludeKeywordsEnabled': excludeKeywordsEnabled,
    'excludeKeywords': excludeKeywords,
    'maxDepthEnabled': maxDepthEnabled,
    'maxDepth': maxDepth,
  };

  static const _kSkipDotDirs = 'webdav_rule_skip_dot_dirs';
  static const _kSkipSystemDirs = 'webdav_rule_skip_system_dirs';
  static const _kMinSizeEnabled = 'webdav_rule_min_size_enabled';
  static const _kMinSizeMb = 'webdav_rule_min_size_mb';
  static const _kSkipUnknownSize = 'webdav_rule_skip_unknown_size';
  static const _kCustomExtsEnabled = 'webdav_rule_custom_exts_enabled';
  static const _kAllowedExts = 'webdav_rule_allowed_exts';
  static const _kExcludeKeywordsEnabled = 'webdav_rule_exclude_kw_enabled';
  static const _kExcludeKeywords = 'webdav_rule_exclude_kw';
  static const _kMaxDepthEnabled = 'webdav_rule_max_depth_enabled';
  static const _kMaxDepth = 'webdav_rule_max_depth';

  static Future<WebDavScanRules> load() async {
    final prefs = await SharedPreferences.getInstance();
    return WebDavScanRules(
      skipDotDirs: prefs.getBool(_kSkipDotDirs) ?? true,
      skipSystemDirs: prefs.getBool(_kSkipSystemDirs) ?? true,
      minVideoSizeEnabled: prefs.getBool(_kMinSizeEnabled) ?? false,
      minVideoSizeMb: (prefs.getInt(_kMinSizeMb) ?? 20).clamp(0, 102400),
      skipUnknownSize: prefs.getBool(_kSkipUnknownSize) ?? false,
      customVideoExtsEnabled: prefs.getBool(_kCustomExtsEnabled) ?? false,
      allowedVideoExts:
          prefs.getStringList(_kAllowedExts) ?? kDefaultVideoExts,
      excludeKeywordsEnabled:
          prefs.getBool(_kExcludeKeywordsEnabled) ?? false,
      excludeKeywords:
          prefs.getStringList(_kExcludeKeywords) ?? kDefaultExcludeKeywords,
      maxDepthEnabled: prefs.getBool(_kMaxDepthEnabled) ?? false,
      maxDepth: (prefs.getInt(_kMaxDepth) ?? 5).clamp(1, 20),
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kSkipDotDirs, skipDotDirs);
    await prefs.setBool(_kSkipSystemDirs, skipSystemDirs);
    await prefs.setBool(_kMinSizeEnabled, minVideoSizeEnabled);
    await prefs.setInt(_kMinSizeMb, minVideoSizeMb);
    await prefs.setBool(_kSkipUnknownSize, skipUnknownSize);
    await prefs.setBool(_kCustomExtsEnabled, customVideoExtsEnabled);
    await prefs.setStringList(_kAllowedExts, allowedVideoExts);
    await prefs.setBool(_kExcludeKeywordsEnabled, excludeKeywordsEnabled);
    await prefs.setStringList(_kExcludeKeywords, excludeKeywords);
    await prefs.setBool(_kMaxDepthEnabled, maxDepthEnabled);
    await prefs.setInt(_kMaxDepth, maxDepth);
    await syncToRustFile();
  }

  Future<void> syncToRustFile() async {
    if (appDataDirPath.isEmpty) return;
    try {
      final file = File(p.join(appDataDirPath, 'webdav_scan_rules.json'));
      await file.writeAsString(jsonEncode(toJson()), flush: true);
    } catch (_) {}
  }
}

final webDavScanRulesProvider =
    NotifierProvider<WebDavScanRulesNotifier, WebDavScanRules>(
      WebDavScanRulesNotifier.new,
    );

class WebDavScanRulesNotifier extends Notifier<WebDavScanRules> {
  @override
  WebDavScanRules build() {
    unawaited(_load());
    return const WebDavScanRules();
  }

  Future<void> _load() async {
    final rules = await WebDavScanRules.load();
    if (ref.mounted) state = rules;
    await rules.syncToRustFile();
  }

  Future<void> update(WebDavScanRules next) async {
    state = next;
    await next.save();
  }
}

import 'dart:async' show unawaited;
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SubtitleFontConfig {
  const SubtitleFontConfig({
    this.allowTtf = true,
    this.allowOtf = true,
    this.allowTtc = true,
    this.allowZip = true,
    this.allowRar = true,
    this.allow7z = true,
  });

  final bool allowTtf;
  final bool allowOtf;
  final bool allowTtc;
  final bool allowZip;
  final bool allowRar;
  final bool allow7z;

  List<String> get enabledFontExts => [
        if (allowTtf) 'ttf',
        if (allowOtf) 'otf',
        if (allowTtc) 'ttc',
      ];

  List<String> get enabledArchiveExts => [
        if (allowZip) 'zip',
        if (allowRar) 'rar',
        if (allow7z) '7z',
      ];

  SubtitleFontConfig copyWith({
    bool? allowTtf,
    bool? allowOtf,
    bool? allowTtc,
    bool? allowZip,
    bool? allowRar,
    bool? allow7z,
  }) {
    return SubtitleFontConfig(
      allowTtf: allowTtf ?? this.allowTtf,
      allowOtf: allowOtf ?? this.allowOtf,
      allowTtc: allowTtc ?? this.allowTtc,
      allowZip: allowZip ?? this.allowZip,
      allowRar: allowRar ?? this.allowRar,
      allow7z: allow7z ?? this.allow7z,
    );
  }

  static const _kTtf = 'sub_font_allow_ttf';
  static const _kOtf = 'sub_font_allow_otf';
  static const _kTtc = 'sub_font_allow_ttc';
  static const _kZip = 'sub_font_allow_zip';
  static const _kRar = 'sub_font_allow_rar';
  static const _k7z = 'sub_font_allow_7z';

  static Future<SubtitleFontConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    return SubtitleFontConfig(
      allowTtf: prefs.getBool(_kTtf) ?? true,
      allowOtf: prefs.getBool(_kOtf) ?? true,
      allowTtc: prefs.getBool(_kTtc) ?? true,
      allowZip: prefs.getBool(_kZip) ?? true,
      allowRar: prefs.getBool(_kRar) ?? true,
      allow7z: prefs.getBool(_k7z) ?? true,
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kTtf, allowTtf);
    await prefs.setBool(_kOtf, allowOtf);
    await prefs.setBool(_kTtc, allowTtc);
    await prefs.setBool(_kZip, allowZip);
    await prefs.setBool(_kRar, allowRar);
    await prefs.setBool(_k7z, allow7z);
  }
}

final subtitleFontConfigProvider =
    NotifierProvider<SubtitleFontConfigNotifier, SubtitleFontConfig>(
      SubtitleFontConfigNotifier.new,
    );

class SubtitleFontConfigNotifier extends Notifier<SubtitleFontConfig> {
  @override
  SubtitleFontConfig build() {
    unawaited(_load());
    return const SubtitleFontConfig();
  }

  Future<void> _load() async {
    final loaded = await SubtitleFontConfig.load();
    if (ref.mounted) state = loaded;
  }

  Future<void> update(SubtitleFontConfig next) async {
    state = next;
    await next.save();
  }
}

class InstalledFont {
  const InstalledFont({
    required this.name,
    required this.path,
    required this.sizeBytes,
    required this.modifiedAt,
  });

  final String name;
  final String path;
  final int sizeBytes;
  final DateTime modifiedAt;
}

class FontImportResult {
  const FontImportResult({
    required this.importedCount,
    required this.skippedCount,
    required this.ignoredCount,
    required this.failedFiles,
  });

  final int importedCount;
  final int skippedCount;
  final int ignoredCount;
  final List<String> failedFiles;
}

class SubtitleFontService {
  SubtitleFontService._();

  static final SubtitleFontService instance = SubtitleFontService._();
  static const MethodChannel _channel = MethodChannel('kurako/mpvex');

  Future<String> getFontsDir() async {
    if (Platform.isAndroid) {
      final dir = await _channel.invokeMethod<String>('getFontsDir');
      if (dir != null && dir.isNotEmpty) {
        await Directory(dir).create(recursive: true);
        return dir;
      }
    }
    final base = await getApplicationSupportDirectory();
    final fallback = Directory(p.join(base.path, 'fonts'));
    await fallback.create(recursive: true);
    return fallback.path;
  }

  Future<List<InstalledFont>> listFonts() async {
    final dirPath = await getFontsDir();
    final dir = Directory(dirPath);
    if (!await dir.exists()) return const [];
    final fonts = <InstalledFont>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name.startsWith('.')) continue;
      try {
        final stat = await entity.stat();
        fonts.add(
          InstalledFont(
            name: name,
            path: entity.path,
            sizeBytes: stat.size,
            modifiedAt: stat.modified,
          ),
        );
      } catch (_) {}
    }
    fonts.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return fonts;
  }

  Future<FontImportResult> importPaths(
    List<String> paths,
    SubtitleFontConfig config,
  ) async {
    if (paths.isEmpty) {
      return const FontImportResult(
        importedCount: 0,
        skippedCount: 0,
        ignoredCount: 0,
        failedFiles: [],
      );
    }

    final fontExts = config.enabledFontExts;
    final archiveExts = config.enabledArchiveExts;

    if (Platform.isAndroid) {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'importFontFiles',
        {
          'paths': paths,
          'allowedFontExts': fontExts,
          'allowedArchiveExts': archiveExts,
        },
      );
      if (raw == null) {
        return const FontImportResult(
          importedCount: 0,
          skippedCount: 0,
          ignoredCount: 0,
          failedFiles: ['原生导入返回空结果'],
        );
      }
      final failed = (raw['failedFiles'] as List? ?? const [])
          .map((e) => e.toString())
          .toList();
      return FontImportResult(
        importedCount: (raw['importedCount'] as num?)?.toInt() ?? 0,
        skippedCount: (raw['skippedCount'] as num?)?.toInt() ?? 0,
        ignoredCount: (raw['ignoredCount'] as num?)?.toInt() ?? 0,
        failedFiles: failed,
      );
    }

    // Desktop fallback: copy standalone font files directly.
    final fontsDir = await getFontsDir();
    final allowed = fontExts.toSet();
    var imported = 0;
    var skipped = 0;
    var ignored = 0;
    final failed = <String>[];
    for (final srcPath in paths) {
      final file = File(srcPath);
      if (!await file.exists()) {
        failed.add('${p.basename(srcPath)}: 文件不存在');
        continue;
      }
      final ext = p.extension(srcPath).toLowerCase().replaceFirst('.', '');
      if (!allowed.contains(ext)) {
        ignored++;
        continue;
      }
      final target = File(p.join(fontsDir, p.basename(srcPath)));
      if (await target.exists()) {
        skipped++;
        continue;
      }
      await file.copy(target.path);
      imported++;
    }
    return FontImportResult(
      importedCount: imported,
      skippedCount: skipped,
      ignoredCount: ignored,
      failedFiles: failed,
    );
  }

  Future<void> deleteFont(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<int> clearAllFonts() async {
    final fonts = await listFonts();
    var removed = 0;
    for (final font in fonts) {
      try {
        final file = File(font.path);
        if (await file.exists()) {
          await file.delete();
          removed++;
        }
      } catch (_) {}
    }
    return removed;
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

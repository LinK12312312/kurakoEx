import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'mpvex_player_bridge.dart';

class TempCacheCleanupReport {
  const TempCacheCleanupReport({
    this.deletedFiles = 0,
    this.deletedDirs = 0,
    this.reclaimedBytes = 0,
  });

  final int deletedFiles;
  final int deletedDirs;
  final int reclaimedBytes;

  bool get isEmpty => deletedFiles == 0 && deletedDirs == 0;
}

/// Cleans stale temporary files left behind by interrupted operations:
/// - `<tempDir>/file_picker/*` (font/file imports)
/// - `<tempDir>/kurako-mpvex-subs/*` (mpvex subtitle staging sessions)
/// - `<tempDir>/kurako_online_sub_*` (online subtitle download/extract dirs)
///
/// Entries modified within [maxAge] or matching [skipPaths] are preserved.
Future<TempCacheCleanupReport> cleanupStaleTempCache({
  required Directory tempDir,
  Duration maxAge = const Duration(hours: 1),
  DateTime? now,
  Set<String> skipPaths = const {},
}) async {
  if (!await tempDir.exists()) {
    return const TempCacheCleanupReport();
  }

  final cutoff = (now ?? DateTime.now()).subtract(maxAge);
  final normalizedSkips = {for (final s in skipPaths) p.normalize(s)};

  var deletedFiles = 0;
  var deletedDirs = 0;
  var reclaimedBytes = 0;

  bool isSkipped(String path) {
    final norm = p.normalize(path);
    return normalizedSkips.contains(norm);
  }

  Future<({int files, int dirs, int bytes, DateTime latestModified})>
  measureEntry(FileSystemEntity entity) async {
    final stat = await entity.stat();
    if (entity is File) {
      return (
        files: 1,
        dirs: 0,
        bytes: stat.size,
        latestModified: stat.modified,
      );
    }
    if (entity is Directory) {
      var files = 0;
      var dirs = 1;
      var bytes = 0;
      DateTime? latestFileMod;
      await for (final child in entity.list(
        recursive: true,
        followLinks: false,
      )) {
        try {
          final cStat = await child.stat();
          if (child is File) {
            files++;
            bytes += cStat.size;
            if (latestFileMod == null ||
                cStat.modified.isAfter(latestFileMod)) {
              latestFileMod = cStat.modified;
            }
          } else if (child is Directory) {
            dirs++;
          }
        } catch (_) {}
      }
      return (
        files: files,
        dirs: dirs,
        bytes: bytes,
        latestModified: latestFileMod ?? stat.modified,
      );
    }
    return (files: 0, dirs: 0, bytes: 0, latestModified: stat.modified);
  }

  Future<void> tryDeleteIfStale(FileSystemEntity entity) async {
    if (isSkipped(entity.path)) return;
    try {
      final info = await measureEntry(entity);
      if (!info.latestModified.isBefore(cutoff)) return;
      await entity.delete(recursive: true);
      deletedFiles += info.files;
      deletedDirs += info.dirs;
      reclaimedBytes += info.bytes;
    } catch (_) {}
  }

  Future<void> cleanChildrenOf(Directory dir) async {
    if (!await dir.exists()) return;
    try {
      await for (final child in dir.list(followLinks: false)) {
        await tryDeleteIfStale(child);
      }
    } catch (_) {}
  }

  // 1. `<tempDir>/file_picker/*`
  await cleanChildrenOf(Directory(p.join(tempDir.path, 'file_picker')));

  // 2. `<tempDir>/kurako-mpvex-subs/*`
  await cleanChildrenOf(Directory(p.join(tempDir.path, 'kurako-mpvex-subs')));

  // 3. `<tempDir>/kurako_online_sub_*`
  try {
    await for (final child in tempDir.list(followLinks: false)) {
      if (p.basename(child.path).startsWith('kurako_online_sub_')) {
        await tryDeleteIfStale(child);
      }
    }
  } catch (_) {}

  return TempCacheCleanupReport(
    deletedFiles: deletedFiles,
    deletedDirs: deletedDirs,
    reclaimedBytes: reclaimedBytes,
  );
}

/// Cold-start temp cleanup entry point invoked from `HomePage.initState`.
Future<TempCacheCleanupReport> cleanupAppTempCacheOnLaunch({
  Duration maxAge = const Duration(hours: 1),
}) async {
  try {
    final tempDir = await getTemporaryDirectory();
    final activeSubDir = MpvexPlayerBridge.instance.activeSubtitleCacheDirPath;
    return await cleanupStaleTempCache(
      tempDir: tempDir,
      maxAge: maxAge,
      skipPaths: {?activeSubDir},
    );
  } catch (_) {
    return const TempCacheCleanupReport();
  }
}

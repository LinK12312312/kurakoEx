import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:saf_util/saf_util.dart';
import 'package:saf_util/saf_util_platform_interface.dart';

import '../rust/api.dart' as rust;
import '../rust/models.dart';
import '../services/download_storage.dart';
import '../services/security_scope.dart';
import 'cloud_offline_client.dart';
import 'external_player.dart' show smbUncPath, ensureUncAuth;
import 'ios_platform.dart';
import 'magnet_offline_settings.dart';
import 'native_115_client.dart';
import 'native_115_stream_proxy.dart';
import 'webdav_scan_rules.dart';

class _SafScanCancelled implements Exception {
  const _SafScanCancelled();

  @override
  String toString() => '扫描已取消';
}

/// Abstracts where the library's video files live and how to reach them, so the
/// scan + playback code is identical across desktop (POSIX paths) and Android
/// (Storage Access Framework content:// URIs). Future: an SMB source.
abstract class MediaSource {
  /// "local" or "saf" — matches the Rust `source_type` column.
  String get sourceType;

  /// Let the user pick a library folder. Returns the folder's identifier
  /// (absolute path for local, tree URI for SAF), or null if cancelled.
  Future<String?> pickFolder();

  /// Enumerate all video files under [folderUri] as ScannedFile (uri +
  /// filename + folder-relative path). Empty for the local source, which lets
  /// Rust's walkdir do the enumeration instead.
  Future<List<ScannedFile>> enumerate(
    String folderUri, {
    bool Function()? isCancelled,
  });

  /// Resolve an episode's stored path into a URI media_kit can open. May open a
  /// file descriptor that must stay alive during playback — release it via
  /// [releasePlayable] when done.
  Future<PlayableHandle> resolvePlayable(Episode episode);

  /// External subtitle files sitting next to the video (same folder, same
  /// name stem, subtitle extension). Each candidate's uri is loadable by mpv.
  /// SAF has no directory access from a file URI, so it returns empty.
  Future<List<SubtitleCandidate>> listSubtitles(Episode episode) async =>
      const [];

  /// Pick the source appropriate for this episode's stored source_type.
  static MediaSource forEpisode(Episode e) => switch (e.sourceType) {
    'saf' => SafMediaSource(),
    'smb' => SmbMediaSource(),
    'webdav' => WebDavMediaSource(),
    'cloud115' => Cloud115MediaSource(),
    _ => LocalMediaSource(),
  };

  /// Pick the default source for adding a new folder on this platform.
  static MediaSource forNewFolder() =>
      Platform.isAndroid ? SafMediaSource() : LocalMediaSource();
}

String localPlaybackUri(String path, {bool? windows}) =>
    Uri.file(path, windows: windows ?? Platform.isWindows).toString();

/// A resolved playable URI plus optional cleanup: SAF opens a file descriptor,
/// SMB registers a proxy token — both must be released after playback.
class PlayableHandle {
  final String uri;
  final int? fd;
  final bool networkProxy;
  final Future<void> Function()? onRelease;
  bool _released = false;
  PlayableHandle(
    this.uri, {
    this.fd,
    this.networkProxy = false,
    this.onRelease,
  });

  Future<void> release() async {
    if (_released) return;
    _released = true;
    final openFd = fd;
    if (openFd != null) {
      try {
        await SafUtil().closeFileDescriptor(openFd);
      } catch (_) {}
    }
    if (networkProxy) {
      try {
        await rust.releaseNetworkUrl(url: uri);
      } catch (_) {}
    }
    final releaseScope = onRelease;
    if (releaseScope != null) {
      try {
        await releaseScope();
      } catch (_) {}
    }
  }
}

/// Human-readable transport derived from the active handle, rather than only
/// the library row. Remote episodes may currently be reading a downloaded local
/// copy, in which case reporting SMB/WebDAV would be misleading.
String playbackTransportLabel(Episode episode, PlayableHandle? handle) {
  final uri = handle?.uri.toLowerCase();
  final readsLocalFile = uri?.startsWith('file:') == true;
  if (readsLocalFile &&
      (episode.sourceType == 'smb' || episode.sourceType == 'webdav')) {
    return '本地文件（已下载副本）';
  }
  return switch (episode.sourceType) {
    'smb' => 'SMB',
    'webdav' => 'WebDAV',
    'cloud115' => '115 网盘直连',
    'saf' => 'Android SAF',
    _ => '本地文件',
  };
}

/// Desktop (and any POSIX-path) source. Enumeration is delegated to Rust's
/// walkdir, so [enumerate] returns empty and callers use `scanAndMatch`.
class LocalMediaSource extends MediaSource {
  @override
  String get sourceType => 'local';

  @override
  Future<String?> pickFolder() => Platform.isIOS
      ? IosPlatform.pickLibraryFolder()
      : FilePicker.getDirectoryPath();

  @override
  Future<List<ScannedFile>> enumerate(
    String folderUri, {
    bool Function()? isCancelled,
  }) async => const [];

  @override
  Future<PlayableHandle> resolvePlayable(Episode episode) async {
    var path = episode.filePath;
    // macOS sandbox: the folder picker's grant does not survive a relaunch;
    // start the retained security-scoped access before anything reads the
    // file. The player releases it with the handle.
    if (Platform.isMacOS) {
      // The bookmark is per FOLDER, so access() returns that folder as the
      // scope path. The playable file path must stay the episode's own file —
      // using the folder here made every previous transport (file, fd://,
      // loopback HTTP) try to open a directory.
      final scope = await SecurityScope.access(path);
      path = scope.path;
      // Kernel + mpv evidence: even with the scope active, mpv's own
      // path-based open() is denied (file-read-data on the volume root during
      // path resolution), and fd:// reaches mpv but its demuxer cannot probe
      // the descriptor ("Failed to recognize file format"). Serve the bytes
      // through the same loopback HTTP mechanism SMB/WebDAV already uses:
      // Rust opens the file (allowed while the scope is held) and mpv
      // plays a Range-capable http:// URL — no file-system access needed.
      var stage = 'register';
      String? url;
      try {
        final playableUrl = await rust.localPlayableUrl(path: path);
        url = playableUrl;
        stage = 'verify';
        await _verifyLoopbackStream(playableUrl, sourceName: '本地文件');
        return PlayableHandle(
          playableUrl,
          onRelease: () async {
            try {
              await rust.releaseNetworkUrl(url: playableUrl);
            } catch (_) {}
            await SecurityScope.release(scope.scopePath);
          },
        );
      } catch (error) {
        if (kDebugMode) {
          debugPrint(
            'kurako/local-playback $stage failed: ${error.runtimeType}',
          );
        }
        if (url != null) {
          try {
            await rust.releaseNetworkUrl(url: url);
          } catch (_) {}
        }
        await SecurityScope.release(scope.scopePath);
        rethrow;
      }
    }
    return PlayableHandle(localPlaybackUri(path));
  }

  @override
  Future<List<SubtitleCandidate>> listSubtitles(Episode episode) async {
    var path = episode.filePath;
    if (Platform.isMacOS) {
      // listSubtitles runs while playback access is already active; keep it
      // that way for standalone reads by pairing a temporary access.
      final scope = await SecurityScope.access(path);
      try {
        return await listLocalSubtitles(scope.path);
      } finally {
        await SecurityScope.release(scope.scopePath);
      }
    }
    return listLocalSubtitles(path);
  }
}

/// A downloaded copy may live in a user-chosen folder, which on macOS needs an
/// active security scope. Holding it for the whole playback keeps seeks and
/// sidecar reads working; the handle releases it on stop.
Future<PlayableHandle> _localCopyHandle(String path) async {
  if (path.startsWith('content://')) {
    final fd = await SafUtil().getFileDescriptor(path);
    return PlayableHandle('fd://$fd', fd: fd);
  }
  if (!Platform.isMacOS) return PlayableHandle(localPlaybackUri(path));
  final ScopedPath scope;
  try {
    scope = await SecurityScope.access(path);
  } on SecurityScopeException {
    // No bookmark (e.g. the default container folder): play the plain path.
    return PlayableHandle(localPlaybackUri(path));
  }
  return PlayableHandle(
    localPlaybackUri(scope.path),
    onRelease: () => SecurityScope.release(scope.scopePath),
  );
}

/// Subtitle files next to a local video. Rust applies the same conservative
/// title + episode recognizer used for SMB streaming and downloaded sidecars.
Future<List<SubtitleCandidate>> listLocalSubtitles(String videoPath) async {
  final file = File(videoPath);
  final videoDir = file.parent;
  if (!await videoDir.exists()) return const [];
  final base = file.uri.pathSegments.last;
  final candidates = <SubtitleCandidate>[];
  final seen = <String>{};
  final directories = [videoDir, Directory(p.join(videoDir.path, 'Subtitles'))];
  for (final dir in directories) {
    if (!await dir.exists()) continue;
    await for (final e in dir.list(followLinks: false)) {
      if (e is! File || !seen.add(e.path)) continue;
      final name = e.uri.pathSegments.last;
      candidates.add(SubtitleCandidate(fileName: name, uri: e.path));
    }
  }
  final matchingNames = (await rust.matchingSubtitleFileNames(
    videoName: base,
    subtitleNames: candidates.map((candidate) => candidate.fileName).toList(),
  )).toSet();
  final out = candidates
      .where((candidate) => matchingNames.contains(candidate.fileName))
      .toList();
  out.sort((a, b) => a.fileName.compareTo(b.fileName));
  return out;
}

/// Android Storage Access Framework source: pick a directory tree, recursively
/// list content:// documents, and open them by file descriptor for libmpv.
class SafMediaSource extends MediaSource {
  final _saf = SafUtil();

  static const _videoExts = {
    'mkv',
    'mp4',
    'avi',
    'mov',
    'wmv',
    'flv',
    'webm',
    'm4v',
    'ts',
    'm2ts',
    'rmvb',
    'rm',
    'mpg',
    'mpeg',
    '3gp',
    'ogv',
  };

  @override
  String get sourceType => 'saf';

  @override
  Future<String?> pickFolder() async {
    final dir = await _saf.pickDirectory(
      writePermission: false,
      persistablePermission: true,
    );
    return dir?.uri;
  }

  @override
  Future<List<ScannedFile>> enumerate(
    String folderUri, {
    bool Function()? isCancelled,
  }) async {
    final out = <ScannedFile>[];
    await _walk(folderUri, '', out, isCancelled);
    return out;
  }

  Future<void> _walk(
    String dirUri,
    String relativeParent,
    List<ScannedFile> out,
    bool Function()? isCancelled,
  ) async {
    if (isCancelled?.call() == true) return;
    final children = await _listDirectoryForScan(dirUri, isCancelled);
    for (final c in children) {
      if (isCancelled?.call() == true) return;
      if (c.isDir) {
        final childRel = relativeParent.isEmpty
            ? c.name
            : '$relativeParent/${c.name}';
        await _walk(c.uri, childRel, out, isCancelled);
      } else if (_isVideo(c.name)) {
        out.add(
          ScannedFile(
            uri: c.uri,
            fileName: c.name,
            fileSize: c.length,
            relativeParent: relativeParent,
          ),
        );
      }
    }
  }

  Future<List<SafDocumentFile>> _listDirectoryForScan(
    String dirUri,
    bool Function()? isCancelled,
  ) async {
    final completer = Completer<List<SafDocumentFile>>();
    final startedAt = DateTime.now();
    final timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (completer.isCompleted) return;
      if (isCancelled?.call() == true) {
        completer.completeError(const _SafScanCancelled());
      } else if (DateTime.now().difference(startedAt) >=
          const Duration(seconds: 20)) {
        completer.completeError(
          TimeoutException('Android 文件夹读取超过 20 秒', const Duration(seconds: 20)),
        );
      }
    });
    _saf
        .list(dirUri)
        .then(
          (children) {
            if (!completer.isCompleted) {
              completer.complete(children);
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!completer.isCompleted) {
              completer.completeError(error, stackTrace);
            }
          },
        );
    try {
      return await completer.future;
    } finally {
      timer.cancel();
    }
  }

  bool _isVideo(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0) return false;
    return _videoExts.contains(name.substring(dot + 1).toLowerCase());
  }

  @override
  Future<PlayableHandle> resolvePlayable(Episode episode) async {
    // libmpv can read directly from a file descriptor: fd://<n>. The fd must be
    // kept open for the duration of playback and closed afterwards.
    final fd = await _saf.getFileDescriptor(episode.filePath);
    return PlayableHandle('fd://$fd', fd: fd);
  }

  @override
  Future<List<SubtitleCandidate>> listSubtitles(Episode episode) {
    return _mediaStoreSubtitles(episode.fileName, episode.filePath);
  }
}

/// SMB network share source. Enumeration + playback go through Rust: the file
/// list comes from the Rust smb2 client, and playback is served by a local HTTP
/// proxy (libmpv can't play smb:// directly). Credentials live in Rust (set on
/// connect / restored at startup), so this class is a thin dispatcher.
class SmbMediaSource extends MediaSource {
  @override
  String get sourceType => 'smb';

  @override
  Future<String?> pickFolder() async {
    // SMB folders are added via the credentials dialog in settings, which calls
    // rust.smbConnect then addLibraryFolder directly — not through here.
    throw UnsupportedError('SMB folders are added via the settings dialog');
  }

  @override
  Future<List<ScannedFile>> enumerate(
    String folderUri, {
    bool Function()? isCancelled,
  }) async {
    // folderUri is smb://host/share/subdir — enumerate the sub-path.
    final sub = _subPath(folderUri);
    return rust.smbEnumerate(subdir: sub);
  }

  @override
  Future<PlayableHandle> resolvePlayable(Episode episode) async {
    // Prefer a downloaded local copy — instant, no network, seekable.
    final local = await rust.downloadedLocalPath(smbUri: episode.filePath);
    if (local != null) {
      return _localCopyHandle(local);
    }
    // Windows: play the UNC path directly through the OS SMB redirector, exactly
    // like the external player. Windows keeps ONE persistent authenticated
    // session per share and serves every file like a local file — so switching
    // episodes (same folder or across folders) reuses that session instead of
    // hammering the loopback proxy with a fresh smb2 connection per request,
    // which was starving the NAS session table and freezing playback.
    if (Platform.isWindows) {
      final unc = smbUncPath(episode.filePath);
      if (unc.startsWith(r'\\')) {
        await ensureUncAuth(unc);
        return PlayableHandle(unc);
      }
    }
    // Other platforms (Android/macOS/Linux) have no UNC: register with the
    // local proxy; libmpv plays the http:// URL.
    final url = await rust.smbPlayableUrl(smbUri: episode.filePath);
    if (usesLoopbackProxy) {
      // Validate the exact loopback route through the platform network stack
      // before handing it to libmpv. This turns "SMB session + proxy + mpv
      // demux all at once" into "session established during warmup", which is
      // the difference between a slow first play and an apparently hung one.
      // Failures surface here as a concrete error instead of an mpv spinner.
      try {
        await _verifyLoopbackStream(url, sourceName: 'SMB');
      } catch (_) {
        // smbPlayableUrl already registered the proxy token; no PlayableHandle
        // is ever constructed on this path, so release it here or it leaks.
        try {
          await rust.releaseNetworkUrl(url: url);
        } catch (_) {}
        rethrow;
      }
    }
    return PlayableHandle(url, networkProxy: true);
  }

  @override
  Future<List<SubtitleCandidate>> listSubtitles(Episode episode) async {
    // If we have a local copy, use the local sidecar subtitles; else ask Rust
    // to enumerate their source URIs over SMB. The player prepares every text
    // sidecar as UTF-8 before handing it to mpv.
    final local = await rust.downloadedLocalPath(smbUri: episode.filePath);
    if (local != null) {
      if (local.startsWith('content://')) {
        return _mediaStoreSubtitles(episode.fileName, local);
      }
      return listLocalSubtitles(local);
    }
    // Windows: the UNC share behaves like a local directory once authenticated,
    // so enumerate sidecar subtitles with the normal filesystem walk (their UNC
    // paths load straight into mpv, no proxy).
    if (Platform.isWindows) {
      final unc = smbUncPath(episode.filePath);
      if (unc.startsWith(r'\\')) {
        try {
          await ensureUncAuth(unc);
          return await listLocalSubtitles(unc);
        } catch (_) {
          return const [];
        }
      }
    }
    try {
      return await rust.smbListSubtitles(smbUri: episode.filePath);
    } catch (_) {
      return const [];
    }
  }

  /// smb://host:port/share/sub/dir -> "sub/dir" (path within the share).
  static String _subPath(String smbUri) {
    final rest = smbUri.replaceFirst('smb://', '');
    final parts = rest.split('/');
    // parts[0]=host:port, parts[1]=share, rest=sub-path
    return parts.length > 2 ? parts.sublist(2).join('/') : '';
  }
}

class WebDavMediaSource extends MediaSource {
  @override
  String get sourceType => 'webdav';

  @override
  Future<String?> pickFolder() async {
    throw UnsupportedError('WebDAV folders are added through settings');
  }

  @override
  Future<List<ScannedFile>> enumerate(
    String folderUri, {
    bool Function()? isCancelled,
  }) {
    return rust.webdavEnumerate(sourceUri: folderUri);
  }

  @override
  Future<PlayableHandle> resolvePlayable(Episode episode) async {
    final local = await rust.downloadedLocalPath(smbUri: episode.filePath);
    if (local != null) return _localCopyHandle(local);
    final url = await rust.webdavPlayableUrl(remoteUri: episode.filePath);
    if (usesLoopbackProxy) {
      try {
        await _verifyLoopbackStream(url, sourceName: 'WebDAV');
      } catch (_) {
        try {
          await rust.releaseNetworkUrl(url: url);
        } catch (_) {}
        rethrow;
      }
    }
    return PlayableHandle(url, networkProxy: true);
  }

  @override
  Future<List<SubtitleCandidate>> listSubtitles(Episode episode) async {
    final local = await rust.downloadedLocalPath(smbUri: episode.filePath);
    if (local != null) {
      if (local.startsWith('content://')) {
        return _mediaStoreSubtitles(episode.fileName, local);
      }
      return listLocalSubtitles(local);
    }
    try {
      return await rust.webdavListSubtitles(remoteUri: episode.filePath);
    } catch (_) {
      return const [];
    }
  }
}

/// Native 115 Cloud media source: scans a user-selected cloud folder via
/// [Native115Client] with persistent directory-timestamp snapshot caching
/// (skipping unchanged anime subfolders completely to minimize API calls) and
/// streams playback through [Native115StreamProxy] with auto-refresh on 403.
/// Pure helper removing deleted/mutated 115 directory keys (and optionally
/// their descendants and ancestors) from a persisted cache `dirs` map.
Set<String> pruneCloud115CacheMapForPaths(
  Map<String, dynamic> dirsMap,
  Iterable<String> mutatedPaths, {
  bool includeAncestors = true,
}) {
  final targets = <String>{};
  final prefixes = <String>{};
  final ancestors = <String>{};

  for (final raw in mutatedPaths) {
    final norm = MagnetOfflineConfig.normalizeCloudPath(raw);
    if (norm.isEmpty) continue;
    final lower = norm.toLowerCase();
    targets.add(lower);
    prefixes.add(norm == '/' ? '/' : '$lower/');
    if (includeAncestors) {
      var cur = norm;
      while (cur != '/') {
        final idx = cur.lastIndexOf('/');
        cur = idx <= 0 ? '/' : cur.substring(0, idx);
        ancestors.add(cur.toLowerCase());
      }
    }
  }

  final removed = <String>{};
  for (final key in List<String>.of(dirsMap.keys)) {
    final kl = MagnetOfflineConfig.normalizeCloudPath(key).toLowerCase();
    final shouldDrop =
        targets.contains(kl) ||
        ancestors.contains(kl) ||
        prefixes.any((p) => kl.startsWith(p));
    if (shouldDrop) {
      dirsMap.remove(key);
      removed.add(key);
    }
  }
  return removed;
}

class Cloud115MediaSource extends MediaSource {
  Cloud115MediaSource({this.incremental = true});

  final bool incremental;

  static const Set<String> _kSystemDirs = {
    '@eadir',
    '#recycle',
    '__macosx',
    '\$recycle.bin',
    'system volume information',
  };

  @override
  String get sourceType => 'cloud115';

  @override
  Future<String?> pickFolder() async {
    throw UnsupportedError('115 云盘目录请通过媒体来源菜单选择');
  }

  Future<String> _requireCookie() async {
    final cfg = await MagnetOfflineSettingsService.instance.load();
    final cookie = normalize115Cookie(cfg.native115Cookie);
    if (!hasRequired115CookieKeys(cookie)) {
      throw StateError('尚未登录 115 网盘，请先在「我的 → 磁力与离线入库」或添加媒体来源时扫码登录');
    }
    return cookie;
  }

  static Future<File> _scanCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'cloud115_scan_cache_v1.json'));
  }

  /// Removes deleted or mutated 115 directory keys from both the in-memory
  /// `Native115Client` cache and the persistent disk scan/subtitle caches.
  static Future<void> invalidateDirScanCacheForPaths(
    Iterable<String> cloudPaths,
  ) async {
    final list = cloudPaths.toList();
    if (list.isEmpty) return;
    Native115Client.invalidateDirCacheForPaths(list);

    Future<void> pruneFile(
      File file, {
      required bool includeAncestors,
    }) async {
      try {
        if (!await file.exists()) return;
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! Map<String, dynamic>) return;
        final dirs = decoded['dirs'];
        if (dirs is! Map<String, dynamic>) return;
        final removed = pruneCloud115CacheMapForPaths(
          dirs,
          list,
          includeAncestors: includeAncestors,
        );
        if (removed.isNotEmpty) {
          await file.writeAsString(jsonEncode(decoded), flush: false);
        }
      } catch (_) {}
    }

    await pruneFile(await _scanCacheFile(), includeAncestors: true);
    await pruneFile(await _subtitleCacheFile(), includeAncestors: false);
  }

  static Future<File> _subtitleCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'cloud115_dir_subs_v1.json'));
  }

  static const Duration _subtitleCacheTtl = Duration(hours: 24);
  static const Duration _emptySubtitleCacheTtl = Duration(minutes: 2);
  static const Set<String> _kSubtitleExts = {
    'ass',
    'ssa',
    'srt',
    'vtt',
    'sub',
    'sup',
    'idx',
    'smi',
    'lrc',
  };

  static bool _isSubtitleFile(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot + 1 >= name.length) return false;
    return _kSubtitleExts.contains(name.substring(dot + 1).toLowerCase());
  }

  /// Reads cached same-directory subtitle entries for a 115 directory so
  /// playback startup does not block on `files/getid` + `listFiles`.
  static Future<
    ({int videoCount, List<({String name, String pickCode})> subtitles})?
  >
  loadCachedDirSubtitles(String ownerUid, String dirPath) async {
    if (ownerUid.isEmpty) return null;
    try {
      final file = await _subtitleCacheFile();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      if ((decoded['owner_uid'] ?? '').toString() != ownerUid) return null;
      final dirs = decoded['dirs'];
      if (dirs is! Map) return null;
      final norm = MagnetOfflineConfig.normalizeCloudPath(dirPath);
      final raw = dirs[norm];
      if (raw is! Map) return null;
      final rawSubs = raw['subtitles'] as List? ?? const [];
      final savedMs = (raw['saved_at'] as num?)?.toInt() ?? 0;
      final ttl = rawSubs.isEmpty ? _emptySubtitleCacheTtl : _subtitleCacheTtl;
      if (savedMs <= 0 ||
          DateTime.now().millisecondsSinceEpoch - savedMs >
              ttl.inMilliseconds) {
        return null;
      }
      final videoCount = (raw['video_count'] as num?)?.toInt() ?? 0;
      final subs = <({String name, String pickCode})>[];
      for (final s in rawSubs) {
        if (s is! Map) continue;
        final name = (s['name'] ?? '').toString();
        final pc = (s['pick_code'] ?? '').toString();
        if (name.isNotEmpty && pc.isNotEmpty) {
          subs.add((name: name, pickCode: pc));
        }
      }
      return (videoCount: videoCount, subtitles: subs);
    } catch (_) {
      return null;
    }
  }

  /// Persists same-directory subtitle entries for one or more 115 directories.
  static Future<void> saveCachedDirSubtitles(
    String ownerUid,
    Map<
      String,
      ({int videoCount, List<({String name, String pickCode})> subtitles})
    >
    updates,
  ) async {
    if (ownerUid.isEmpty || updates.isEmpty) return;
    try {
      final file = await _subtitleCacheFile();
      await file.parent.create(recursive: true);
      final existingDirs = <String, dynamic>{};
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic> &&
            (decoded['owner_uid'] ?? '').toString() == ownerUid &&
            decoded['dirs'] is Map) {
          existingDirs.addAll((decoded['dirs'] as Map).cast<String, dynamic>());
        }
      }
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (final entry in updates.entries) {
        final norm = MagnetOfflineConfig.normalizeCloudPath(entry.key);
        existingDirs[norm] = {
          'saved_at': nowMs,
          'video_count': entry.value.videoCount,
          'subtitles': [
            for (final s in entry.value.subtitles)
              {'name': s.name, 'pick_code': s.pickCode},
          ],
        };
      }
      await file.writeAsString(
        jsonEncode({'owner_uid': ownerUid, 'dirs': existingDirs}),
        flush: false,
      );
    } catch (_) {}
  }

  static final Set<String> _warmingDirs = {};

  /// Silently warms the 24-hour disk subtitle cache for a `cloud115` anime
  /// folder when the user opens its detail page, so the very first tap on Play
  /// launches immediately instead of waiting for `files/getid` + `listFiles`.
  ///
  /// Strictly rate-limited and no-ops when already cached or in risk cooldown.
  static Future<void> warmDirSubtitlesIfUncached(Episode episode) async {
    if (episode.sourceType != 'cloud115') return;
    if (Native115RateLimiter.instance.isCoolingDown) return;
    try {
      final cfg = await MagnetOfflineSettingsService.instance.load();
      final cookie = normalize115Cookie(cfg.native115Cookie);
      if (!hasRequired115CookieKeys(cookie)) return;
      final ownerUid = extract115UidFromCookie(cookie);
      final parsed = parseCloud115Uri(episode.filePath);
      final idx = parsed.cloudPath.lastIndexOf('/');
      final parent = idx <= 0 ? '/' : parsed.cloudPath.substring(0, idx);
      if (parent == '/') return;
      if (Native115Client.peekCachedDir(parent, cookie) != null) return;
      final diskCached = await loadCachedDirSubtitles(ownerUid, parent);
      if (diskCached != null) return;
      final key = '$ownerUid:$parent';
      if (!_warmingDirs.add(key)) return;
      try {
        final entries = await Native115Client(cookie: cookie).listFiles(parent);
        final rawSubs = <({String name, String pickCode})>[];
        var videoCount = 0;
        for (final entry in entries) {
          if (entry.isDirectory) continue;
          if (entry.pickCode.isNotEmpty && _isSubtitleFile(entry.name)) {
            rawSubs.add((name: entry.name, pickCode: entry.pickCode));
          } else {
            final dot = entry.name.lastIndexOf('.');
            if (dot > 0 &&
                kDefaultVideoExts.contains(
                  entry.name.substring(dot + 1).toLowerCase(),
                )) {
              videoCount += 1;
            }
          }
        }
        await saveCachedDirSubtitles(ownerUid, {
          parent: (videoCount: videoCount, subtitles: rawSubs),
        });
      } finally {
        _warmingDirs.remove(key);
      }
    } catch (_) {}
  }

  Future<Map<String, ({int modifiedAt, bool hasSubdirs, List<ScannedFile> files})>>
  _loadDirCache(String ownerUid) async {
    final result =
        <String, ({int modifiedAt, bool hasSubdirs, List<ScannedFile> files})>{};
    try {
      final file = await _scanCacheFile();
      if (!await file.exists()) return result;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return result;
      if ((decoded['owner_uid'] ?? '').toString() != ownerUid) return result;
      final dirs = decoded['dirs'];
      if (dirs is! Map) return result;
      for (final entry in dirs.entries) {
        final raw = entry.value;
        if (raw is! Map) continue;
        final modAt = (raw['modified_at'] as num?)?.toInt() ?? 0;
        final hasSubdirs = raw['has_subdirs'] is bool
            ? raw['has_subdirs'] as bool
            : true;
        final rawFiles = raw['files'] as List? ?? const [];
        final files = <ScannedFile>[];
        for (final rf in rawFiles) {
          if (rf is! Map) continue;
          files.add(
            ScannedFile(
              uri: (rf['uri'] ?? '').toString(),
              fileName: (rf['file_name'] ?? '').toString(),
              relativeParent: (rf['relative_parent'] ?? '').toString(),
              fileSize: (rf['file_size'] as num?)?.toInt() ?? 0,
            ),
          );
        }
        result[entry.key.toString()] = (
          modifiedAt: modAt,
          hasSubdirs: hasSubdirs,
          files: files,
        );
      }
    } catch (_) {}
    return result;
  }

  Future<void> _saveDirCache(
    String ownerUid,
    Map<String, ({int modifiedAt, bool hasSubdirs, List<ScannedFile> files})>
    cache,
  ) async {
    try {
      final file = await _scanCacheFile();
      await file.parent.create(recursive: true);
      final encoded = {
        'owner_uid': ownerUid,
        'dirs': {
          for (final entry in cache.entries)
            entry.key: {
              'modified_at': entry.value.modifiedAt,
              'has_subdirs': entry.value.hasSubdirs,
              'files': [
                for (final f in entry.value.files)
                  {
                    'uri': f.uri,
                    'file_name': f.fileName,
                    'relative_parent': f.relativeParent,
                    'file_size': f.fileSize,
                  },
              ],
            },
        },
      };
      await file.writeAsString(jsonEncode(encoded), flush: false);
    } catch (_) {}
  }

  bool _shouldSkipDir(String name, WebDavScanRules rules) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return true;
    if (rules.skipDotDirs && trimmed.startsWith('.')) return true;
    if (rules.skipSystemDirs && _kSystemDirs.contains(trimmed.toLowerCase())) {
      return true;
    }
    return false;
  }

  bool _matchesVideoRules(
    CloudFileEntry file,
    WebDavScanRules rules,
    Set<String> allowedExts,
  ) {
    final dot = file.name.lastIndexOf('.');
    if (dot < 0 || dot + 1 >= file.name.length) return false;
    final ext = file.name.substring(dot + 1).toLowerCase();
    if (!allowedExts.contains(ext)) return false;
    if (rules.minVideoSizeEnabled) {
      if (file.size <= 0 && rules.skipUnknownSize) return false;
      final minBytes = rules.minVideoSizeMb * 1024 * 1024;
      if (file.size > 0 && file.size < minBytes) return false;
    }
    if (rules.excludeKeywordsEnabled && rules.excludeKeywords.isNotEmpty) {
      final lowerName = file.name.toLowerCase();
      for (final rawKw in rules.excludeKeywords) {
        final kw = rawKw.trim().toLowerCase();
        if (kw.isEmpty) continue;
        final escaped = RegExp.escape(kw);
        final re = RegExp('(^|[^a-z0-9])$escaped([^a-z0-9]|\$)');
        if (re.hasMatch(lowerName)) return false;
      }
    }
    return true;
  }

  @override
  Future<List<ScannedFile>> enumerate(
    String folderUri, {
    bool Function()? isCancelled,
  }) async {
    final cookie = await _requireCookie();
    final parsed = parseCloud115Uri(folderUri);
    final rootPath = parsed.cloudPath;
    if (rootPath == '/') {
      throw StateError('为防止触发 115 风控，禁止直接扫描网盘根目录，请选择具体的追番文件夹');
    }

    final ownerUid = extract115UidFromCookie(cookie);
    final rules = await WebDavScanRules.load();
    final allowedExts = (rules.customVideoExtsEnabled
            ? rules.allowedVideoExts
            : kDefaultVideoExts)
        .map((e) => e.trim().toLowerCase().replaceFirst('.', ''))
        .where((e) => e.isNotEmpty)
        .toSet();
    final maxDepth = rules.maxDepthEnabled ? rules.maxDepth : 6;

    final client = Native115Client(cookie: cookie);
    final cache = await _loadDirCache(ownerUid);
    final nextCache =
        <String, ({int modifiedAt, bool hasSubdirs, List<ScannedFile> files})>{};
    final subtitleUpdates =
        <
          String,
          ({int videoCount, List<({String name, String pickCode})> subtitles})
        >{};
    final out = <ScannedFile>[];

    Future<List<ScannedFile>> walkDir(
      String dirPath,
      String relPrefix,
      int depth,
      int knownModifiedAt,
    ) async {
      if (isCancelled?.call() == true) {
        throw const _SafScanCancelled();
      }
      final cached = cache[dirPath];
      if (incremental &&
          depth > 0 &&
          knownModifiedAt > 0 &&
          cached != null &&
          !cached.hasSubdirs &&
          cached.modifiedAt == knownModifiedAt) {
        nextCache[dirPath] = cached;
        return cached.files;
      }

      final entries = await client.listFiles(
        dirPath,
        forceRefresh: true,
      );
      final collected = <ScannedFile>[];
      final dirSubs = <({String name, String pickCode})>[];
      var dirVideoCount = 0;
      var hasSubdirs = false;
      for (final entry in entries) {
        if (isCancelled?.call() == true) {
          throw const _SafScanCancelled();
        }
        if (entry.isDirectory) {
          if (depth >= maxDepth || _shouldSkipDir(entry.name, rules)) continue;
          hasSubdirs = true;
          final childRel = relPrefix.isEmpty
              ? entry.name
              : '$relPrefix/${entry.name}';
          final childFiles = await walkDir(
            entry.fullPath,
            childRel,
            depth + 1,
            entry.modifiedAt,
          );
          collected.addAll(childFiles);
        } else if (_matchesVideoRules(entry, rules, allowedExts)) {
          if (entry.pickCode.isEmpty) continue;
          dirVideoCount += 1;
          collected.add(
            ScannedFile(
              uri: buildCloud115FileUri(
                entry.fullPath,
                pickCode: entry.pickCode,
                fileId: entry.id,
              ),
              fileName: entry.name,
              relativeParent: relPrefix,
              fileSize: entry.size,
            ),
          );
        } else if (entry.pickCode.isNotEmpty && _isSubtitleFile(entry.name)) {
          dirSubs.add((name: entry.name, pickCode: entry.pickCode));
        }
      }
      if (dirVideoCount > 0 || dirSubs.isNotEmpty) {
        subtitleUpdates[dirPath] = (
          videoCount: dirVideoCount,
          subtitles: dirSubs,
        );
      }
      if (knownModifiedAt > 0) {
        nextCache[dirPath] = (
          modifiedAt: knownModifiedAt,
          hasSubdirs: hasSubdirs,
          files: collected,
        );
      }
      return collected;
    }

    final files = await walkDir(rootPath, '', 0, 0);
    out.addAll(files);
    // Prune stale entries under the scanned rootPath so deleted folders never
    // remain in the persistent disk cache. Keep snapshots for other mounts.
    final rootLower = MagnetOfflineConfig.normalizeCloudPath(rootPath)
        .toLowerCase();
    final rootPrefix = rootLower == '/' ? '/' : '$rootLower/';
    final mergedCache =
        Map<String, ({int modifiedAt, bool hasSubdirs, List<ScannedFile> files})>.of(
          cache,
        )
          ..removeWhere((k, _) {
            final kl = MagnetOfflineConfig.normalizeCloudPath(k).toLowerCase();
            return kl == rootLower || kl.startsWith(rootPrefix);
          })
          ..addAll(nextCache);
    await _saveDirCache(ownerUid, mergedCache);
    if (subtitleUpdates.isNotEmpty) {
      await saveCachedDirSubtitles(ownerUid, subtitleUpdates);
    }
    return out;
  }

  Future<String> _resolvePickCode(Episode episode, String cookie) async {
    final parsed = parseCloud115Uri(episode.filePath);
    if (parsed.pickCode.isNotEmpty) return parsed.pickCode;
    final norm = parsed.cloudPath;
    final idx = norm.lastIndexOf('/');
    final parent = idx <= 0 ? '/' : norm.substring(0, idx);
    final entries = await Native115Client(cookie: cookie).listFiles(parent);
    for (final e in entries) {
      if (!e.isDirectory && e.name == episode.fileName && e.pickCode.isNotEmpty) {
        return e.pickCode;
      }
    }
    throw StateError('无法找到 115 文件「${episode.fileName}」的 pickcode，请重新扫描目录');
  }

  @override
  Future<PlayableHandle> resolvePlayable(Episode episode) async {
    final cookie = await _requireCookie();
    final pc = await _resolvePickCode(episode, cookie);
    final proxyUrl = await Native115StreamProxy.instance.registerPlayable(
      pickCode: pc,
      fileName: episode.fileName,
      cookie: cookie,
      prewarm: true,
    );
    return PlayableHandle(
      proxyUrl,
      onRelease: () async =>
          Native115StreamProxy.instance.unregisterPlayable(proxyUrl),
    );
  }

  @override
  Future<List<SubtitleCandidate>> listSubtitles(Episode episode) async {
    try {
      final cookie = await _requireCookie();
      final parsed = parseCloud115Uri(episode.filePath);
      final idx = parsed.cloudPath.lastIndexOf('/');
      final parent = idx <= 0 ? '/' : parsed.cloudPath.substring(0, idx);
      final entries = await Native115Client(cookie: cookie).listFiles(parent);
      final files = entries.where((e) => !e.isDirectory && e.pickCode.isNotEmpty);
      final matched = (await rust.matchingSubtitleFileNames(
        videoName: episode.fileName,
        subtitleNames: files.map((f) => f.name).toList(),
      )).toSet();
      final out = <SubtitleCandidate>[];
      for (final f in files) {
        if (!matched.contains(f.name)) continue;
        final uri = await Native115StreamProxy.instance.registerPlayable(
          pickCode: f.pickCode,
          fileName: f.name,
          cookie: cookie,
          prewarm: false,
        );
        out.add(SubtitleCandidate(fileName: f.name, uri: uri));
      }
      out.sort((a, b) => a.fileName.compareTo(b.fileName));
      return out;
    } catch (_) {
      return const [];
    }
  }
}

Future<List<SubtitleCandidate>> _mediaStoreSubtitles(
  String videoFileName,
  String videoUri,
) async {
  if (!videoUri.startsWith('content://')) return const [];
  final entries = await AndroidMediaStoreStorage().listSubtitles(videoFileName);
  return [
    for (final entry in entries)
      SubtitleCandidate(fileName: entry.fileName, uri: entry.uri),
  ];
}

/// Platforms whose remote playback goes through the Rust loopback HTTP proxy:
/// iOS and macOS have no UNC path, so libmpv plays `http://127.0.0.1/...`.
/// Windows plays UNC directly and Android uses SAF file descriptors.
bool get usesLoopbackProxy => Platform.isIOS || Platform.isMacOS;

/// Fetch one byte through the Rust loopback proxy using the Dart HTTP stack.
/// media_kit otherwise only reports a permanent "loading" state when the
/// platform cannot connect to 127.0.0.1 or the SMB server rejects the request.
/// Also warms the authenticated SMB session, so mpv's first demux reads find
/// an established connection instead of building one under load.
Future<void> _verifyLoopbackStream(
  String url, {
  required String sourceName,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  try {
    final request = await client.getUrl(Uri.parse(url));
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    final response = await request.close().timeout(const Duration(seconds: 15));
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      final detail = await response.transform(utf8.decoder).join();
      throw HttpException(
        'HTTP ${response.statusCode}${detail.isEmpty ? '' : ': $detail'}',
        uri: Uri.parse(url),
      );
    }
    final firstChunk = await response
        .take(1)
        .toList()
        .timeout(const Duration(seconds: 15));
    if (firstChunk.isEmpty || firstChunk.first.isEmpty) {
      throw HttpException('$sourceName 串流未返回视频数据');
    }
  } on SocketException catch (e) {
    throw StateError('无法连接本机 $sourceName 中转：${e.message}');
  } on TimeoutException {
    throw StateError('$sourceName 中转连接超时，请检查服务器与网络连接');
  } finally {
    client.close(force: true);
  }
}

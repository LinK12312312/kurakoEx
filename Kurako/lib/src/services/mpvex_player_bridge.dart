import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../rust/api.dart' as rust;
import '../rust/models.dart';
import '../state/providers.dart';
import '../state/watch_providers.dart';
import 'download_storage.dart';
import 'magnet_offline_settings.dart';
import 'media_source.dart';
import 'native_115_client.dart';
import 'native_115_stream_proxy.dart';
import 'subtitle_matcher.dart';
import 'watch_recorder.dart';

class MpvexPlayerBridge {
  MpvexPlayerBridge._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static final MpvexPlayerBridge instance = MpvexPlayerBridge._();

  static const MethodChannel _channel = MethodChannel('kurako/mpvex');

  static const Set<String> _kVideoExtensions = {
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

  int _sessionCounter = 0;
  String? _activeSessionId;
  int _animeId = 0;
  String _animeTitle = '';
  bool _autoResume = true;
  List<Episode> _episodes = const [];
  Directory? _subtitleCacheDir;
  String? get activeSubtitleCacheDirPath => _subtitleCacheDir?.path;
  final Set<String> _activeProxyUrls = <String>{};
  final Set<String> _activeCloud115ProxyUrls = <String>{};
  final WatchRecorder _watchRecorder = WatchRecorder(queue: watchWriteQueue);
  String? _activeWatchMediaKey;
  Completer<void>? _sessionCompleter;

  Future<Map<String, dynamic>> getSettingsSummary() async {
    if (!Platform.isAndroid) return const {};
    final raw = await _channel.invokeMapMethod<String, dynamic>('getSettingsSummary');
    return raw ?? const {};
  }

  Future<void> openSettings(String screen) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod<void>('openSettings', {'screen': screen});
  }

  Future<void> setBehaviorPrefs({
    bool? savePosition,
    bool? autoplayNext,
    int? streamDiskCacheMb,
  }) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod<void>('setBehaviorPrefs', {
      'savePosition': savePosition,
      'autoplayNext': autoplayNext,
      'streamDiskCacheMb': streamDiskCacheMb,
    });
  }

  Future<bool> hasAllFilesAccess() async {
    if (!Platform.isAndroid) return true;
    final granted = await _channel.invokeMethod<bool>('hasAllFilesAccess');
    return granted ?? false;
  }

  Future<void> requestAllFilesAccess() async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod<void>('requestAllFilesAccess');
  }

  Future<void> play({
    required List<Episode> episodes,
    required int initialIndex,
    required int animeId,
    required String animeTitle,
    required bool autoResume,
    required bool autoPlayNext,
  }) async {
    if (episodes.isEmpty) return;

    // Clean up any leftover session state before starting a new playback session.
    await _cleanupSessionState();

    final sessionId = '${DateTime.now().microsecondsSinceEpoch}-${++_sessionCounter}';
    final safeIndex = initialIndex.clamp(0, episodes.length - 1);

    _activeSessionId = sessionId;
    _animeId = animeId;
    _animeTitle = animeTitle;
    _autoResume = autoResume;
    _episodes = List<Episode>.from(episodes);
    _activeWatchMediaKey = null;

    final tempRoot = await getTemporaryDirectory();
    final cacheDir = Directory(p.join(tempRoot.path, 'kurako-mpvex-subs', sessionId));
    await cacheDir.create(recursive: true);
    _subtitleCacheDir = cacheDir;

    final completer = Completer<void>();
    _sessionCompleter = completer;

    try {
      final firstEp = _episodes[safeIndex];
      final resolved = await _resolveEpisode(firstEp);
      _selectWatchTarget(firstEp, resolved['mediaKey'] as String);

      await _channel.invokeMethod<void>('playEpisode', {
        'sessionId': sessionId,
        'animeId': animeId,
        'animeTitle': animeTitle,
        'currentIndex': safeIndex,
        'savePosition': autoResume,
        'autoplayNext': autoPlayNext,
        'episodes': [
          for (var i = 0; i < _episodes.length; i++)
            {
              'index': i,
              'episodeId': _episodes[i].id.toInt(),
              'episodeNo': (_episodes[i].episodeNo?.toInt() ?? 0).toDouble(),
              'title': _episodes[i].title ?? '',
              'fileName': _episodes[i].fileName,
              'sourceLabel': _sourceLabel(_episodes[i]),
              'lastPositionMs': _episodes[i].lastPositionMs.toInt(),
              'durationMs': _episodes[i].durationMs.toInt(),
              'watched': _episodes[i].watched,
            },
        ],
        'resolved': resolved,
      });

      await completer.future;
    } catch (e) {
      if (identical(_sessionCompleter, completer) && !completer.isCompleted) {
        completer.complete();
      }
      await _cleanupSessionState();
      rethrow;
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    final sessionId = args['sessionId'] as String?;

    switch (call.method) {
      case 'resolveEpisode':
        if (sessionId == null || sessionId != _activeSessionId) return null;
        final index = (args['index'] as num?)?.toInt() ?? -1;
        if (index < 0 || index >= _episodes.length) return null;
        final ep = _episodes[index];
        final resolved = await _resolveEpisode(ep);
        _selectWatchTarget(ep, resolved['mediaKey'] as String);
        return resolved;

      case 'loadEpisodeSubtitles':
        if (sessionId == null || sessionId != _activeSessionId) return null;
        final index = (args['index'] as num?)?.toInt() ?? -1;
        final episodeId = (args['episodeId'] as num?)?.toInt() ?? 0;
        Episode? ep;
        if (index >= 0 && index < _episodes.length) {
          ep = _episodes[index];
        } else if (episodeId > 0) {
          for (final candidate in _episodes) {
            if (candidate.id.toInt() == episodeId) {
              ep = candidate;
              break;
            }
          }
        }
        if (ep == null) return null;
        final dirListing = await _listAllSameDirSubtitles(ep);
        final config = await SubtitleMatchConfig.load();
        final autoMatched = SubtitleMatcher.match(
          videoFileName: ep.fileName,
          allDirSubtitles: dirListing.subtitles,
          config: config,
          videoCountInDir: dirListing.videoCount,
        );
        final stagedSubtitles = await _stageMatchedSubtitles(autoMatched);
        if (sessionId != _activeSessionId) return null;
        return {
          'subtitles': stagedSubtitles,
          'directorySubtitles': [
            for (final sub in dirListing.subtitles)
              {'uri': sub.uri, 'fileName': sub.fileName},
          ],
        };

      case 'stageSubtitle':
        if (sessionId == null || sessionId != _activeSessionId) return null;
        final subUri = args['uri'] as String? ?? '';
        final fileName = args['fileName'] as String? ?? '';
        if (subUri.isEmpty || fileName.isEmpty) return null;
        final localPath = await _stageSingleSubtitle(subUri, fileName);
        if (localPath == null) return null;
        return {'path': localPath, 'title': fileName};

      case 'onProgress':
        if (sessionId == null || sessionId != _activeSessionId) return null;
        final episodeId = (args['episodeId'] as num?)?.toInt() ?? 0;
        final positionMs = (args['positionMs'] as num?)?.toInt() ?? 0;
        final durationMs = (args['durationMs'] as num?)?.toInt() ?? 0;
        if (episodeId > 0 && durationMs > 0) {
          try {
            await rust.updateProgress(
              episodeId: episodeId,
              positionMs: positionMs,
              durationMs: durationMs,
            );
          } catch (_) {}
        }
        return null;

      case 'onWatchState':
        if (sessionId == null || sessionId != _activeSessionId) return null;
        final mediaKey = args['mediaKey'] as String? ?? '';
        final epId = (args['episodeId'] as num?)?.toInt() ?? 0;
        final epNoNum = (args['episodeNo'] as num?)?.toInt() ?? 0;
        final epTitle = args['episodeTitle'] as String? ?? '';
        final animeTitle = args['animeTitle'] as String? ?? _animeTitle;
        final fileName = args['fileName'] as String? ?? '';

        if (mediaKey.isNotEmpty && _activeWatchMediaKey != mediaKey) {
          _activeWatchMediaKey = mediaKey;
          _watchRecorder.select(
            WatchTarget(
              mediaKey: mediaKey,
              animeId: _animeId,
              episodeId: epId,
              episodeNo: epNoNum > 0 ? epNoNum : null,
              animeTitle: animeTitle,
              episodeTitle: epTitle,
              fileName: fileName,
            ),
          );
        }

        _watchRecorder.update(
          ready: args['ready'] as bool?,
          playing: args['playing'] as bool?,
          buffering: args['buffering'] as bool?,
          foreground: args['foreground'] as bool?,
        );
        if (args['stop'] == true) {
          _watchRecorder.stop();
        }
        unawaited(_watchRecorder.flush());
        return null;

      case 'releaseEpisodeUrl':
        final url = args['playableUrl'] as String?;
        if (url != null && _activeProxyUrls.remove(url)) {
          try {
            await rust.releaseNetworkUrl(url: url);
          } catch (_) {}
        }
        return null;

      case 'onSessionClosed':
        if (sessionId == null || sessionId != _activeSessionId) return null;
        final lastEpisodeId = (args['lastEpisodeId'] as num?)?.toInt() ?? 0;
        final positionMs = (args['positionMs'] as num?)?.toInt() ?? 0;
        final durationMs = (args['durationMs'] as num?)?.toInt() ?? 0;
        if (lastEpisodeId > 0 && durationMs > 0) {
          try {
            await rust.updateProgress(
              episodeId: lastEpisodeId,
              positionMs: positionMs,
              durationMs: durationMs,
            );
          } catch (_) {}
        }
        await _cleanupSessionState();
        return null;

      default:
        return null;
    }
  }

  Future<Map<String, dynamic>> _resolveEpisode(Episode ep) async {
    final playable = await _resolvePlayable(ep);
    final deferSubtitles =
        ep.sourceType == 'cloud115' ||
        ep.sourceType == 'webdav' ||
        ep.sourceType == 'smb';
    var stagedSubtitles = const <Map<String, String>>[];
    var dirSubsPayload = const <Map<String, String>>[];
    if (!deferSubtitles) {
      final dirListing = await _listAllSameDirSubtitles(ep);
      final config = await SubtitleMatchConfig.load();
      final autoMatched = SubtitleMatcher.match(
        videoFileName: ep.fileName,
        allDirSubtitles: dirListing.subtitles,
        config: config,
        videoCountInDir: dirListing.videoCount,
      );
      stagedSubtitles = await _stageMatchedSubtitles(autoMatched);
      dirSubsPayload = [
        for (final sub in dirListing.subtitles)
          {'uri': sub.uri, 'fileName': sub.fileName},
      ];
    }
    final epNo = ep.episodeNo?.toInt() ?? 0;
    final mediaKey = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              ep.animeId.toInt() > 0 ? ep.animeId.toInt() : _animeTitle,
              epNo > 0 ? epNo : ep.fileName,
            ]),
          ),
        )
        .toString();

    return {
      'episodeId': ep.id.toInt(),
      'episodeNo': epNo.toDouble(),
      'animeId': ep.animeId.toInt(),
      'animeTitle': _animeTitle,
      'episodeTitle': ep.title ?? '',
      'fileName': ep.fileName,
      'mediaKey': mediaKey,
      'playableUrl': playable.url,
      'httpHeaders': playable.httpHeaders,
      'resumePositionMs': _autoResume ? ep.lastPositionMs.toInt() : 0,
      'subtitles': stagedSubtitles,
      'directorySubtitles': dirSubsPayload,
      'deferredSubtitles': deferSubtitles,
    };
  }

  Future<({String url, Map<String, String> httpHeaders})> _resolvePlayable(
    Episode ep,
  ) async {
    if (ep.sourceType == 'smb') {
      final local = await rust.downloadedLocalPath(smbUri: ep.filePath);
      if (local != null) return (url: local, httpHeaders: const <String, String>{});
      final proxyUrl = await rust.smbPlayableUrl(smbUri: ep.filePath);
      _activeProxyUrls.add(proxyUrl);
      return (url: proxyUrl, httpHeaders: const <String, String>{});
    }
    if (ep.sourceType == 'webdav') {
      final local = await rust.downloadedLocalPath(smbUri: ep.filePath);
      if (local != null) return (url: local, httpHeaders: const <String, String>{});
      final proxyUrl = await rust.webdavPlayableUrl(remoteUri: ep.filePath);
      _activeProxyUrls.add(proxyUrl);
      return (url: proxyUrl, httpHeaders: const <String, String>{});
    }
    if (ep.sourceType == 'cloud115') {
      final cfg = await MagnetOfflineSettingsService.instance.load();
      final cookie = normalize115Cookie(cfg.native115Cookie);
      if (!hasRequired115CookieKeys(cookie)) {
        throw StateError('尚未登录 115 网盘，请先在设置中扫码登录');
      }
      final parsed = parseCloud115Uri(ep.filePath);
      var pc = parsed.pickCode;
      if (pc.isEmpty) {
        final norm = parsed.cloudPath;
        final idx = norm.lastIndexOf('/');
        final parent = idx <= 0 ? '/' : norm.substring(0, idx);
        final entries = await Native115Client(cookie: cookie).listFiles(parent);
        for (final e in entries) {
          if (!e.isDirectory && e.name == ep.fileName && e.pickCode.isNotEmpty) {
            pc = e.pickCode;
            break;
          }
        }
      }
      if (pc.isEmpty) {
        throw StateError('无法找到 115 文件「${ep.fileName}」的 pickcode，请重新扫描目录');
      }
      final reg = await Native115StreamProxy.instance.registerDirectRedirect(
        pickCode: pc,
        fileName: ep.fileName,
        cookie: cookie,
      );
      _activeCloud115ProxyUrls.add(reg.proxyUrl);
      return (url: reg.proxyUrl, httpHeaders: reg.httpHeaders);
    }
    // SAF content:// URIs MUST be handed directly to mpvex (let PlayerActivity openContentFd).
    return (url: ep.filePath, httpHeaders: const <String, String>{});
  }

  Future<({List<SubtitleCandidate> subtitles, int videoCount})>
  _listAllSameDirSubtitles(Episode ep) async {
    final base = await _listSourceSameDirSubtitles(ep);
    return _mergeLocalFallbackSubtitles(ep, base);
  }

  Future<({List<SubtitleCandidate> subtitles, int videoCount})>
  _listSourceSameDirSubtitles(Episode ep) async {
    try {
      // Downloaded remote episode with local copy
      if (ep.sourceType == 'webdav' || ep.sourceType == 'smb') {
        final local = await rust.downloadedLocalPath(smbUri: ep.filePath);
        if (local != null) {
          if (local.startsWith('content://')) {
            return await _listSafSameDirSubtitles(ep.fileName, local);
          }
          return await _listLocalSameDirSubtitles(ep.fileName, local);
        }
      }

      if (ep.sourceType == 'webdav') {
        final creds = await WebDavCredentials.load();
        final baseUri = Uri.tryParse(creds.baseUrl);
        final epUri = Uri.tryParse(ep.filePath);
        if (baseUri != null && epUri != null) {
          final baseSegs = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
          final epSegs = epUri.pathSegments.where((s) => s.isNotEmpty).toList();
          if (epSegs.length > baseSegs.length) {
            final matchesBase = [
              for (var i = 0; i < baseSegs.length; i++)
                epSegs[i] == baseSegs[i],
            ].every((ok) => ok);
            if (matchesBase) {
              final parentSubdir = epSegs
                  .sublist(baseSegs.length, epSegs.length - 1)
                  .join('/');
              final entries = await rust.webdavListEntries(subdir: parentSubdir);
              final subs = <SubtitleCandidate>[];
              var videoCount = 0;
              for (final entry in entries) {
                if (entry.isDirectory) continue;
                if (_isVideoFileName(entry.name)) videoCount += 1;
                if (entry.name == ep.fileName || !isSubtitleFileName(entry.name)) {
                  continue;
                }
                final uri = await rust.webdavUriForRelative(subdir: entry.path);
                subs.add(SubtitleCandidate(fileName: entry.name, uri: uri));
              }
              return (subtitles: subs, videoCount: videoCount);
            }
          }
        }
        final fallback = await MediaSource.forEpisode(ep).listSubtitles(ep);
        return (subtitles: fallback, videoCount: 0);
      }

      if (ep.sourceType == 'cloud115') {
        final cfg = await MagnetOfflineSettingsService.instance.load();
        final cookie = normalize115Cookie(cfg.native115Cookie);
        if (!hasRequired115CookieKeys(cookie)) {
          return (subtitles: const <SubtitleCandidate>[], videoCount: 0);
        }
        final ownerUid = extract115UidFromCookie(cookie);
        final parsed = parseCloud115Uri(ep.filePath);
        final idx = parsed.cloudPath.lastIndexOf('/');
        final parent = idx <= 0 ? '/' : parsed.cloudPath.substring(0, idx);

        // Fast path 1: in-memory directory cache (0ms, 0 API requests).
        final memEntries = Native115Client.peekCachedDir(parent, cookie);
        if (memEntries != null) {
          final subs = <SubtitleCandidate>[];
          var videoCount = 0;
          for (final entry in memEntries) {
            if (entry.isDirectory) continue;
            if (_isVideoFileName(entry.name)) videoCount += 1;
            if (entry.name == ep.fileName ||
                entry.pickCode.isEmpty ||
                !isSubtitleFileName(entry.name)) {
              continue;
            }
            final uri = await Native115StreamProxy.instance.registerPlayable(
              pickCode: entry.pickCode,
              fileName: entry.name,
              cookie: cookie,
              prewarm: false,
            );
            _activeCloud115ProxyUrls.add(uri);
            subs.add(SubtitleCandidate(fileName: entry.name, uri: uri));
          }
          return (subtitles: subs, videoCount: videoCount);
        }

        // Fast path 2: persistent disk subtitle cache from scan / prior play
        // (0ms, 0 API requests across cold app restarts).
        final diskCached = await Cloud115MediaSource.loadCachedDirSubtitles(
          ownerUid,
          parent,
        );
        if (diskCached != null) {
          final subs = <SubtitleCandidate>[];
          for (final entry in diskCached.subtitles) {
            if (entry.name == ep.fileName) continue;
            final uri = await Native115StreamProxy.instance.registerPlayable(
              pickCode: entry.pickCode,
              fileName: entry.name,
              cookie: cookie,
              prewarm: false,
            );
            _activeCloud115ProxyUrls.add(uri);
            subs.add(SubtitleCandidate(fileName: entry.name, uri: uri));
          }
          return (subtitles: subs, videoCount: diskCached.videoCount);
        }

        // Cold miss: list once and persist subtitles for instant future starts.
        final entries = await Native115Client(cookie: cookie).listFiles(parent);
        final subs = <SubtitleCandidate>[];
        final rawSubs = <({String name, String pickCode})>[];
        var videoCount = 0;
        for (final entry in entries) {
          if (entry.isDirectory) continue;
          if (_isVideoFileName(entry.name)) videoCount += 1;
          if (entry.pickCode.isEmpty || !isSubtitleFileName(entry.name)) {
            continue;
          }
          rawSubs.add((name: entry.name, pickCode: entry.pickCode));
          if (entry.name == ep.fileName) continue;
          final uri = await Native115StreamProxy.instance.registerPlayable(
            pickCode: entry.pickCode,
            fileName: entry.name,
            cookie: cookie,
            prewarm: false,
          );
          _activeCloud115ProxyUrls.add(uri);
          subs.add(SubtitleCandidate(fileName: entry.name, uri: uri));
        }
        unawaited(
          Cloud115MediaSource.saveCachedDirSubtitles(ownerUid, {
            parent: (videoCount: videoCount, subtitles: rawSubs),
          }),
        );
        return (subtitles: subs, videoCount: videoCount);
      }

      if (ep.sourceType == 'saf' || ep.filePath.startsWith('content://')) {
        return await _listSafSameDirSubtitles(ep.fileName, ep.filePath);
      }

      if (ep.sourceType == 'smb') {
        final fallback = await MediaSource.forEpisode(ep).listSubtitles(ep);
        return (subtitles: fallback, videoCount: 0);
      }

      return await _listLocalSameDirSubtitles(ep.fileName, ep.filePath);
    } catch (_) {
      return (subtitles: const <SubtitleCandidate>[], videoCount: 0);
    }
  }

  Future<({List<SubtitleCandidate> subtitles, int videoCount})>
  _mergeLocalFallbackSubtitles(
    Episode ep,
    ({List<SubtitleCandidate> subtitles, int videoCount}) base,
  ) async {
    try {
      if (appDataDirPath.isEmpty) return base;
      final dir = Directory(
        p.join(appDataDirPath, 'online_subtitles', 'anime_${ep.animeId}'),
      );
      if (!await dir.exists()) return base;

      final merged = List<SubtitleCandidate>.from(base.subtitles);
      final seenNames = merged.map((s) => s.fileName.toLowerCase()).toSet();
      await for (final entity in dir.list(recursive: false, followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (!isSubtitleFileName(name)) continue;
        if (seenNames.add(name.toLowerCase())) {
          merged.add(SubtitleCandidate(fileName: name, uri: entity.path));
        }
      }
      return (subtitles: merged, videoCount: base.videoCount);
    } catch (_) {
      return base;
    }
  }

  Future<({List<SubtitleCandidate> subtitles, int videoCount})>
  _listSafSameDirSubtitles(String videoFileName, String videoUri) async {
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'listSafSubtitles',
      {
        'videoUri': videoUri,
        'videoFileName': videoFileName,
      },
    );
    if (raw == null) {
      return (subtitles: const <SubtitleCandidate>[], videoCount: 0);
    }
    final list = raw['subtitles'] as List? ?? const [];
    final subs = <SubtitleCandidate>[
      for (final item in list)
        if (item is Map && item['uri'] is String && item['fileName'] is String)
          SubtitleCandidate(
            fileName: item['fileName'] as String,
            uri: item['uri'] as String,
          ),
    ];
    final videoCount = (raw['videoCount'] as num?)?.toInt() ?? 0;
    return (subtitles: subs, videoCount: videoCount);
  }

  Future<({List<SubtitleCandidate> subtitles, int videoCount})>
  _listLocalSameDirSubtitles(String videoFileName, String filePath) async {
    final parent = File(filePath).parent;
    if (!await parent.exists()) {
      return (subtitles: const <SubtitleCandidate>[], videoCount: 0);
    }
    final subs = <SubtitleCandidate>[];
    var videoCount = 0;
    await for (final entity in parent.list(recursive: false, followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (_isVideoFileName(name)) videoCount += 1;
      if (name == videoFileName || !isSubtitleFileName(name)) continue;
      subs.add(SubtitleCandidate(fileName: name, uri: entity.path));
    }
    return (subtitles: subs, videoCount: videoCount);
  }

  bool _isVideoFileName(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot >= name.length - 1) return false;
    return _kVideoExtensions.contains(name.substring(dot + 1).toLowerCase());
  }

  Future<List<Map<String, String>>> _stageMatchedSubtitles(
    List<SubtitleCandidate> subs,
  ) async {
    if (subs.isEmpty) return const [];
    final result = <Map<String, String>>[];
    for (final sub in subs) {
      final localPath = await _stageSingleSubtitle(sub.uri, sub.fileName);
      if (localPath != null) {
        result.add({'path': localPath, 'title': sub.fileName});
      }
    }
    return result;
  }

  Future<String?> _stageSingleSubtitle(String sourceUri, String fileName) async {
    final cacheDir = _subtitleCacheDir;
    if (cacheDir == null) return null;
    String? copiedContentPath;
    PreparedSubtitle? prepared;
    try {
      var effectiveUri = sourceUri;
      if (effectiveUri.startsWith('content://')) {
        copiedContentPath = await AndroidMediaStoreStorage().copyToCache(
          effectiveUri,
          fileName,
        );
        effectiveUri = copiedContentPath;
      } else if (Native115StreamProxy.instance.isProxyUrl(effectiveUri)) {
        copiedContentPath = await Native115StreamProxy.instance
            .downloadProxyToTempFile(
              effectiveUri,
              cacheDir: cacheDir,
              fileName: fileName,
            );
        effectiveUri = copiedContentPath;
      }
      prepared = await rust.prepareSubtitle(
        sourceUri: effectiveUri,
        fileName: fileName,
        cacheDir: cacheDir.path,
      );
      return await _materializePreparedSubtitle(
        prepared,
        fileName,
        cacheDir,
        0,
      );
    } catch (e) {
      debugPrint('stageSingleSubtitle failed ($fileName): $e');
      return null;
    } finally {
      final proxyUrl = prepared?.proxyUrl;
      if (proxyUrl != null) {
        try {
          await rust.releaseNetworkUrl(url: proxyUrl);
        } catch (_) {}
      }
      if (copiedContentPath != null) {
        try {
          final f = File(copiedContentPath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
  }

  Future<String?> _materializePreparedSubtitle(
    PreparedSubtitle prepared,
    String fileName,
    Directory cacheDir,
    int idx,
  ) async {
    final safeName = '${idx}_${fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}';
    final tempPath = prepared.temporaryPath;
    if (tempPath != null && await File(tempPath).exists()) {
      return tempPath;
    }

    if (prepared.uri.startsWith('file://')) {
      final path = Uri.parse(prepared.uri).toFilePath();
      if (await File(path).exists()) return path;
    }

    if (prepared.uri.startsWith('http://') || prepared.uri.startsWith('https://')) {
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(prepared.uri));
        final resp = await req.close();
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          final destFile = File(p.join(cacheDir.path, safeName));
          final sink = destFile.openWrite();
          await resp.pipe(sink);
          return destFile.path;
        }
      } finally {
        client.close();
      }
      return null;
    }

    if (await File(prepared.uri).exists()) {
      return prepared.uri;
    }
    return null;
  }

  void _selectWatchTarget(Episode ep, String mediaKey) {
    _activeWatchMediaKey = mediaKey;
    final epNo = ep.episodeNo?.toInt() ?? 0;
    _watchRecorder.select(
      WatchTarget(
        mediaKey: mediaKey,
        animeId: _animeId,
        episodeId: ep.id.toInt(),
        episodeNo: epNo > 0 ? epNo : null,
        animeTitle: _animeTitle,
        episodeTitle: ep.title ?? '',
        fileName: ep.fileName,
      ),
    );
  }

  Future<void> _cleanupSessionState() async {
    _watchRecorder.stop();
    try {
      await _watchRecorder.flush();
    } catch (_) {}

    final urls = List<String>.from(_activeProxyUrls);
    _activeProxyUrls.clear();
    for (final url in urls) {
      try {
        await rust.releaseNetworkUrl(url: url);
      } catch (_) {}
    }

    final c115Urls = List<String>.from(_activeCloud115ProxyUrls);
    _activeCloud115ProxyUrls.clear();
    for (final url in c115Urls) {
      Native115StreamProxy.instance.unregisterPlayable(url);
    }

    final dir = _subtitleCacheDir;
    _subtitleCacheDir = null;
    if (dir != null) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    }

    _activeSessionId = null;
    _activeWatchMediaKey = null;
    _episodes = const [];

    final completer = _sessionCompleter;
    _sessionCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  String _sourceLabel(Episode ep) {
    if (ep.isDownloaded && (ep.sourceType == 'smb' || ep.sourceType == 'webdav')) {
      return '已下载';
    }
    return switch (ep.sourceType) {
      'smb' => 'SMB',
      'webdav' => 'WebDAV',
      'cloud115' => '115 直连',
      'saf' => 'SAF',
      _ => '本地',
    };
  }
}

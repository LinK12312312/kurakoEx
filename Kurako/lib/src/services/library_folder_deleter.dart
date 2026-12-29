import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../rust/models.dart';
import '../state/providers.dart';
import 'magnet_offline_settings.dart';
import 'media_source.dart';
import 'native_115_client.dart';

enum DeletionSourceKind { cloud115, webdav, local, unsupported }

class AnimeDeletionTarget {
  const AnimeDeletionTarget({
    required this.kind,
    required this.rawTarget,
    required this.displayPath,
    required this.episodeCount,
  });

  final DeletionSourceKind kind;
  final String rawTarget;
  final String displayPath;
  final int episodeCount;
}

class AnimeDeletionPlan {
  const AnimeDeletionPlan({
    required this.targets,
    this.blockedReason,
    this.protectedPaths = const [],
  });

  final List<AnimeDeletionTarget> targets;
  final String? blockedReason;
  final List<String> protectedPaths;

  bool get canDelete => blockedReason == null && targets.isNotEmpty;
}

bool isSeasonSubfolderName(String name) => RegExp(
  r'^(?:Season\s*\d+|S\d{1,2}|第\s*[一二三四五六七八九十\d]+\s*[季期部])$',
  caseSensitive: false,
).hasMatch(name.trim());

bool canDeleteEmptyParentFolder(
  String parentPath,
  List<String> protectedPaths,
) {
  final norm = _normalizeSlashPath(parentPath);
  final segCount = norm.split('/').where((s) => s.isNotEmpty).length;
  if (norm == '/' || norm.toLowerCase() == '/dav' || segCount < 2) {
    return false;
  }
  final strippedDav = _stripLeadingDavPrefix(norm);
  for (final prot in protectedPaths) {
    if (prot == '/' || prot.isEmpty) continue;
    if (_isSameOrAncestorPath(norm, prot) ||
        _isSameOrAncestorPath(strippedDav, prot)) {
      return false;
    }
  }
  return true;
}

String _normalizeSlashPath(String raw) {
  var p = raw.trim().replaceAll('\\', '/');
  if (p.isEmpty) return '/';
  if (!p.startsWith('/')) p = '/$p';
  p = p.replaceAll(RegExp(r'/+'), '/');
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

String _decodeUriPath(Uri uri) {
  final decodedSegs = uri.pathSegments
      .where((s) => s.isNotEmpty)
      .map((s) {
        try {
          return Uri.decodeComponent(s);
        } catch (_) {
          return s;
        }
      })
      .toList();
  return _normalizeSlashPath('/${decodedSegs.join('/')}');
}

String _stripLeadingDavPrefix(String decodedPath) {
  final norm = _normalizeSlashPath(decodedPath);
  if (norm.toLowerCase() == '/dav') return '/';
  if (norm.toLowerCase().startsWith('/dav/')) {
    return _normalizeSlashPath(norm.substring(4));
  }
  return norm;
}

String _stripFirstSegment(String decodedPath) {
  final norm = _normalizeSlashPath(decodedPath);
  final segs = norm.split('/').where((s) => s.isNotEmpty).toList();
  if (segs.length <= 1) return '/';
  return _normalizeSlashPath('/${segs.sublist(1).join('/')}');
}

bool _isSameOrAncestorPath(String candidate, String protectedPath) {
  final c = _normalizeSlashPath(candidate).toLowerCase();
  final p = _normalizeSlashPath(protectedPath).toLowerCase();
  if (c == p) return true;
  if (c == '/') return true;
  return p.startsWith('$c/');
}

/// Pure testable helper that resolves the exact folder(s) belonging to an
/// anime and rejects any unsafe target (library roots, TV版 root, SMB/SAF).
AnimeDeletionPlan resolveAnimeDeletionPlan({
  required List<Episode> episodes,
  required List<LibraryFolder> libraryFolders,
  MagnetOfflineConfig? offlineConfig,
}) {
  if (episodes.isEmpty) {
    return const AnimeDeletionPlan(
      targets: [],
      blockedReason: '该番剧暂无可删除的关联文件',
    );
  }

  final protectedPaths = <String>{};
  void addProtected(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    if (trimmed.toLowerCase().startsWith('cloud115://')) {
      final parsed = parseCloud115Uri(trimmed);
      protectedPaths.add(parsed.cloudPath);
      protectedPaths.add(_stripFirstSegment(parsed.cloudPath));
      return;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'http' ||
            uri.scheme == 'https' ||
            uri.scheme == 'webdav' ||
            uri.scheme == 'webdavs')) {
      final decoded = _decodeUriPath(uri);
      protectedPaths.add(decoded);
      protectedPaths.add(_stripLeadingDavPrefix(decoded));
    } else {
      final norm = _normalizeSlashPath(trimmed);
      protectedPaths.add(norm);
      protectedPaths.add(_stripFirstSegment(norm));
    }
  }

  for (final f in libraryFolders) {
    addProtected(f.path);
  }
  if (offlineConfig != null) {
    addProtected(offlineConfig.native115TargetRootPath);
    addProtected(offlineConfig.native115StagingPath);
    addProtected(offlineConfig.effectiveTvRootPath);
    addProtected(offlineConfig.effectiveMovieRootPath);
    addProtected(offlineConfig.ovaRootPath);
  }

  final grouped = <String, ({DeletionSourceKind kind, String raw, String display, int count})>{};

  for (final ep in episodes) {
    if (ep.sourceType == 'cloud115') {
      final parsed = parseCloud115Uri(ep.filePath);
      final idx = parsed.cloudPath.lastIndexOf('/');
      final parentPath = idx <= 0 ? '/' : parsed.cloudPath.substring(0, idx);
      final normParent = _normalizeSlashPath(parentPath);
      final segCount = normParent.split('/').where((s) => s.isNotEmpty).length;
      if (normParent == '/' || segCount < 2) {
        return const AnimeDeletionPlan(
          targets: [],
          blockedReason: '检测到剧集位于 115 媒体库根目录中，为防止误删整个媒体库，已禁止删除该目录',
        );
      }
      for (final prot in protectedPaths) {
        if (prot == '/' || prot.isEmpty) continue;
        if (_isSameOrAncestorPath(normParent, prot)) {
          return const AnimeDeletionPlan(
            targets: [],
            blockedReason: '检测到剧集位于媒体库根目录中，为防止误删整个媒体库，已禁止删除该目录',
          );
        }
      }
      final key = 'cloud115:$normParent';
      final prev = grouped[key];
      grouped[key] = (
        kind: DeletionSourceKind.cloud115,
        raw: normParent,
        display: normParent,
        count: (prev?.count ?? 0) + 1,
      );
      continue;
    }
    if (ep.sourceType == 'webdav') {
      final normalizedRaw = ep.filePath.replaceFirstMapped(
        RegExp(r'^webdav(s?)://', caseSensitive: false),
        (m) => m.group(1)!.isNotEmpty ? 'https://' : 'http://',
      );
      final uri = Uri.tryParse(normalizedRaw);
      if (uri == null || uri.host.isEmpty || uri.pathSegments.length < 2) {
        return const AnimeDeletionPlan(
          targets: [],
          blockedReason: '无法安全解析剧集 WebDAV 目录路径',
        );
      }
      final parentSegs = List<String>.from(uri.pathSegments)
        ..removeWhere((s) => s.isEmpty);
      if (parentSegs.length < 2) {
        return const AnimeDeletionPlan(
          targets: [],
          blockedReason: '检测到剧集位于 WebDAV 根目录，已禁止删除',
        );
      }
      parentSegs.removeLast();
      final decodedParentSegs = parentSegs.map((s) {
        try {
          return Uri.decodeComponent(s);
        } catch (_) {
          return s;
        }
      }).toList();
      final parentUri = uri.replace(pathSegments: decodedParentSegs);
      final decodedParentPath = _decodeUriPath(parentUri);
      final strippedDav = _stripLeadingDavPrefix(decodedParentPath);

      final segCount = decodedParentPath
          .split('/')
          .where((s) => s.isNotEmpty)
          .length;
      if (decodedParentPath == '/' ||
          decodedParentPath.toLowerCase() == '/dav' ||
          segCount < 2) {
        return const AnimeDeletionPlan(
          targets: [],
          blockedReason: '检测到剧集位于媒体库根目录中，为防止误删整个媒体库，已禁止删除该目录',
        );
      }

      for (final prot in protectedPaths) {
        if (prot == '/' || prot.isEmpty) continue;
        if (_isSameOrAncestorPath(decodedParentPath, prot) ||
            _isSameOrAncestorPath(strippedDav, prot)) {
          return const AnimeDeletionPlan(
            targets: [],
            blockedReason: '检测到剧集位于媒体库根目录中，为防止误删整个媒体库，已禁止删除该目录',
          );
        }
      }

      final key = 'webdav:${parentUri.toString()}';
      final prev = grouped[key];
      grouped[key] = (
        kind: DeletionSourceKind.webdav,
        raw: parentUri.toString(),
        display: decodedParentPath,
        count: (prev?.count ?? 0) + 1,
      );
    } else if (ep.sourceType == 'local' &&
        !ep.filePath.startsWith('content://')) {
      final parentPath = Directory(ep.filePath).parent.path;
      final normParent = _normalizeSlashPath(parentPath);
      final segCount = normParent.split('/').where((s) => s.isNotEmpty).length;
      if (normParent == '/' || segCount < 2) {
        return const AnimeDeletionPlan(
          targets: [],
          blockedReason: '检测到剧集位于系统或媒体库根目录中，已禁止删除',
        );
      }
      for (final prot in protectedPaths) {
        if (prot == '/' || prot.isEmpty) continue;
        if (_isSameOrAncestorPath(normParent, prot)) {
          return const AnimeDeletionPlan(
            targets: [],
            blockedReason: '检测到剧集位于媒体库根目录中，为防止误删整个媒体库，已禁止删除该目录',
          );
        }
      }
      final key = 'local:$parentPath';
      final prev = grouped[key];
      grouped[key] = (
        kind: DeletionSourceKind.local,
        raw: parentPath,
        display: parentPath,
        count: (prev?.count ?? 0) + 1,
      );
    } else {
      return AnimeDeletionPlan(
        targets: const [],
        blockedReason: '当前来源（${ep.sourceType}）暂不支持直接删除远端文件夹',
      );
    }
  }

  final targets = [
    for (final v in grouped.values)
      AnimeDeletionTarget(
        kind: v.kind,
        rawTarget: v.raw,
        displayPath: v.display,
        episodeCount: v.count,
      ),
  ]..sort((a, b) => a.displayPath.compareTo(b.displayPath));

  return AnimeDeletionPlan(
    targets: targets,
    protectedPaths: protectedPaths.toList(growable: false),
  );
}

class LibraryFolderDeleter {
  LibraryFolderDeleter._();

  static final LibraryFolderDeleter instance = LibraryFolderDeleter._();
  static const Duration _timeout = Duration(seconds: 30);

  String? _originOf(String raw) {
    final normalized = raw.trim().replaceFirstMapped(
      RegExp(r'^webdav(s?)://', caseSensitive: false),
      (m) => m.group(1)!.isNotEmpty ? 'https://' : 'http://',
    );
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.host.isEmpty) return null;
    final port = uri.hasPort
        ? uri.port
        : (uri.scheme == 'https' ? 443 : 80);
    return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:$port';
  }

  Future<String> deletePlan(AnimeDeletionPlan plan) async {
    if (!plan.canDelete) {
      throw StateError(plan.blockedReason ?? '无法删除该番剧文件夹');
    }

    final cfg = await MagnetOfflineSettingsService.instance.load();
    final activeCred = await WebDavCredentials.load();
    final historyCreds = await WebDavCredentials.loadHistory();
    final allCreds = <WebDavCredentials>[
      if (activeCred.isConfigured) activeCred,
      ...historyCreds,
    ];

    Native115Client? native115Client;
    if (hasRequired115CookieKeys(cfg.native115Cookie)) {
      native115Client = Native115Client(cookie: cfg.native115Cookie);
    }

    final methodsUsed = <String>{};
    final deleted115Paths = <String>[];

    for (final target in plan.targets) {
      if (target.kind == DeletionSourceKind.cloud115) {
        if (native115Client == null) {
          throw StateError('尚未登录 115 网盘，无法删除 115 目录');
        }
        await native115Client.deleteFiles([target.rawTarget]);
        deleted115Paths.add(target.rawTarget);
        final idx = target.rawTarget.lastIndexOf('/');
        final parent = idx <= 0 ? '/' : target.rawTarget.substring(0, idx);
        final name = idx < 0
            ? target.rawTarget
            : target.rawTarget.substring(idx + 1);
        if (isSeasonSubfolderName(name) &&
            canDeleteEmptyParentFolder(parent, plan.protectedPaths)) {
          try {
            final remaining = await native115Client.listFiles(
              parent,
              forceRefresh: true,
            );
            if (remaining.isEmpty) {
              await native115Client.deleteFiles([parent]);
              deleted115Paths.add(parent);
            }
          } catch (_) {}
        }
        methodsUsed.add('115 直连');
        continue;
      }

      if (target.kind == DeletionSourceKind.local) {
        final dir = Directory(target.rawTarget);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
        final segs = dir.uri.pathSegments.where((s) => s.isNotEmpty).toList();
        final lastSeg = segs.isEmpty ? '' : segs.last;
        if (isSeasonSubfolderName(lastSeg)) {
          final parentDir = dir.parent;
          if (canDeleteEmptyParentFolder(parentDir.path, plan.protectedPaths) &&
              await parentDir.exists()) {
            try {
              if (await parentDir.list().isEmpty) {
                await parentDir.delete();
              }
            } catch (_) {}
          }
        }
        methodsUsed.add('本地');
        continue;
      }

      if (target.kind == DeletionSourceKind.webdav) {
        var deletedViaFastCloud = false;
        final targetOrigin = _originOf(target.rawTarget);

        // Fast path: 115 direct single-call folder deletion (`rb/delete`).
        if (native115Client != null) {
          final candidates = <String>[];
          final seenCand = <String>{};
          void addCand(String raw) {
            final norm = MagnetOfflineConfig.normalizeCloudPath(raw);
            if (norm != '/' && seenCand.add(norm)) candidates.add(norm);
          }

          final strippedDav = _stripLeadingDavPrefix(target.displayPath);
          addCand(strippedDav);
          final segs = strippedDav
              .split('/')
              .where((s) => s.isNotEmpty)
              .toList();
          if (segs.length >= 2) {
            final firstLower = segs.first.toLowerCase();
            if (firstLower == '115' ||
                firstLower == '115open' ||
                firstLower == '115cloud' ||
                firstLower == '115网盘') {
              addCand('/${segs.sublist(1).join('/')}');
            }
          }
          for (final cand in candidates) {
            try {
              final cid = await native115Client.resolveDirCid(cand);
              if (cid != null && cid.isNotEmpty && cid != '0') {
                await native115Client.deleteFiles([cand]);
                deleted115Paths.add(cand);
                final idx = cand.lastIndexOf('/');
                final parent = idx <= 0 ? '/' : cand.substring(0, idx);
                final name = idx < 0 ? cand : cand.substring(idx + 1);
                if (isSeasonSubfolderName(name) &&
                    canDeleteEmptyParentFolder(parent, plan.protectedPaths)) {
                  try {
                    final remaining = await native115Client.listFiles(
                      parent,
                      forceRefresh: true,
                    );
                    if (remaining.isEmpty) {
                      await native115Client.deleteFiles([parent]);
                      deleted115Paths.add(parent);
                    }
                  } catch (_) {}
                }
                deletedViaFastCloud = true;
                methodsUsed.add('115 直连');
                break;
              }
            } catch (_) {
              // Try next candidate or fall back cleanly.
            }
          }
        }

        if (!deletedViaFastCloud) {
          WebDavCredentials? matchingCred;
          for (final c in allCreds) {
            if (_originOf(c.baseUrl) == targetOrigin) {
              matchingCred = c;
              break;
            }
          }
          matchingCred ??= activeCred.isConfigured ? activeCred : null;
          if (matchingCred == null) {
            throw StateError('未找到与 ${target.displayPath} 匹配的 WebDAV 凭据');
          }
          await _deleteViaWebDav(target.rawTarget, matchingCred);
          final targetUri = Uri.tryParse(target.rawTarget);
          final segs =
              targetUri?.pathSegments.where((s) => s.isNotEmpty).toList() ??
              const <String>[];
          if (targetUri != null && segs.length >= 2) {
            final lastSeg = (() {
              try {
                return Uri.decodeComponent(segs.last);
              } catch (_) {
                return segs.last;
              }
            })();
            if (isSeasonSubfolderName(lastSeg)) {
              final parentSegs = segs.sublist(0, segs.length - 1).map((s) {
                try {
                  return Uri.decodeComponent(s);
                } catch (_) {
                  return s;
                }
              }).toList();
              final parentUri = targetUri.replace(pathSegments: parentSegs);
              final decodedParentPath = _decodeUriPath(parentUri);
              if (canDeleteEmptyParentFolder(
                decodedParentPath,
                plan.protectedPaths,
              )) {
                try {
                  final empty = await _isWebDavDirEmpty(
                    parentUri.toString(),
                    matchingCred,
                  );
                  if (empty) {
                    await _deleteViaWebDav(parentUri.toString(), matchingCred);
                  }
                } catch (_) {}
              }
            }
          }
          methodsUsed.add('WebDAV');
        }
      }
    }

    if (deleted115Paths.isNotEmpty) {
      await Cloud115MediaSource.invalidateDirScanCacheForPaths(deleted115Paths);
    }

    final via = methodsUsed.isEmpty ? '' : '（${methodsUsed.join(' / ')}）';
    return '已删除文件夹$via，正在刷新番剧库…';
  }

  Future<bool> _isWebDavDirEmpty(
    String rawFolderUrl,
    WebDavCredentials creds,
  ) async {
    final uri = Uri.parse(rawFolderUrl.endsWith('/') ? rawFolderUrl : '$rawFolderUrl/');
    final client = HttpClient()..connectionTimeout = _timeout;
    if (creds.allowInsecureTls) {
      client.badCertificateCallback = (_, _, _) => true;
    }
    final basicHeader =
        (creds.authMode != 'anonymous' && creds.user.isNotEmpty)
        ? 'Basic ${base64Encode(utf8.encode('${creds.user}:${creds.password}'))}'
        : null;
    try {
      final req = await client.openUrl('PROPFIND', uri).timeout(_timeout);
      req.headers.set('Depth', '1');
      if (basicHeader != null) {
        req.headers.set(HttpHeaders.authorizationHeader, basicHeader);
      }
      final resp = await req.close().timeout(_timeout);
      if (resp.statusCode != 207) {
        await resp.drain<void>();
        return false;
      }
      final body = await utf8.decoder.bind(resp).join().timeout(_timeout);
      final count = RegExp(
        r'<\s*(?:[a-zA-Z0-9_-]+:)?response\b',
        caseSensitive: false,
      ).allMatches(body).length;
      return count == 1;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _deleteViaWebDav(
    String rawFolderUrl,
    WebDavCredentials creds,
  ) async {
    final baseUri = Uri.parse(rawFolderUrl);
    final withSlash = rawFolderUrl.endsWith('/')
        ? baseUri
        : Uri.parse('$rawFolderUrl/');
    final withoutSlash = rawFolderUrl.endsWith('/')
        ? Uri.parse(rawFolderUrl.substring(0, rawFolderUrl.length - 1))
        : baseUri;

    final client = HttpClient()..connectionTimeout = _timeout;
    if (creds.allowInsecureTls) {
      client.badCertificateCallback = (_, _, _) => true;
    }
    final basicHeader =
        (creds.authMode != 'anonymous' && creds.user.isNotEmpty)
        ? 'Basic ${base64Encode(utf8.encode('${creds.user}:${creds.password}'))}'
        : null;

    try {
      String? lastError;
      for (final uri in [withSlash, withoutSlash]) {
        const backoffMs = [600, 1400];
        var retryAlternateUrl = false;

        for (var attempt = 1; attempt <= 3; attempt++) {
          try {
            final req = await client.openUrl('DELETE', uri).timeout(_timeout);
            if (basicHeader != null) {
              req.headers.set(HttpHeaders.authorizationHeader, basicHeader);
            }
            final resp = await req.close().timeout(_timeout);
            await resp.drain<void>();
            final code = resp.statusCode;
            if (code == 200 || code == 202 || code == 204 || code == 404) {
              return;
            }
            if (code == 400 || code == 405) {
              retryAlternateUrl = true;
              lastError = 'HTTP $code';
              break;
            }
            if (code == 401 || code == 403) {
              throw StateError('WebDAV 删除无权限（HTTP $code）');
            }
            lastError = 'HTTP $code';
            final transient =
                code == 423 || code == 429 || (code >= 500 && code < 600);
            if (!transient) break;
          } on TimeoutException {
            lastError = '连接超时';
          } on SocketException catch (e) {
            lastError = e.message;
          }
          if (attempt < 3) {
            await Future<void>.delayed(
              Duration(milliseconds: backoffMs[attempt - 1]),
            );
          }
        }
        if (!retryAlternateUrl) break;
      }
      throw StateError('删除远端文件夹失败：${lastError ?? '未知错误'}');
    } finally {
      client.close(force: true);
    }
  }
}

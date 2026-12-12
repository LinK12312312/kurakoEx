import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../rust/models.dart';
import '../state/providers.dart';

enum UploadStatus { uploaded, skipped, failed }

class SubtitleUploadItemResult {
  const SubtitleUploadItemResult({
    required this.episodeId,
    required this.episodeLabel,
    required this.targetFileName,
    required this.targetLocation,
    required this.status,
    required this.message,
  });

  final int episodeId;
  final String episodeLabel;
  final String targetFileName;
  final String targetLocation;
  final UploadStatus status;
  final String message;
}

class WebDavUploader {
  WebDavUploader._();

  static final WebDavUploader instance = WebDavUploader._();
  static const Duration _timeout = Duration(seconds: 60);
  static const int _deleteMaxAttempts = 3;
  static const Duration _postDeleteSettle = Duration(milliseconds: 600);
  static const Duration _putRetryDelay = Duration(milliseconds: 1500);

  Future<SubtitleUploadItemResult> uploadSubtitleForEpisode({
    required Episode ep,
    required File localSubFile,
    required String targetFileName,
    required bool overwrite,
  }) async {
    final epLabel = ep.episodeNo != null
        ? '第 ${ep.episodeNo!.toInt()} 集'
        : ep.fileName;

    if (!await localSubFile.exists()) {
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: ep.filePath,
        status: UploadStatus.failed,
        message: '本地临时字幕文件已丢失',
      );
    }

    if (ep.sourceType == 'local' && !ep.filePath.startsWith('content://')) {
      try {
        final parent = File(ep.filePath).parent;
        final target = File(p.join(parent.path, targetFileName));
        if (!overwrite && await target.exists()) {
          return SubtitleUploadItemResult(
            episodeId: ep.id.toInt(),
            episodeLabel: epLabel,
            targetFileName: targetFileName,
            targetLocation: target.path,
            status: UploadStatus.skipped,
            message: '目标目录已存在同名文件，已跳过',
          );
        }
        await localSubFile.copy(target.path);
        return SubtitleUploadItemResult(
          episodeId: ep.id.toInt(),
          episodeLabel: epLabel,
          targetFileName: targetFileName,
          targetLocation: target.path,
          status: UploadStatus.uploaded,
          message: '已保存到本机同目录',
        );
      } catch (e) {
        return SubtitleUploadItemResult(
          episodeId: ep.id.toInt(),
          episodeLabel: epLabel,
          targetFileName: targetFileName,
          targetLocation: ep.filePath,
          status: UploadStatus.failed,
          message: '写入本机目录失败: $e',
        );
      }
    }

    if (ep.sourceType != 'webdav') {
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: ep.filePath,
        status: UploadStatus.failed,
        message: '当前来源（${ep.sourceType}）不支持直接远端写入，请使用「改存到 App 本地目录」',
      );
    }

    final creds = await WebDavCredentials.load();
    if (!creds.isConfigured) {
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: ep.filePath,
        status: UploadStatus.failed,
        message: '未找到 WebDAV 凭据配置',
      );
    }

    final targetUri = _buildSiblingUri(ep.filePath, targetFileName);
    if (targetUri == null) {
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: ep.filePath,
        status: UploadStatus.failed,
        message: '无法解析剧集 WebDAV 目录地址',
      );
    }

    final client = HttpClient()..connectionTimeout = _timeout;
    if (creds.allowInsecureTls) {
      client.badCertificateCallback = (_, _, _) => true;
    }
    final basicHeader = (creds.authMode != 'anonymous' && creds.user.isNotEmpty)
        ? 'Basic ${base64Encode(utf8.encode('${creds.user}:${creds.password}'))}'
        : null;

    try {
      if (!overwrite) {
        final headReq = await client.openUrl('HEAD', targetUri).timeout(_timeout);
        if (basicHeader != null) {
          headReq.headers.set(HttpHeaders.authorizationHeader, basicHeader);
        }
        final headResp = await headReq.close().timeout(_timeout);
        await headResp.drain<void>();
        if (headResp.statusCode == 200) {
          return SubtitleUploadItemResult(
            episodeId: ep.id.toInt(),
            episodeLabel: epLabel,
            targetFileName: targetFileName,
            targetLocation: targetUri.toString(),
            status: UploadStatus.skipped,
            message: 'WebDAV 已存在同名字幕，已跳过',
          );
        }
      }

      if (overwrite) {
        final deleteError = await _deleteExistingWithRetry(
          client: client,
          targetUri: targetUri,
          basicHeader: basicHeader,
        );
        if (deleteError != null) {
          return SubtitleUploadItemResult(
            episodeId: ep.id.toInt(),
            episodeLabel: epLabel,
            targetFileName: targetFileName,
            targetLocation: targetUri.toString(),
            status: UploadStatus.failed,
            message: deleteError,
          );
        }
      }

      final bytes = await localSubFile.readAsBytes();
      int? lastStatusCode;
      String lastRespText = '';
      Object? lastException;

      for (var attempt = 1; attempt <= 2; attempt++) {
        try {
          final putReq = await client.putUrl(targetUri).timeout(_timeout);
          if (basicHeader != null) {
            putReq.headers.set(HttpHeaders.authorizationHeader, basicHeader);
          }
          putReq.headers.set(
            HttpHeaders.contentTypeHeader,
            'application/octet-stream',
          );
          putReq.contentLength = bytes.length;
          putReq.add(bytes);

          final putResp = await putReq.close().timeout(_timeout);
          lastStatusCode = putResp.statusCode;
          lastRespText =
              await putResp.transform(utf8.decoder).join().timeout(_timeout);

          if (lastStatusCode >= 200 && lastStatusCode < 300) {
            return SubtitleUploadItemResult(
              episodeId: ep.id.toInt(),
              episodeLabel: epLabel,
              targetFileName: targetFileName,
              targetLocation: targetUri.toString(),
              status: UploadStatus.uploaded,
              message: attempt > 1 ? '上传成功（重试后完成）' : '上传成功',
            );
          }

          final isTransientStatus =
              lastStatusCode == 429 ||
              (lastStatusCode >= 500 && lastStatusCode < 600);
          if (!isTransientStatus || attempt == 2) {
            break;
          }
        } on TimeoutException catch (e) {
          lastException = e;
          if (attempt == 2) rethrow;
        } on SocketException catch (e) {
          lastException = e;
          if (attempt == 2) rethrow;
        }
        await Future<void>.delayed(_putRetryDelay);
      }

      final code = lastStatusCode ?? 0;
      final hint = switch (code) {
        401 => 'HTTP 401 认证失败',
        403 => 'HTTP 403 无写入权限（只读网盘或目录权限不足）',
        405 => 'HTTP 405 服务端不允许 PUT 写入',
        409 => 'HTTP 409 目标目录不存在或冲突',
        423 => 'HTTP 423 目标文件被锁定',
        429 => 'HTTP 429 请求过于频繁，请稍后重试',
        _ => code > 0
            ? 'HTTP $code${lastRespText.trim().isNotEmpty ? ': ${lastRespText.trim()}' : ''}'
            : '上传失败: $lastException',
      };
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: targetUri.toString(),
        status: UploadStatus.failed,
        message: hint,
      );
    } on TimeoutException {
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: targetUri.toString(),
        status: UploadStatus.failed,
        message: '上传超时（60 秒无响应）',
      );
    } on SocketException catch (e) {
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: targetUri.toString(),
        status: UploadStatus.failed,
        message: '网络错误: ${e.message}',
      );
    } catch (e) {
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: targetUri.toString(),
        status: UploadStatus.failed,
        message: '上传失败: $e',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<SubtitleUploadItemResult> saveToLocalFallback({
    required Episode ep,
    required File localSubFile,
    required String targetFileName,
    required bool overwrite,
  }) async {
    final epLabel = ep.episodeNo != null
        ? '第 ${ep.episodeNo!.toInt()} 集'
        : ep.fileName;
    try {
      final dir = Directory(
        p.join(appDataDirPath, 'online_subtitles', 'anime_${ep.animeId}'),
      );
      await dir.create(recursive: true);
      final target = File(p.join(dir.path, targetFileName));
      if (!overwrite && await target.exists()) {
        return SubtitleUploadItemResult(
          episodeId: ep.id.toInt(),
          episodeLabel: epLabel,
          targetFileName: targetFileName,
          targetLocation: target.path,
          status: UploadStatus.skipped,
          message: '本地应急目录已存在同名文件，已跳过',
        );
      }
      await localSubFile.copy(target.path);
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: target.path,
        status: UploadStatus.uploaded,
        message: '已保存到 App 本地字幕目录（播放时自动加载）',
      );
    } catch (e) {
      return SubtitleUploadItemResult(
        episodeId: ep.id.toInt(),
        episodeLabel: epLabel,
        targetFileName: targetFileName,
        targetLocation: appDataDirPath,
        status: UploadStatus.failed,
        message: '保存本地失败: $e',
      );
    }
  }

  Uri? _buildSiblingUri(String videoUrl, String targetFileName) {
    final uri = Uri.tryParse(videoUrl);
    if (uri == null || uri.pathSegments.isEmpty) return null;
    final segs = List<String>.from(uri.pathSegments);
    segs[segs.length - 1] = targetFileName;
    return uri.replace(pathSegments: segs);
  }

  /// Deletes an existing remote file before overwriting so servers like
  /// CloudDrive2 do not leave behind UUID staging files. Returns an error
  /// message if deletion fails after retries, or null when safe to proceed.
  Future<String?> _deleteExistingWithRetry({
    required HttpClient client,
    required Uri targetUri,
    required String? basicHeader,
  }) async {
    const backoffMs = [800, 1600];
    String lastErr = '删除旧字幕失败';

    for (var attempt = 1; attempt <= _deleteMaxAttempts; attempt++) {
      try {
        final delReq = await client.openUrl('DELETE', targetUri).timeout(_timeout);
        if (basicHeader != null) {
          delReq.headers.set(HttpHeaders.authorizationHeader, basicHeader);
        }
        final delResp = await delReq.close().timeout(_timeout);
        await delResp.drain<void>();
        final code = delResp.statusCode;

        if (code == 404) {
          return null;
        }
        if (code == 200 || code == 202 || code == 204) {
          await Future<void>.delayed(_postDeleteSettle);
          return null;
        }
        if (code == 405 || code == 501) {
          // Server does not support DELETE; let PUT attempt overwrite directly.
          return null;
        }
        if (code == 401 || code == 403) {
          return '删除旧字幕失败 (HTTP $code 无权限)';
        }

        lastErr = '删除旧字幕失败 (HTTP $code)';
        final isTransient = code == 423 || code == 429 || (code >= 500 && code < 600);
        if (!isTransient) return lastErr;
      } on TimeoutException {
        lastErr = '删除旧字幕超时（已重试 $attempt/$_deleteMaxAttempts 次）';
      } on SocketException catch (e) {
        lastErr = '删除旧字幕网络错误: ${e.message}';
      } catch (e) {
        lastErr = '删除旧字幕异常: $e';
      }

      if (attempt < _deleteMaxAttempts) {
        await Future<void>.delayed(Duration(milliseconds: backoffMs[attempt - 1]));
      }
    }
    return lastErr;
  }
}

import 'dart:async';

import 'magnet_offline_settings.dart';
import 'native_115_client.dart';

class CloudFileEntry {
  const CloudFileEntry({
    required this.id,
    required this.name,
    required this.fullPath,
    required this.size,
    required this.isDirectory,
    this.canOfflineDownload = false,
    this.pickCode = '',
    this.modifiedAt = 0,
  });

  final String id;
  final String name;
  final String fullPath;
  final int size;
  final bool isDirectory;
  final bool canOfflineDownload;
  final String pickCode;
  final int modifiedAt;
}

enum CloudOfflineTaskStatus {
  init,
  downloading,
  finished,
  error,
  unknown;
}

class CloudOfflineTask {
  const CloudOfflineTask({
    required this.name,
    required this.size,
    required this.url,
    required this.status,
    required this.infoHash,
    required this.percentDone,
    this.fileId = '',
    this.parentId = '',
    this.peers = 0,
  });

  final String name;
  final int size;
  final String url;
  final CloudOfflineTaskStatus status;
  final String infoHash;
  final double percentDone;
  final String fileId;
  final String parentId;
  final int peers;
}

class CloudOfflineQuota {
  const CloudOfflineQuota({required this.remaining, required this.total});

  final int remaining;
  final int total;
}

class CloudOfflineListResult {
  const CloudOfflineListResult({
    required this.tasks,
    this.quota,
  });

  final List<CloudOfflineTask> tasks;
  final CloudOfflineQuota? quota;
}

class CloudConnectionTestResult {
  const CloudConnectionTestResult({
    required this.ok,
    required this.channelLabel,
    required this.summary,
    this.targetExists = false,
    this.stagingExists = false,
    this.canOfflineDownload = false,
    this.quota,
    this.error,
  });

  final bool ok;
  final String channelLabel;
  final String summary;
  final bool targetExists;
  final bool stagingExists;
  final bool canOfflineDownload;
  final CloudOfflineQuota? quota;
  final String? error;
}

class CloudOfflineException implements Exception {
  const CloudOfflineException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

enum CloudOfflineClearFilter {
  all,
  finished,
  error,
  downloading,
}

String cloudMountRootPath(String path) {
  final norm = MagnetOfflineConfig.normalizeCloudPath(path);
  final segs = norm.split('/').where((s) => s.isNotEmpty).toList();
  if (segs.isEmpty) return '/';
  return '/${segs.first}';
}

bool isDuplicateOfflineTaskError(Object error) {
  final msg = error.toString().toLowerCase();
  return msg.contains('10008') ||
      msg.contains('任务已存在') ||
      msg.contains('请勿输入重复') ||
      msg.contains('already exist');
}

abstract class CloudOfflineClient {
  Future<CloudConnectionTestResult> testConnection({
    required String targetRootPath,
    String? stagingPath,
  });

  Future<List<CloudFileEntry>> listFiles(
    String path, {
    bool forceRefresh = false,
  });

  Future<void> ensureDirectory(String fullPath);

  Future<void> addOfflineDownload({
    required String magnetUri,
    required String toFolder,
  });

  Future<CloudOfflineListResult> listOfflineTasks(
    String path, {
    bool forceRefresh = true,
  });

  Future<void> removeOfflineTasks({
    required String path,
    required List<String> infoHashes,
    bool deleteFiles = false,
  });

  Future<void> clearOfflineTasks({
    required String path,
    required CloudOfflineClearFilter filter,
    bool deleteFiles = false,
  });

  Future<void> renameFile({
    required String filePath,
    required String newName,
  });

  Future<void> moveFiles({
    required List<String> filePaths,
    required String destPath,
    required OfflineConflictPolicy conflictPolicy,
  });

  Future<void> deleteFiles(List<String> paths);
}

CloudOfflineClient createCloudOfflineClient(MagnetOfflineConfig config) =>
    Native115Client(cookie: config.native115Cookie);

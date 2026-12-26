import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'magnet_offline_settings.dart';

class CloudFileEntry {
  const CloudFileEntry({
    required this.id,
    required this.name,
    required this.fullPath,
    required this.size,
    required this.isDirectory,
    this.canOfflineDownload = false,
  });

  final String id;
  final String name;
  final String fullPath;
  final int size;
  final bool isDirectory;
  final bool canOfflineDownload;
}

enum CloudOfflineTaskStatus {
  init,
  downloading,
  finished,
  error,
  unknown;

  static CloudOfflineTaskStatus fromProto(int code) => switch (code) {
    0 => CloudOfflineTaskStatus.init,
    1 => CloudOfflineTaskStatus.downloading,
    2 => CloudOfflineTaskStatus.finished,
    3 => CloudOfflineTaskStatus.error,
    _ => CloudOfflineTaskStatus.unknown,
  };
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
  all(0),
  finished(1),
  error(2),
  downloading(3);

  const CloudOfflineClearFilter(this.protoValue);

  final int protoValue;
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

CloudOfflineTask _parseOfflineFileProto(Uint8List bytes) {
  var name = '';
  var size = 0;
  var url = '';
  var status = CloudOfflineTaskStatus.unknown;
  var hash = '';
  var fileId = '';
  var parentId = '';
  var percent = 0.0;
  var peers = 0;
  for (final sf in decodeProtoFields(bytes)) {
    switch (sf.fieldNo) {
      case 1:
        name = sf.stringValue;
      case 2:
        size = sf.intValue;
      case 3:
        url = sf.stringValue;
      case 4:
        status = CloudOfflineTaskStatus.fromProto(sf.intValue);
      case 5:
        hash = sf.stringValue.toLowerCase();
      case 6:
        fileId = sf.stringValue;
      case 8:
        parentId = sf.stringValue;
      case 9:
        percent = sf.doubleValue;
      case 10:
        peers = sf.intValue;
    }
  }
  return CloudOfflineTask(
    name: name,
    size: size,
    url: url,
    status: status,
    infoHash: hash,
    percentDone: percent,
    fileId: fileId,
    parentId: parentId,
    peers: peers,
  );
}

CloudOfflineQuota _parseOfflineQuotaProto(Uint8List bytes) {
  var rem = 0;
  var tot = 0;
  for (final sf in decodeProtoFields(bytes)) {
    if (sf.fieldNo == 1) rem = sf.intValue;
    if (sf.fieldNo == 2) tot = sf.intValue;
  }
  return CloudOfflineQuota(remaining: rem, total: tot);
}

@visibleForTesting
CloudOfflineListResult parseOfflineFileListAllResult(Uint8List bytes) {
  final tasks = <CloudOfflineTask>[];
  CloudOfflineQuota? quota;
  for (final f in decodeProtoFields(bytes)) {
    if (f.fieldNo == 5 && f.wireType == 2) {
      quota = _parseOfflineQuotaProto(f.bytesValue);
    } else if (f.fieldNo == 6 && f.wireType == 2) {
      tasks.add(_parseOfflineFileProto(f.bytesValue));
    }
  }
  return CloudOfflineListResult(tasks: tasks, quota: quota);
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

CloudOfflineClient createCloudOfflineClient(MagnetOfflineConfig config) {
  if (config.channel == OfflineChannel.openList) {
    return OpenListClient(
      baseUrl: config.openListBaseUrl,
      token: config.openListToken,
      tool: config.openListTool,
    );
  }
  return CloudDrive2Client(
    baseUrl: config.cd2BaseUrl,
    authMode: config.cd2AuthMode,
    username: config.cd2Username,
    password: config.cd2Password,
    apiToken: config.cd2Token,
  );
}

// ---------------------------------------------------------------------------
// Pure-Dart Protobuf & gRPC-Web wire helpers (unit-testable)
// ---------------------------------------------------------------------------

@visibleForTesting
class ProtoWriter {
  final BytesBuilder _buf = BytesBuilder(copy: false);

  void writeVarint(int value) {
    var v = value;
    while (true) {
      final byte = v & 0x7f;
      v = (v >> 7) & 0x01ffffffffffffff;
      if (v == 0) {
        _buf.addByte(byte);
        return;
      }
      _buf.addByte(byte | 0x80);
    }
  }

  void writeTag(int fieldNo, int wireType) {
    writeVarint((fieldNo << 3) | wireType);
  }

  void writeBool(int fieldNo, bool value) {
    writeTag(fieldNo, 0);
    writeVarint(value ? 1 : 0);
  }

  void writeInt(int fieldNo, int value) {
    writeTag(fieldNo, 0);
    writeVarint(value);
  }

  void writeString(int fieldNo, String value) {
    final bytes = utf8.encode(value);
    writeTag(fieldNo, 2);
    writeVarint(bytes.length);
    _buf.add(bytes);
  }

  void writeBytes(int fieldNo, Uint8List bytes) {
    writeTag(fieldNo, 2);
    writeVarint(bytes.length);
    _buf.add(bytes);
  }

  Uint8List toBytes() => _buf.takeBytes();
}

@visibleForTesting
class ProtoField {
  const ProtoField(this.fieldNo, this.wireType, this.intValue, this.bytesValue);

  final int fieldNo;
  final int wireType;
  final int intValue;
  final Uint8List bytesValue;

  String get stringValue => utf8.decode(bytesValue, allowMalformed: true);
  bool get boolValue => intValue != 0;

  double get doubleValue {
    if (bytesValue.length < 8) return 0.0;
    return ByteData.sublistView(bytesValue).getFloat64(0, Endian.little);
  }
}

@visibleForTesting
List<ProtoField> decodeProtoFields(Uint8List data) {
  final out = <ProtoField>[];
  var i = 0;

  int readVarint() {
    var result = 0;
    var shift = 0;
    while (i < data.length && shift < 64) {
      final b = data[i++];
      if (shift < 63) {
        result |= (b & 0x7f) << shift;
      }
      if ((b & 0x80) == 0) break;
      shift += 7;
    }
    return result;
  }

  while (i < data.length) {
    final tag = readVarint();
    final fieldNo = tag >> 3;
    final wireType = tag & 0x07;
    if (fieldNo <= 0) break;
    switch (wireType) {
      case 0:
        out.add(ProtoField(fieldNo, 0, readVarint(), Uint8List(0)));
      case 1:
        if (i + 8 > data.length) return out;
        out.add(ProtoField(fieldNo, 1, 0, Uint8List.sublistView(data, i, i + 8)));
        i += 8;
      case 2:
        final len = readVarint();
        if (len < 0 || i + len > data.length) return out;
        out.add(
          ProtoField(fieldNo, 2, 0, Uint8List.sublistView(data, i, i + len)),
        );
        i += len;
      case 5:
        if (i + 4 > data.length) return out;
        out.add(ProtoField(fieldNo, 5, 0, Uint8List.sublistView(data, i, i + 4)));
        i += 4;
      default:
        return out;
    }
  }
  return out;
}

@visibleForTesting
Uint8List grpcWebEncode(Uint8List payload) {
  final frame = Uint8List(5 + payload.length);
  frame[0] = 0x00;
  ByteData.sublistView(frame).setUint32(1, payload.length, Endian.big);
  frame.setRange(5, frame.length, payload);
  return frame;
}

@visibleForTesting
({List<Uint8List> messages, String trailers}) grpcWebDecode(Uint8List raw) {
  final messages = <Uint8List>[];
  final trailerBuf = BytesBuilder(copy: false);
  var i = 0;
  while (i + 5 <= raw.length) {
    final flag = raw[i];
    final len = ByteData.sublistView(raw, i + 1, i + 5).getUint32(0, Endian.big);
    i += 5;
    if (i + len > raw.length) break;
    final chunk = Uint8List.sublistView(raw, i, i + len);
    i += len;
    if ((flag & 0x80) != 0) {
      trailerBuf.add(chunk);
    } else {
      messages.add(chunk);
    }
  }
  return (
    messages: messages,
    trailers: utf8.decode(trailerBuf.takeBytes(), allowMalformed: true),
  );
}

// ---------------------------------------------------------------------------
// CloudDrive2 gRPC-Web Client (Primary)
// ---------------------------------------------------------------------------

class CloudDrive2Client implements CloudOfflineClient {
  CloudDrive2Client({
    required String baseUrl,
    required this.authMode,
    this.username = '',
    this.password = '',
    this.apiToken = '',
  }) : baseUrl = MagnetOfflineConfig.normalizeCloudBaseUrl(baseUrl);

  final String baseUrl;
  final Cd2AuthMode authMode;
  final String username;
  final String password;
  final String apiToken;

  late final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 30);

  String? _sessionJwt;

  static String _parentOf(String path) {
    final clean = MagnetOfflineConfig.normalizeCloudPath(path);
    if (clean == '/') return '/';
    final idx = clean.lastIndexOf('/');
    if (idx <= 0) return '/';
    return clean.substring(0, idx);
  }

  static String _nameOf(String path) {
    final clean = MagnetOfflineConfig.normalizeCloudPath(path);
    if (clean == '/') return '';
    final idx = clean.lastIndexOf('/');
    return idx < 0 ? clean : clean.substring(idx + 1);
  }

  Future<String> _ensureToken({bool forceLogin = false}) async {
    if (authMode == Cd2AuthMode.token) {
      if (apiToken.trim().isEmpty) {
        throw const CloudOfflineException('请先填写 CloudDrive2 API Token');
      }
      return apiToken.trim();
    }
    if (!forceLogin && _sessionJwt != null && _sessionJwt!.isNotEmpty) {
      return _sessionJwt!;
    }
    if (username.trim().isEmpty || password.isEmpty) {
      throw const CloudOfflineException('请先填写 CloudDrive2 账号和密码');
    }
    final w = ProtoWriter()
      ..writeString(1, username.trim())
      ..writeString(2, password);
    final res = await _postGrpc(
      '/clouddrive.CloudDriveFileSrv/GetToken',
      w.toBytes(),
      token: null,
    );
    if (res.messages.isEmpty) {
      throw const CloudOfflineException('CloudDrive2 登录返回为空');
    }
    var ok = false;
    var err = '';
    var tok = '';
    for (final f in decodeProtoFields(res.messages.first)) {
      if (f.fieldNo == 1) ok = f.boolValue;
      if (f.fieldNo == 2) err = f.stringValue;
      if (f.fieldNo == 3) tok = f.stringValue;
    }
    if (!ok || tok.isEmpty) {
      throw CloudOfflineException(
        err.isNotEmpty ? 'CloudDrive2 登录失败：$err' : 'CloudDrive2 登录失败',
      );
    }
    _sessionJwt = tok;
    return tok;
  }

  Future<({List<Uint8List> messages, String trailers})> _rpc(
    String rpcPath,
    Uint8List payload, {
    bool retryAuth = true,
  }) async {
    final token = await _ensureToken();
    try {
      return await _postGrpc(rpcPath, payload, token: token);
    } on CloudOfflineException catch (e) {
      if (retryAuth &&
          authMode == Cd2AuthMode.password &&
          (e.statusCode == 16 || e.statusCode == 401)) {
        _sessionJwt = null;
        final fresh = await _ensureToken(forceLogin: true);
        return _postGrpc(rpcPath, payload, token: fresh);
      }
      rethrow;
    }
  }

  Future<({List<Uint8List> messages, String trailers})> _postGrpc(
    String rpcPath,
    Uint8List payload, {
    required String? token,
  }) async {
    if (baseUrl.isEmpty) {
      throw const CloudOfflineException('请先填写 CloudDrive2 服务地址');
    }
    final uri = Uri.parse('$baseUrl$rpcPath');
    try {
      final req = await _httpClient
          .postUrl(uri)
          .timeout(const Duration(seconds: 15));
      req.headers.set('Content-Type', 'application/grpc-web+proto');
      req.headers.set('X-Grpc-Web', '1');
      if (token != null && token.isNotEmpty) {
        req.headers.set('Authorization', 'Bearer $token');
      }
      req.add(grpcWebEncode(payload));
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp) {
        builder.add(chunk);
      }
      final raw = builder.takeBytes();
      if (resp.statusCode != 200) {
        throw CloudOfflineException(
          'CloudDrive2 请求失败（HTTP ${resp.statusCode}）',
          statusCode: resp.statusCode,
        );
      }
      final decoded = grpcWebDecode(raw);
      final statusStr =
          _extractTrailer(decoded.trailers, 'grpc-status') ??
          resp.headers.value('grpc-status') ??
          '0';
      final grpcStatus = int.tryParse(statusStr.trim()) ?? 0;
      if (grpcStatus != 0) {
        final msg =
            _extractTrailer(decoded.trailers, 'grpc-message') ??
            resp.headers.value('grpc-message') ??
            'gRPC status $grpcStatus';
        throw CloudOfflineException(
          Uri.decodeFull(msg.replaceAll('+', ' ')),
          statusCode: grpcStatus,
        );
      }
      return decoded;
    } on TimeoutException {
      throw const CloudOfflineException('连接 CloudDrive2 超时');
    } on SocketException catch (e) {
      throw CloudOfflineException('无法连接 CloudDrive2：${e.message}');
    }
  }

  static String? _extractTrailer(String trailers, String key) {
    final lower = key.toLowerCase();
    for (final line in trailers.split(RegExp(r'\r?\n'))) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      if (line.substring(0, idx).trim().toLowerCase() == lower) {
        return line.substring(idx + 1).trim();
      }
    }
    return null;
  }

  static ({bool success, String error, List<String> paths}) _parseOpResult(
    Uint8List bytes,
  ) {
    var ok = false;
    var err = '';
    final paths = <String>[];
    for (final f in decodeProtoFields(bytes)) {
      if (f.fieldNo == 1) ok = f.boolValue;
      if (f.fieldNo == 2) err = f.stringValue;
      if (f.fieldNo == 3) paths.add(f.stringValue);
    }
    return (success: ok, error: err, paths: paths);
  }

  @override
  Future<CloudConnectionTestResult> testConnection({
    required String targetRootPath,
    String? stagingPath,
  }) async {
    try {
      await _ensureToken(forceLogin: authMode == Cd2AuthMode.password);
      final targetNorm = MagnetOfflineConfig.normalizeCloudPath(targetRootPath);
      final targetParent = _parentOf(targetNorm);
      final targetName = _nameOf(targetNorm);
      bool targetExists = false;
      bool canOffline = false;

      if (targetNorm == '/') {
        targetExists = true;
      } else {
        final parentEntries = await listFiles(targetParent, forceRefresh: true);
        for (final e in parentEntries) {
          if (e.isDirectory && e.name == targetName) {
            targetExists = true;
            canOffline = e.canOfflineDownload;
            break;
          }
        }
      }

      var stagingExists = false;
      if (stagingPath != null && stagingPath.trim().isNotEmpty) {
        final stNorm = MagnetOfflineConfig.normalizeCloudPath(stagingPath);
        final stParent = _parentOf(stNorm);
        final stName = _nameOf(stNorm);
        final entries = await listFiles(stParent, forceRefresh: false);
        for (final e in entries) {
          if (e.isDirectory && e.name == stName) {
            stagingExists = true;
            if (e.canOfflineDownload) canOffline = true;
            break;
          }
        }
      }

      CloudOfflineQuota? quota;
      if (targetExists || stagingExists) {
        try {
          final checkPath = stagingExists ? stagingPath! : targetNorm;
          final listRes = await listOfflineTasks(checkPath, forceRefresh: false);
          quota = listRes.quota;
          canOffline = true;
        } catch (_) {}
      }

      final parts = <String>[
        'CloudDrive2 连接成功',
        if (targetExists) '追番库目录就绪' else '追番库目录不存在（将在入库时自动创建）',
        if (stagingPath != null && stagingPath.isNotEmpty)
          (stagingExists ? '暂存区目录就绪' : '暂存区目录不存在（将在入库时自动创建）'),
        if (quota != null && quota.total > 0)
          '115 离线配额 ${quota.remaining}/${quota.total}',
      ];
      return CloudConnectionTestResult(
        ok: true,
        channelLabel: 'CloudDrive2',
        summary: parts.join(' · '),
        targetExists: targetExists,
        stagingExists: stagingExists,
        canOfflineDownload: canOffline,
        quota: quota,
      );
    } catch (e) {
      return CloudConnectionTestResult(
        ok: false,
        channelLabel: 'CloudDrive2',
        summary: '连接失败',
        error: e.toString(),
      );
    }
  }

  @override
  Future<List<CloudFileEntry>> listFiles(
    String path, {
    bool forceRefresh = false,
  }) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(path);
    final w = ProtoWriter()
      ..writeString(1, norm)
      ..writeBool(2, forceRefresh);
    final res = await _rpc('/clouddrive.CloudDriveFileSrv/GetSubFiles', w.toBytes());
    final out = <CloudFileEntry>[];
    for (final msg in res.messages) {
      for (final f in decodeProtoFields(msg)) {
        if (f.fieldNo != 1 || f.wireType != 2) continue;
        var id = '';
        var name = '';
        var fullPath = '';
        var size = 0;
        var isDir = false;
        var canOffline = false;
        for (final sf in decodeProtoFields(f.bytesValue)) {
          switch (sf.fieldNo) {
            case 1:
              id = sf.stringValue;
            case 2:
              name = sf.stringValue;
            case 3:
              fullPath = sf.stringValue;
            case 4:
              size = sf.intValue;
            case 5:
              if (sf.intValue == 0) isDir = true;
            case 30:
              if (sf.boolValue) isDir = true;
            case 66:
              canOffline = sf.boolValue;
          }
        }
        if (name.isEmpty) continue;
        out.add(
          CloudFileEntry(
            id: id,
            name: name,
            fullPath: fullPath.isNotEmpty
                ? fullPath
                : (norm == '/' ? '/$name' : '$norm/$name'),
            size: size,
            isDirectory: isDir,
            canOfflineDownload: canOffline,
          ),
        );
      }
    }
    return out;
  }

  @override
  Future<void> ensureDirectory(String fullPath) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(fullPath);
    if (norm == '/') return;
    final segments = norm.split('/').where((s) => s.isNotEmpty).toList();
    var current = '';
    for (final seg in segments) {
      final parent = current.isEmpty ? '/' : current;
      final next = '$current/$seg';
      List<CloudFileEntry> entries;
      try {
        entries = await listFiles(parent, forceRefresh: false);
      } catch (_) {
        entries = const [];
      }
      final exists = entries.any((e) => e.isDirectory && e.name == seg);
      if (!exists) {
        final w = ProtoWriter()
          ..writeString(1, parent)
          ..writeString(2, seg);
        final res = await _rpc(
          '/clouddrive.CloudDriveFileSrv/CreateFolder',
          w.toBytes(),
        );
        if (res.messages.isNotEmpty) {
          for (final f in decodeProtoFields(res.messages.first)) {
            if (f.fieldNo == 2 && f.wireType == 2) {
              final op = _parseOpResult(f.bytesValue);
              if (!op.success &&
                  !op.error.toLowerCase().contains('exist') &&
                  !op.error.contains('已存在')) {
                throw CloudOfflineException('创建目录失败（$next）：${op.error}');
              }
            }
          }
        }
      }
      current = next;
    }
  }

  @override
  Future<void> addOfflineDownload({
    required String magnetUri,
    required String toFolder,
  }) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(toFolder);
    final w = ProtoWriter()
      ..writeString(1, magnetUri.trim())
      ..writeString(2, norm)
      ..writeInt(3, 0);
    final res = await _rpc(
      '/clouddrive.CloudDriveFileSrv/AddOfflineFiles',
      w.toBytes(),
    );
    if (res.messages.isEmpty) {
      throw const CloudOfflineException('提交离线任务返回为空');
    }
    final op = _parseOpResult(res.messages.first);
    if (!op.success) {
      throw CloudOfflineException(
        op.error.isNotEmpty ? '提交 115 离线失败：${op.error}' : '提交 115 离线失败',
      );
    }
  }

  @override
  Future<CloudOfflineListResult> listOfflineTasks(
    String path, {
    bool forceRefresh = true,
  }) async {
    final mountRoot = cloudMountRootPath(path);
    try {
      final allReq = ProtoWriter()
        ..writeString(1, '')
        ..writeString(2, '')
        ..writeInt(3, 1)
        ..writeString(4, mountRoot);
      final allRes = await _rpc(
        '/clouddrive.CloudDriveFileSrv/ListAllOfflineFiles',
        allReq.toBytes(),
      );
      if (allRes.messages.isNotEmpty) {
        return parseOfflineFileListAllResult(allRes.messages.first);
      }
      return const CloudOfflineListResult(tasks: []);
    } catch (_) {
      final norm = MagnetOfflineConfig.normalizeCloudPath(path);
      final w = ProtoWriter()
        ..writeString(1, norm)
        ..writeBool(2, forceRefresh);
      final res = await _rpc(
        '/clouddrive.CloudDriveFileSrv/ListOfflineFilesByPath',
        w.toBytes(),
      );
      final tasks = <CloudOfflineTask>[];
      CloudOfflineQuota? quota;
      if (res.messages.isNotEmpty) {
        for (final f in decodeProtoFields(res.messages.first)) {
          if (f.fieldNo == 1 && f.wireType == 2) {
            tasks.add(_parseOfflineFileProto(f.bytesValue));
          } else if (f.fieldNo == 2 && f.wireType == 2) {
            quota = _parseOfflineQuotaProto(f.bytesValue);
          }
        }
      }
      return CloudOfflineListResult(tasks: tasks, quota: quota);
    }
  }

  @override
  Future<void> removeOfflineTasks({
    required String path,
    required List<String> infoHashes,
    bool deleteFiles = false,
  }) async {
    final normalizedHashes = infoHashes
        .map((h) => h.trim().toLowerCase())
        .where((h) => h.isNotEmpty)
        .toList();
    if (normalizedHashes.isEmpty) return;
    final mountRoot = cloudMountRootPath(path);
    final w = ProtoWriter()
      ..writeString(1, '')
      ..writeString(2, '')
      ..writeBool(3, deleteFiles);
    for (final h in normalizedHashes) {
      w.writeString(4, h);
    }
    w.writeString(5, mountRoot);
    final res = await _rpc(
      '/clouddrive.CloudDriveFileSrv/RemoveOfflineFiles',
      w.toBytes(),
    );
    if (res.messages.isNotEmpty) {
      final op = _parseOpResult(res.messages.first);
      if (!op.success) {
        throw CloudOfflineException(
          op.error.isNotEmpty ? '清除云端离线记录失败：${op.error}' : '清除云端离线记录失败',
        );
      }
    }
  }

  @override
  Future<void> clearOfflineTasks({
    required String path,
    required CloudOfflineClearFilter filter,
    bool deleteFiles = false,
  }) async {
    final mountRoot = cloudMountRootPath(path);
    final w = ProtoWriter()
      ..writeString(1, '')
      ..writeString(2, '')
      ..writeInt(3, filter.protoValue)
      ..writeBool(4, deleteFiles)
      ..writeString(5, mountRoot);
    await _rpc('/clouddrive.CloudDriveFileSrv/ClearOfflineFiles', w.toBytes());
  }

  @override
  Future<void> renameFile({
    required String filePath,
    required String newName,
  }) async {
    final w = ProtoWriter()
      ..writeString(1, MagnetOfflineConfig.normalizeCloudPath(filePath))
      ..writeString(2, newName);
    final res = await _rpc('/clouddrive.CloudDriveFileSrv/RenameFile', w.toBytes());
    if (res.messages.isNotEmpty) {
      final op = _parseOpResult(res.messages.first);
      if (!op.success) {
        throw CloudOfflineException('重命名失败（$newName）：${op.error}');
      }
    }
  }

  @override
  Future<void> moveFiles({
    required List<String> filePaths,
    required String destPath,
    required OfflineConflictPolicy conflictPolicy,
  }) async {
    if (filePaths.isEmpty) return;
    final normalizedDest = MagnetOfflineConfig.normalizeCloudPath(destPath);
    final byParent = <String, List<String>>{};
    for (final fp in filePaths) {
      final norm = MagnetOfflineConfig.normalizeCloudPath(fp);
      byParent.putIfAbsent(_parentOf(norm), () => []).add(norm);
    }

    const maxBatchSize = 20;
    final failedPaths = <String>[];
    String? lastError;

    for (final entry in byParent.entries) {
      final paths = entry.value;
      for (var i = 0; i < paths.length; i += maxBatchSize) {
        final end = (i + maxBatchSize < paths.length)
            ? i + maxBatchSize
            : paths.length;
        final batch = paths.sublist(i, end);
        if (i > 0 || byParent.length > 1) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        try {
          await _moveBatch(batch, normalizedDest, conflictPolicy);
        } on CloudOfflineException catch (e) {
          lastError = e.message;
          if (batch.length == 1) {
            failedPaths.add(_nameOf(batch.first));
            continue;
          }
          // Fall back to moving each file in the failed batch individually so
          // a single conflict/missing file does not block the whole season.
          for (final single in batch) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            try {
              await _moveBatch([single], normalizedDest, conflictPolicy);
            } on CloudOfflineException catch (singleErr) {
              lastError = singleErr.message;
              failedPaths.add(_nameOf(single));
            }
          }
        }
      }
    }

    if (failedPaths.isNotEmpty) {
      final preview = failedPaths.take(4).join('、');
      final extra = failedPaths.length > 4
          ? ' 等 ${failedPaths.length} 个文件'
          : '';
      throw CloudOfflineException(
        '移动部分文件失败（$preview$extra）：${lastError ?? ''}',
      );
    }
  }

  Future<void> _moveBatch(
    List<String> filePaths,
    String normalizedDest,
    OfflineConflictPolicy conflictPolicy,
  ) async {
    final w = ProtoWriter();
    for (final fp in filePaths) {
      w.writeString(1, fp);
    }
    w
      ..writeString(2, normalizedDest)
      ..writeInt(3, conflictPolicy == OfflineConflictPolicy.skip ? 2 : 0)
      ..writeBool(4, false)
      ..writeBool(5, true);
    final res = await _rpc('/clouddrive.CloudDriveFileSrv/MoveFile', w.toBytes());
    if (res.messages.isNotEmpty) {
      final op = _parseOpResult(res.messages.first);
      if (!op.success) {
        throw CloudOfflineException('移动文件失败：${op.error}');
      }
    }
  }

  @override
  Future<void> deleteFiles(List<String> paths) async {
    if (paths.isEmpty) return;
    final w = ProtoWriter();
    for (final p in paths) {
      w.writeString(1, MagnetOfflineConfig.normalizeCloudPath(p));
    }
    final res = await _rpc(
      '/clouddrive.CloudDriveFileSrv/DeleteFiles',
      w.toBytes(),
    );
    if (res.messages.isNotEmpty) {
      final op = _parseOpResult(res.messages.first);
      if (!op.success) {
        throw CloudOfflineException('删除文件失败：${op.error}');
      }
    }
  }
}

// ---------------------------------------------------------------------------
// OpenList / AList REST Client (Backup)
// ---------------------------------------------------------------------------

class OpenListClient implements CloudOfflineClient {
  OpenListClient({
    required String baseUrl,
    required this.token,
    this.tool = '115 Cloud',
  }) : baseUrl = MagnetOfflineConfig.normalizeCloudBaseUrl(baseUrl);

  final String baseUrl;
  final String token;
  final String tool;

  late final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 30);

  Future<Map<String, dynamic>> _jsonPost(
    String path,
    Map<String, dynamic> body,
  ) async {
    if (baseUrl.isEmpty) {
      throw const CloudOfflineException('请先填写 OpenList 服务地址');
    }
    final uri = Uri.parse('$baseUrl$path');
    try {
      final req = await _httpClient
          .postUrl(uri)
          .timeout(const Duration(seconds: 15));
      req.headers.set('Content-Type', 'application/json');
      if (token.trim().isNotEmpty) {
        req.headers.set('Authorization', token.trim());
      }
      req.add(utf8.encode(jsonEncode(body)));
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final text = await utf8.decoder.bind(resp).join();
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw const CloudOfflineException('OpenList 返回格式异常');
      }
      final code = (decoded['code'] as num?)?.toInt() ?? resp.statusCode;
      if (code != 200) {
        throw CloudOfflineException(
          decoded['message']?.toString() ?? 'OpenList 请求失败（$code）',
          statusCode: code,
        );
      }
      return decoded;
    } on TimeoutException {
      throw const CloudOfflineException('连接 OpenList 超时');
    } on SocketException catch (e) {
      throw CloudOfflineException('无法连接 OpenList：${e.message}');
    }
  }

  Future<dynamic> _jsonGet(String path) async {
    final uri = Uri.parse('$baseUrl$path');
    final req = await _httpClient
        .getUrl(uri)
        .timeout(const Duration(seconds: 15));
    if (token.trim().isNotEmpty) {
      req.headers.set('Authorization', token.trim());
    }
    final resp = await req.close().timeout(const Duration(seconds: 20));
    final text = await utf8.decoder.bind(resp).join();
    final decoded = jsonDecode(text);
    if (decoded is Map<String, dynamic>) {
      final code = (decoded['code'] as num?)?.toInt() ?? resp.statusCode;
      if (code != 200) {
        throw CloudOfflineException(
          decoded['message']?.toString() ?? 'OpenList 请求失败（$code）',
          statusCode: code,
        );
      }
      return decoded['data'];
    }
    return decoded;
  }

  @override
  Future<CloudConnectionTestResult> testConnection({
    required String targetRootPath,
    String? stagingPath,
  }) async {
    try {
      var targetOk = false;
      try {
        await listFiles(targetRootPath, forceRefresh: true);
        targetOk = true;
      } catch (_) {}
      var stagingOk = false;
      if (stagingPath != null && stagingPath.isNotEmpty) {
        try {
          await listFiles(stagingPath, forceRefresh: false);
          stagingOk = true;
        } catch (_) {}
      }
      return CloudConnectionTestResult(
        ok: true,
        channelLabel: 'OpenList',
        summary: [
          'OpenList 连接成功',
          targetOk ? '追番库目录就绪' : '追番库目录将在入库时创建',
          if (stagingPath != null && stagingPath.isNotEmpty)
            stagingOk ? '暂存区目录就绪' : '暂存区目录将在入库时创建',
        ].join(' · '),
        targetExists: targetOk,
        stagingExists: stagingOk,
        canOfflineDownload: true,
      );
    } catch (e) {
      return CloudConnectionTestResult(
        ok: false,
        channelLabel: 'OpenList',
        summary: '连接失败',
        error: e.toString(),
      );
    }
  }

  @override
  Future<List<CloudFileEntry>> listFiles(
    String path, {
    bool forceRefresh = false,
  }) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(path);
    final res = await _jsonPost('/api/fs/list', {
      'path': norm,
      'password': '',
      'page': 1,
      'per_page': 0,
      'refresh': forceRefresh,
    });
    final data = res['data'];
    final content = data is Map ? data['content'] : null;
    if (content is! List) return const [];
    return [
      for (final raw in content)
        if (raw is Map)
          CloudFileEntry(
            id: raw['id']?.toString() ?? '',
            name: raw['name']?.toString() ?? '',
            fullPath: norm == '/'
                ? '/${raw['name']}'
                : '$norm/${raw['name']}',
            size: (raw['size'] as num?)?.toInt() ?? 0,
            isDirectory: raw['is_dir'] as bool? ?? false,
          ),
    ];
  }

  @override
  Future<void> ensureDirectory(String fullPath) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(fullPath);
    if (norm == '/') return;
    try {
      await _jsonPost('/api/fs/mkdir', {'path': norm});
    } on CloudOfflineException catch (e) {
      if (!e.message.toLowerCase().contains('exist') &&
          !e.message.contains('已存在')) {
        rethrow;
      }
    }
  }

  @override
  Future<void> addOfflineDownload({
    required String magnetUri,
    required String toFolder,
  }) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(toFolder);
    await _jsonPost('/api/fs/add_offline_download', {
      'path': norm,
      'urls': [magnetUri.trim()],
      'tool': tool.trim().isEmpty ? '115 Cloud' : tool.trim(),
      'delete_policy': 'delete_on_upload_succeed',
    });
  }

  @override
  Future<CloudOfflineListResult> listOfflineTasks(
    String path, {
    bool forceRefresh = true,
  }) async {
    final tasks = <CloudOfflineTask>[];
    for (final endpoint in const [
      ('/api/task/offline_download/undone', CloudOfflineTaskStatus.downloading),
      ('/api/task/offline_download/done', CloudOfflineTaskStatus.finished),
    ]) {
      try {
        final data = await _jsonGet(endpoint.$1);
        if (data is List) {
          for (final item in data) {
            if (item is! Map) continue;
            final name = item['name']?.toString() ?? '';
            final progress = (item['progress'] as num?)?.toDouble() ??
                (endpoint.$2 == CloudOfflineTaskStatus.finished ? 100.0 : 0.0);
            final err = item['error']?.toString() ?? '';
            tasks.add(
              CloudOfflineTask(
                name: name,
                size: 0,
                url: '',
                status: err.isNotEmpty ? CloudOfflineTaskStatus.error : endpoint.$2,
                infoHash: '',
                percentDone: progress,
                fileId: item['id']?.toString() ?? '',
              ),
            );
          }
        }
      } catch (_) {}
    }
    return CloudOfflineListResult(tasks: tasks);
  }

  @override
  Future<void> removeOfflineTasks({
    required String path,
    required List<String> infoHashes,
    bool deleteFiles = false,
  }) async {
    // OpenList manages offline tasks separately by task ID.
  }

  @override
  Future<void> clearOfflineTasks({
    required String path,
    required CloudOfflineClearFilter filter,
    bool deleteFiles = false,
  }) async {
    if (filter == CloudOfflineClearFilter.finished ||
        filter == CloudOfflineClearFilter.all) {
      await _jsonPost('/api/task/offline_download/clear_done', const {});
    }
  }

  @override
  Future<void> renameFile({
    required String filePath,
    required String newName,
  }) async {
    await _jsonPost('/api/fs/rename', {
      'path': MagnetOfflineConfig.normalizeCloudPath(filePath),
      'name': newName,
    });
  }

  @override
  Future<void> moveFiles({
    required List<String> filePaths,
    required String destPath,
    required OfflineConflictPolicy conflictPolicy,
  }) async {
    final byParent = <String, List<String>>{};
    for (final fp in filePaths) {
      final norm = MagnetOfflineConfig.normalizeCloudPath(fp);
      final idx = norm.lastIndexOf('/');
      final parent = idx <= 0 ? '/' : norm.substring(0, idx);
      final name = idx < 0 ? norm : norm.substring(idx + 1);
      byParent.putIfAbsent(parent, () => []).add(name);
    }
    final dest = MagnetOfflineConfig.normalizeCloudPath(destPath);
    for (final entry in byParent.entries) {
      await _jsonPost('/api/fs/move', {
        'src_dir': entry.key,
        'dst_dir': dest,
        'names': entry.value,
      });
    }
  }

  @override
  Future<void> deleteFiles(List<String> paths) async {
    final byParent = <String, List<String>>{};
    for (final fp in paths) {
      final norm = MagnetOfflineConfig.normalizeCloudPath(fp);
      final idx = norm.lastIndexOf('/');
      final parent = idx <= 0 ? '/' : norm.substring(0, idx);
      final name = idx < 0 ? norm : norm.substring(idx + 1);
      byParent.putIfAbsent(parent, () => []).add(name);
    }
    for (final entry in byParent.entries) {
      await _jsonPost('/api/fs/remove', {
        'dir': entry.key,
        'names': entry.value,
      });
    }
  }
}

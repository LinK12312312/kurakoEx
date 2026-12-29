import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud_offline_client.dart';
import 'magnet_offline_settings.dart';

/// Unified modern 115 client User-Agent verified against both 115 APIs and
/// 115 CDN nodes (replaces legacy `115Browser/27.0.5.7` which 115 CDN rejects
/// with 403). Kept single & consistent across all requests for a cookie.
const String kNative115UserAgent =
    'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36 115disk/30.1.0';

/// Independent 115 QR login terminal types chosen specifically so they do NOT
/// kick out the user's primary mobile 115 App (`android` / `ios`) or PC web.
enum Native115AppType {
  tv('tv', '电视端（推荐）', '独立大屏通道，不踢手机 115 App'),
  alipayMini('alipaymini', '支付宝小程序', '独立小程序通道，请勿与其它挂载软件重复选此端'),
  wechatMini('wechatmini', '微信小程序', '独立小程序通道，请勿与其它挂载软件重复选此端'),
  qandroid('qandroid', 'Android 兼容端', '备用独立通道');

  const Native115AppType(this.id, this.label, this.hint);
  final String id;
  final String label;
  final String hint;

  static Native115AppType fromId(String? id) => switch (id) {
    'alipaymini' => Native115AppType.alipayMini,
    'wechatmini' => Native115AppType.wechatMini,
    'qandroid' => Native115AppType.qandroid,
    _ => Native115AppType.tv,
  };
}

class Native115RiskCooldownException extends CloudOfflineException {
  const Native115RiskCooldownException(
    super.message, {
    required this.cooldownUntil,
    super.statusCode,
  });

  final DateTime cooldownUntil;
}

class Native115AuthExpiredException extends CloudOfflineException {
  const Native115AuthExpiredException(super.message, {super.statusCode});
}

class Native115QrSession {
  const Native115QrSession({
    required this.appType,
    required this.uid,
    required this.time,
    required this.sign,
    required this.qrContent,
    required this.qrImageUrl,
  });

  final Native115AppType appType;
  final String uid;
  final int time;
  final String sign;
  final String qrContent;
  final String qrImageUrl;
}

enum Native115QrPollState { waiting, scanned, confirmed, expired, cancelled }

class Native115QrPollResult {
  const Native115QrPollResult({required this.state, this.message = ''});

  final Native115QrPollState state;
  final String message;
}

class Native115LoginResult {
  const Native115LoginResult({
    required this.cookie,
    required this.userId,
    required this.userName,
    required this.appType,
  });

  final String cookie;
  final String userId;
  final String userName;
  final Native115AppType appType;
}

/// Normalizes a pasted or exchanged 115 cookie string, keeping essential
/// session keys in a canonical order and trimming surrounding quotes/newlines.
String normalize115Cookie(String raw) {
  var cleaned = raw.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
  if (cleaned.length >= 2 &&
      ((cleaned.startsWith('"') && cleaned.endsWith('"')) ||
          (cleaned.startsWith("'") && cleaned.endsWith("'")))) {
    cleaned = cleaned.substring(1, cleaned.length - 1).trim();
  }
  if (cleaned.toLowerCase().startsWith('cookie:')) {
    cleaned = cleaned.substring(7).trim();
  }
  if (cleaned.isEmpty) return '';
  final pairs = <String, String>{};
  for (final part in cleaned.split(';')) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) continue;
    final eq = trimmed.indexOf('=');
    if (eq <= 0) continue;
    final key = trimmed.substring(0, eq).trim();
    final value = trimmed.substring(eq + 1).trim();
    if (key.isEmpty || value.isEmpty) continue;
    pairs[key] = value;
  }
  if (pairs.isEmpty) return '';
  const preferredOrder = [
    'UID',
    'CID',
    'SEID',
    'KID',
    'USERSESSIONID',
    'acw_tc',
  ];
  final ordered = <String>[];
  final seen = <String>{};
  for (final key in preferredOrder) {
    final val = pairs[key];
    if (val != null && val.isNotEmpty) {
      ordered.add('$key=$val');
      seen.add(key);
    }
  }
  for (final entry in pairs.entries) {
    if (seen.add(entry.key)) {
      ordered.add('${entry.key}=${entry.value}');
    }
  }
  return ordered.join('; ');
}

/// Returns true if the cookie contains the minimum required 115 keys (`UID`,
/// `CID`, `SEID`).
bool hasRequired115CookieKeys(String raw) {
  final norm = normalize115Cookie(raw);
  if (norm.isEmpty) return false;
  final keys = <String>{};
  for (final part in norm.split(';')) {
    final eq = part.indexOf('=');
    if (eq > 0) keys.add(part.substring(0, eq).trim().toUpperCase());
  }
  return keys.contains('UID') && keys.contains('CID') && keys.contains('SEID');
}

/// Extracts numeric user ID from `UID=<digits>_...`.
String extract115UidFromCookie(String raw) {
  final m = RegExp(r'(?:^|;\s*)UID=(\d+)', caseSensitive: false).firstMatch(raw);
  return m?.group(1) ?? '';
}

/// Extracts the 115 terminal/channel code from `UID=<digits>_<CODE>_<ts>`
/// (e.g. `R2` = Alipay mini, `R1` = WeChat mini, `I1` = TV, `A1` = Web).
String extract115TerminalCode(String raw) {
  final m = RegExp(
    r'(?:^|;\s*)UID=\d+_([A-Za-z0-9]+)_',
    caseSensitive: false,
  ).firstMatch(raw);
  return (m?.group(1) ?? '').toUpperCase();
}

/// Human-readable Chinese terminal label parsed from a 115 Cookie's `UID`.
/// Returns `null` when the cookie does not carry a recognized terminal code.
String? extract115TerminalLabel(String raw) {
  final code = extract115TerminalCode(raw);
  if (code.isEmpty) return null;
  return switch (code) {
    'R2' => '支付宝小程序',
    'R1' => '微信小程序',
    'I1' => '电视端',
    'A1' => '网页端',
    'B1' => '115 浏览器',
    'D1' => 'Android 端',
    'D3' => 'Android 兼容端',
    'F1' => 'iOS 端',
    'H1' => 'iPad 端',
    'P1' => 'Windows 客户端',
    'M1' => 'macOS 客户端',
    'O1' => 'Linux 客户端',
    _ => '终端 $code',
  };
}

/// Maps a cookie's `UID` terminal code to [Native115AppType] if it matches one
/// of our built-in QR login terminals.
Native115AppType? detect115AppTypeFromCookie(String raw) {
  return switch (extract115TerminalCode(raw)) {
    'R2' => Native115AppType.alipayMini,
    'R1' => Native115AppType.wechatMini,
    'I1' => Native115AppType.tv,
    'D3' => Native115AppType.qandroid,
    _ => null,
  };
}

/// Global single-channel conservative rate limiter + automatic risk-control
/// circuit breaker for all 115 non-open API calls.
///
/// Design guardrails:
/// - Strict serial queue (concurrency = 1) to prevent WAF `405` bursts.
/// - Minimum 1200ms + 150~350ms jitter between standard API calls (~0.65 QPS).
/// - Minimum 2500ms + 200~400ms jitter between offline task submissions.
/// - Immediate 15-minute cooldown circuit breaker on HTTP 405 / 429 / errno 911
///   / captcha responses so the client never hammers 115 into a longer ban.
class Native115RateLimiter extends ChangeNotifier {
  Native115RateLimiter({this.isSingleton = false});

  static final Native115RateLimiter instance = Native115RateLimiter(
    isSingleton: true,
  );

  static const int kStandardMinGapMs = 1200;
  static const int kOfflineSubmitMinGapMs = 2500;
  static const Duration kDefaultCooldown = Duration(minutes: 15);

  final bool isSingleton;
  final Random _rng = Random();
  Future<void> _queue = Future<void>.value();
  DateTime? _lastRequestAt;
  DateTime? _cooldownUntil;
  String? _cooldownReason;
  bool _testingBypassDelay = false;

  DateTime? get cooldownUntil => _cooldownUntil;
  String? get cooldownReason => _cooldownReason;

  bool get isCoolingDown =>
      _cooldownUntil != null && DateTime.now().isBefore(_cooldownUntil!);

  Duration get remainingCooldown {
    final until = _cooldownUntil;
    if (until == null) return Duration.zero;
    final diff = until.difference(DateTime.now());
    return diff.isNegative ? Duration.zero : diff;
  }

  @visibleForTesting
  void setTestingBypassDelay(bool bypass) {
    _testingBypassDelay = bypass;
  }

  void triggerCooldown(String reason, {Duration duration = kDefaultCooldown}) {
    _cooldownUntil = DateTime.now().add(duration);
    _cooldownReason = reason;
    notifyListeners();
  }

  void clearCooldown() {
    if (_cooldownUntil == null && _cooldownReason == null) return;
    _cooldownUntil = null;
    _cooldownReason = null;
    notifyListeners();
  }

  Future<T> schedule<T>(
    Future<T> Function() action, {
    int minGapMs = kStandardMinGapMs,
    int jitterMaxMs = 200,
  }) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        if (isCoolingDown) {
          final rem = remainingCooldown;
          final mins = (rem.inSeconds / 60).ceil().clamp(1, 60);
          throw Native115RiskCooldownException(
            '115 已触发风控保护熔断（${_cooldownReason ?? '频率限制'}），'
            '为保护账号安全已暂停请求，剩余约 $mins 分钟（可在设置中手动解除）',
            cooldownUntil: _cooldownUntil!,
          );
        }
        if (!_testingBypassDelay && _lastRequestAt != null) {
          final jitter = jitterMaxMs > 0 ? 150 + _rng.nextInt(jitterMaxMs + 1) : 0;
          final targetGap = Duration(milliseconds: minGapMs + jitter);
          final elapsed = DateTime.now().difference(_lastRequestAt!);
          if (elapsed < targetGap) {
            await Future<void>.delayed(targetGap - elapsed);
          }
        }
        _lastRequestAt = DateTime.now();
        final result = await action();
        if (!completer.isCompleted) completer.complete(result);
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }
}

int? _tryParse115Int(Object? v) {
  if (v is num) return v.toInt();
  if (v is String) {
    final s = v.trim();
    if (s.isEmpty) return null;
    return int.tryParse(s) ?? double.tryParse(s)?.toInt();
  }
  return null;
}

double? _tryParse115Double(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) {
    final s = v.trim();
    if (s.isEmpty) return null;
    return double.tryParse(s);
  }
  return null;
}

/// Checks HTTP status / raw response text / decoded JSON for 115 risk-control
/// (`405`, `429`, `911`, captcha) or session expiry (`990001`, `99`).
/// Throws [Native115RiskCooldownException] or [Native115AuthExpiredException]
/// when matched.
@visibleForTesting
void detect115RiskOrAuthError({
  required int statusCode,
  required String rawBody,
  Map<String, dynamic>? decoded,
  Native115RateLimiter? limiter,
}) {
  final effectiveLimiter = limiter ?? Native115RateLimiter.instance;
  final lowerBody = rawBody.toLowerCase();

  if (statusCode == 405 ||
      statusCode == 429 ||
      rawBody.contains('安全威胁') ||
      rawBody.contains('访问被阻断')) {
    const reason = '触发 115 安全风控拦截 (HTTP 405/429)';
    effectiveLimiter.triggerCooldown(reason);
    throw Native115RiskCooldownException(
      '$reason，已自动暂停 115 请求 15 分钟保护账号',
      cooldownUntil:
          effectiveLimiter.cooldownUntil ??
          DateTime.now().add(Native115RateLimiter.kDefaultCooldown),
      statusCode: statusCode,
    );
  }

  if (decoded == null) return;

  final errno =
      _tryParse115Int(decoded['errno']) ??
      _tryParse115Int(decoded['errNo']) ??
      _tryParse115Int(decoded['errcode']) ??
      0;
  final errText =
      (decoded['error'] ?? decoded['error_msg'] ?? decoded['msg'] ?? '')
          .toString()
          .trim();
  final lowerErr = errText.toLowerCase();

  if (errno == 990001 ||
      errno == 99 ||
      lowerErr.contains('not login') ||
      errText.contains('重新登录') ||
      errText.contains('未登录')) {
    throw Native115AuthExpiredException(
      '115 登录状态已失效（可能同端被挤下线或代理 IP 跳变），请重新扫码登录',
      statusCode: statusCode,
    );
  }

  if (errno == 911 ||
      errno == 405 ||
      errText.contains('验证码') ||
      errText.contains('验证账号') ||
      errText.contains('操作频繁') ||
      errText.contains('访问上限') ||
      lowerBody.contains('captcha')) {
    final reason = errText.isNotEmpty ? errText : '频率过高 (errno $errno)';
    effectiveLimiter.triggerCooldown(reason);
    throw Native115RiskCooldownException(
      '115 触发风控限制（$reason），已自动熔断暂停 15 分钟保护账号',
      cooldownUntil:
          effectiveLimiter.cooldownUntil ??
          DateTime.now().add(Native115RateLimiter.kDefaultCooldown),
      statusCode: statusCode,
    );
  }
}

/// Builds a `cloud115:///...` URI for a library folder.
String buildCloud115FolderUri(String cloudPath) =>
    'cloud115://${MagnetOfflineConfig.normalizeCloudPath(cloudPath)}';

/// Builds a `cloud115:///...?pc=...&fid=...` URI for a playable cloud file.
String buildCloud115FileUri(
  String cloudPath, {
  required String pickCode,
  String fileId = '',
}) {
  final norm = MagnetOfflineConfig.normalizeCloudPath(cloudPath);
  final buf = StringBuffer('cloud115://')
    ..write(norm)
    ..write('?pc=')
    ..write(Uri.encodeQueryComponent(pickCode));
  if (fileId.isNotEmpty) {
    buf
      ..write('&fid=')
      ..write(Uri.encodeQueryComponent(fileId));
  }
  return buf.toString();
}

/// Parses either a `cloud115:///...` URI or a plain `/...` cloud path.
({String cloudPath, String pickCode, String fileId}) parseCloud115Uri(
  String rawUri,
) {
  final trimmed = rawUri.trim();
  if (trimmed.isEmpty) {
    return (cloudPath: '/', pickCode: '', fileId: '');
  }
  if (!trimmed.toLowerCase().startsWith('cloud115://')) {
    return (
      cloudPath: MagnetOfflineConfig.normalizeCloudPath(trimmed),
      pickCode: '',
      fileId: '',
    );
  }
  var rest = trimmed.substring('cloud115://'.length);
  var query = '';
  final qIdx = rest.indexOf('?');
  if (qIdx >= 0) {
    query = rest.substring(qIdx + 1);
    rest = rest.substring(0, qIdx);
  }
  final decodedSegs = rest
      .split('/')
      .where((s) => s.isNotEmpty)
      .map((s) {
        try {
          return Uri.decodeComponent(s);
        } catch (_) {
          return s;
        }
      })
      .toList();
  final cloudPath = decodedSegs.isEmpty ? '/' : '/${decodedSegs.join('/')}';
  var pickCode = '';
  var fileId = '';
  if (query.isNotEmpty) {
    final params = Uri.splitQueryString(query);
    pickCode = (params['pc'] ?? '').trim();
    fileId = (params['fid'] ?? '').trim();
  }
  return (cloudPath: cloudPath, pickCode: pickCode, fileId: fileId);
}

// ---------------------------------------------------------------------------
// Pure-Dart m115 hybrid cipher (matching SheltonZhu/115driver pkg/crypto/m115)
// ---------------------------------------------------------------------------

final BigInt _m115RsaN = BigInt.parse(
  '8686980c0f5a24c4b9d43020cd2c22703ff3f450756529058b1cf88f09b86021'
  '36477198a6e2683149659bd122c33592fdb5ad47944ad1ea4d36c6b172aad633'
  '8c3bb6ac6227502d010993ac967d1aef00f0c8e038de2e4d3bc2ec368af2e9f1'
  '0a6f1eda4f7262f136420c07c331b871bf139f74f3010e3c4fe57df3afb71683',
  radix: 16,
);
final BigInt _m115RsaE = BigInt.from(0x10001);
final int _m115KeyLen = _m115RsaN.bitLength ~/ 8; // 128 bytes

const List<int> _m115XorKeySeed = [
  0xf0, 0xe5, 0x69, 0xae, 0xbf, 0xdc, 0xbf, 0x8a,
  0x1a, 0x45, 0xe8, 0xbe, 0x7d, 0xa6, 0x73, 0xb8,
  0xde, 0x8f, 0xe7, 0xc4, 0x45, 0xda, 0x86, 0xc4,
  0x9b, 0x64, 0x8b, 0x14, 0x6a, 0xb4, 0xf1, 0xaa,
  0x38, 0x01, 0x35, 0x9e, 0x26, 0x69, 0x2c, 0x86,
  0x00, 0x6b, 0x4f, 0xa5, 0x36, 0x34, 0x62, 0xa6,
  0x2a, 0x96, 0x68, 0x18, 0xf2, 0x4a, 0xfd, 0xbd,
  0x6b, 0x97, 0x8f, 0x4d, 0x8f, 0x89, 0x13, 0xb7,
  0x6c, 0x8e, 0x93, 0xed, 0x0e, 0x0d, 0x48, 0x3e,
  0xd7, 0x2f, 0x88, 0xd8, 0xfe, 0xfe, 0x7e, 0x86,
  0x50, 0x95, 0x4f, 0xd1, 0xeb, 0x83, 0x26, 0x34,
  0xdb, 0x66, 0x7b, 0x9c, 0x7e, 0x9d, 0x7a, 0x81,
  0x32, 0xea, 0xb6, 0x33, 0xde, 0x3a, 0xa9, 0x59,
  0x34, 0x66, 0x3b, 0xaa, 0xba, 0x81, 0x60, 0x48,
  0xb9, 0xd5, 0x81, 0x9c, 0xf8, 0x6c, 0x84, 0x77,
  0xff, 0x54, 0x78, 0x26, 0x5f, 0xbe, 0xe8, 0x1e,
  0x36, 0x9f, 0x34, 0x80, 0x5c, 0x45, 0x2c, 0x9b,
  0x76, 0xd5, 0x1b, 0x8f, 0xcc, 0xc3, 0xb8, 0xf5,
];

const List<int> _m115XorClientKey = [
  0x78, 0x06, 0xad, 0x4c, 0x33, 0x86, 0x5d, 0x18,
  0x4c, 0x01, 0x3f, 0x46,
];

Uint8List m115GenerateKey() {
  final rng = Random.secure();
  return Uint8List.fromList(List<int>.generate(16, (_) => rng.nextInt(256)));
}

Uint8List _m115XorDeriveKey(List<int> seed, int size) {
  final key = Uint8List(size);
  for (var i = 0; i < size; i++) {
    key[i] = ((seed[i] + _m115XorKeySeed[size * i]) & 0xff) ^
        _m115XorKeySeed[size * (size - i - 1)];
  }
  return key;
}

void _m115XorTransform(Uint8List data, Uint8List key) {
  final dataSize = data.length;
  final keySize = key.length;
  final mod = dataSize % 4;
  for (var i = 0; i < mod; i++) {
    data[i] ^= key[i % keySize];
  }
  for (var i = mod; i < dataSize; i++) {
    data[i] ^= key[(i - mod) % keySize];
  }
}

void _m115ReverseInPlace(Uint8List data) {
  for (var i = 0, j = data.length - 1; i < j; i++, j--) {
    final tmp = data[i];
    data[i] = data[j];
    data[j] = tmp;
  }
}

BigInt _bytesToBigInt(Uint8List bytes) {
  var result = BigInt.zero;
  for (final b in bytes) {
    result = (result << 8) | BigInt.from(b);
  }
  return result;
}

Uint8List _bigIntToBytes(BigInt value, {int? fixedLength}) {
  if (value == BigInt.zero) {
    return fixedLength != null ? Uint8List(fixedLength) : Uint8List(1);
  }
  var hex = value.toRadixString(16);
  if (hex.length.isOdd) hex = '0$hex';
  final rawLen = hex.length ~/ 2;
  final outLen = fixedLength ?? rawLen;
  final out = Uint8List(outLen);
  final offset = outLen - rawLen;
  for (var i = 0; i < rawLen; i++) {
    final byteVal = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    if (offset + i >= 0) {
      out[offset + i] = byteVal;
    }
  }
  return out;
}

Uint8List _m115RsaEncrypt(Uint8List input) {
  final rng = Random.secure();
  final maxSlice = _m115KeyLen - 11;
  final out = BytesBuilder(copy: false);
  for (var off = 0; off < input.length; off += maxSlice) {
    final end = (off + maxSlice).clamp(0, input.length);
    final chunk = input.sublist(off, end);
    final padLen = _m115KeyLen - chunk.length - 3;
    final block = Uint8List(_m115KeyLen);
    block[0] = 0;
    block[1] = 2;
    for (var i = 0; i < padLen; i++) {
      block[2 + i] = (rng.nextInt(256) % 0xff) + 1;
    }
    block[padLen + 2] = 0;
    block.setRange(padLen + 3, _m115KeyLen, chunk);
    final enc = _bytesToBigInt(block).modPow(_m115RsaE, _m115RsaN);
    out.add(_bigIntToBytes(enc, fixedLength: _m115KeyLen));
  }
  return out.takeBytes();
}

Uint8List _m115RsaDecrypt(Uint8List input) {
  final out = BytesBuilder(copy: false);
  for (var off = 0; off < input.length; off += _m115KeyLen) {
    final end = (off + _m115KeyLen).clamp(0, input.length);
    final chunk = input.sublist(off, end);
    final dec = _bytesToBigInt(chunk).modPow(_m115RsaE, _m115RsaN);
    final bytes = _bigIntToBytes(dec);
    final sepIdx = bytes.indexOf(0, 1);
    if (sepIdx >= 0 && sepIdx + 1 < bytes.length) {
      out.add(bytes.sublist(sepIdx + 1));
    }
  }
  return out.takeBytes();
}

/// Encrypts a plaintext payload using 115's `m115` scheme.
String m115Encode(Uint8List input, Uint8List key) {
  final buf = Uint8List(16 + input.length);
  buf.setRange(0, 16, key);
  final body = Uint8List.fromList(input);
  _m115XorTransform(body, _m115XorDeriveKey(key, 4));
  _m115ReverseInPlace(body);
  _m115XorTransform(body, Uint8List.fromList(_m115XorClientKey));
  buf.setRange(16, buf.length, body);
  return base64.encode(_m115RsaEncrypt(buf));
}

/// Decrypts a Base64 `m115`-encrypted response payload.
Uint8List m115Decode(String base64Input, Uint8List key) {
  final raw = _m115RsaDecrypt(base64.decode(base64Input));
  if (raw.length < 16) {
    throw const CloudOfflineException('115 直链解密失败：密文长度异常');
  }
  final body = Uint8List.fromList(raw.sublist(16));
  _m115XorTransform(body, _m115XorDeriveKey(raw.sublist(0, 16), 12));
  _m115ReverseInPlace(body);
  _m115XorTransform(body, _m115XorDeriveKey(key, 4));
  return body;
}

class Native115DownloadLink {
  const Native115DownloadLink({
    required this.url,
    required this.cookie,
    required this.userAgent,
    required this.fileName,
    required this.fileSize,
    required this.fetchedAt,
  });

  final String url;
  final String cookie;
  final String userAgent;
  final String fileName;
  final int fileSize;
  final DateTime fetchedAt;
}

/// Parses `webapi.115.com/files` or `aps.115.com/natsort/files.php` `data` rows
/// into [CloudFileEntry] objects.
@visibleForTesting
List<CloudFileEntry> parse115FileEntries(
  List<dynamic> rawRows, {
  required String parentPath,
}) {
  final normParent = MagnetOfflineConfig.normalizeCloudPath(parentPath);
  final out = <CloudFileEntry>[];
  for (final raw in rawRows) {
    if (raw is! Map) continue;
    final name = (raw['n'] ?? '').toString().trim();
    if (name.isEmpty) continue;
    final fid = (raw['fid'] ?? '').toString().trim();
    final cid = (raw['cid'] ?? '').toString().trim();
    // In 115's schema: files have a non-empty `fid` (and `cid` is parent cid);
    // folders have no `fid` and `cid` is the folder's own ID.
    final isDir = fid.isEmpty;
    final id = isDir ? cid : fid;
    if (id.isEmpty) continue;
    final size = _tryParse115Int(raw['s']) ?? 0;
    final pickCode = (raw['pc'] ?? '').toString().trim();
    final modifiedAt = int.tryParse((raw['te'] ?? raw['t'] ?? '').toString()) ?? 0;
    final fullPath = normParent == '/' ? '/$name' : '$normParent/$name';
    out.add(
      CloudFileEntry(
        id: id,
        name: name,
        fullPath: fullPath,
        size: size,
        isDirectory: isDir,
        canOfflineDownload: isDir,
        pickCode: pickCode,
        modifiedAt: modifiedAt,
      ),
    );
  }
  out.sort((a, b) {
    if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return out;
}

/// Parses `115.com/web/lixian/?ct=lixian&ac=task_lists` JSON payload into
/// [CloudOfflineListResult].
@visibleForTesting
CloudOfflineListResult parse115OfflineTaskList(Map<String, dynamic> decoded) {
  final rawTasks = decoded['tasks'] as List? ?? const [];
  final tasks = <CloudOfflineTask>[];
  for (final raw in rawTasks) {
    if (raw is! Map) continue;
    final statusCode = _tryParse115Int(raw['status']) ?? 0;
    final status = switch (statusCode) {
      2 => CloudOfflineTaskStatus.finished,
      1 => CloudOfflineTaskStatus.downloading,
      0 => CloudOfflineTaskStatus.init,
      -1 => CloudOfflineTaskStatus.error,
      _ => CloudOfflineTaskStatus.unknown,
    };
    final percent =
        _tryParse115Double(raw['percentDone']) ??
        _tryParse115Double(raw['display_percent']) ??
        (status == CloudOfflineTaskStatus.finished ? 100.0 : 0.0);
    tasks.add(
      CloudOfflineTask(
        name: (raw['name'] ?? '').toString(),
        size: _tryParse115Int(raw['size']) ?? 0,
        url: (raw['url'] ?? '').toString(),
        status: status,
        infoHash: (raw['info_hash'] ?? '').toString().toLowerCase(),
        percentDone: percent,
        fileId: (raw['file_id'] ?? '').toString(),
        parentId: (raw['wp_path_id'] ?? '').toString(),
        peers: _tryParse115Int(raw['peers']) ?? 0,
      ),
    );
  }
  final quotaRem = _tryParse115Int(decoded['quota']);
  final quotaTot = _tryParse115Int(decoded['total']);
  final quota = (quotaRem != null && quotaTot != null)
      ? CloudOfflineQuota(remaining: quotaRem, total: quotaTot)
      : null;
  return CloudOfflineListResult(tasks: tasks, quota: quota);
}

/// QR login helper for 115 (unauthenticated passport/qrcode endpoints).
class Native115QrAuth {
  static const Duration _timeout = Duration(seconds: 15);

  static Future<Native115QrSession> start(Native115AppType appType) async {
    final uri = Uri.parse(
      'https://qrcodeapi.115.com/api/1.0/${appType.id}/1.0/token/',
    );
    final decoded = await _getJson(uri);
    final data = decoded['data'];
    if (decoded['state'] != 1 || data is! Map) {
      throw CloudOfflineException(
        '获取 115 登录二维码失败：${decoded['message'] ?? '接口返回异常'}',
      );
    }
    final uid = (data['uid'] ?? '').toString().trim();
    final time = _tryParse115Int(data['time']) ?? 0;
    final sign = (data['sign'] ?? '').toString().trim();
    final qrContent = (data['qrcode'] ?? '').toString().trim();
    if (uid.isEmpty || sign.isEmpty) {
      throw const CloudOfflineException('获取 115 登录二维码失败：缺少 uid/sign');
    }
    return Native115QrSession(
      appType: appType,
      uid: uid,
      time: time,
      sign: sign,
      qrContent: qrContent,
      qrImageUrl:
          'https://qrcodeapi.115.com/api/1.0/${appType.id}/1.0/qrcode?uid=${Uri.encodeQueryComponent(uid)}',
    );
  }

  static Future<Uint8List> fetchQrImageBytes(Native115QrSession session) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final req = await client
          .getUrl(Uri.parse(session.qrImageUrl))
          .timeout(_timeout);
      req.headers.set(HttpHeaders.userAgentHeader, kNative115UserAgent);
      final resp = await req.close().timeout(_timeout);
      if (resp.statusCode != 200) {
        await resp.drain<void>();
        throw CloudOfflineException('加载二维码图片失败 (HTTP ${resp.statusCode})');
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  static Future<Native115QrPollResult> poll(Native115QrSession session) async {
    final uri = Uri.https('qrcodeapi.115.com', '/get/status/', {
      'uid': session.uid,
      'time': '${session.time}',
      'sign': session.sign,
      '_': '${DateTime.now().millisecondsSinceEpoch}',
    });
    final decoded = await _getJson(uri, timeout: const Duration(seconds: 35));
    final code = _tryParse115Int(decoded['code']) ?? 0;
    final msg = (decoded['message'] ?? '').toString().trim();
    if (code == 40199002 || msg.contains('过期') || msg.contains('失效')) {
      return const Native115QrPollResult(
        state: Native115QrPollState.expired,
        message: '二维码已过期，请刷新重试',
      );
    }
    final data = decoded['data'];
    if (data is! Map) {
      return Native115QrPollResult(
        state: Native115QrPollState.waiting,
        message: msg,
      );
    }
    final status = _tryParse115Int(data['status']) ?? 0;
    final statusMsg = (data['msg'] ?? msg).toString().trim();
    return switch (status) {
      1 => Native115QrPollResult(
        state: Native115QrPollState.scanned,
        message: statusMsg.isEmpty ? '已扫码，请在手机 115 App 中点击确认登录' : statusMsg,
      ),
      2 => const Native115QrPollResult(
        state: Native115QrPollState.confirmed,
        message: '已确认登录，正在换取会话…',
      ),
      -1 => const Native115QrPollResult(
        state: Native115QrPollState.expired,
        message: '二维码已过期，请刷新重试',
      ),
      -2 => const Native115QrPollResult(
        state: Native115QrPollState.cancelled,
        message: '已取消扫码登录',
      ),
      _ => Native115QrPollResult(
        state: Native115QrPollState.waiting,
        message: statusMsg,
      ),
    };
  }

  static Future<Native115LoginResult> exchangeCookie(
    Native115QrSession session,
  ) async {
    final uri = Uri.parse(
      'https://passportapi.115.com/app/1.0/${session.appType.id}/1.0/login/qrcode/',
    );
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final form =
          'account=${Uri.encodeQueryComponent(session.uid)}'
          '&app=${Uri.encodeQueryComponent(session.appType.id)}';
      final bodyBytes = utf8.encode(form);
      final req = await client.postUrl(uri).timeout(_timeout);
      req.headers.set(HttpHeaders.userAgentHeader, kNative115UserAgent);
      req.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
        charset: 'utf-8',
      );
      req.contentLength = bodyBytes.length;
      req.add(bodyBytes);
      final resp = await req.close().timeout(_timeout);
      final text = await utf8.decoder.bind(resp).join().timeout(_timeout);
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw const CloudOfflineException('115 登录返回格式异常');
      }
      final stateVal = decoded['state'];
      if (stateVal != 1 && stateVal != true) {
        throw CloudOfflineException(
          '115 换取登录凭证失败：${decoded['message'] ?? decoded['error'] ?? text}',
        );
      }

      final cookieParts = <String, String>{};
      for (final c in resp.cookies) {
        if (c.name.isNotEmpty && c.value.isNotEmpty) {
          cookieParts[c.name] = c.value;
        }
      }
      final data = decoded['data'];
      var userId = '';
      var userName = '';
      if (data is Map) {
        userId = (data['user_id'] ?? '').toString().trim();
        userName = (data['user_name'] ?? '').toString().trim();
        final jsonCookie = data['cookie'];
        if (jsonCookie is Map) {
          for (final entry in jsonCookie.entries) {
            final k = entry.key.toString().trim();
            final v = entry.value?.toString().trim() ?? '';
            if (k.isNotEmpty && v.isNotEmpty) {
              cookieParts[k] = v;
            }
          }
        }
      }

      final joined = cookieParts.entries
          .map((e) => '${e.key}=${e.value}')
          .join('; ');
      final normalized = normalize115Cookie(joined);
      if (!hasRequired115CookieKeys(normalized)) {
        throw const CloudOfflineException(
          '115 登录成功但未返回完整的 UID/CID/SEID 凭据，请换用其它终端重试',
        );
      }
      if (userId.isEmpty) {
        userId = extract115UidFromCookie(normalized);
      }
      if (userName.isEmpty) userName = userId;
      return Native115LoginResult(
        cookie: normalized,
        userId: userId,
        userName: userName,
        appType: session.appType,
      );
    } finally {
      client.close(force: true);
    }
  }

  static Future<Map<String, dynamic>> _getJson(
    Uri uri, {
    Duration timeout = _timeout,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.userAgentHeader, kNative115UserAgent);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final resp = await req.close().timeout(timeout);
      final text = await utf8.decoder.bind(resp).join().timeout(timeout);
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw const CloudOfflineException('115 扫码接口返回格式异常');
      }
      return decoded;
    } finally {
      client.close(force: true);
    }
  }
}

enum _Native115DownloadEndpoint { chrome, android, web }

/// Native direct 115 Cloud client implementing [CloudOfflineClient].
///
/// Key guarantees:
/// - Zero external servers (no CloudDrive2 / OpenList required).
/// - All calls pass through [Native115RateLimiter] (serial concurrency=1,
///   conservative pacing, automatic 15-minute cooldown on 405/911/captcha).
/// - 10-minute in-memory path->cid and directory listing cache to minimize API
///   calls.
/// - Single-call folder deletion via `webapi.115.com/rb/delete` (moves entire
///   folder to recycle bin in 1 HTTP request, never recursive file-by-file).
class Native115Client implements CloudOfflineClient {
  Native115Client({required String cookie, Native115RateLimiter? limiter})
    : _cookie = normalize115Cookie(cookie),
      _limiter = limiter ?? Native115RateLimiter.instance;

  final String _cookie;
  final Native115RateLimiter _limiter;

  static const Duration _timeout = Duration(seconds: 20);
  static const Duration _cacheTtl = Duration(minutes: 30);
  static const Duration _offlineSignTtl = Duration(minutes: 4);
  static const Duration _downUrlCacheTtl = Duration(minutes: 45);

  // Shared across short-lived Native115Client instances for the same cookie so
  // directory picker, organizer, and deleter don't redundantly re-query 115.
  static String _cacheOwnerUid = '';
  static _Native115DownloadEndpoint _preferredDownloadEndpoint =
      _Native115DownloadEndpoint.android;
  static bool _preferredEndpointLoaded = false;
  static final Map<String, ({String cid, DateTime savedAt})> _pathCidCache = {};
  static final Map<String, ({List<CloudFileEntry> entries, DateTime savedAt})>
  _dirCache = {};
  static final Map<String, Native115DownloadLink> _downUrlCache = {};
  static ({String sign, int time, String uid, DateTime savedAt})?
  _offlineSignCache;

  void _ensureCacheOwner() {
    final uid = extract115UidFromCookie(_cookie);
    if (uid != _cacheOwnerUid) {
      _cacheOwnerUid = uid;
      _preferredDownloadEndpoint = _Native115DownloadEndpoint.android;
      _preferredEndpointLoaded = false;
      _pathCidCache.clear();
      _dirCache.clear();
      _downUrlCache.clear();
      _offlineSignCache = null;
    }
  }

  static void invalidateDirCacheForPaths(Iterable<String> rawPaths) {
    for (final raw in rawPaths) {
      final norm = MagnetOfflineConfig.normalizeCloudPath(raw);
      if (norm.isEmpty) continue;
      final lower = norm.toLowerCase();
      final prefix = norm == '/' ? '/' : '$lower/';
      _dirCache.removeWhere(
        (k, _) => k.toLowerCase() == lower || k.toLowerCase().startsWith(prefix),
      );
      _pathCidCache.removeWhere(
        (k, _) => k.toLowerCase() == lower || k.toLowerCase().startsWith(prefix),
      );
      // Also invalidate every ancestor directory so parent listings refresh.
      var cur = norm;
      while (cur != '/') {
        final idx = cur.lastIndexOf('/');
        cur = idx <= 0 ? '/' : cur.substring(0, idx);
        final curLower = cur.toLowerCase();
        _dirCache.removeWhere((k, _) => k.toLowerCase() == curLower);
      }
    }
  }

  static void clearAllCaches() {
    _preferredDownloadEndpoint = _Native115DownloadEndpoint.android;
    _preferredEndpointLoaded = false;
    _pathCidCache.clear();
    _dirCache.clear();
    _downUrlCache.clear();
    _offlineSignCache = null;
  }

  Future<void> _ensurePreferredEndpointLoaded() async {
    if (_preferredEndpointLoaded) return;
    _preferredEndpointLoaded = true;
    final uid = extract115UidFromCookie(_cookie);
    if (uid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString('native_115_pref_dl_ep_v2_$uid');
      for (final ep in _Native115DownloadEndpoint.values) {
        if (ep.name == saved) {
          _preferredDownloadEndpoint = ep;
          break;
        }
      }
    } catch (_) {}
  }

  Future<void> _savePreferredEndpoint(_Native115DownloadEndpoint ep) async {
    _preferredDownloadEndpoint = ep;
    final uid = extract115UidFromCookie(_cookie);
    if (uid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('native_115_pref_dl_ep_v2_$uid', ep.name);
    } catch (_) {}
  }

  /// Returns a fresh in-memory cached directory listing if available without
  /// issuing any network call.
  static List<CloudFileEntry>? peekCachedDir(String path, String cookie) {
    final uid = extract115UidFromCookie(cookie);
    if (uid.isEmpty || uid != _cacheOwnerUid) return null;
    final norm = MagnetOfflineConfig.normalizeCloudPath(path);
    final cached = _dirCache[norm];
    if (cached != null &&
        DateTime.now().difference(cached.savedAt) < _cacheTtl) {
      return List<CloudFileEntry>.of(cached.entries);
    }
    return null;
  }

  void invalidateDownloadUrlCache(String pickCode) {
    _downUrlCache.remove(pickCode.trim());
  }

  void _invalidatePathCache(String path) {
    final norm = MagnetOfflineConfig.normalizeCloudPath(path);
    _dirCache.remove(norm);
    _pathCidCache.removeWhere(
      (k, _) => k == norm || k.startsWith(norm == '/' ? '/' : '$norm/'),
    );
    _dirCache.removeWhere(
      (k, _) => k == norm || k.startsWith(norm == '/' ? '/' : '$norm/'),
    );
  }

  String _requireCookie() {
    if (!hasRequired115CookieKeys(_cookie)) {
      throw const Native115AuthExpiredException('尚未登录 115 网盘，请先扫码登录');
    }
    return _cookie;
  }

  String _parentPathOf(String fullPath) {
    final norm = MagnetOfflineConfig.normalizeCloudPath(fullPath);
    final idx = norm.lastIndexOf('/');
    if (idx <= 0) return '/';
    return norm.substring(0, idx);
  }

  String _baseNameOf(String fullPath) {
    final norm = MagnetOfflineConfig.normalizeCloudPath(fullPath);
    final idx = norm.lastIndexOf('/');
    return idx < 0 ? norm : norm.substring(idx + 1);
  }

  Future<Map<String, dynamic>> _requestJson(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? formBody,
    int minGapMs = Native115RateLimiter.kStandardMinGapMs,
    int jitterMaxMs = 200,
  }) async {
    final cookie = _requireCookie();
    _ensureCacheOwner();
    return _limiter.schedule(
      () async {
        final client = HttpClient()..connectionTimeout = _timeout;
        try {
          final req = (method == 'POST')
              ? await client.postUrl(uri).timeout(_timeout)
              : await client.getUrl(uri).timeout(_timeout);
          req.headers.set(HttpHeaders.userAgentHeader, kNative115UserAgent);
          req.headers.set(HttpHeaders.cookieHeader, cookie);
          req.headers.set(
            HttpHeaders.acceptHeader,
            'application/json, text/javascript, */*; q=0.01',
          );
          req.headers.set(HttpHeaders.refererHeader, 'https://115.com/');
          if (formBody != null) {
            final encoded = formBody.entries
                .map(
                  (e) =>
                      '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
                )
                .join('&');
            final bytes = utf8.encode(encoded);
            req.headers.contentType = ContentType(
              'application',
              'x-www-form-urlencoded',
              charset: 'utf-8',
            );
            req.contentLength = bytes.length;
            req.add(bytes);
          }
          final resp = await req.close().timeout(_timeout);
          final text = await utf8.decoder.bind(resp).join().timeout(_timeout);
          Map<String, dynamic>? decoded;
          try {
            final parsed = jsonDecode(text);
            if (parsed is Map<String, dynamic>) decoded = parsed;
          } catch (_) {}

          detect115RiskOrAuthError(
            statusCode: resp.statusCode,
            rawBody: text,
            decoded: decoded,
            limiter: _limiter,
          );

          if (resp.statusCode < 200 || resp.statusCode >= 300) {
            throw CloudOfflineException(
              '115 接口请求失败 (HTTP ${resp.statusCode})',
              statusCode: resp.statusCode,
            );
          }
          if (decoded == null) {
            throw const CloudOfflineException('115 返回数据格式异常');
          }
          return decoded;
        } on SocketException catch (e) {
          throw CloudOfflineException('无法连接 115 服务器：${e.message}');
        } on TimeoutException {
          throw const CloudOfflineException('连接 115 服务器超时，请检查网络');
        } finally {
          client.close(force: true);
        }
      },
      minGapMs: minGapMs,
      jitterMaxMs: jitterMaxMs,
    );
  }

  Future<({String sign, int time, String uid})> _getOfflineAuth({
    bool forceRefresh = false,
  }) async {
    _ensureCacheOwner();
    final cached = _offlineSignCache;
    if (!forceRefresh &&
        cached != null &&
        DateTime.now().difference(cached.savedAt) < _offlineSignTtl) {
      return (sign: cached.sign, time: cached.time, uid: cached.uid);
    }
    final uri = Uri.https('115.com', '/', {
      'ct': 'offline',
      'ac': 'space',
      '_': '${DateTime.now().millisecondsSinceEpoch}',
    });
    final decoded = await _requestJson(uri);
    final sign = (decoded['sign'] ?? '').toString().trim();
    final time = _tryParse115Int(decoded['time']) ?? 0;
    if (decoded['state'] != true || sign.isEmpty || time <= 0) {
      throw CloudOfflineException(
        '获取 115 离线签名失败：${decoded['error'] ?? decoded['msg'] ?? '请检查登录状态'}',
      );
    }
    var uid = extract115UidFromCookie(_cookie);
    if (uid.isEmpty) {
      final info = await fetchAccountInfo();
      uid = info.userId;
    }
    _offlineSignCache = (
      sign: sign,
      time: time,
      uid: uid,
      savedAt: DateTime.now(),
    );
    return (sign: sign, time: time, uid: uid);
  }

  Future<({String userId, String userName, bool isVip, String spaceText})>
  fetchAccountInfo() async {
    final nav = await _requestJson(
      Uri.https('my.115.com', '/', {'ct': 'ajax', 'ac': 'nav'}),
    );
    final data = nav['data'];
    if (nav['state'] != true || data is! Map) {
      throw const Native115AuthExpiredException('115 登录状态已失效，请重新扫码登录');
    }
    final userName = (data['user_name'] ?? '').toString().trim();
    final cookieUid = extract115UidFromCookie(_cookie);
    final uid = cookieUid.isNotEmpty ? cookieUid : userName;
    final vip = (_tryParse115Int(data['vip']) ?? 0) > 0;
    final space = await _requestJson(
      Uri.https('115.com', '/', {
        'ct': 'offline',
        'ac': 'space',
        '_': '${DateTime.now().millisecondsSinceEpoch}',
      }),
    );
    final sign = (space['sign'] ?? '').toString().trim();
    final time = _tryParse115Int(space['time']) ?? 0;
    if (space['state'] == true && sign.isNotEmpty && time > 0) {
      _offlineSignCache = (
        sign: sign,
        time: time,
        uid: uid,
        savedAt: DateTime.now(),
      );
    }
    final sizeText = (space['size'] ?? '').toString().trim();
    return (userId: uid, userName: userName, isVip: vip, spaceText: sizeText);
  }

  /// Resolves a cloud directory path (e.g. `/动画区/追番库`) to its 115 `cid`.
  /// Returns `null` when the directory does not exist.
  Future<String?> resolveDirCid(
    String path, {
    bool forceRefresh = false,
  }) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(path);
    if (norm == '/') return '0';
    _ensureCacheOwner();
    if (!forceRefresh) {
      final cached = _pathCidCache[norm];
      if (cached != null &&
          DateTime.now().difference(cached.savedAt) < _cacheTtl) {
        return cached.cid;
      }
    }
    final uri = Uri.https('webapi.115.com', '/files/getid', {'path': norm});
    final decoded = await _requestJson(uri);
    final id = (decoded['id'] ?? '').toString().trim();
    if (decoded['state'] == true && id.isNotEmpty && id != '0') {
      _pathCidCache[norm] = (cid: id, savedAt: DateTime.now());
      return id;
    }
    return null;
  }

  Future<CloudFileEntry?> _findEntryByPath(
    String fullPath, {
    bool forceRefresh = false,
  }) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(fullPath);
    if (norm == '/') {
      return const CloudFileEntry(
        id: '0',
        name: '/',
        fullPath: '/',
        size: 0,
        isDirectory: true,
        canOfflineDownload: true,
      );
    }
    final parent = _parentPathOf(norm);
    final name = _baseNameOf(norm);
    final siblings = await listFiles(parent, forceRefresh: forceRefresh);
    for (final s in siblings) {
      if (s.name == name) return s;
    }
    return null;
  }

  @override
  Future<CloudConnectionTestResult> testConnection({
    required String targetRootPath,
    String? stagingPath,
  }) async {
    try {
      final info = await fetchAccountInfo();
      final targetCid = await resolveDirCid(targetRootPath, forceRefresh: true);
      final targetExists = targetCid != null;
      var stagingExists = true;
      if (stagingPath != null && stagingPath.trim().isNotEmpty) {
        stagingExists =
            (await resolveDirCid(stagingPath, forceRefresh: true)) != null;
      }
      CloudOfflineQuota? quota;
      try {
        final listRes = await listOfflineTasks(targetRootPath);
        quota = listRes.quota;
      } catch (_) {}

      final parts = <String>[
        '115 已登录（${info.userName.isNotEmpty ? info.userName : info.userId}${info.isVip ? ' · VIP' : ''}）',
        if (info.spaceText.isNotEmpty) '容量 ${info.spaceText}',
        if (quota != null) '离线配额 ${quota.remaining}/${quota.total}',
        targetExists ? '追番库目录就绪' : '追番库目录不存在（入库时将自动创建）',
        if (stagingPath != null && stagingPath.trim().isNotEmpty)
          stagingExists ? '暂存区目录就绪' : '暂存区目录不存在（入库时将自动创建）',
      ];
      return CloudConnectionTestResult(
        ok: true,
        channelLabel: '115 网盘直连',
        summary: parts.join(' · '),
        targetExists: targetExists,
        stagingExists: stagingExists,
        canOfflineDownload: true,
        quota: quota,
      );
    } catch (e) {
      return CloudConnectionTestResult(
        ok: false,
        channelLabel: '115 网盘直连',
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
    _ensureCacheOwner();
    if (!forceRefresh) {
      final cached = _dirCache[norm];
      if (cached != null &&
          DateTime.now().difference(cached.savedAt) < _cacheTtl) {
        return List<CloudFileEntry>.of(cached.entries);
      }
    }
    final cid = await resolveDirCid(norm, forceRefresh: forceRefresh);
    if (cid == null) {
      throw CloudOfflineException('目录不存在：$norm');
    }

    const pageSize = 1150;
    const maxPages = 10;
    final allRows = <dynamic>[];
    var offset = 0;

    for (var page = 0; page < maxPages; page++) {
      final query = {
        'aid': '1',
        'cid': cid,
        'o': 'user_ptime',
        'asc': '0',
        'offset': '$offset',
        'show_dir': '1',
        'limit': '$pageSize',
        'natsort': '1',
        'format': 'json',
      };
      var decoded = await _requestJson(
        Uri.https('webapi.115.com', '/files', query),
      );
      final errNo =
          _tryParse115Int(decoded['errNo']) ??
          _tryParse115Int(decoded['errno']) ??
          0;
      // 20130827 indicates natural-sort order is enabled on this directory;
      // 115 serves those directories from aps.115.com/natsort/files.php.
      if (errNo == 20130827) {
        decoded = await _requestJson(
          Uri.https('aps.115.com', '/natsort/files.php', query),
        );
      }
      if (decoded['state'] != true) {
        throw CloudOfflineException(
          '读取 115 目录失败：${decoded['error'] ?? decoded['error_msg'] ?? norm}',
        );
      }
      final rows = decoded['data'] as List? ?? const [];
      allRows.addAll(rows);
      final count = _tryParse115Int(decoded['count']) ?? allRows.length;
      offset += rows.length;
      if (rows.length < pageSize || offset >= count) break;
    }

    final entries = parse115FileEntries(allRows, parentPath: norm);
    final now = DateTime.now();
    _dirCache[norm] = (entries: entries, savedAt: now);
    for (final e in entries) {
      if (e.isDirectory) {
        _pathCidCache[e.fullPath] = (cid: e.id, savedAt: now);
      }
    }
    return List<CloudFileEntry>.of(entries);
  }

  @override
  Future<void> ensureDirectory(String fullPath) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(fullPath);
    if (norm == '/') return;
    final existing = await resolveDirCid(norm);
    if (existing != null) return;

    final segs = norm.split('/').where((s) => s.isNotEmpty).toList();
    var currentPath = '';
    var parentCid = '0';

    for (final seg in segs) {
      currentPath = '$currentPath/$seg';
      final foundCid = await resolveDirCid(currentPath);
      if (foundCid != null) {
        parentCid = foundCid;
        continue;
      }
      final decoded = await _requestJson(
        Uri.https('webapi.115.com', '/files/add'),
        method: 'POST',
        formBody: {'pid': parentCid, 'cname': seg},
      );
      final errNo =
          _tryParse115Int(decoded['errno']) ??
          _tryParse115Int(decoded['errNo']) ??
          0;
      if (decoded['state'] == true) {
        final newCid =
            (decoded['cid'] ?? decoded['file_id'] ?? '').toString().trim();
        if (newCid.isNotEmpty) {
          parentCid = newCid;
          _pathCidCache[currentPath] = (cid: newCid, savedAt: DateTime.now());
          _dirCache.remove(_parentPathOf(currentPath));
          continue;
        }
      }
      // 20004 = folder already exists.
      if (errNo == 20004) {
        final retryCid = await resolveDirCid(currentPath, forceRefresh: true);
        if (retryCid != null) {
          parentCid = retryCid;
          continue;
        }
      }
      throw CloudOfflineException(
        '创建 115 目录失败（$currentPath）：${decoded['error'] ?? decoded['error_msg'] ?? 'errno $errNo'}',
      );
    }
  }

  @override
  Future<void> addOfflineDownload({
    required String magnetUri,
    required String toFolder,
  }) async {
    await ensureDirectory(toFolder);
    final cid = await resolveDirCid(toFolder, forceRefresh: true);
    if (cid == null) {
      throw CloudOfflineException('找不到离线目标目录：$toFolder');
    }
    final auth = await _getOfflineAuth();
    final decoded = await _requestJson(
      Uri.https('115.com', '/web/lixian/', {
        'ct': 'lixian',
        'ac': 'add_task_url',
      }),
      method: 'POST',
      minGapMs: Native115RateLimiter.kOfflineSubmitMinGapMs,
      jitterMaxMs: 250,
      formBody: {
        'url': magnetUri,
        'wp_path_id': cid,
        'uid': auth.uid,
        'sign': auth.sign,
        'time': '${auth.time}',
      },
    );
    if (decoded['state'] == true) {
      _dirCache.remove(MagnetOfflineConfig.normalizeCloudPath(toFolder));
      return;
    }
    final errCode =
        _tryParse115Int(decoded['errcode']) ??
        _tryParse115Int(decoded['errno']) ??
        0;
    final errMsg =
        (decoded['error_msg'] ?? decoded['error'] ?? decoded['msg'] ?? '')
            .toString()
            .trim();
    throw CloudOfflineException(
      '115 添加离线任务失败${errCode != 0 ? ' (code: $errCode)' : ''}'
      '${errMsg.isNotEmpty ? ': $errMsg' : ''}',
    );
  }

  @override
  Future<CloudOfflineListResult> listOfflineTasks(
    String path, {
    bool forceRefresh = true,
  }) async {
    final auth = await _getOfflineAuth();
    final allTasks = <CloudOfflineTask>[];
    CloudOfflineQuota? quota;
    const maxPages = 3;

    for (var page = 1; page <= maxPages; page++) {
      final decoded = await _requestJson(
        Uri.https('115.com', '/web/lixian/', {
          'ct': 'lixian',
          'ac': 'task_lists',
        }),
        method: 'POST',
        formBody: {
          'page': '$page',
          'uid': auth.uid,
          'sign': auth.sign,
          'time': '${auth.time}',
        },
      );
      final parsed = parse115OfflineTaskList(decoded);
      quota ??= parsed.quota;
      allTasks.addAll(parsed.tasks);
      final pageCount = _tryParse115Int(decoded['page_count']) ?? 1;
      if (page >= pageCount || parsed.tasks.isEmpty) break;
    }
    return CloudOfflineListResult(tasks: allTasks, quota: quota);
  }

  @override
  Future<void> removeOfflineTasks({
    required String path,
    required List<String> infoHashes,
    bool deleteFiles = false,
  }) async {
    final hashes = infoHashes
        .map((h) => h.trim().toLowerCase())
        .where((h) => h.isNotEmpty)
        .toList();
    if (hashes.isEmpty) return;
    final auth = await _getOfflineAuth();
    final form = <String, String>{
      'flag': deleteFiles ? '1' : '0',
      'uid': auth.uid,
      'sign': auth.sign,
      'time': '${auth.time}',
    };
    for (var i = 0; i < hashes.length; i++) {
      form['hash[$i]'] = hashes[i];
    }
    final decoded = await _requestJson(
      Uri.https('115.com', '/web/lixian/', {'ct': 'lixian', 'ac': 'task_del'}),
      method: 'POST',
      formBody: form,
    );
    if (decoded['state'] != true) {
      throw CloudOfflineException(
        '清理 115 离线记录失败：${decoded['error_msg'] ?? decoded['error'] ?? ''}',
      );
    }
  }

  @override
  Future<void> clearOfflineTasks({
    required String path,
    required CloudOfflineClearFilter filter,
    bool deleteFiles = false,
  }) async {
    final auth = await _getOfflineAuth();
    // 115 task_clear flags:
    // 0 = clear completed (keep files), 1 = clear all (keep files),
    // 2 = clear failed, 3 = clear downloading,
    // 4 = clear completed + delete files, 5 = clear all + delete files.
    final flag = switch (filter) {
      CloudOfflineClearFilter.finished => deleteFiles ? '4' : '0',
      CloudOfflineClearFilter.all => deleteFiles ? '5' : '1',
      CloudOfflineClearFilter.error => '2',
      CloudOfflineClearFilter.downloading => '3',
    };
    final decoded = await _requestJson(
      Uri.https('115.com', '/web/lixian/', {
        'ct': 'lixian',
        'ac': 'task_clear',
      }),
      method: 'POST',
      formBody: {
        'flag': flag,
        'uid': auth.uid,
        'sign': auth.sign,
        'time': '${auth.time}',
      },
    );
    if (decoded['state'] != true) {
      throw CloudOfflineException(
        '批量清理 115 离线记录失败：${decoded['error_msg'] ?? decoded['error'] ?? ''}',
      );
    }
  }

  @override
  Future<void> renameFile({
    required String filePath,
    required String newName,
  }) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(filePath);
    final entry = await _findEntryByPath(norm);
    if (entry == null) {
      throw CloudOfflineException('重命名失败：找不到文件 $norm');
    }
    final decoded = await _requestJson(
      Uri.https('webapi.115.com', '/files/batch_rename'),
      method: 'POST',
      formBody: {'files_new_name[${entry.id}]': newName},
    );
    if (decoded['state'] != true) {
      // Fallback to single-file edit endpoint if batch_rename rejects.
      final fallback = await _requestJson(
        Uri.https('webapi.115.com', '/files/edit'),
        method: 'POST',
        formBody: {'fid': entry.id, 'file_name': newName},
      );
      if (fallback['state'] != true) {
        throw CloudOfflineException(
          '115 重命名失败：${fallback['error'] ?? decoded['error'] ?? newName}',
        );
      }
    }
    _invalidatePathCache(_parentPathOf(norm));
  }

  @override
  Future<void> moveFiles({
    required List<String> filePaths,
    required String destPath,
    required OfflineConflictPolicy conflictPolicy,
  }) async {
    if (filePaths.isEmpty) return;
    await ensureDirectory(destPath);
    final destNorm = MagnetOfflineConfig.normalizeCloudPath(destPath);
    final destCid = await resolveDirCid(destNorm);
    if (destCid == null) {
      throw CloudOfflineException('找不到目标目录：$destNorm');
    }

    // Check existing destination items once for overwrite/skip policy.
    final destEntries = await listFiles(destNorm, forceRefresh: true);
    final destByName = {for (final e in destEntries) e.name: e};

    final idsToMove = <String>[];
    final conflictDeleteIds = <String>[];
    final touchedParents = <String>{destNorm};

    for (final rawPath in filePaths) {
      final norm = MagnetOfflineConfig.normalizeCloudPath(rawPath);
      final parent = _parentPathOf(norm);
      touchedParents.add(parent);
      final entry = await _findEntryByPath(norm);
      if (entry == null) continue;
      final existing = destByName[entry.name];
      if (existing != null) {
        if (existing.id == entry.id) continue;
        if (conflictPolicy == OfflineConflictPolicy.skip) continue;
        conflictDeleteIds.add(existing.id);
      }
      idsToMove.add(entry.id);
    }

    if (conflictDeleteIds.isNotEmpty) {
      await _deleteIds(parentCid: destCid, ids: conflictDeleteIds);
    }
    if (idsToMove.isEmpty) return;

    // Move in batches of up to 100 items per single API call.
    const batchSize = 100;
    for (var start = 0; start < idsToMove.length; start += batchSize) {
      final chunk = idsToMove.sublist(
        start,
        (start + batchSize).clamp(0, idsToMove.length),
      );
      final form = <String, String>{'pid': destCid};
      for (var i = 0; i < chunk.length; i++) {
        form['fid[$i]'] = chunk[i];
      }
      final decoded = await _requestJson(
        Uri.https('webapi.115.com', '/files/move'),
        method: 'POST',
        formBody: form,
      );
      if (decoded['state'] != true) {
        throw CloudOfflineException(
          '115 移动文件失败：${decoded['error'] ?? decoded['error_msg'] ?? ''}',
        );
      }
    }

    for (final p in touchedParents) {
      _invalidatePathCache(p);
    }
  }

  /// Deletes entire folders or files in ONE single `rb/delete` request per
  /// parent directory (never recursively walking files inside a folder).
  @override
  Future<void> deleteFiles(List<String> paths) async {
    if (paths.isEmpty) return;
    final byParent = <String, List<String>>{};
    final parentPaths = <String>{};

    for (final rawPath in paths) {
      final norm = MagnetOfflineConfig.normalizeCloudPath(rawPath);
      if (norm == '/') continue;
      final parentPath = _parentPathOf(norm);
      parentPaths.add(parentPath);

      // Fast path for directories: resolve cid directly without listing parent.
      final dirCid = await resolveDirCid(norm);
      String? targetId = dirCid;
      if (targetId == null) {
        final entry = await _findEntryByPath(norm);
        targetId = entry?.id;
      }
      if (targetId == null || targetId.isEmpty) continue;
      final parentCid = await resolveDirCid(parentPath) ?? '0';
      byParent.putIfAbsent(parentCid, () => <String>[]).add(targetId);
    }

    for (final entry in byParent.entries) {
      await _deleteIds(parentCid: entry.key, ids: entry.value);
    }
    for (final p in parentPaths) {
      _invalidatePathCache(p);
    }
    invalidateDirCacheForPaths(paths);
  }

  Future<void> _deleteIds({
    required String parentCid,
    required List<String> ids,
  }) async {
    if (ids.isEmpty) return;
    const batchSize = 100;
    for (var start = 0; start < ids.length; start += batchSize) {
      final chunk = ids.sublist(start, (start + batchSize).clamp(0, ids.length));
      final form = <String, String>{'pid': parentCid, 'ignore_warn': '1'};
      for (var i = 0; i < chunk.length; i++) {
        form['fid[$i]'] = chunk[i];
      }
      final decoded = await _requestJson(
        Uri.https('webapi.115.com', '/rb/delete'),
        method: 'POST',
        formBody: form,
      );
      if (decoded['state'] != true) {
        throw CloudOfflineException(
          '115 删除失败：${decoded['error'] ?? decoded['error_msg'] ?? ''}',
        );
      }
    }
  }

  /// Resolves a direct CDN playback URL for a 115 file by its [pickCode].
  ///
  /// Uses a 3-tier resilient chain (45-minute cache):
  /// 1. `proapi.115.com/app/chrome/downurl` (m115 encrypted)
  /// 2. `proapi.115.com/android/2.0/ufile/download` (m115 encrypted, Android UA)
  /// 3. `webapi.115.com/files/download?pickcode=...` (classic web GET fallback)
  Future<Native115DownloadLink> fetchDownloadUrl(
    String pickCode, {
    bool forceRefresh = false,
  }) async {
    final pc = pickCode.trim();
    if (pc.isEmpty) {
      throw const CloudOfflineException('缺少 115 文件 pickcode，请重新扫描该目录');
    }
    final cookie = _requireCookie();
    _ensureCacheOwner();
    if (!forceRefresh) {
      final cached = _downUrlCache[pc];
      if (cached != null &&
          DateTime.now().difference(cached.fetchedAt) < _downUrlCacheTtl) {
        return cached;
      }
    }

    await _ensurePreferredEndpointLoaded();

    final errors = <String>[];
    final orderedEndpoints = <_Native115DownloadEndpoint>[
      _preferredDownloadEndpoint,
      for (final ep in _Native115DownloadEndpoint.values)
        if (ep != _preferredDownloadEndpoint) ep,
    ];

    for (var i = 0; i < orderedEndpoints.length; i++) {
      final ep = orderedEndpoints[i];
      final isFallback = i > 0;
      try {
        Native115DownloadLink? link;
        switch (ep) {
          case _Native115DownloadEndpoint.chrome:
            final res = await _postM115Download(
              uri: Uri.https('proapi.115.com', '/app/chrome/downurl', {
                't': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
              }),
              cookie: cookie,
              userAgent: kNative115UserAgent,
              payload: {'pickcode': pc},
              isFallback: isFallback,
            );
            final parsed = parseM115DownloadPayload(
              decoded: res.decoded,
              key: res.key,
            );
            if (parsed != null) {
              link = Native115DownloadLink(
                url: parsed.url,
                cookie: _mergeSetCookies(cookie, res.setCookies),
                userAgent: kNative115UserAgent,
                fileName: parsed.fileName,
                fileSize: parsed.fileSize,
                fetchedAt: DateTime.now(),
              );
            } else {
              final msg =
                  (res.decoded['msg'] ?? res.decoded['error'] ?? '')
                      .toString()
                      .trim();
              if (msg.isNotEmpty) errors.add('chrome: $msg');
            }
          case _Native115DownloadEndpoint.android:
            final res = await _postM115Download(
              uri: Uri.https('proapi.115.com', '/android/2.0/ufile/download', {
                't': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
              }),
              cookie: cookie,
              userAgent: kNative115UserAgent,
              payload: {'pick_code': pc},
              isFallback: isFallback,
            );
            final parsed = parseM115DownloadPayload(
              decoded: res.decoded,
              key: res.key,
            );
            if (parsed != null) {
              link = Native115DownloadLink(
                url: parsed.url,
                cookie: _mergeSetCookies(cookie, res.setCookies),
                userAgent: kNative115UserAgent,
                fileName: parsed.fileName,
                fileSize: parsed.fileSize,
                fetchedAt: DateTime.now(),
              );
            } else {
              final msg =
                  (res.decoded['msg'] ?? res.decoded['error'] ?? '')
                      .toString()
                      .trim();
              if (msg.isNotEmpty) errors.add('android: $msg');
            }
          case _Native115DownloadEndpoint.web:
            link = await _getWebDownload(
              pickCode: pc,
              cookie: cookie,
              isFallback: isFallback,
            );
        }
        if (link != null) {
          unawaited(_savePreferredEndpoint(ep));
          _downUrlCache[pc] = link;
          return link;
        }
      } on Native115RiskCooldownException {
        rethrow;
      } on Native115AuthExpiredException {
        rethrow;
      } catch (e) {
        errors.add(e.toString());
      }
    }

    final detail = errors.isEmpty ? '未返回可用直链' : errors.first;
    if (detail.startsWith('获取 115 直链失败') || detail.startsWith('115 ')) {
      throw CloudOfflineException(detail);
    }
    throw CloudOfflineException('获取 115 播放直链失败：$detail');
  }

  /// Extracts `{url, fileName, fileSize}` from decrypted m115 `downurl` /
  /// `ufile/download` responses (supports both map-by-fid and flat shapes).
  @visibleForTesting
  static ({String url, String fileName, int fileSize})?
  parseM115DownloadPayload({
    required Map<String, dynamic> decoded,
    required Uint8List key,
  }) {
    if (decoded['state'] != true) return null;
    final rawData = decoded['data'];
    if (rawData is! String || rawData.isEmpty) return null;
    final plainBytes = m115Decode(rawData, key);
    final plainJson = jsonDecode(utf8.decode(plainBytes));
    if (plainJson is! Map) return null;

    // Shape A: { "url": "https://..." } or { "url": { "url": "https://..." } }
    final directUrl = _extractUrlField(plainJson['url']);
    if (directUrl.isNotEmpty) {
      return (
        url: directUrl,
        fileName: (plainJson['file_name'] ?? '').toString(),
        fileSize: int.tryParse('${plainJson['file_size'] ?? 0}') ?? 0,
      );
    }
    // Shape B: { "<fid>": { "file_name": ..., "file_size": ..., "url": { "url": "https://..." } } }
    for (final value in plainJson.values) {
      if (value is! Map) continue;
      final url = _extractUrlField(value['url']);
      if (url.isNotEmpty) {
        return (
          url: url,
          fileName: (value['file_name'] ?? '').toString(),
          fileSize: int.tryParse('${value['file_size'] ?? 0}') ?? 0,
        );
      }
    }
    return null;
  }

  static String _extractUrlField(Object? urlObj) {
    if (urlObj is String) return urlObj.trim();
    if (urlObj is Map) {
      final inner = urlObj['url'];
      if (inner is String) return inner.trim();
    }
    return '';
  }

  /// Classifies an HTTP 3xx redirect returned by a 115 API endpoint.
  /// Returns the target [Uri] to follow if it is a safe `*.115.com` API
  /// redirect, or throws a clear auth / risk / diagnostic exception otherwise.
  @visibleForTesting
  static Uri? resolve115RedirectOrThrow({
    required int statusCode,
    required Uri requestUri,
    required String? locationHeader,
    Native115RateLimiter? limiter,
  }) {
    final loc = (locationHeader ?? '').trim();
    if (loc.isEmpty) {
      throw CloudOfflineException(
        '获取 115 直链失败 (HTTP $statusCode)',
        statusCode: statusCode,
      );
    }
    final resolved = requestUri.resolve(loc);
    final host = resolved.host.toLowerCase();
    final lowerFull = resolved.toString().toLowerCase();

    if (host.contains('captcha') ||
        lowerFull.contains('security_code') ||
        lowerFull.contains('captcha')) {
      final effectiveLimiter = limiter ?? Native115RateLimiter.instance;
      const reason = '115 需要安全验证（可能因代理/VPN 导致 IP 变动）';
      effectiveLimiter.triggerCooldown(reason);
      throw Native115RiskCooldownException(
        '$reason，建议将 *.115.com 设为直连或在 115 App 完成验证',
        cooldownUntil:
            effectiveLimiter.cooldownUntil ??
            DateTime.now().add(Native115RateLimiter.kDefaultCooldown),
        statusCode: statusCode,
      );
    }

    if (host.contains('passport') ||
        lowerFull.contains('ct=login') ||
        lowerFull.contains('/login')) {
      throw Native115AuthExpiredException(
        '115 登录会话已失效，请在设置中重新扫码登录',
        statusCode: statusCode,
      );
    }

    // Safe API-level redirect within *.115.com (e.g. host/path migration).
    if ((host == '115.com' || host.endsWith('.115.com')) &&
        resolved.path.isNotEmpty &&
        resolved.path != '/') {
      return resolved;
    }

    throw CloudOfflineException(
      '获取 115 直链失败 (HTTP $statusCode → ${resolved.host}${resolved.path})',
      statusCode: statusCode,
    );
  }

  Future<Native115DownloadLink?> _getWebDownload({
    required String pickCode,
    required String cookie,
    bool isFallback = false,
  }) {
    return _limiter.schedule(
      () async {
      final uri = Uri.https('webapi.115.com', '/files/download', {
        'pickcode': pickCode,
        '_': '${DateTime.now().millisecondsSinceEpoch}',
      });
      final client = HttpClient()..connectionTimeout = _timeout;
      try {
        final req = await client.getUrl(uri).timeout(_timeout);
        req.followRedirects = false;
        req.headers.set(HttpHeaders.userAgentHeader, kNative115UserAgent);
        req.headers.set(HttpHeaders.cookieHeader, cookie);
        req.headers.set(HttpHeaders.refererHeader, 'https://115.com/');
        req.headers.set('X-Requested-With', 'XMLHttpRequest');
        req.headers.set(HttpHeaders.acceptHeader, 'application/json');
        final resp = await req.close().timeout(_timeout);
        if (resp.statusCode >= 300 && resp.statusCode < 400) {
          await resp.drain<void>();
          resolve115RedirectOrThrow(
            statusCode: resp.statusCode,
            requestUri: uri,
            locationHeader: resp.headers.value(HttpHeaders.locationHeader),
            limiter: _limiter,
          );
          return null;
        }
        final text = await utf8.decoder.bind(resp).join().timeout(_timeout);
        Map<String, dynamic>? decoded;
        try {
          final parsed = jsonDecode(text);
          if (parsed is Map<String, dynamic>) decoded = parsed;
        } catch (_) {}
        detect115RiskOrAuthError(
          statusCode: resp.statusCode,
          rawBody: text,
          decoded: decoded,
          limiter: _limiter,
        );
        if (resp.statusCode < 200 || resp.statusCode >= 300 || decoded == null) {
          throw CloudOfflineException(
            '获取 115 直链失败 (HTTP ${resp.statusCode})',
            statusCode: resp.statusCode,
          );
        }
        final url = (decoded['file_url'] ?? '').toString().trim();
        if (decoded['state'] == true && url.isNotEmpty) {
          return Native115DownloadLink(
            url: url,
            cookie: _mergeSetCookies(cookie, resp.cookies),
            userAgent: kNative115UserAgent,
            fileName: (decoded['file_name'] ?? '').toString(),
            fileSize: int.tryParse('${decoded['file_size'] ?? 0}') ?? 0,
            fetchedAt: DateTime.now(),
          );
        }
        final msg = (decoded['msg'] ?? decoded['error'] ?? '').toString().trim();
        if (msg.isNotEmpty) {
          throw CloudOfflineException(msg);
        }
        return null;
      } on SocketException catch (e) {
        throw CloudOfflineException('无法连接 115 直链服务器：${e.message}');
      } on TimeoutException {
        throw const CloudOfflineException('获取 115 直链超时，请检查网络');
      } finally {
        client.close(force: true);
      }
    },
      minGapMs: isFallback ? 800 : Native115RateLimiter.kStandardMinGapMs,
      jitterMaxMs: 200,
    );
  }

  Future<
    ({
      Map<String, dynamic> decoded,
      List<Cookie> setCookies,
      Uint8List key,
    })
  >
  _postM115Download({
    required Uri uri,
    required String cookie,
    required String userAgent,
    required Map<String, String> payload,
    bool isFallback = false,
  }) {
    return _limiter.schedule(
      () async {
      final key = m115GenerateKey();
      final encodedData = m115Encode(
        Uint8List.fromList(utf8.encode(jsonEncode(payload))),
        key,
      );
      final formBody = 'data=${Uri.encodeQueryComponent(encodedData)}';
      final bodyBytes = utf8.encode(formBody);
      final client = HttpClient()..connectionTimeout = _timeout;
      try {
        var currentUri = uri;
        for (var hop = 0; hop < 3; hop++) {
          final req = await client.postUrl(currentUri).timeout(_timeout);
          req.followRedirects = false;
          req.headers.set(HttpHeaders.userAgentHeader, userAgent);
          req.headers.set(HttpHeaders.cookieHeader, cookie);
          req.headers.set(HttpHeaders.acceptHeader, 'application/json');
          req.headers.contentType = ContentType(
            'application',
            'x-www-form-urlencoded',
            charset: 'utf-8',
          );
          req.contentLength = bodyBytes.length;
          req.add(bodyBytes);
          final resp = await req.close().timeout(_timeout);

          if (resp.statusCode >= 300 && resp.statusCode < 400) {
            await resp.drain<void>();
            final nextUri = resolve115RedirectOrThrow(
              statusCode: resp.statusCode,
              requestUri: currentUri,
              locationHeader: resp.headers.value(HttpHeaders.locationHeader),
              limiter: _limiter,
            );
            if (nextUri != null && hop < 2) {
              currentUri = nextUri;
              continue;
            }
            throw CloudOfflineException(
              '获取 115 直链失败 (HTTP ${resp.statusCode})',
              statusCode: resp.statusCode,
            );
          }

          final text = await utf8.decoder.bind(resp).join().timeout(_timeout);
          Map<String, dynamic>? decoded;
          try {
            final parsed = jsonDecode(text);
            if (parsed is Map<String, dynamic>) decoded = parsed;
          } catch (_) {}
          detect115RiskOrAuthError(
            statusCode: resp.statusCode,
            rawBody: text,
            decoded: decoded,
            limiter: _limiter,
          );
          if (resp.statusCode < 200 || resp.statusCode >= 300) {
            throw CloudOfflineException(
              '获取 115 直链失败 (HTTP ${resp.statusCode})',
              statusCode: resp.statusCode,
            );
          }
          if (decoded == null) {
            throw const CloudOfflineException('115 直链接口返回格式异常');
          }
          return (decoded: decoded, setCookies: resp.cookies, key: key);
        }
        throw const CloudOfflineException('获取 115 直链失败：重定向次数过多');
      } on SocketException catch (e) {
        throw CloudOfflineException('无法连接 115 直链服务器：${e.message}');
      } on TimeoutException {
        throw const CloudOfflineException('获取 115 直链超时，请检查网络');
      } finally {
        client.close(force: true);
      }
    },
      minGapMs: isFallback ? 800 : Native115RateLimiter.kStandardMinGapMs,
      jitterMaxMs: 200,
    );
  }

  String _mergeSetCookies(String baseCookie, List<Cookie> setCookies) {
    if (setCookies.isEmpty) return baseCookie;
    final parts = <String, String>{};
    for (final seg in baseCookie.split(';')) {
      final eq = seg.indexOf('=');
      if (eq > 0) {
        parts[seg.substring(0, eq).trim()] = seg.substring(eq + 1).trim();
      }
    }
    for (final c in setCookies) {
      if (c.name.isNotEmpty && c.value.isNotEmpty) {
        parts[c.name] = c.value;
      }
    }
    return parts.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }
}

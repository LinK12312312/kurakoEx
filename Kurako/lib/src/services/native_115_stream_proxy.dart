import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'native_115_client.dart';

/// Pure-Dart loopback HTTP Range streaming proxy for 115 Cloud direct links.
///
/// Why this exists:
/// - 115 CDN direct links require the exact matching `User-Agent` and merged
///   `Cookie` returned by `downurl`, which mpv / mpvEx cannot easily be handed
///   per-file without exposing secrets on command lines or losing Range headers.
/// - The phone itself fetches the CDN URL so the client IP matches 100%.
/// - On CDN `403` / `410` (expired link mid-playback or seek), the proxy
///   transparently invalidates the cached URL, re-fetches a fresh one once, and
///   retries the Range request so playback never drops.
class Native115StreamProxy {
  Native115StreamProxy._();

  static final Native115StreamProxy instance = Native115StreamProxy._();

  HttpServer? _server;
  int _port = 0;
  final Map<String, ({String pickCode, String fileName, String cookie})>
  _entries = {};
  final HttpClient _upstreamClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 30)
    ..maxConnectionsPerHost = 6;
  int _totalBytesStreamed = 0;

  int get port => _port;
  int get totalBytesStreamed => _totalBytesStreamed;

  bool isProxyUrl(String url) =>
      _port > 0 && url.startsWith('http://127.0.0.1:$_port/');

  String _randomToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<int> _ensureStarted() async {
    final existing = _server;
    if (existing != null && _port > 0) return _port;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _port = server.port;
    unawaited(
      server.forEach((req) {
        unawaited(_handleRequest(req));
      }),
    );
    return _port;
  }

  /// Registers a 115 file for loopback Range streaming and returns its
  /// `http://127.0.0.1:<port>/<token>/<fileName>` URL.
  ///
  /// When [prewarm] is true, fetches the direct link immediately so auth or
  /// risk-control errors surface cleanly before opening the player.
  Future<String> registerPlayable({
    required String pickCode,
    required String fileName,
    required String cookie,
    bool prewarm = true,
  }) async {
    final pc = pickCode.trim();
    if (pc.isEmpty) {
      throw StateError('缺少 115 文件 pickcode，请重新扫描该目录');
    }
    if (prewarm) {
      await Native115Client(cookie: cookie).fetchDownloadUrl(pc);
    }
    final port = await _ensureStarted();
    final token = _randomToken();
    _entries[token] = (pickCode: pc, fileName: fileName, cookie: cookie);
    final encodedName = Uri.encodeComponent(fileName);
    return 'http://127.0.0.1:$port/$token/$encodedName';
  }

  void unregisterPlayable(String proxyUrl) {
    final uri = Uri.tryParse(proxyUrl);
    if (uri == null || uri.pathSegments.isEmpty) return;
    _entries.remove(uri.pathSegments.first);
  }

  @visibleForTesting
  Future<Uri> ensureRunningForTest() async {
    final port = await _ensureStarted();
    return Uri.parse('http://127.0.0.1:$port');
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      if (req.method != 'GET' && req.method != 'HEAD') {
        req.response.statusCode = HttpStatus.methodNotAllowed;
        await req.response.close();
        return;
      }
      final segs = req.uri.pathSegments;
      final token = segs.isNotEmpty ? segs.first : '';
      final entry = _entries[token];
      if (entry == null) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
      final client115 = Native115Client(cookie: entry.cookie);

      HttpClientResponse? upstream;
      for (var attempt = 0; attempt < 2; attempt++) {
        final link = await client115.fetchDownloadUrl(
          entry.pickCode,
          forceRefresh: attempt > 0,
        );
        final upReq = await _upstreamClient.openUrl(
          req.method,
          Uri.parse(link.url),
        );
        upReq.followRedirects = true;
        upReq.maxRedirects = 5;
        upReq.headers.set(HttpHeaders.userAgentHeader, link.userAgent);
        upReq.headers.set(HttpHeaders.cookieHeader, link.cookie);
        if (rangeHeader != null && rangeHeader.isNotEmpty) {
          upReq.headers.set(HttpHeaders.rangeHeader, rangeHeader);
        }
        final resp = await upReq.close();
        if ((resp.statusCode == HttpStatus.forbidden ||
                resp.statusCode == HttpStatus.gone) &&
            attempt == 0) {
          await resp.drain<void>();
          client115.invalidateDownloadUrlCache(entry.pickCode);
          continue;
        }
        upstream = resp;
        break;
      }

      if (upstream == null) {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
        return;
      }

      final out = req.response;
      out.statusCode = upstream.statusCode;
      out.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      final ct = upstream.headers.value(HttpHeaders.contentTypeHeader);
      if (ct != null && ct.isNotEmpty) {
        out.headers.set(HttpHeaders.contentTypeHeader, ct);
      }
      final cl = upstream.headers.value(HttpHeaders.contentLengthHeader);
      if (cl != null && cl.isNotEmpty) {
        out.headers.set(HttpHeaders.contentLengthHeader, cl);
      }
      final cr = upstream.headers.value(HttpHeaders.contentRangeHeader);
      if (cr != null && cr.isNotEmpty) {
        out.headers.set(HttpHeaders.contentRangeHeader, cr);
      }

      if (req.method == 'HEAD') {
        await upstream.drain<void>();
        await out.close();
        return;
      }

      await for (final chunk in upstream) {
        _totalBytesStreamed += chunk.length;
        out.add(chunk);
      }
      await out.flush();
      await out.close();
    } on SocketException {
      // Client disconnected or seek cancelled mid-stream.
    } on HttpException {
      // Client closed connection early.
    } catch (e) {
      try {
        req.response.statusCode = HttpStatus.badGateway;
        req.response.write(e.toString());
        await req.response.close();
      } catch (_) {}
    }
  }
}

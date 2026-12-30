import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'native_115_client.dart';

/// Pure-Dart loopback HTTP Range streaming proxy for 115 Cloud direct links.
///
/// Why this exists:
/// - 115 CDN direct links require the exact matching `User-Agent` and merged
///   `Cookie` returned by `downurl`, which mpv / mpvEx cannot easily be handed
///   per-file without exposing secrets on command lines or losing Range headers.
/// - The device itself fetches the CDN URL so the client IP matches 100%.
/// - Sets exact `Content-Length` (disabling `Transfer-Encoding: chunked` on
///   `206 Partial Content`), disables transparent gzip, enforces TCP
///   backpressure via `addStream`, and aborts stale upstream CDN sockets the
///   instant mpv disconnects during a seek — matching WebDAV seek precision.
/// - On CDN `403` / `410` (expired link mid-playback or seek), transparently
///   invalidates the cached URL, re-fetches a fresh one once, and retries.
class Native115StreamProxy {
  Native115StreamProxy._();

  static final Native115StreamProxy instance = Native115StreamProxy._();

  HttpServer? _server;
  int _port = 0;
  final Map<
    String,
    ({String pickCode, String fileName, String cookie, bool redirectMode})
  >
  _entries = {};
  final HttpClient _upstreamClient = HttpClient()
    ..autoUncompress = false
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 30)
    ..maxConnectionsPerHost = 12;
  int _totalBytesStreamed = 0;

  /// Optional test hook to override direct-link resolution without hitting 115.
  @visibleForTesting
  Future<Native115DownloadLink> Function(
    String pickCode, {
    required bool forceRefresh,
  })?
  debugLinkResolver;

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
      final resolver = debugLinkResolver;
      if (resolver != null) {
        await resolver(pc, forceRefresh: false);
      } else {
        await Native115Client(cookie: cookie).fetchDownloadUrl(pc);
      }
    }
    final port = await _ensureStarted();
    final token = _randomToken();
    _entries[token] = (
      pickCode: pc,
      fileName: fileName,
      cookie: cookie,
      redirectMode: false,
    );
    final encodedName = Uri.encodeComponent(fileName);
    return 'http://127.0.0.1:$port/$token/$encodedName';
  }

  /// Registers a 115 video for OpenList-style HTTP `302 Found` direct
  /// redirection so mpv connects straight to the 115 CDN (zero Dart byte
  /// copying) with the exact matching `User-Agent` and `Cookie` headers.
  Future<({String proxyUrl, Map<String, String> httpHeaders})>
  registerDirectRedirect({
    required String pickCode,
    required String fileName,
    required String cookie,
  }) async {
    final pc = pickCode.trim();
    if (pc.isEmpty) {
      throw StateError('缺少 115 文件 pickcode，请重新扫描该目录');
    }
    final resolver = debugLinkResolver;
    final link = resolver != null
        ? await resolver(pc, forceRefresh: false)
        : await Native115Client(cookie: cookie).fetchDownloadUrl(pc);
    final port = await _ensureStarted();
    final token = _randomToken();
    _entries[token] = (
      pickCode: pc,
      fileName: fileName,
      cookie: cookie,
      redirectMode: true,
    );
    final encodedName = Uri.encodeComponent(fileName);
    return (
      proxyUrl: 'http://127.0.0.1:$port/$token/$encodedName',
      httpHeaders: <String, String>{
        'User-Agent': link.userAgent,
        if (link.cookie.isNotEmpty) 'Cookie': link.cookie,
        'Referer': 'https://115.com/',
      },
    );
  }

  void unregisterPlayable(String proxyUrl) {
    final uri = Uri.tryParse(proxyUrl);
    if (uri == null || uri.pathSegments.isEmpty) return;
    _entries.remove(uri.pathSegments.first);
  }

  /// Downloads a registered loopback proxy URL (e.g. a 115 sidecar subtitle)
  /// to a local temporary file inside [cacheDir] so downstream tools such as
  /// `rust.prepareSubtitle` can read it from disk without routing `http://`
  /// through the WebDAV backend.
  Future<String> downloadProxyToTempFile(
    String proxyUrl, {
    required Directory cacheDir,
    required String fileName,
    int maxBytes = 64 * 1024 * 1024,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (!isProxyUrl(proxyUrl)) {
      throw StateError('不是有效的 115 本地代理地址：$proxyUrl');
    }
    await cacheDir.create(recursive: true);
    final safeName = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final destFile = File(
      p.join(
        cacheDir.path,
        'c115_sub_${DateTime.now().microsecondsSinceEpoch}_$safeName',
      ),
    );
    final client = HttpClient()..connectionTimeout = timeout;
    IOSink? sink;
    try {
      final uri = Uri.parse(proxyUrl);
      final req = await client.getUrl(uri).timeout(timeout);
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.drain<void>();
        throw HttpException('HTTP ${resp.statusCode}', uri: uri);
      }
      sink = destFile.openWrite();
      var total = 0;
      await for (final chunk in resp.timeout(timeout)) {
        total += chunk.length;
        if (total > maxBytes) {
          throw StateError('字幕文件超过安全大小上限');
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      return destFile.path;
    } catch (_) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      try {
        if (await destFile.exists()) await destFile.delete();
      } catch (_) {}
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  @visibleForTesting
  Future<Uri> ensureRunningForTest() async {
    final port = await _ensureStarted();
    return Uri.parse('http://127.0.0.1:$port');
  }

  Future<void> _handleRequest(HttpRequest req) async {
    HttpClientRequest? activeUpReq;
    var clientDisconnected = false;
    final out = req.response;
    out.bufferOutput = false;

    // Immediately abort the upstream 115 CDN connection when mpv cancels an
    // old Range request during a seek so sockets/bandwidth never pile up.
    unawaited(
      out.done
          .then<void>((_) {}, onError: (_) {})
          .whenComplete(() {
            clientDisconnected = true;
            try {
              activeUpReq?.abort();
            } catch (_) {}
          }),
    );

    try {
      if (req.method != 'GET' && req.method != 'HEAD') {
        out.statusCode = HttpStatus.methodNotAllowed;
        await out.close();
        return;
      }
      final segs = req.uri.pathSegments;
      final token = segs.isNotEmpty ? segs.first : '';
      final entry = _entries[token];
      if (entry == null) {
        out.statusCode = HttpStatus.notFound;
        await out.close();
        return;
      }

      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
      final client115 = Native115Client(cookie: entry.cookie);
      final resolver = debugLinkResolver;

      // OpenList-style 302 mode: hand mpv the live 115 CDN URL directly so
      // libmpv/curl streams without Dart memory copying, while keeping automatic
      // link refresh on reconnect after the 45-minute cache expires.
      if (entry.redirectMode) {
        final link = resolver != null
            ? await resolver(entry.pickCode, forceRefresh: false)
            : await client115.fetchDownloadUrl(
                entry.pickCode,
                forceRefresh: false,
              );
        if (clientDisconnected) return;
        out.statusCode = HttpStatus.found;
        out.headers.set(HttpHeaders.locationHeader, link.url);
        out.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        out.contentLength = 0;
        await out.close();
        return;
      }

      HttpClientResponse? upstream;
      for (var attempt = 0; attempt < 2; attempt++) {
        if (clientDisconnected) return;
        final link = resolver != null
            ? await resolver(entry.pickCode, forceRefresh: attempt > 0)
            : await client115.fetchDownloadUrl(
                entry.pickCode,
                forceRefresh: attempt > 0,
              );
        if (clientDisconnected) return;

        final upReq = await _upstreamClient.openUrl(
          req.method,
          Uri.parse(link.url),
        );
        activeUpReq = upReq;
        upReq.followRedirects = true;
        upReq.maxRedirects = 5;
        upReq.headers.set(HttpHeaders.userAgentHeader, link.userAgent);
        upReq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        if (link.cookie.isNotEmpty) {
          upReq.headers.set(HttpHeaders.cookieHeader, link.cookie);
        }
        if (rangeHeader != null && rangeHeader.isNotEmpty) {
          upReq.headers.set(HttpHeaders.rangeHeader, rangeHeader);
        }
        final resp = await upReq.close();
        if (clientDisconnected) {
          try {
            upReq.abort();
          } catch (_) {}
          return;
        }
        if ((resp.statusCode == HttpStatus.forbidden ||
                resp.statusCode == HttpStatus.gone) &&
            attempt == 0) {
          await resp.drain<void>();
          if (resolver == null) {
            client115.invalidateDownloadUrlCache(entry.pickCode);
          }
          continue;
        }
        upstream = resp;
        break;
      }

      if (upstream == null || clientDisconnected) {
        if (!clientDisconnected) {
          out.statusCode = HttpStatus.badGateway;
          await out.close();
        }
        return;
      }

      out.statusCode = upstream.statusCode;
      out.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      for (final headerName in const [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.etagHeader,
        HttpHeaders.lastModifiedHeader,
      ]) {
        final v = upstream.headers.value(headerName);
        if (v != null && v.isNotEmpty) {
          out.headers.set(headerName, v);
        }
      }

      final clRaw = upstream.headers.value(HttpHeaders.contentLengthHeader);
      final parsedLength = clRaw != null ? int.tryParse(clRaw.trim()) : null;

      if (req.method == 'HEAD') {
        out.headers.chunkedTransferEncoding = false;
        if (parsedLength != null && parsedLength >= 0) {
          out.headers.set(HttpHeaders.contentLengthHeader, '$parsedLength');
        }
        await upstream.drain<void>();
        await out.close();
        return;
      }

      // CRITICAL for mpv/FFmpeg seek accuracy: set `out.contentLength`
      // directly (not only via header map) so dart:io NEVER falls back to
      // `Transfer-Encoding: chunked` on `206 Partial Content` responses.
      if (parsedLength != null && parsedLength >= 0) {
        out.contentLength = parsedLength;
        out.headers.chunkedTransferEncoding = false;
      }

      final tracked = upstream.map<List<int>>((chunk) {
        _totalBytesStreamed += chunk.length;
        return chunk;
      });
      await out.addStream(tracked);
      await out.close();
    } on SocketException {
      try {
        activeUpReq?.abort();
      } catch (_) {}
    } on HttpException {
      try {
        activeUpReq?.abort();
      } catch (_) {}
    } catch (e) {
      try {
        activeUpReq?.abort();
      } catch (_) {}
      if (!clientDisconnected) {
        try {
          out.statusCode = HttpStatus.badGateway;
          out.write(e.toString());
          await out.close();
        } catch (_) {}
      }
    }
  }
}

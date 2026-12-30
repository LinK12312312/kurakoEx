import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/rust/models.dart';
import 'package:kurako/src/services/cloud_offline_client.dart';
import 'package:kurako/src/services/library_folder_deleter.dart';
import 'package:kurako/src/services/magnet_offline_settings.dart';
import 'package:kurako/src/services/native_115_client.dart';
import 'package:kurako/src/services/native_115_stream_proxy.dart';

void main() {
  group('115 cookie helpers', () {
    test('normalizes cookie order and strips quotes/prefix', () {
      const raw =
          '"Cookie: SEID=mock_seid;\n  CID=mock_cid; UID=123456_R2_99999; foo=bar"';
      expect(
        normalize115Cookie(raw),
        'UID=123456_R2_99999; CID=mock_cid; SEID=mock_seid; foo=bar',
      );
      expect(hasRequired115CookieKeys(raw), isTrue);
      expect(extract115UidFromCookie(raw), '123456');
      expect(extract115TerminalCode(raw), 'R2');
      expect(extract115TerminalLabel(raw), '支付宝小程序');
      expect(detect115AppTypeFromCookie(raw), Native115AppType.alipayMini);
      expect(
        extract115TerminalLabel('UID=123456_R1_999; CID=a; SEID=b'),
        '微信小程序',
      );
      expect(
        extract115TerminalLabel('UID=123456_I1_999; CID=a; SEID=b'),
        '电视端',
      );
      expect(
        extract115TerminalLabel('UID=123456_A1_999; CID=a; SEID=b'),
        '网页端',
      );
    });

    test('rejects cookies missing required keys', () {
      expect(hasRequired115CookieKeys('UID=123_R1; CID=abc'), isFalse);
      expect(hasRequired115CookieKeys(''), isFalse);
    });
  });

  group('115 parsers', () {
    test('distinguishes folders and files and sorts folders first', () {
      final entries = parse115FileEntries([
        {'fid': '101', 'cid': '10', 'n': 'ep01.mkv', 's': 102400},
        {'cid': '20', 'n': 'Season 01', 's': 0},
        {'fid': '102', 'cid': '10', 'n': 'ep02.mkv', 's': 204800},
      ], parentPath: '/动画区/追番库');
      expect(entries.length, 3);
      expect(entries[0].isDirectory, isTrue);
      expect(entries[0].id, '20');
      expect(entries[0].fullPath, '/动画区/追番库/Season 01');
      expect(entries[1].isDirectory, isFalse);
      expect(entries[1].id, '101');
      expect(entries[1].size, 102400);
    });

    test('extracts pickCode and modifiedAt from file entries', () {
      final entries = parse115FileEntries([
        {
          'fid': '201',
          'cid': '10',
          'n': 'ep01.mkv',
          's': 4096,
          'pc': 'abc123pick',
          'te': '1798311584',
        },
        {'cid': '30', 'n': 'SubFolder', 'pc': 'dirpc', 'te': '1798000000'},
      ], parentPath: '/动画区/追番库');
      expect(entries[0].pickCode, 'dirpc');
      expect(entries[0].modifiedAt, 1798000000);
      expect(entries[1].pickCode, 'abc123pick');
      expect(entries[1].modifiedAt, 1798311584);
    });

    test('parses offline task statuses and quota', () {
      final result = parse115OfflineTaskList({
        'quota': 1470,
        'total': 1500,
        'tasks': [
          {
            'info_hash': 'ABCDEF',
            'name': 'Finished Show',
            'size': 500,
            'status': 2,
            'percentDone': 100,
            'file_id': '888',
            'wp_path_id': '777',
          },
          {'info_hash': '1111', 'name': 'Downloading', 'status': 1, 'percentDone': 42.5},
          {'info_hash': '2222', 'name': 'Init', 'status': 0},
          {'info_hash': '3333', 'name': 'Failed', 'status': -1},
        ],
      });
      expect(result.quota?.remaining, 1470);
      expect(result.quota?.total, 1500);
      expect(result.tasks[0].status, CloudOfflineTaskStatus.finished);
      expect(result.tasks[0].infoHash, 'abcdef');
      expect(result.tasks[1].status, CloudOfflineTaskStatus.downloading);
      expect(result.tasks[1].percentDone, 42.5);
      expect(result.tasks[2].status, CloudOfflineTaskStatus.init);
      expect(result.tasks[3].status, CloudOfflineTaskStatus.error);
    });
  });

  group('115 risk control and rate limiter', () {
    test('detects 405/429/911/captcha and triggers cooldown', () {
      final limiter = Native115RateLimiter();
      expect(
        () => detect115RiskOrAuthError(
          statusCode: 405,
          rawBody: '访问被阻断',
          limiter: limiter,
        ),
        throwsA(isA<Native115RiskCooldownException>()),
      );
      expect(limiter.isCoolingDown, isTrue);

      limiter.clearCooldown();
      expect(limiter.isCoolingDown, isFalse);

      expect(
        () => detect115RiskOrAuthError(
          statusCode: 200,
          rawBody: '{}',
          decoded: {'errno': 911, 'error': '请输入验证码'},
          limiter: limiter,
        ),
        throwsA(isA<Native115RiskCooldownException>()),
      );
      expect(limiter.isCoolingDown, isTrue);
    });

    test('detects 990001 session expiry without cooldown', () {
      final limiter = Native115RateLimiter();
      expect(
        () => detect115RiskOrAuthError(
          statusCode: 200,
          rawBody: '{}',
          decoded: {'errno': 990001, 'error': 'user not login'},
          limiter: limiter,
        ),
        throwsA(isA<Native115AuthExpiredException>()),
      );
      expect(limiter.isCoolingDown, isFalse);
    });

    test('executes queued calls serially and blocks during cooldown', () async {
      final limiter = Native115RateLimiter()..setTestingBypassDelay(true);
      final order = <int>[];
      await Future.wait([
        limiter.schedule(() async {
          order.add(1);
          await Future<void>.delayed(const Duration(milliseconds: 10));
          order.add(2);
        }),
        limiter.schedule(() async {
          order.add(3);
        }),
      ]);
      expect(order, [1, 2, 3]);

      limiter.triggerCooldown('test', duration: const Duration(minutes: 5));
      await expectLater(
        limiter.schedule(() async => 'ok'),
        throwsA(isA<Native115RiskCooldownException>()),
      );
      limiter.clearCooldown();
    });
  });

  group('MagnetOfflineConfig migration & deleter protection', () {
    test('defaults new configs to 115 direct and ignores legacy external fields', () {
      final fresh = MagnetOfflineConfig.fromPrefsJson({});
      expect(fresh.channelLabel, '115 网盘直连');
      expect(fresh.activeTargetRootPath, '/动画区/追番库');

      final legacyIgnored = MagnetOfflineConfig.fromPrefsJson({
        'channel': 'cd2',
        'cd2BaseUrl': 'http://192.168.31.2:19798',
        'native115TargetRootPath': '/动画区/追番库',
      });
      expect(legacyIgnored.channelLabel, '115 网盘直连');
      expect(legacyIgnored.activeTargetRootPath, '/动画区/追番库');

      final explicit115 = MagnetOfflineConfig.fromPrefsJson(
        {'native115TargetRootPath': '/动画区/追番库'},
        native115Cookie: 'UID=123_R1; CID=abc; SEID=xyz',
      );
      expect(explicit115.isActiveChannelConfigured, isTrue);
      expect(explicit115.toPrefsJson().containsKey('native115Cookie'), isFalse);
    });

    test('protects native115 root and staging directories from deletion', () {
      const cfg = MagnetOfflineConfig(
        native115TargetRootPath: '/动画区/追番库',
        native115StagingPath: '/动画区/暂存区',
      );
      final plan = resolveAnimeDeletionPlan(
        episodes: const [
          Episode(
            id: 1,
            animeId: 1,
            filePath: 'http://192.168.31.2:19798/dav/动画区/追番库/01.mkv',
            fileName: '01.mkv',
            watched: false,
            lastPositionMs: 0,
            durationMs: 0,
            sourceType: 'webdav',
            isNewFile: false,
            isDownloaded: false,
          ),
        ],
        libraryFolders: const [],
        offlineConfig: cfg,
      );
      expect(plan.canDelete, isFalse);
    });
  });

  group('Stage 2: m115 cipher, cloud115 URIs, proxy & deleter', () {
    test('m115Encode produces valid base64 of 128-byte RSA blocks', () {
      final key = m115GenerateKey();
      expect(key.length, 16);
      final encoded = m115Encode(
        utf8.encode('{"pickcode":"sample_pc_123"}'),
        key,
      );
      final raw = base64.decode(encoded);
      expect(raw.length % 128, 0);
      expect(raw.isNotEmpty, isTrue);
    });

    test('cloud115 folder and file URI round-trip with CJK and special chars', () {
      final folderUri = buildCloud115FolderUri('/动画区/追番库/TV版');
      expect(folderUri, 'cloud115:///动画区/追番库/TV版');
      expect(parseCloud115Uri(folderUri).cloudPath, '/动画区/追番库/TV版');

      final fileUri = buildCloud115FileUri(
        '/动画区/追番库/TV版/Re：从零 [S04]/ep 01.mkv',
        pickCode: 'pc_9876',
        fileId: 'fid_555',
      );
      final parsed = parseCloud115Uri(fileUri);
      expect(parsed.cloudPath, '/动画区/追番库/TV版/Re：从零 [S04]/ep 01.mkv');
      expect(parsed.pickCode, 'pc_9876');
      expect(parsed.fileId, 'fid_555');
    });

    test('Native115StreamProxy returns 404 for unknown token', () async {
      final base = await Native115StreamProxy.instance.ensureRunningForTest();
      expect(Native115StreamProxy.instance.isProxyUrl('$base/abc'), isTrue);
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse('$base/nonexistent_token/a.mkv'));
        final resp = await req.close();
        await resp.drain<void>();
        expect(resp.statusCode, HttpStatus.notFound);
      } finally {
        client.close(force: true);
      }
    });

    test('resolveAnimeDeletionPlan supports cloud115 subfolders and blocks roots', () {
      const cfg = MagnetOfflineConfig(
        native115TargetRootPath: '/动画区/追番库',
        native115StagingPath: '/动画区/暂存区',
      );
      final allowed = resolveAnimeDeletionPlan(
        episodes: [
          Episode(
            id: 1,
            animeId: 1,
            filePath: buildCloud115FileUri(
              '/动画区/追番库/TV版/某番剧 (2026)/ep01.mkv',
              pickCode: 'pc1',
            ),
            fileName: 'ep01.mkv',
            watched: false,
            lastPositionMs: 0,
            durationMs: 0,
            sourceType: 'cloud115',
            isNewFile: false,
            isDownloaded: false,
          ),
        ],
        libraryFolders: const [
          LibraryFolder(
            id: 1,
            path: 'cloud115:///动画区/追番库',
            addedAt: 0,
            priority: 0,
            sourceType: 'cloud115',
          ),
        ],
        offlineConfig: cfg,
      );
      expect(allowed.canDelete, isTrue);
      expect(allowed.targets.single.kind, DeletionSourceKind.cloud115);
      expect(allowed.targets.single.rawTarget, '/动画区/追番库/TV版/某番剧 (2026)');

      final blocked = resolveAnimeDeletionPlan(
        episodes: [
          Episode(
            id: 2,
            animeId: 2,
            filePath: buildCloud115FileUri(
              '/动画区/追番库/ep01.mkv',
              pickCode: 'pc2',
            ),
            fileName: 'ep01.mkv',
            watched: false,
            lastPositionMs: 0,
            durationMs: 0,
            sourceType: 'cloud115',
            isNewFile: false,
            isDownloaded: false,
          ),
        ],
        libraryFolders: const [
          LibraryFolder(
            id: 1,
            path: 'cloud115:///动画区/追番库',
            addedAt: 0,
            priority: 0,
            sourceType: 'cloud115',
          ),
        ],
        offlineConfig: cfg,
      );
      expect(blocked.canDelete, isFalse);
    });

    test('resolve115RedirectOrThrow classifies captcha, login, and safe 115 redirects', () {
      final limiter = Native115RateLimiter();
      final reqUri = Uri.parse('https://proapi.115.com/app/chrome/downurl');

      expect(
        () => Native115Client.resolve115RedirectOrThrow(
          statusCode: 302,
          requestUri: reqUri,
          locationHeader: 'https://captchaapi.115.com/?ac=security_code',
          limiter: limiter,
        ),
        throwsA(isA<Native115RiskCooldownException>()),
      );
      expect(limiter.isCoolingDown, isTrue);

      expect(
        () => Native115Client.resolve115RedirectOrThrow(
          statusCode: 302,
          requestUri: reqUri,
          locationHeader: 'https://115.com/?ct=login',
        ),
        throwsA(isA<Native115AuthExpiredException>()),
      );

      final safe = Native115Client.resolve115RedirectOrThrow(
        statusCode: 302,
        requestUri: reqUri,
        locationHeader: 'https://proapi.115.com/app/chrome/downurl?v=2',
      );
      expect(safe?.host, 'proapi.115.com');
      expect(safe?.path, '/app/chrome/downurl');

      expect(
        () => Native115Client.resolve115RedirectOrThrow(
          statusCode: 302,
          requestUri: reqUri,
          locationHeader: 'https://115.com/',
        ),
        throwsA(
          isA<CloudOfflineException>().having(
            (e) => e.message,
            'message',
            contains('115.com/'),
          ),
        ),
      );
    });

    test('Native115StreamProxy serves exact non-chunked 206 Range seeks and HEAD', () async {
      final payload = Uint8List.fromList(List<int>.generate(4096, (i) => i % 251));
      final fakeCdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => fakeCdn.close(force: true));
      fakeCdn.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader);
        final res = req.response;
        res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        res.headers.set(HttpHeaders.contentTypeHeader, 'video/x-matroska');
        if (range != null && range.startsWith('bytes=')) {
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = parts[1].isEmpty
              ? payload.length - 1
              : int.parse(parts[1]).clamp(start, payload.length - 1);
          final slice = payload.sublist(start, end + 1);
          res.statusCode = HttpStatus.partialContent;
          res.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${payload.length}',
          );
          if (req.method == 'HEAD') {
            res.headers.set(HttpHeaders.contentLengthHeader, '${slice.length}');
            await res.close();
            return;
          }
          res.contentLength = slice.length;
          res.add(slice);
          await res.close();
          return;
        }
        res.statusCode = HttpStatus.ok;
        if (req.method == 'HEAD') {
          res.headers.set(HttpHeaders.contentLengthHeader, '${payload.length}');
          await res.close();
          return;
        }
        res.contentLength = payload.length;
        res.add(payload);
        await res.close();
      });

      final proxy = Native115StreamProxy.instance;
      proxy.debugLinkResolver = (pc, {required forceRefresh}) async =>
          Native115DownloadLink(
            url: 'http://127.0.0.1:${fakeCdn.port}/video.mkv',
            cookie: 'UID=1; CID=2; SEID=3',
            userAgent: kNative115UserAgent,
            fileName: 'video.mkv',
            fileSize: payload.length,
            fetchedAt: DateTime.now(),
          );
      addTearDown(() => proxy.debugLinkResolver = null);

      final proxyUrl = await proxy.registerPlayable(
        pickCode: 'test_pc',
        fileName: 'video.mkv',
        cookie: 'UID=1; CID=2; SEID=3',
        prewarm: true,
      );
      addTearDown(() => proxy.unregisterPlayable(proxyUrl));

      final client = HttpClient()..autoUncompress = false;
      addTearDown(() => client.close(force: true));

      // Verify HEAD returns exact length without chunked encoding.
      final headReq = await client.headUrl(Uri.parse(proxyUrl));
      final headResp = await headReq.close();
      expect(headResp.statusCode, HttpStatus.ok);
      expect(headResp.headers.value(HttpHeaders.contentLengthHeader), '4096');
      expect(headResp.headers.value(HttpHeaders.transferEncodingHeader), isNull);
      await headResp.drain<void>();

      // Verify multiple random Range seeks return exact slices, exact Content-Length,
      // and NEVER Transfer-Encoding: chunked.
      for (final (start, end) in [(0, 63), (2048, 3071), (512, 767), (10, 49)]) {
        final req = await client.getUrl(Uri.parse(proxyUrl));
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
        final resp = await req.close();
        expect(resp.statusCode, HttpStatus.partialContent);
        expect(
          resp.headers.value(HttpHeaders.contentRangeHeader),
          'bytes $start-$end/4096',
        );
        expect(resp.contentLength, end - start + 1);
        expect(
          resp.headers.value(HttpHeaders.transferEncodingHeader),
          isNull,
          reason: '206 Partial Content must not use chunked encoding',
        );
        final body = await resp.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        expect(body, payload.sublist(start, end + 1));
      }
    });

    test('Native115StreamProxy registerDirectRedirect returns 302 Location and headers', () async {
      final proxy = Native115StreamProxy.instance;
      proxy.debugLinkResolver = (pc, {required forceRefresh}) async =>
          Native115DownloadLink(
            url: 'https://cdn.example.115.com/stream/$pc.mkv?t=123',
            cookie: 'UID=1_R2_1; CID=2; SEID=3',
            userAgent: kNative115UserAgent,
            fileName: 'ep01.mkv',
            fileSize: 1024,
            fetchedAt: DateTime.now(),
          );
      addTearDown(() => proxy.debugLinkResolver = null);

      final reg = await proxy.registerDirectRedirect(
        pickCode: 'pc_direct',
        fileName: 'ep01.mkv',
        cookie: 'UID=1_R2_1; CID=2; SEID=3',
      );
      addTearDown(() => proxy.unregisterPlayable(reg.proxyUrl));

      expect(reg.httpHeaders['User-Agent'], contains('115disk/'));
      expect(reg.httpHeaders['Cookie'], contains('UID=1_R2_1'));
      expect(reg.httpHeaders['Referer'], 'https://115.com/');

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(Uri.parse(reg.proxyUrl));
      req.followRedirects = false;
      final resp = await req.close();
      expect(resp.statusCode, HttpStatus.found);
      expect(
        resp.headers.value(HttpHeaders.locationHeader),
        'https://cdn.example.115.com/stream/pc_direct.mkv?t=123',
      );
      expect(resp.headers.value(HttpHeaders.cacheControlHeader), 'no-store');
      await resp.drain<void>();
    });

    test('Native115StreamProxy downloadProxyToTempFile downloads subtitle bytes and rejects non-proxy URLs', () async {
      const sampleSub = '[Script Info]\nTitle: Kurako Test\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,你好\n';
      final expectedBytes = utf8.encode(sampleSub);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      unawaited(
        server.forEach((req) async {
          req.response.contentLength = expectedBytes.length;
          req.response.add(expectedBytes);
          await req.response.close();
        }),
      );

      final proxy = Native115StreamProxy.instance;
      proxy.debugLinkResolver = (pc, {required forceRefresh}) async =>
          Native115DownloadLink(
            url: 'http://127.0.0.1:${server.port}/sub.ass',
            cookie: 'UID=1_R2_1; CID=2; SEID=3',
            userAgent: kNative115UserAgent,
            fileName: 'ep01.sc.ass',
            fileSize: expectedBytes.length,
            fetchedAt: DateTime.now(),
          );
      addTearDown(() => proxy.debugLinkResolver = null);

      final proxyUrl = await proxy.registerPlayable(
        pickCode: 'pc_sub',
        fileName: 'ep01.sc.ass',
        cookie: 'UID=1_R2_1; CID=2; SEID=3',
        prewarm: false,
      );
      addTearDown(() => proxy.unregisterPlayable(proxyUrl));

      final tempDir = await Directory.systemTemp.createTemp('kurako_sub_proxy_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final localPath = await proxy.downloadProxyToTempFile(
        proxyUrl,
        cacheDir: tempDir,
        fileName: 'ep01:sc?.ass',
      );
      final actualBytes = await File(localPath).readAsBytes();
      expect(actualBytes, expectedBytes);

      await expectLater(
        proxy.downloadProxyToTempFile(
          'https://example.com/not-a-proxy.ass',
          cacheDir: tempDir,
          fileName: 'bad.ass',
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/services/auto_chase_service.dart';
import 'package:kurako/src/services/bangumi_discovery_service.dart';
import 'package:kurako/src/services/magnet_search_service.dart';
import 'package:kurako/src/services/mikan_direct_source.dart';

MagnetSearchItem _item({
  required String hash,
  required String title,
  String subgroup = '',
  int? seeders,
  bool isCollection = false,
  String resolution = '1080p',
  String subtitleHint = '简日',
  int? episodeNo,
  DateTime? publishedAt,
}) {
  return MagnetSearchItem(
    infoHash: hash,
    magnetUri: 'magnet:?xt=urn:btih:$hash',
    title: title,
    subgroup: subgroup,
    sizeBytes: 500 * 1024 * 1024,
    sizeLabel: '500 MB',
    seeders: seeders,
    publishedAt: publishedAt ?? DateTime(2026, 10, 10),
    sources: const ['AnimeGarden'],
    isCollection: isCollection,
    resolution: resolution,
    subtitleHint: subtitleHint,
    episodeNo: episodeNo,
  );
}

AutoChaseSubscription _sub({
  String subgroup = '',
  bool chineseSubOnly = true,
  String preferredResolution = '',
  bool singleEpisodeOnly = true,
  List<String> includeKeywords = const [],
  List<String> excludeKeywords = const [],
  int episodeOffset = 0,
  int startAfterEpisode = 0,
  Set<int> downloadedEpisodes = const {},
  Set<String> downloadedHashes = const {},
}) {
  return AutoChaseSubscription(
    id: 'bgm_123',
    subjectId: 123,
    title: '测试番剧',
    originalTitle: 'Test Anime',
    coverUrl: 'https://lain.bgm.tv/pic/cover/m/123.jpg',
    airDate: '2026-10-01',
    airWeekday: 4,
    totalEps: 12,
    season: 2,
    subgroup: subgroup,
    chineseSubOnly: chineseSubOnly,
    preferredResolution: preferredResolution,
    singleEpisodeOnly: singleEpisodeOnly,
    includeKeywords: includeKeywords,
    excludeKeywords: excludeKeywords,
    episodeOffset: episodeOffset,
    startAfterEpisode: startAfterEpisode,
    downloadedEpisodes: downloadedEpisodes,
    downloadedHashes: downloadedHashes,
    createdAt: DateTime(2026, 10, 1),
  );
}

void main() {
  group('extractAutoChaseSubgroups', () {
    test('groups single episodes, ignores collections, sorts by count desc', () {
      final items = [
        _item(
          hash: 'a' * 40,
          title: '[LoliHouse] Test Anime [01-12 合集][1080p][简繁]',
          subgroup: 'LoliHouse',
          isCollection: true,
        ),
        _item(
          hash: 'b' * 40,
          title: '[Nekomoe] Test Anime - 01 [1080p][简日]',
          subgroup: 'Nekomoe',
          episodeNo: 1,
          resolution: '1080p',
          subtitleHint: '简日',
        ),
        _item(
          hash: 'c' * 40,
          title: '[Nekomoe] Test Anime - 02 [1080p][简日]',
          subgroup: 'Nekomoe',
          episodeNo: 2,
          resolution: '1080p',
          subtitleHint: '简日',
        ),
        _item(
          hash: 'd' * 40,
          title: '[Nekomoe] Test Anime - 03 [2160p][简日]',
          subgroup: 'Nekomoe',
          episodeNo: 3,
          resolution: '2160p',
          subtitleHint: '简日',
        ),
        _item(
          hash: 'e' * 40,
          title: '[Sakurato] Test Anime - 01 [1080p][简日]',
          subgroup: 'Sakurato',
          episodeNo: 1,
          resolution: '1080p',
          subtitleHint: '简日',
        ),
        _item(
          hash: 'f' * 40,
          title: '[Sakurato] Test Anime - 02 [1080p][简日]',
          subgroup: 'Sakurato',
          episodeNo: 2,
          resolution: '1080p',
          subtitleHint: '简日',
        ),
      ];

      final groups = extractAutoChaseSubgroups(items);
      expect(groups.map((g) => g.subgroup).toList(), ['Nekomoe', 'Sakurato']);
      expect(groups[0].episodeCount, 3);
      expect(groups[0].latestEpisode, 3);
      expect(groups[0].resolutions, containsAll(['1080p', '2160p']));
      expect(groups[0].hasChineseSub, isTrue);
      expect(groups[1].episodeCount, 2);
      expect(groups[1].latestEpisode, 2);
    });
  });

  group('matchAutoChaseCandidates', () {
    test('filters subgroup, chineseSubOnly, resolution, and singleEpisodeOnly', () {
      final items = [
        _item(
          hash: '1' * 40,
          title: '[Nekomoe] Test Anime - 01 [1080p][简日]',
          subgroup: 'Nekomoe',
          episodeNo: 1,
          resolution: '1080p',
          subtitleHint: '简日',
        ),
        _item(
          hash: '2' * 40,
          title: '[Nekomoe] Test Anime - 02 [720p][简日]',
          subgroup: 'Nekomoe',
          episodeNo: 2,
          resolution: '720p',
          subtitleHint: '简日',
        ),
        _item(
          hash: '3' * 40,
          title: '[Nekomoe] Test Anime - 03 [1080p][RAW]',
          subgroup: 'Nekomoe',
          episodeNo: 3,
          resolution: '1080p',
          subtitleHint: '',
        ),
        _item(
          hash: '4' * 40,
          title: '[OtherGroup] Test Anime - 04 [1080p][简日]',
          subgroup: 'OtherGroup',
          episodeNo: 4,
          resolution: '1080p',
          subtitleHint: '简日',
        ),
        _item(
          hash: '5' * 40,
          title: '[Nekomoe] Test Anime [01-12][1080p][简日]',
          subgroup: 'Nekomoe',
          isCollection: true,
          episodeNo: 5,
          resolution: '1080p',
          subtitleHint: '简日',
        ),
      ];

      final strict = matchAutoChaseCandidates(
        sub: _sub(
          subgroup: 'nekomoe',
          chineseSubOnly: true,
          preferredResolution: '1080p',
          singleEpisodeOnly: true,
        ),
        searchItems: items,
      );
      expect(strict.map((m) => m.episodeNo).toList(), [1]);

      final loose = matchAutoChaseCandidates(
        sub: _sub(
          subgroup: '',
          chineseSubOnly: false,
          preferredResolution: '',
          singleEpisodeOnly: true,
        ),
        searchItems: items,
      );
      expect(loose.map((m) => m.episodeNo).toList(), [1, 2, 3, 4]);
    });

    test('applies episodeOffset, startAfterEpisode, and skips downloaded items', () {
      final items = [
        _item(hash: 'a' * 40, title: '[Grp] Show - 13 [1080p][简日]', episodeNo: 13),
        _item(hash: 'b' * 40, title: '[Grp] Show - 14 [1080p][简日]', episodeNo: 14),
        _item(hash: 'c' * 40, title: '[Grp] Show - 15 [1080p][简日]', episodeNo: 15),
        _item(hash: 'd' * 40, title: '[Grp] Show - 16 [1080p][简日]', episodeNo: 16),
      ];

      final matched = matchAutoChaseCandidates(
        sub: _sub(
          episodeOffset: -12,
          startAfterEpisode: 1,
          downloadedEpisodes: {2},
          downloadedHashes: {'d' * 40},
        ),
        searchItems: items,
      );
      expect(matched.map((m) => m.episodeNo).toList(), [3]);
    });

    test('applies includeKeywords and word-boundary excludeKeywords', () {
      final items = [
        _item(
          hash: '1' * 40,
          title: '[Grp] Strawberry Panic - 01 [1080p][简日][WEB-DL]',
          episodeNo: 1,
        ),
        _item(
          hash: '2' * 40,
          title: '[Grp] Test - 02 [1080p][HEVC][简日][WEB-DL]',
          episodeNo: 2,
        ),
        _item(
          hash: '3' * 40,
          title: '[Grp] Test - 03 [1080p][raw][简日][WEB-DL]',
          episodeNo: 3,
        ),
        _item(
          hash: '4' * 40,
          title: '[Grp] Test - 04 [1080p][简日][BDRip]',
          episodeNo: 4,
        ),
      ];

      final matched = matchAutoChaseCandidates(
        sub: _sub(
          includeKeywords: ['WEB-DL'],
          excludeKeywords: ['raw', 'HEVC'],
        ),
        searchItems: items,
      );
      // "Strawberry" contains "raw" as substring, must NOT be excluded by word-boundary.
      expect(matched.map((m) => m.episodeNo).toList(), [1]);
    });

    test('deduplicates same episode preferring v2 > v1, Chinese sub, higher seeders', () {
      final items = [
        _item(
          hash: '1' * 40,
          title: '[Grp] Show - 05 [1080p][简日]',
          episodeNo: 5,
          seeders: 100,
          subtitleHint: '简日',
        ),
        _item(
          hash: '2' * 40,
          title: '[Grp] Show - 05v2 [1080p][简日]',
          episodeNo: 5,
          seeders: 10,
          subtitleHint: '简日',
        ),
        _item(
          hash: '3' * 40,
          title: '[Grp] Show - 06 [1080p]',
          episodeNo: 6,
          seeders: 200,
          subtitleHint: '',
        ),
        _item(
          hash: '4' * 40,
          title: '[Grp] Show - 06 [1080p][简日]',
          episodeNo: 6,
          seeders: 5,
          subtitleHint: '简日',
        ),
        _item(
          hash: '5' * 40,
          title: '[Grp] Show - 07 [1080p][简日]',
          episodeNo: 7,
          seeders: 5,
          subtitleHint: '简日',
        ),
        _item(
          hash: '6' * 40,
          title: '[Grp] Show - 07 [1080p][简日]',
          episodeNo: 7,
          seeders: 80,
          subtitleHint: '简日',
        ),
      ];

      final matched = matchAutoChaseCandidates(
        sub: _sub(chineseSubOnly: false),
        searchItems: items,
      );
      expect(matched.map((m) => m.episodeNo).toList(), [5, 6, 7]);
      expect(matched[0].item.infoHash, '2' * 40);
      expect(matched[1].item.infoHash, '4' * 40);
      expect(matched[2].item.infoHash, '6' * 40);
    });
  });

  group('AutoChaseSubscription JSON round-trip', () {
    test('preserves all fields accurately', () {
      final original = AutoChaseSubscription(
        id: 'bgm_999',
        subjectId: 999,
        title: '葬送的芙莉莲',
        originalTitle: '葬送のフリーレン',
        coverUrl: 'https://lain.bgm.tv/pic/cover/m/999.jpg',
        airDate: '2026-01-16',
        airWeekday: 5,
        totalEps: 28,
        season: 2,
        subgroup: 'Nekomoe kissaten',
        rssUrl: 'https://mikanani.me/RSS/Bangumi?bangumiId=3821&subgroupid=1212',
        sourceType: 'mikan',
        mikanBangumiId: '3821',
        mikanSubgroupId: '1212',
        chineseSubOnly: true,
        preferredResolution: '1080p',
        singleEpisodeOnly: true,
        includeKeywords: const ['简日', 'WEB-DL'],
        excludeKeywords: const ['720p', 'raw'],
        episodeOffset: -28,
        startAfterEpisode: 4,
        downloadedEpisodes: const {5, 6, 7},
        downloadedHashes: const {'abc123', 'def456'},
        enabled: false,
        lastCheckedAt: DateTime.utc(2026, 12, 28, 12, 0),
        lastStatus: '已自动入库第 07 集',
        createdAt: DateTime.utc(2026, 12, 1, 8, 30),
      );

      final encoded = jsonEncode(original.toJson());
      final decoded = AutoChaseSubscription.fromJson(
        Map<String, dynamic>.from(jsonDecode(encoded) as Map),
      );

      expect(decoded.id, original.id);
      expect(decoded.subjectId, original.subjectId);
      expect(decoded.title, original.title);
      expect(decoded.originalTitle, original.originalTitle);
      expect(decoded.coverUrl, original.coverUrl);
      expect(decoded.airDate, original.airDate);
      expect(decoded.airWeekday, 5);
      expect(decoded.weekdayDisplay, '周五');
      expect(decoded.totalEps, 28);
      expect(decoded.season, 2);
      expect(decoded.subgroup, 'Nekomoe kissaten');
      expect(decoded.rssUrl, original.rssUrl);
      expect(decoded.sourceType, 'mikan');
      expect(decoded.mikanBangumiId, '3821');
      expect(decoded.mikanSubgroupId, '1212');
      expect(decoded.chineseSubOnly, isTrue);
      expect(decoded.preferredResolution, '1080p');
      expect(decoded.singleEpisodeOnly, isTrue);
      expect(decoded.includeKeywords, ['简日', 'WEB-DL']);
      expect(decoded.excludeKeywords, ['720p', 'raw']);
      expect(decoded.episodeOffset, -28);
      expect(decoded.startAfterEpisode, 4);
      expect(decoded.downloadedEpisodes, {5, 6, 7});
      expect(decoded.downloadedHashes, {'abc123', 'def456'});
      expect(decoded.enabled, isFalse);
      expect(decoded.lastCheckedAt, original.lastCheckedAt);
      expect(decoded.lastStatus, '已自动入库第 07 集');
      expect(decoded.progressLabel, '已追 3 / 28 集');
    });
  });

  group('Mikanani direct source parsers', () {
    test('decodeHtmlEntities decodes hex, decimal, and named entities', () {
      expect(decodeHtmlEntities('Zzz&#x7761;&#x4E0D;&#x9192;'), 'Zzz睡不醒');
      expect(decodeHtmlEntities('7&#xB3;ACG &amp; &#26376;'), '7³ACG & 月');
    });

    test('isLikelyFakeSubgroupName rejects dates/numbers/codec tags only', () {
      expect(isLikelyFakeSubgroupName('250331'), isTrue);
      expect(isLikelyFakeSubgroupName('2022.04.06'), isTrue);
      expect(isLikelyFakeSubgroupName('2024-05-29'), isTrue);
      expect(isLikelyFakeSubgroupName('1080p'), isTrue);
      expect(isLikelyFakeSubgroupName('HEVC'), isTrue);
      expect(isLikelyFakeSubgroupName('Nesuto个人发布'), isFalse);
      expect(isLikelyFakeSubgroupName('LoliHouse'), isFalse);
      expect(isLikelyFakeSubgroupName('7³ACG'), isFalse);
    });

    test('parseMikanSearchHtml and parseMikanBangumiPageHtml extract entries and subgroups', () {
      const searchHtml = '''
        <a href="/Home/Bangumi/4132">
          <span data-src="/images/Bangumi/202611/abc.jpg" class="b-lazy"></span>
          <div class="an-text" title="&#x611A;&#x8005;&#x4E4B;&#x591C;"></div>
        </a>
      ''';
      final cands = parseMikanSearchHtml(
        searchHtml,
        baseUrl: 'https://mikanani.me',
      );
      expect(cands.length, 1);
      expect(cands.first.bangumiId, '4132');
      expect(cands.first.title, '愚者之夜');
      expect(
        cands.first.coverUrl,
        'https://mikanani.me/images/Bangumi/202611/abc.jpg',
      );

      const pageHtml = '''
        <a href="https://bgm.tv/subject/661692">Bangumi</a>
        <ul>
          <li class="leftbar-item">
            <span><a class="subgroup-name subgroup-1252" data-anchor="#1252">Nesuto&#x4E2A;&#x4EBA;&#x53D1;&#x5E03;</a></span>
            <span class="date"> 11/29/2026 </span>
          </li>
          <li class="leftbar-item">
            <span><a class="subgroup-name subgroup-202" data-anchor="#202">&#x751F;&#x8089;/&#x4E0D;&#x660E;&#x5B57;&#x5E55;</a></span>
            <span class="date"> 12/15/2026 </span>
          </li>
        </ul>
        <div class="subgroup-text" id="202">&#x751F;&#x8089;/&#x4E0D;&#x660E;&#x5B57;&#x5E55; <a href="/RSS/Bangumi?bangumiId=4132&subgroupid=202" class="mikan-rss"></a></div>
        <table><tbody>
          <tr>
            <td><input data-magnet="magnet:?xt=urn:btih:d679197c5a8026988f6cfb59b8542bae3bed74e5" /></td>
            <td><a class="magnet-link-wrap" href="/Home/Episode/d679197c5a8026988f6cfb59b8542bae3bed74e5">Fool Night - 01 [1080p][RAW]</a></td>
            <td>1.2 GB</td>
            <td>2026/12/15 10:00</td>
          </tr>
        </tbody></table>
        <div class="subgroup-text" id="1252"><a href="/Home/PublishGroup/1024">Nesuto&#x4E2A;&#x4EBA;&#x53D1;&#x5E03;</a> <a href="/RSS/Bangumi?bangumiId=4132&subgroupid=1252" class="mikan-rss"></a></div>
        <table><tbody>
          <tr>
            <td><input data-magnet="magnet:?xt=urn:btih:e09f9f8dd135eae415fd3eb3b88d7c57af5ad459" /></td>
            <td><a class="magnet-link-wrap" href="/Home/Episode/e09f9f8dd135eae415fd3eb3b88d7c57af5ad459">[NEST] &#x611A;&#x8005;&#x4E4B;&#x591C; [01-12Fin][1080p][&#x7B80;&#x7E41;&#x65E5;&#x5185;&#x5C01;]</a></td>
            <td>11.7 GB</td>
            <td>2026/11/29 16:31</td>
          </tr>
        </tbody></table>
      ''';

      final detail = parseMikanBangumiPageHtml(
        pageHtml,
        bangumiId: '4132',
        baseUrl: 'https://mikanani.me',
      );
      expect(detail.bgmSubjectId, 661692);
      // Sorted: Chinese subgroup first, 生肉 second, aggregate 'all' last.
      expect(detail.groups.map((g) => g.subgroupId).toList(), ['1252', '202', 'all']);
      final nest = detail.groups.first;
      expect(nest.subgroupName, 'Nesuto个人发布');
      expect(nest.updateDate, '11/29/2026');
      expect(
        nest.rssUrl,
        'https://mikanani.me/RSS/Bangumi?bangumiId=4132&subgroupid=1252',
      );
      expect(nest.items.length, 1);
      expect(nest.items.first.sizeLabel, '11.7 GB');
      expect(nest.items.first.publishedAt, DateTime(2026, 11, 29, 16, 31));
      expect(nest.items.first.isCollection, isTrue);
      expect(nest.items.first.hasChineseSubtitle, isTrue);
    });
  });

  group('evaluateAutoChasePreview & airing status', () {
    test('reports exact match and skip reasons and allows collections when toggled off', () {
      final items = [
        _item(
          hash: '1' * 40,
          title: '[NEST] Fool Night [01-12Fin][1080p][简繁]',
          isCollection: true,
        ),
        _item(
          hash: '2' * 40,
          title: '[Grp] Show - 01 [1080p][简日]',
          episodeNo: 1,
        ),
        _item(
          hash: '3' * 40,
          title: '[Grp] Show - 02 [1080p][简日]',
          episodeNo: 2,
        ),
        _item(
          hash: '4' * 40,
          title: '[Grp] Show - 03 [1080p][RAW]',
          episodeNo: 3,
          subtitleHint: '',
        ),
        _item(
          hash: '5' * 40,
          title: '[Grp] Show - 04 [1080p][简日][720p]',
          episodeNo: 4,
        ),
      ];

      final strict = evaluateAutoChasePreview(
        sub: _sub(
          singleEpisodeOnly: true,
          startAfterEpisode: 1,
          excludeKeywords: ['720p'],
        ),
        items: items,
      );
      expect(strict[0].willDownload, isFalse);
      expect(strict[0].statusLabel, contains('合集'));
      expect(strict[1].willDownload, isFalse);
      expect(strict[1].statusLabel, '≤起始集');
      expect(strict[2].willDownload, isTrue);
      expect(strict[2].statusLabel, contains('将自动下载'));
      expect(strict[3].willDownload, isFalse);
      expect(strict[3].statusLabel, '非简体中文字幕');
      expect(strict[4].willDownload, isFalse);
      expect(strict[4].statusLabel, contains('720p'));

      final allowColl = evaluateAutoChasePreview(
        sub: _sub(singleEpisodeOnly: false),
        items: [items[0]],
      );
      expect(allowColl.single.willDownload, isTrue);
      expect(allowColl.single.statusLabel, contains('合集'));
    });

    test('isAnimeAiringOrUpcoming identifies upcoming, ongoing, and finished anime', () {
      final now = DateTime(2026, 12, 29);
      expect(
        isAnimeAiringOrUpcoming(airDate: '2027-01-10', eps: 12, now: now),
        isTrue,
      );
      expect(
        isAnimeAiringOrUpcoming(airDate: '2026-11-01', eps: 12, now: now),
        isTrue,
      );
      expect(
        isAnimeAiringOrUpcoming(airDate: '2025-01-01', eps: 12, now: now),
        isFalse,
      );
      expect(
        isAnimeAiringOrUpcoming(
          airDate: '2026-11-26',
          eps: 12,
          endDate: '2026-11-26',
          now: now,
        ),
        isFalse,
      );
    });
  });

  group('4-way subtitle mode, manual skip & airing fallback', () {
    test('separates simplified and traditional Chinese accurately (no mixing)', () {
      final tc1 = _item(
        hash: 'a' * 40,
        title: '【喵萌奶茶屋】★01月新番★[魂环 / Spirit Circle][01][1080p][繁日雙語]',
        episodeNo: 1,
        subtitleHint: '繁日',
        publishedAt: DateTime(2026, 12, 28, 1, 59),
      );
      final sc1 = _item(
        hash: 'b' * 40,
        title: '【喵萌奶茶屋】★01月新番★[魂环 / Spirit Circle][01][1080p][简日双语]',
        episodeNo: 1,
        subtitleHint: '简日',
        publishedAt: DateTime(2026, 12, 27, 15, 4),
      );
      final dual2 = _item(
        hash: 'c' * 40,
        title: '[NEST] 愚者之夜 - 02 [1080p][简繁日内封]',
        episodeNo: 2,
        subtitleHint: '简繁',
      );

      final scOnly = evaluateAutoChasePreview(
        sub: _sub().copyWith(subtitleMode: AutoChaseSubtitleMode.simplifiedOnly),
        items: [tc1, sc1, dual2],
      );
      expect(scOnly[0].willDownload, isFalse);
      expect(scOnly[0].statusLabel, contains('纯繁体'));
      expect(scOnly[1].willDownload, isTrue);
      expect(scOnly[2].willDownload, isTrue);

      final tcOnly = evaluateAutoChasePreview(
        sub: _sub().copyWith(
          subtitleMode: AutoChaseSubtitleMode.traditionalOnly,
        ),
        items: [tc1, sc1, dual2],
      );
      expect(tcOnly[0].willDownload, isTrue);
      expect(tcOnly[1].willDownload, isFalse);
      expect(tcOnly[1].statusLabel, contains('纯简体'));
      expect(tcOnly[2].willDownload, isTrue);

      // anyChinese prefers simplified even when traditional is published later.
      final anyZh = matchAutoChaseCandidates(
        sub: _sub().copyWith(subtitleMode: AutoChaseSubtitleMode.anyChinese),
        searchItems: [tc1, sc1],
      );
      expect(anyZh.single.item.infoHash, sc1.infoHash);
    });

    test('persists skippedEpisodes and skippedHashes and skips them in checks', () {
      final sub = _sub().copyWith(
        subtitleMode: AutoChaseSubtitleMode.simplifiedOnly,
        skippedEpisodes: {1},
        skippedHashes: {'b' * 40},
      );
      final encoded = jsonEncode(sub.toJson());
      final decoded = AutoChaseSubscription.fromJson(
        Map<String, dynamic>.from(jsonDecode(encoded) as Map),
      );
      expect(decoded.subtitleMode, AutoChaseSubtitleMode.simplifiedOnly);
      expect(decoded.skippedEpisodes, {1});
      expect(decoded.skippedHashes, {'b' * 40});

      final items = [
        _item(hash: 'a' * 40, title: '[Grp] Show - 01 [1080p][简日]', episodeNo: 1),
        _item(hash: 'b' * 40, title: '[Grp] Show - 02 [1080p][简日]', episodeNo: 2),
        _item(hash: 'c' * 40, title: '[Grp] Show - 03 [1080p][简日]', episodeNo: 3),
      ];
      final pv = evaluateAutoChasePreview(sub: decoded, items: items);
      expect(pv[0].willDownload, isFalse);
      expect(pv[0].statusLabel, '已手动跳过');
      expect(pv[1].willDownload, isFalse);
      expect(pv[1].statusLabel, '已手动跳过');
      expect(pv[2].willDownload, isTrue);
    });

    test('filters Hi-Res/manga/OST fake groups in fallback', () {
      expect(isLikelyFakeSubgroupName('Hi-Res'), isTrue);
      expect(isLikelyFakeSubgroupName('漫画'), isTrue);
      expect(isLikelyFakeSubgroupName('OST'), isTrue);
      expect(isLikelyFakeSubgroupName('FLAC'), isTrue);
    });

    test('analyzeEpisodesAiringStatus detects Netflix batch drops & ongoing shows', () {
      final now = DateTime(2026, 12, 29);
      final foolNightEps = [
        for (var i = 1; i <= 12; i++)
          {'type': 0, 'sort': i, 'airdate': '2026-11-26'},
      ];
      final fn = analyzeEpisodesAiringStatus(
        episodes: foolNightEps,
        expectedEps: 12,
        now: now,
      );
      expect(fn?.status, '已完结');
      expect(fn?.endDate, '2026-11-26');

      final ongoingEps = [
        {'type': 0, 'sort': 1, 'airdate': '2026-12-20'},
        {'type': 0, 'sort': 2, 'airdate': '2027-01-05'},
      ];
      final og = analyzeEpisodesAiringStatus(
        episodes: ongoingEps,
        expectedEps: 12,
        now: now,
      );
      expect(og?.status, '连载中');

      expect(
        extractEndDateFromInfobox([
          {'key': '放送开始', 'value': '2026年10月1日'},
          {'key': '放送结束', 'value': '2026年12月17日'},
        ]),
        '2026-12-17',
      );

      final item = DiscoveryAnimeItem.fromSearchJson({
        'id': 661692,
        'name': 'フールナイト',
        'name_cn': '愚者之夜',
        'date': '2026-11-26',
        'eps': 12,
        'total_episodes': 14,
      });
      expect(item.eps, 12);
    });
  });
}

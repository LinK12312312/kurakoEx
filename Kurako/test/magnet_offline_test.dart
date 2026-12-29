import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/pages/about_page.dart';
import 'package:kurako/src/rust/models.dart';
import 'package:kurako/src/services/cloud_offline_client.dart';
import 'package:kurako/src/services/magnet_offline_organizer.dart';
import 'package:kurako/src/services/magnet_offline_settings.dart';
import 'package:kurako/src/services/magnet_search_service.dart';
import 'package:kurako/src/services/scan_coordinator.dart';
import 'package:kurako/src/widgets/cover_header.dart';
import 'package:kurako/src/widgets/subject_resource_workbench.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('magnet hash & XML helpers', () {
    test('merges duplicate items across dual-language queries', () {
      const a = MagnetSearchItem(
        infoHash: '382102b87879f6cddcacc8abd742caa9565b90d3',
        magnetUri: 'magnet:?xt=urn:btih:382102b87879f6cddcacc8abd742caa9565b90d3',
        title: '[LoliHouse] 更衣人偶 - 01',
        subgroup: 'LoliHouse',
        sizeBytes: null,
        sizeLabel: '',
        seeders: null,
        publishedAt: null,
        sources: ['动漫花园'],
        isCollection: false,
        resolution: '1080p',
        subtitleHint: '简繁',
        episodeNo: 1,
      );
      const b = MagnetSearchItem(
        infoHash: '382102b87879f6cddcacc8abd742caa9565b90d3',
        magnetUri:
            'magnet:?xt=urn:btih:382102b87879f6cddcacc8abd742caa9565b90d3&tr=udp://tracker.opentrackr.org:1337',
        title: '[LoliHouse] Sono Bisque Doll wa Koi wo Suru - 01 [1080p]',
        subgroup: '',
        sizeBytes: 404016128,
        sizeLabel: '385.3 MiB',
        seeders: 55,
        publishedAt: null,
        sources: ['Nyaa'],
        isCollection: false,
        resolution: '',
        subtitleHint: '',
        episodeNo: null,
      );
      final merged = a.mergeWith(b);
      expect(merged.sources, ['动漫花园', 'Nyaa']);
      expect(merged.seeders, 55);
      expect(merged.sizeBytes, 404016128);
      expect(merged.sizeLabel, '385.3 MiB');
      expect(merged.subgroup, 'LoliHouse');
      expect(merged.resolution, '1080p');
      expect(merged.subtitleHint, '简繁');
      expect(merged.episodeNo, 1);
      expect(merged.magnetUri, contains('&tr='));
    });

    test('normalizes 32-char base32 and 40-char hex infoHashes', () {
      const hex = '382102b87879f6cddcacc8abd742caa9565b90d3';
      expect(normalizeInfoHash(hex.toUpperCase()), hex);
      // 32-char base32 for DMHY
      final b32 = normalizeInfoHash('HAQQFODYPH3M3XFMZCV5OQWKVFLFXEGT');
      expect(b32, isNotNull);
      expect(b32!.length, 40);
      expect(normalizeInfoHash('bad'), isNull);
    });

    test('unescapes double-encoded XML entities', () {
      expect(
        unescapeXmlEntities('[喵萌&amp;amp;LoliHouse] 测试'),
        '[喵萌&LoliHouse] 测试',
      );
    });

    test('parses AnimeGarden JSON response', () {
      final json = jsonEncode({
        'status': 'OK',
        'resources': [
          {
            'provider': 'dmhy',
            'title': '[喵萌奶茶屋&LoliHouse] 更衣人偶坠入爱河 - 01 [WebRip 1080p][简繁内封]',
            'magnet': 'magnet:?xt=urn:btih:382102b87879f6cddcacc8abd742caa9565b90d3',
            'size': 404016128,
            'createdAt': '2026-03-11T11:54:00.000Z',
          },
        ],
      });
      final items = parseAnimeGardenJson(json);
      expect(items, hasLength(1));
      expect(items.first.infoHash, '382102b87879f6cddcacc8abd742caa9565b90d3');
      expect(items.first.resolution, '1080p');
      expect(items.first.sources, ['动漫花园']);
    });

    test('parses Kisssub double-escaped RSS and Nyaa metadata', () {
      const kisssubXml = '''
<rss><channel><item>
  <title><![CDATA[[VCB-Studio] 示例番剧 [Ma10p_1080p][01-12 合集]]]></title>
  <link>http://www.kisssub.org/show-382102b87879f6cddcacc8abd742caa9565b90d3.html</link>
  <enclosure url="http://v2.uploadbt.com/?r=down&amp;hash=382102b87879f6cddcacc8abd742caa9565b90d3" type="application/x-bittorrent"/>
</item></channel></rss>
''';
      final kiss = parseRssItems(kisssubXml, sourceLabel: '爱恋');
      expect(kiss, hasLength(1));
      expect(kiss.first.isCollection, isTrue);
      expect(kiss.first.infoHash, '382102b87879f6cddcacc8abd742caa9565b90d3');

      const nyaaXml = '''
<rss><channel><item>
  <title>[LoliHouse] Test Show - 01 [1080p]</title>
  <nyaa:infoHash>382102b87879f6cddcacc8abd742caa9565b90d3</nyaa:infoHash>
  <nyaa:size>385.3 MiB</nyaa:size>
  <nyaa:seeders>42</nyaa:seeders>
</item></channel></rss>
''';
      final nyaa = parseRssItems(nyaaXml, sourceLabel: 'Nyaa');
      expect(nyaa, hasLength(1));
      expect(nyaa.first.seeders, 42);
      expect(nyaa.first.sizeBytes, greaterThan(380 * 1024 * 1024));
    });
  });

  group('cloud file stripping & renaming', () {
    const cfg = MagnetOfflineConfig();

    test('strips junk/NCOP/small videos while NEVER dropping small subtitles', () {
      const video = CloudFileEntry(
        id: '1',
        name: '[VCB-Studio] Show [01][Ma10p_1080p].mkv',
        fullPath: '/tmp/[VCB-Studio] Show [01][Ma10p_1080p].mkv',
        size: 800 * 1024 * 1024,
        isDirectory: false,
      );
      const sub = CloudFileEntry(
        id: '2',
        name: '[VCB-Studio] Show [01][Ma10p_1080p].sc.ass',
        fullPath: '/tmp/[VCB-Studio] Show [01][Ma10p_1080p].sc.ass',
        size: 95 * 1024,
        isDirectory: false,
      );
      const ncop = CloudFileEntry(
        id: '3',
        name: '[VCB-Studio] Show [NCOP][Ma10p_1080p].mkv',
        fullPath: '/tmp/[VCB-Studio] Show [NCOP][Ma10p_1080p].mkv',
        size: 200 * 1024 * 1024,
        isDirectory: false,
      );
      const tinyAd = CloudFileEntry(
        id: '4',
        name: 'ad_sample.mp4',
        fullPath: '/tmp/ad_sample.mp4',
        size: 5 * 1024 * 1024,
        isDirectory: false,
      );
      const fonts = CloudFileEntry(
        id: '5',
        name: 'Fonts.zip',
        fullPath: '/tmp/Fonts.zip',
        size: 50 * 1024 * 1024,
        isDirectory: false,
      );

      expect(shouldStripCloudFile(video, cfg), isNull);
      expect(shouldStripCloudFile(sub, cfg), isNull);
      expect(shouldStripCloudFile(ncop, cfg), isNotNull);
      expect(shouldStripCloudFile(tinyAd, cfg), isNotNull);
      expect(shouldStripCloudFile(fonts, cfg), isNotNull);
      expect(
        shouldStripCloudFile(fonts, cfg.copyWith(keepFontArchives: true)),
        isNull,
      );
    });

    test('planOrganization flattens, aligns subtitles, and preserves .sc/.tc', () {
      const files = [
        CloudFileEntry(
          id: '1',
          name: '[LoliHouse] Demo - 01 [WebRip 1080p].mkv',
          fullPath: '/staging/sub/Demo - 01.mkv',
          size: 500 * 1024 * 1024,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: '2',
          name: '[LoliHouse] Demo - 01 [WebRip 1080p].sc.ass',
          fullPath: '/staging/sub/Fonts/Demo - 01.sc.ass',
          size: 120 * 1024,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: '3',
          name: 'readme.txt',
          fullPath: '/staging/sub/readme.txt',
          size: 1024,
          isDirectory: false,
        ),
      ];
      final plan = planOrganization(
        files: files,
        animeTitle: '更衣人偶坠入爱河 (2022)',
        season: 1,
        subgroup: 'LoliHouse',
        resolution: '1080p',
        targetFolder: '/115open/动画区/追番库/更衣人偶坠入爱河',
        config: cfg,
      );
      expect(plan.videoCount, 1);
      expect(plan.subtitleCount, 1);
      expect(plan.strippedFiles, hasLength(1));
      expect(plan.keepActions[0].targetName, '更衣人偶坠入爱河 S01E01.mkv');
      expect(plan.keepActions[1].targetName, '更衣人偶坠入爱河 S01E01.sc.ass');
      expect(plan.keepActions[1].targetDir, '/115open/动画区/追番库/更衣人偶坠入爱河');
    });
  });

  group('folder naming, season detection & migration', () {
    test('detectSeasonFromTitles parses Chinese, English, short Sx, and Roman numerals', () {
      expect(detectSeasonFromTitles('更衣人偶坠入爱河 第二季'), 2);
      expect(detectSeasonFromTitles('某科学的超电磁炮 第3期'), 3);
      expect(detectSeasonFromTitles('咒术回战', 'Jujutsu Kaisen Season 2'), 2);
      expect(detectSeasonFromTitles('Re:从零开始', 'Re:ZERO 3rd Season'), 3);
      expect(detectSeasonFromTitles('进击的巨人 S4'), 4);
      expect(detectSeasonFromTitles('无职转生 II'), 2);
      expect(detectSeasonFromTitles('更衣人偶坠入爱河'), 1);
    });

    test('parseAirDateMeta extracts year and quarter', () {
      expect(parseAirDateMeta('2025-07-05'), (year: '2025', quarter: '2025-07'));
      expect(parseAirDateMeta('2024-02-10'), (year: '2024', quarter: '2024-01'));
      expect(parseAirDateMeta('2023-11'), (year: '2023', quarter: '2023-10'));
      expect(parseAirDateMeta('2022'), (year: '2022', quarter: ''));
      expect(parseAirDateMeta(null), (year: '', quarter: ''));
    });

    test('renderFolderNameTemplate supports nested paths and cleans empty brackets', () {
      expect(
        renderFolderNameTemplate(
          template: r'${title} (${year})/Season ${seasonFormat}',
          title: '更衣人偶坠入爱河',
          season: 2,
          year: '2025',
        ),
        '更衣人偶坠入爱河 (2025)/Season 02',
      );
      expect(
        renderFolderNameTemplate(
          template: r'${title} (${year}) [${subgroup}]',
          title: '更衣人偶坠入爱河',
          season: 1,
          year: '',
          subgroup: '',
        ),
        '更衣人偶坠入爱河',
      );
      expect(
        renderFolderNameTemplate(
          template: r'../${title}/./Season ${seasonFormat}/',
          title: '测试:番剧?',
          season: 3,
        ),
        '测试 番剧/Season 03',
      );
    });

    test('migrates legacy seasonSubfolder=true to folderNameTemplate', () {
      final migrated = MagnetOfflineConfig.fromPrefsJson({
        'seasonSubfolder': true,
      });
      expect(migrated.folderNameTemplate, r'${title}/Season ${seasonFormat}');
      expect(migrated.seasonSubfolder, isFalse);

      final explicit = MagnetOfflineConfig.fromPrefsJson({
        'seasonSubfolder': true,
        'folderNameTemplate': r'${title} (${year})',
      });
      expect(explicit.folderNameTemplate, r'${title} (${year})');
      expect(explicit.seasonSubfolder, isFalse);
    });

    test('detectMediaKind and movie routing/naming work as expected', () {
      expect(
        detectMediaKind(
          title: '超辉夜姬！',
          originalTitle: '超かぐや姫！',
          tags: '百合,剧场版,原创',
        ),
        OfflineMediaKind.movie,
      );
      expect(
        detectMediaKind(
          title: '某番剧',
          tags: 'OVA,校园',
        ),
        OfflineMediaKind.movie,
      );
      expect(OfflineMediaKind.fromName('ova'), OfflineMediaKind.movie);
      expect(
        detectMediaKind(
          title: '更衣人偶坠入爱河 第二季',
          tags: '恋爱,校园',
        ),
        OfflineMediaKind.tv,
      );
      expect(
        detectMediaKind(
          title: '无标签测试',
          magnetTitle: '[北宇治字幕组] Demo [Movie][WebRip].mkv',
        ),
        OfflineMediaKind.movie,
      );

      final movieCfg = const MagnetOfflineConfig(
        native115TargetRootPath: '/115open/动画区/追番库/TV版',
        separateOvaDir: true,
        ovaRootPath: '/115open/动画区/追番库/剧场版',
        folderNameTemplate: r'${title} (${year})/Season ${seasonFormat}',
        movieRenameTemplate: r'${title} (${year})',
      );
      final target = MagnetOfflineOrganizer.instance.computeTargetFolder(
        config: movieCfg,
        animeTitle: '超辉夜姬！',
        airDate: '2026-01-22',
        mediaKind: OfflineMediaKind.movie,
        season: 1,
      );
      expect(target, '/115open/动画区/追番库/剧场版/超辉夜姬！ (2026)');

      final tvTarget = MagnetOfflineOrganizer.instance.computeTargetFolder(
        config: movieCfg,
        animeTitle: '更衣人偶坠入爱河',
        airDate: '2025-07-05',
        mediaKind: OfflineMediaKind.tv,
        season: 2,
      );
      expect(tvTarget, '/115open/动画区/追番库/TV版/更衣人偶坠入爱河 (2025)/Season 02');

      const movieFiles = [
        CloudFileEntry(
          id: '1',
          name: '[LoliHouse] Chou Kaguya-hime! [WebRip 1080p].mkv',
          fullPath: '/staging/movie.mkv',
          size: 5 * 1024 * 1024 * 1024,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: '2',
          name: '[LoliHouse] Chou Kaguya-hime!.sc.ass',
          fullPath: '/staging/movie.sc.ass',
          size: 120 * 1024,
          isDirectory: false,
        ),
      ];
      final plan = planOrganization(
        files: movieFiles,
        animeTitle: '超辉夜姬！',
        airDate: '2026-01-22',
        mediaKind: OfflineMediaKind.movie,
        season: 1,
        subgroup: 'LoliHouse',
        resolution: '1080p',
        targetFolder: target,
        config: movieCfg,
      );
      expect(plan.keepActions[0].targetName, '超辉夜姬！ (2026).mkv');
      expect(plan.keepActions[1].targetName, '超辉夜姬！ (2026).sc.ass');

      const multiOvaFiles = [
        CloudFileEntry(
          id: '1',
          name: '[LoliHouse] Demo OVA - 01 [1080p].mkv',
          fullPath: '/staging/ova01.mkv',
          size: 800 * 1024 * 1024,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: '2',
          name: '[LoliHouse] Demo OVA - 02 [1080p].mkv',
          fullPath: '/staging/ova02.mkv',
          size: 800 * 1024 * 1024,
          isDirectory: false,
        ),
      ];
      final ovaPlan = planOrganization(
        files: multiOvaFiles,
        animeTitle: '示例 OVA',
        airDate: '2025-05-01',
        mediaKind: OfflineMediaKind.movie,
        season: 1,
        subgroup: 'LoliHouse',
        resolution: '1080p',
        targetFolder: '/115open/动画区/追番库/剧场版/示例 OVA (2025)',
        config: movieCfg.copyWith(keepSpAndOva: true),
      );
      expect(ovaPlan.keepActions[0].targetName, '示例 OVA S01E01.mkv');
      expect(ovaPlan.keepActions[1].targetName, '示例 OVA S01E02.mkv');
    });

    test('detects multi-season/movie magnet titles and strips SPs/[IV] bonuses', () {
      final m1 = parseMagnetTitleMeta(
        '[悠哈璃羽&VCB-Studio] 小林家的龙女仆 [S1+S2+Movie][1080p][BDRip]',
        45 * 1024 * 1024 * 1024,
      );
      expect(m1.isCollection, isTrue);
      expect(m1.isMultiSeason, isTrue);
      expect(m1.includesMovieOrOva, isTrue);

      final m2 = parseMagnetTitleMeta(
        '[SubGroup] 某番剧 第1-2季 合集 [1080p]',
        12 * 1024 * 1024 * 1024,
      );
      expect(m2.isMultiSeason, isTrue);
      expect(m2.includesMovieOrOva, isFalse);

      final m3 = parseMagnetTitleMeta(
        '[VCB-Studio] 小林家的龙女仆 [01-13 Fin][1080p]',
        23 * 1024 * 1024 * 1024,
      );
      expect(m3.isCollection, isTrue);
      expect(m3.isMultiSeason, isFalse);
      expect(m3.includesMovieOrOva, isFalse);

      const cfg = MagnetOfflineConfig(keepSpAndOva: false);
      const spInterview = CloudFileEntry(
        id: 'sp1',
        name: '[VCB-Studio] Kobayashi-san Chi no Maid Dragon [IV][Ma10p_1080p].mkv',
        fullPath: '/staging/SPs/[VCB-Studio] Kobayashi-san Chi no Maid Dragon [IV][Ma10p_1080p].mkv',
        size: 300 * 1024 * 1024,
        isDirectory: false,
      );
      expect(shouldStripCloudFile(spInterview, cfg), isNotNull);

      const normalRoman = CloudFileEntry(
        id: 'ep1',
        name: '[VCB-Studio] Overlord IV [01][Ma10p_1080p].mkv',
        fullPath: '/staging/Overlord IV/[VCB-Studio] Overlord IV [01][Ma10p_1080p].mkv',
        size: 500 * 1024 * 1024,
        isDirectory: false,
      );
      expect(shouldStripCloudFile(normalRoman, cfg), isNull);
    });

    test('splits multi-season + movie subfolders and matches Bangumi years', () {
      const files = [
        CloudFileEntry(
          id: '1',
          name: 'Maid Dragon - 01.mkv',
          fullPath: '/staging/Kobayashi-san Chi no Maid Dragon/Maid Dragon - 01.mkv',
          size: 800 * 1024 * 1024,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: '2',
          name: 'Maid Dragon - 01.sc.ass',
          fullPath: '/staging/Kobayashi-san Chi no Maid Dragon/Maid Dragon - 01.sc.ass',
          size: 120 * 1024,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: '3',
          name: 'Maid Dragon S - 01.mkv',
          fullPath: '/staging/Kobayashi-san Chi no Maid Dragon S/Maid Dragon S - 01.mkv',
          size: 900 * 1024 * 1024,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: '4',
          name: 'Movie.mkv',
          fullPath: '/staging/Movie/Movie.mkv',
          size: 4 * 1024 * 1024 * 1024,
          isDirectory: false,
        ),
      ];

      final rawBuckets = splitCloudFilesIntoBuckets(files, '/staging');
      expect(rawBuckets, hasLength(3));

      const candidates = [
        RelatedSubjectCandidate(
          subjectId: 1,
          title: '小林家的龙女仆',
          originalTitle: 'Kobayashi-san Chi no Maid Dragon',
          airDate: '2017-01-12',
          mediaKind: OfflineMediaKind.tv,
          season: 1,
          relation: '当前条目',
        ),
        RelatedSubjectCandidate(
          subjectId: 2,
          title: '小林家的龙女仆S',
          originalTitle: 'Kobayashi-san Chi no Maid Dragon S',
          airDate: '2021-07-08',
          mediaKind: OfflineMediaKind.tv,
          season: 2,
          relation: '续集',
        ),
        RelatedSubjectCandidate(
          subjectId: 3,
          title: '小林家的龙女仆 怕寂寞的龙',
          originalTitle: 'Eiga Kobayashi-san Chi no Maid Dragon',
          airDate: '2025-06-27',
          mediaKind: OfflineMediaKind.movie,
          season: 1,
          relation: '剧场版',
        ),
      ];
      const cfg = MagnetOfflineConfig(
        native115TargetRootPath: '/115open/动画区/追番库/TV版',
        separateOvaDir: true,
        ovaRootPath: '/115open/动画区/追番库/剧场版',
        folderNameTemplate: r'${title} (${year})',
      );

      final drafts = buildMultiSeasonBuckets(
        rawBuckets: rawBuckets,
        candidates: candidates,
        config: cfg,
        subgroup: 'VCB-Studio',
        resolution: '1080p',
      );
      final s1 = drafts.firstWhere((b) => b.folderLabel == 'Kobayashi-san Chi no Maid Dragon');
      final s2 = drafts.firstWhere((b) => b.folderLabel == 'Kobayashi-san Chi no Maid Dragon S');
      final mv = drafts.firstWhere((b) => b.folderLabel == 'Movie');

      expect(s1.matchedSubject?.subjectId, 1);
      expect(s1.targetDir, '/115open/动画区/追番库/TV版/小林家的龙女仆 (2017)');
      expect(s1.videoCount, 1);
      expect(s1.subtitleCount, 1);

      expect(s2.matchedSubject?.subjectId, 2);
      expect(s2.targetDir, '/115open/动画区/追番库/TV版/小林家的龙女仆S (2021)');

      expect(mv.matchedSubject?.subjectId, 3);
      expect(mv.mediaKind, OfflineMediaKind.movie);
      expect(mv.targetDir, '/115open/动画区/追番库/剧场版/小林家的龙女仆 怕寂寞的龙 (2025)');
    });

    test('resolves cloud mount root and skips bonus/scans directories cleanly', () {
      expect(
        cloudMountRootOf('/115open/动画区/暂存区/_kurako_179949_1'),
        '/115open',
      );
      expect(cloudMountRootOf('/'), '/');

      const defaultCfg = MagnetOfflineConfig(
        stripExtrasAndAds: true,
        keepSpAndOva: false,
      );
      for (final d in ['Extra', 'Scans', 'SPs', 'Menu', 'CDs']) {
        expect(shouldSkipScanDirectory(d, defaultCfg), isTrue, reason: d);
      }
      // Never skip Fonts/Subs/Season directories.
      for (final d in ['Season 01', 'Fonts', 'Subs']) {
        expect(shouldSkipScanDirectory(d, defaultCfg), isFalse, reason: d);
      }
      expect(
        shouldSkipScanDirectory(
          'SPs',
          defaultCfg.copyWith(keepSpAndOva: true),
        ),
        isFalse,
      );
      expect(
        shouldSkipScanDirectory(
          'Scans',
          defaultCfg.copyWith(keepSpAndOva: true),
        ),
        isTrue,
      );
    });

    test('tryBuildSplitCourBuckets splits Re:Zero S4 19 eps into 11 + 8 parts', () {
      final files = <CloudFileEntry>[
        for (var ep = 67; ep <= 85; ep++)
          CloudFileEntry(
            id: 'v$ep',
            name: 'Re Zero kara Hajimeru Isekai Seikatsu 4th Season - $ep.mkv',
            fullPath:
                '/staging/Re Zero kara Hajimeru Isekai Seikatsu 4th Season - $ep.mkv',
            size: 1200 * 1024 * 1024,
            isDirectory: false,
          ),
        for (var ep = 67; ep <= 85; ep++)
          CloudFileEntry(
            id: 's$ep',
            name: 'Re Zero kara Hajimeru Isekai Seikatsu 4th Season - $ep.sc.ass',
            fullPath:
                '/staging/Re Zero kara Hajimeru Isekai Seikatsu 4th Season - $ep.sc.ass',
            size: 120 * 1024,
            isDirectory: false,
          ),
      ];
      const candidates = [
        RelatedSubjectCandidate(
          subjectId: 100,
          title: 'Re：从零开始的异世界生活 第四季 丧失篇',
          originalTitle: 'Re:ゼロから始める異世界生活 4th season 喪失編',
          airDate: '2026-04-08',
          totalEps: 11,
          mediaKind: OfflineMediaKind.tv,
          season: 4,
          relation: '前传',
        ),
        RelatedSubjectCandidate(
          subjectId: 101,
          title: 'Re：从零开始的异世界生活 第四季 夺还篇',
          originalTitle: 'Re:ゼロから始める異世界生活 4th season 奪還編',
          airDate: '2026-08-12',
          totalEps: 8,
          mediaKind: OfflineMediaKind.tv,
          season: 4,
          relation: '当前条目',
        ),
      ];
      const cfg = MagnetOfflineConfig(
        native115TargetRootPath: '/115open/动画区/追番库/TV版',
        folderNameTemplate: r'${title} (${year})',
      );

      final split = tryBuildSplitCourBuckets(
        keptFiles: files,
        currentSubjectId: 101,
        candidates: candidates,
        config: cfg,
        subgroup: 'H-Enc',
        resolution: '1080p',
      );
      expect(split, isNotNull);
      expect(split!, hasLength(2));
      expect(split[0].highConfidence, isTrue);
      expect(split[0].animeTitle, contains('丧失篇'));
      expect(split[0].videoCount, 11);
      expect(split[0].subtitleCount, 11);
      expect(split[0].folderLabel, contains('67~77'));
      expect(
        split[0].targetDir,
        '/115open/动画区/追番库/TV版/Re：从零开始的异世界生活 第四季 丧失篇 (2026)',
      );
      expect(split[1].animeTitle, contains('夺还篇'));
      expect(split[1].videoCount, 8);
      expect(split[1].subtitleCount, 8);
      expect(split[1].folderLabel, contains('78~85'));
      expect(
        split[1].targetDir,
        '/115open/动画区/追番库/TV版/Re：从零开始的异世界生活 第四季 夺还篇 (2026)',
      );

      // Normal single-cour 12-ep release should NOT split.
      final normalFiles = [
        for (var ep = 1; ep <= 12; ep++)
          CloudFileEntry(
            id: 'n$ep',
            name: 'Normal Show - ${ep.toString().padLeft(2, '0')}.mkv',
            fullPath: '/staging/Normal - $ep.mkv',
            size: 500 * 1024 * 1024,
            isDirectory: false,
          ),
      ];
      expect(
        tryBuildSplitCourBuckets(
          keptFiles: normalFiles,
          currentSubjectId: 201,
          candidates: const [
            RelatedSubjectCandidate(
              subjectId: 201,
              title: '普通番剧',
              airDate: '2026-01-01',
              totalEps: 12,
            ),
            RelatedSubjectCandidate(
              subjectId: 202,
              title: '普通番剧 第二季',
              airDate: '2026-07-01',
              totalEps: 12,
            ),
          ],
          config: cfg,
          subgroup: 'LoliHouse',
          resolution: '1080p',
        ),
        isNull,
      );
    });

    test('tryBuildSplitCourBuckets ignores wedging spin-off and TBA sequel dates', () {
      final files = [
        for (var ep = 67; ep <= 85; ep++)
          CloudFileEntry(
            id: 'rz$ep',
            name: '[H-Enc] Re Zero 4th - $ep.mkv',
            fullPath: '/staging/[H-Enc] Re Zero 4th - $ep.mkv',
            size: 800 * 1024 * 1024,
            isDirectory: false,
          ),
      ];
      const candidates = [
        RelatedSubjectCandidate(
          subjectId: 510728,
          title: 'Re：从零开始的异世界生活 第三季 反击篇',
          airDate: '2025-02-05',
          totalEps: 8,
          mediaKind: OfflineMediaKind.tv,
          season: 3,
          relation: '前传',
        ),
        RelatedSubjectCandidate(
          subjectId: 547888,
          title: 'Re：从零开始的异世界生活 第四季 丧失篇',
          airDate: '2026-04-08',
          totalEps: 11,
          mediaKind: OfflineMediaKind.tv,
          season: 4,
          relation: '前传',
        ),
        RelatedSubjectCandidate(
          subjectId: 638494,
          title: 'Re：从零开始的休息时间4',
          airDate: '2026-04-08',
          totalEps: 19,
          mediaKind: OfflineMediaKind.tv,
          season: 4,
          relation: '衍生',
        ),
        RelatedSubjectCandidate(
          subjectId: 633836,
          title: 'Re：从零开始的异世界生活 第四季 夺还篇',
          airDate: '2026-08-12',
          totalEps: 8,
          mediaKind: OfflineMediaKind.tv,
          season: 4,
          relation: '当前条目',
        ),
        RelatedSubjectCandidate(
          subjectId: 720204,
          title: 'Re：从零开始的异世界生活 第五季',
          airDate: '0000-00-00',
          totalEps: 0,
          mediaKind: OfflineMediaKind.tv,
          season: 5,
          relation: '续集',
        ),
      ];
      const cfg = MagnetOfflineConfig(
        native115TargetRootPath: '/115open/动画区/追番库/TV版',
        folderNameTemplate: r'${title} (${year})',
      );

      final split = tryBuildSplitCourBuckets(
        keptFiles: files,
        currentSubjectId: 633836,
        candidates: candidates,
        config: cfg,
        subgroup: 'H-Enc',
        resolution: '1080p',
      );
      expect(split, isNotNull);
      expect(split!, hasLength(2));
      expect(split[0].matchedSubject?.subjectId, 547888);
      expect(split[0].videoCount, 11);
      expect(split[0].highConfidence, isTrue);
      expect(split[0].folderLabel, contains('67~77'));
      expect(split[1].matchedSubject?.subjectId, 633836);
      expect(split[1].videoCount, 8);
      expect(split[1].highConfidence, isTrue);
      expect(split[1].folderLabel, contains('78~85'));
    });
  });

  group('offline task cleanup & duplicate 10008 retry', () {
    test('cloudMountRootPath extracts mount root reliably', () {
      expect(
        cloudMountRootPath('/115open/动画区/暂存区/_kurako_123'),
        '/115open',
      );
      expect(cloudMountRootPath('/115open'), '/115open');
      expect(cloudMountRootPath('115open/anime'), '/115open');
      expect(cloudMountRootPath('/'), '/');
      expect(cloudMountRootPath(''), '/');
    });

    test('isDuplicateOfflineTaskError matches 115 code 10008 only', () {
      expect(
        isDuplicateOfflineTaskError(
          const CloudOfflineException(
            'api error Cloud 115open(100000000) api error: code: 10008, message: 任务已存在，请勿输入重复的链接地址',
          ),
        ),
        isTrue,
      );
      expect(isDuplicateOfflineTaskError('task already exists'), isTrue);
      expect(isDuplicateOfflineTaskError('connection timeout'), isFalse);
      expect(isDuplicateOfflineTaskError('HTTP 401 unauthorized'), isFalse);
    });

    test('addOfflineDownloadWithDuplicateRetry clears stale record and retries on 10008', () async {
      final fake = _FakeOfflineClient()
        ..errorsQueue.add(
          const CloudOfflineException(
            'api error Cloud 115open(100000000) api error: code: 10008, message: 任务已存在，请勿输入重复的链接地址',
          ),
        );
      final statuses = <String>[];
      final retried = await addOfflineDownloadWithDuplicateRetry(
        client: fake,
        magnetUri: 'magnet:?xt=urn:btih:A94E518E1D0478DC7AF6F8A86A36BCA901816ECF',
        toFolder: '/115open/动画区/暂存区/_kurako_99',
        infoHash: 'A94E518E1D0478DC7AF6F8A86A36BCA901816ECF',
        retryDelay: Duration.zero,
        onDuplicateClearing: statuses.add,
      );
      expect(retried, isTrue);
      expect(statuses, hasLength(1));
      expect(fake.addCalls, 2);
      expect(fake.removeCalls, hasLength(1));
      expect(fake.removeCalls.first.path, '/115open');
      expect(fake.removeCalls.first.deleteFiles, isFalse);
      expect(
        fake.removeCalls.first.infoHashes,
        ['a94e518e1d0478dc7af6f8a86a36bca901816ecf'],
      );
    });

    test('addOfflineDownloadWithDuplicateRetry rethrows non-10008 error without removing', () async {
      final fake = _FakeOfflineClient()
        ..errorsQueue.add(const CloudOfflineException('network timeout'));
      await expectLater(
        () => addOfflineDownloadWithDuplicateRetry(
          client: fake,
          magnetUri: 'magnet:?xt=urn:btih:abc',
          toFolder: '/115open/动画区/暂存区/_kurako_99',
          infoHash: 'a94e518e1d0478dc7af6f8a86a36bca901816ecf',
          retryDelay: Duration.zero,
        ),
        throwsA(isA<CloudOfflineException>()),
      );
      expect(fake.addCalls, 1);
      expect(fake.removeCalls, isEmpty);
    });
  });

  group('naming & organizer edge-case audit fixes', () {
    const cfg = MagnetOfflineConfig();

    test('flattenCollection=false with sourceRoot maps into destination folder instead of staging', () {
      const files = [
        CloudFileEntry(
          id: '1',
          name: '[LoliHouse] Demo - 01 [1080p].mkv',
          fullPath: '/115open/动画区/暂存区/_kurako_1/CD1/Demo - 01.mkv',
          size: 500 * 1024 * 1024,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: '2',
          name: '[LoliHouse] Demo - 02 [1080p].mkv',
          fullPath: '/115open/动画区/暂存区/_kurako_1/Demo - 02.mkv',
          size: 500 * 1024 * 1024,
          isDirectory: false,
        ),
      ];
      final plan = planOrganization(
        files: files,
        animeTitle: 'Demo',
        season: 1,
        subgroup: 'LoliHouse',
        resolution: '1080p',
        targetFolder: '/115open/动画区/追番库/TV版/Demo',
        sourceRoot: '/115open/动画区/暂存区/_kurako_1',
        config: cfg.copyWith(flattenCollection: false),
      );
      expect(plan.keepActions[0].targetDir, '/115open/动画区/追番库/TV版/Demo/CD1');
      expect(plan.keepActions[1].targetDir, '/115open/动画区/追番库/TV版/Demo');
    });

    test('word-boundary exclude keywords never strip LPCM/PCM/CMCT/Baka/OPV episodes', () {
      for (final keepName in [
        '[VCB-Studio] Show [01][Ma10p_1080p][x265_flac_lpcm].mkv',
        '[H-Enc] Show - 02 [BDRip 1080p PCM].mkv',
        '[CMCT] Show - 03 [1080p].mkv',
        '[Baka] Show - 04 [1080p].mkv',
        '[Sub] Show - 05 [OPV].mkv',
      ]) {
        expect(
          shouldStripCloudFile(
            CloudFileEntry(
              id: keepName,
              name: keepName,
              fullPath: '/staging/$keepName',
              size: 800 * 1024 * 1024,
              isDirectory: false,
            ),
            cfg,
          ),
          isNull,
          reason: '$keepName should NOT be stripped',
        );
      }

      for (final stripName in [
        '[VCB-Studio] Show [CM][1080p].mkv',
        'CM01.mkv',
        '[Sub] Show [PV].mkv',
        'PV02.mkv',
        'Scans/01.jpg',
        'BK/book.mkv',
      ]) {
        final full = stripName.contains('/') ? '/staging/$stripName' : '/staging/$stripName';
        final base = stripName.split('/').last;
        expect(
          shouldStripCloudFile(
            CloudFileEntry(
              id: stripName,
              name: base,
              fullPath: full,
              size: 100 * 1024 * 1024,
              isDirectory: false,
            ),
            cfg,
          ),
          isNotNull,
          reason: '$stripName SHOULD be stripped',
        );
      }
    });

    test('renderRenameTemplate preserves S01E01 suffix when title exceeds maxLength', () {
      final longTitle = '超长番剧名称测试' * 20;
      final out = renderRenameTemplate(
        template: r'${title} S${seasonFormat}E${episodeFormat}',
        title: longTitle,
        season: 1,
        episode: 1,
        subgroup: 'LoliHouse',
        resolution: '1080p',
        maxLength: 80,
      );
      expect(out.length, lessThanOrEqualTo(80));
      expect(out, endsWith('S01E01'));
    });

    test('extractEpisodeNumberFromFileName handles Ma10p_1080p, title digits, and .5 half eps', () {
      expect(
        extractEpisodeNumberFromFileName(
          '[VCB-Studio] Show [01][Ma10p_1080p][x265_10bit].mkv',
        ),
        1,
      );
      expect(extractEpisodeNumberFromFileName('Mob Psycho 100 01.mkv'), 1);
      expect(extractEpisodeNumberFromFileName('86 02.mkv'), 2);
      expect(extractEpisodeNumberFromFileName('Show S01E01.5.mkv'), isNull);
    });

    test('extractSubtitleLanguageSuffix handles JPSC/JPTC/简中/繁中 without false .scene hit', () {
      expect(extractSubtitleLanguageSuffix('Show 01.JPSC.ass'), '.sc&jpn');
      expect(extractSubtitleLanguageSuffix('Show 01.JPTC.ass'), '.tc&jpn');
      expect(extractSubtitleLanguageSuffix('Show 01 简中.ass'), '.sc');
      expect(extractSubtitleLanguageSuffix('Show 01 繁中.ass'), '.tc');
      expect(extractSubtitleLanguageSuffix('Show 01.scene.ass'), '');
    });

    test('detectSeasonFromTitles supports compound Chinese numerals and 1st Season', () {
      expect(detectSeasonFromTitles('长篇动画 第十一季'), 11);
      expect(detectSeasonFromTitles('长篇动画 第二十季'), 20);
      expect(detectSeasonFromTitles('Show 1st Season'), 1);
    });

    test('renderRenameTemplate cleans stray leading separator when subgroup is blank', () {
      expect(
        renderRenameTemplate(
          template: r'${subgroup} - ${title} S${seasonFormat}E${episodeFormat}',
          title: '更衣人偶',
          season: 1,
          episode: 1,
          subgroup: '',
          resolution: '1080p',
          maxLength: 120,
        ),
        '更衣人偶 S01E01',
      );
    });

    test('hasChineseSubtitleInMagnet matches SC/TC tags and avoids GB size false positive', () {
      for (final zhTitle in [
        '[喵萌奶茶屋&LoliHouse] 测试 - 01 [1080p][简繁内封]',
        '[NC-Raws] 测试 - 01 [1080p][简日内嵌]',
        '[LoliHouse] Test - 01 [1080p][繁日内封]',
        '[Sub] Test [01][简体]',
        '[Sub] Test [01][繁體]',
        '[Sub] Test [01][简中]',
        '[Sub] Test [01][繁中]',
        '[Sub] Test [01][中字]',
        '[Sub] Test [01][CHS]',
        '[Sub] Test [01][CHT]',
        '[Sub] Test [01][JPSC]',
        '[Sub] Test [01][JPTC]',
        '[Sub] Test [01][SC]',
        '[Sub] Test [01][TC]',
        '[Sub] Test [01][GB]',
        '[Sub] Test [01][Big5]',
      ]) {
        expect(
          hasChineseSubtitleInMagnet(title: zhTitle),
          isTrue,
          reason: '$zhTitle should match Chinese subtitle',
        );
      }

      for (final nonZhTitle in [
        '[SubsPlease] Show - 01 [1080p][12.5 GB].mkv',
        '[Erai-raws] Show - 01 [1080p][Multiple Subtitle]',
        '[VCB-Studio] Show [Ma10p_1080p][FLAC][Disc 1]',
        '[Raw] Show - 01 (scripted) 2.4 GB',
      ]) {
        expect(
          hasChineseSubtitleInMagnet(title: nonZhTitle),
          isFalse,
          reason: '$nonZhTitle should NOT match Chinese subtitle',
        );
        expect(
          parseMagnetTitleMeta(nonZhTitle, null).subtitleHint,
          isEmpty,
          reason: '$nonZhTitle should not get a false subtitle badge',
        );
      }
    });
  });

  testWidgets('phone portrait detail hero keeps magnet & Ani-RSS buttons unclipped below cover', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const sampleAnime = Anime(
      id: 633836,
      titleRaw: 'Re：从零开始的异世界生活 第四季 夺还篇',
      bangumiId: 633836,
      name: 'Re:ゼロから始める異世界生活 4th season 奪還編',
      nameCn: 'Re：从零开始的异世界生活 第四季 夺还篇',
      airDate: '2026-08-12',
      airWeekday: 3,
      totalEps: 8,
      rating: 7.4,
      ratingTotal: 5589,
      ratingRank: 1949,
      hasNewFiles: false,
      collection: 2,
      matchConfidence: 'high',
      corrected: false,
      episodeCount: 0,
      watchedCount: 0,
      specialCount: 0,
    );

    late double expandedHeight;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              expandedHeight = coverHeaderExpandedHeight(
                context,
                sampleAnime,
                hasMultiActions: true,
                hasInLibraryBadge: true,
              );
              return SizedBox(
                height: expandedHeight,
                child: CoverHeaderHero(
                  anime: sampleAnime,
                  topInset: kToolbarHeight,
                  layoutHeight: expandedHeight,
                  placeControlBelowCoverOnNarrow: true,
                  collectionControl: SubjectResourceHeroActions(
                    collectionButton: FilledButton.tonal(
                      onPressed: () {},
                      child: const Text('在看'),
                    ),
                    onOpenMagnetSearch: () {},
                    onOpenAniRss: () {},
                    libraryEpisodeCount: 8,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    final coverRect = tester.getRect(
      find.byKey(const ValueKey('detail-header-cover')),
    );
    final magnetRect = tester.getRect(find.text('搜索磁力'));
    final aniRssRect = tester.getRect(find.text('自动追番'));
    final heroRect = tester.getRect(find.byType(CoverHeaderHero));

    // Action row sits below the cover on portrait phone and fully fits inside
    // the expanded hero box without getting clipped by the bottom tab bar.
    expect(magnetRect.top, greaterThanOrEqualTo(coverRect.bottom));
    expect(magnetRect.bottom, lessThanOrEqualTo(heroRect.bottom));
    expect(aniRssRect.bottom, lessThanOrEqualTo(heroRect.bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('SubjectResourceHeroActions hides auto-chase button when showAniRssButton is false', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SubjectResourceHeroActions(
            collectionButton: FilledButton.tonal(
              onPressed: () {},
              child: const Text('追番'),
            ),
            onOpenMagnetSearch: () {},
            onOpenAniRss: () {},
            showAniRssButton: false,
          ),
        ),
      ),
    );
    expect(find.text('搜索磁力'), findsOneWidget);
    expect(find.text('自动追番'), findsNothing);
    expect(find.text('已追更'), findsNothing);
  });

  test('MagnetOfflineConfig normalizes and persists mikanMirrorHost', () {
    expect(MagnetOfflineConfig.normalizeMikanHost('  '), '');
    expect(
      MagnetOfflineConfig.normalizeMikanHost('mikan.example.com/'),
      'https://mikan.example.com',
    );
    expect(
      MagnetOfflineConfig.normalizeMikanHost('http://192.168.1.2:8080///'),
      'http://192.168.1.2:8080',
    );
    const cfg = MagnetOfflineConfig(mikanMirrorHost: 'https://mikan.example.com');
    final restored = MagnetOfflineConfig.fromPrefsJson(cfg.toPrefsJson());
    expect(restored.mikanMirrorHost, 'https://mikan.example.com');
  });

  test('selectTargetedScanFolders picks only covering cloud115 folders', () {
    const folders = [
      LibraryFolder(
        id: 1,
        path: 'cloud115:///动画区/追番库',
        sourceType: 'cloud115',
        priority: 0,
        addedAt: 0,
      ),
      LibraryFolder(
        id: 2,
        path: 'cloud115:///其他视频',
        sourceType: 'cloud115',
        priority: 1,
        addedAt: 0,
      ),
      LibraryFolder(
        id: 3,
        path: 'http://192.168.1.2:19798/dav/动画区/追番库',
        sourceType: 'webdav',
        priority: 2,
        addedAt: 0,
      ),
      LibraryFolder(
        id: 4,
        path: '/storage/emulated/0/Anime',
        sourceType: 'local',
        priority: 3,
        addedAt: 0,
      ),
    ];

    final hitSub = selectTargetedScanFolders(folders, '/动画区/追番库/愚者之夜 (2026)');
    expect(hitSub.map((f) => f.id).toList(), [1]);

    final hitExact = selectTargetedScanFolders(folders, '/动画区/追番库');
    expect(hitExact.map((f) => f.id).toList(), [1]);

    final hitMiss = selectTargetedScanFolders(folders, '/电影区/剧场版');
    expect(hitMiss, isEmpty);
  });

  testWidgets('InLibraryStatusPill invokes onTap when clickable', (
    tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InLibraryStatusPill(
            episodeCount: 12,
            onTap: () => tapped = true,
          ),
        ),
      ),
    );
    await tester.tap(find.text('已在库中 · 12 集'));
    expect(tapped, isTrue);
  });
  testWidgets('AboutPanel honors upstream Kurako and shows KurakoEx repo', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: AboutPanel())),
      ),
    );
    await tester.pump();
    expect(find.text('KurakoEx'), findsOneWidget);
    expect(find.textContaining('Tesget512'), findsWidgets);
    expect(find.text('KurakoEx 项目主页'), findsOneWidget);
    expect(find.text('LinK12312312/kurakoEx'), findsOneWidget);
    expect(find.text('原版 Kurako 项目'), findsOneWidget);
    expect(find.text('Tesget512/Kurako'), findsOneWidget);
    expect(find.textContaining('未写入编译时间'), findsNothing);
  });
}

class _FakeOfflineClient implements CloudOfflineClient {
  final List<Object> errorsQueue = [];
  int addCalls = 0;
  final List<({String path, List<String> infoHashes, bool deleteFiles})>
      removeCalls = [];

  @override
  Future<void> addOfflineDownload({
    required String magnetUri,
    required String toFolder,
  }) async {
    addCalls++;
    if (errorsQueue.isNotEmpty) {
      throw errorsQueue.removeAt(0);
    }
  }

  @override
  Future<void> removeOfflineTasks({
    required String path,
    required List<String> infoHashes,
    bool deleteFiles = false,
  }) async {
    removeCalls.add((
      path: path,
      infoHashes: List<String>.of(infoHashes),
      deleteFiles: deleteFiles,
    ));
  }

  @override
  Future<void> clearOfflineTasks({
    required String path,
    required CloudOfflineClearFilter filter,
    bool deleteFiles = false,
  }) async {}

  @override
  Future<void> deleteFiles(List<String> paths) async {}

  @override
  Future<void> ensureDirectory(String fullPath) async {}

  @override
  Future<List<CloudFileEntry>> listFiles(
    String path, {
    bool forceRefresh = false,
  }) async => const [];

  @override
  Future<CloudOfflineListResult> listOfflineTasks(
    String path, {
    bool forceRefresh = true,
  }) async => const CloudOfflineListResult(tasks: []);

  @override
  Future<void> moveFiles({
    required List<String> filePaths,
    required String destPath,
    required OfflineConflictPolicy conflictPolicy,
  }) async {}

  @override
  Future<void> renameFile({
    required String filePath,
    required String newName,
  }) async {}

  @override
  Future<CloudConnectionTestResult> testConnection({
    required String targetRootPath,
    String? stagingPath,
  }) async => const CloudConnectionTestResult(
    ok: true,
    channelLabel: 'Fake',
    summary: 'ok',
  );
}

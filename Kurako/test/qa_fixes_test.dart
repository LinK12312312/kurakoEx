import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/services/bangumi_discovery_service.dart';
import 'package:kurako/src/services/cloud_offline_client.dart';
import 'package:kurako/src/services/magnet_offline_organizer.dart';
import 'package:kurako/src/services/magnet_offline_settings.dart';
import 'package:kurako/src/services/magnet_search_service.dart';
import 'package:kurako/src/services/media_source.dart';
import 'package:kurako/src/services/native_115_client.dart';
import 'package:kurako/src/services/temp_cache_cleaner.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('cleanupStaleTempCache deletes stale target caches and keeps fresh/skipped/unrelated entries', () async {
    final tempDir = await Directory.systemTemp.createTemp('kurako_cleaner_test_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final now = DateTime(2026, 12, 29, 15, 0);
    final oldTime = now.subtract(const Duration(hours: 2));
    final freshTime = now.subtract(const Duration(minutes: 10));

    // file_picker: 1 stale file, 1 fresh file
    final fpDir = await Directory(p.join(tempDir.path, 'file_picker')).create();
    final fpOld = File(p.join(fpDir.path, 'old.ttf'))..writeAsStringSync('abc');
    final fpFresh = File(p.join(fpDir.path, 'fresh.ttf'))..writeAsStringSync('def');
    await fpOld.setLastModified(oldTime);
    await fpFresh.setLastModified(freshTime);

    // kurako-mpvex-subs: 1 stale session, 1 skipped stale session, 1 fresh session
    final subsDir = await Directory(p.join(tempDir.path, 'kurako-mpvex-subs')).create();
    final subOld = await Directory(p.join(subsDir.path, 'sess_old')).create();
    final subOldFile = File(p.join(subOld.path, 'a.ass'))..writeAsStringSync('sub');
    await subOldFile.setLastModified(oldTime);

    final subSkip = await Directory(p.join(subsDir.path, 'sess_active')).create();
    final subSkipFile = File(p.join(subSkip.path, 'b.ass'))..writeAsStringSync('active');
    await subSkipFile.setLastModified(oldTime);

    final subFresh = await Directory(p.join(subsDir.path, 'sess_fresh')).create();
    final subFreshFile = File(p.join(subFresh.path, 'c.ass'))..writeAsStringSync('fresh');
    await subFreshFile.setLastModified(freshTime);

    // kurako_online_sub_*: 1 stale dir, 1 fresh dir
    final onlineOld = await Directory(p.join(tempDir.path, 'kurako_online_sub_1')).create();
    final onlineOldFile = File(p.join(onlineOld.path, 'x.zip'))..writeAsStringSync('zip');
    await onlineOldFile.setLastModified(oldTime);

    final onlineFresh = await Directory(p.join(tempDir.path, 'kurako_online_sub_2')).create();
    final onlineFreshFile = File(p.join(onlineFresh.path, 'y.zip'))..writeAsStringSync('zip2');
    await onlineFreshFile.setLastModified(freshTime);

    // unrelated file (even if stale) must remain untouched
    final unrelated = File(p.join(tempDir.path, 'other_cache.bin'))..writeAsStringSync('keep');
    await unrelated.setLastModified(oldTime);

    final report = await cleanupStaleTempCache(
      tempDir: tempDir,
      maxAge: const Duration(hours: 1),
      now: now,
      skipPaths: {subSkip.path},
    );

    expect(await fpOld.exists(), isFalse);
    expect(await fpFresh.exists(), isTrue);
    expect(await subOld.exists(), isFalse);
    expect(await subSkip.exists(), isTrue);
    expect(await subFresh.exists(), isTrue);
    expect(await onlineOld.exists(), isFalse);
    expect(await onlineFresh.exists(), isTrue);
    expect(await unrelated.exists(), isTrue);
    expect(report.deletedFiles, greaterThanOrEqualTo(3));
    expect(report.deletedDirs, greaterThanOrEqualTo(2));
    expect(report.reclaimedBytes, greaterThan(0));
  });

  test('patchDiscoveryCacheMapRating updates matching subject across hot, hot_nsfw, and calendar', () {
    final root = <String, dynamic>{
      'hot': {
        'items': [
          {'id': 101, 'rating': 6.5, 'rating_total': 100},
          {'id': 202, 'rating': 7.0, 'rating_total': 50},
        ],
      },
      'hot_nsfw': {
        'items': [
          {'id': 101, 'rating': 0.0, 'rating_total': 0},
        ],
      },
      'calendar': {
        'days': {
          '1': [
            {'id': 101, 'rating': 6.8, 'rating_total': 120},
          ],
          '2': [
            {'id': 303, 'rating': 8.2, 'rating_total': 300},
          ],
        },
      },
    };

    final changed = patchDiscoveryCacheMapRating(
      root,
      subjectId: 101,
      rating: 7.4,
      ratingTotal: 520,
    );
    expect(changed, isTrue);

    final hotItems = (root['hot'] as Map)['items'] as List;
    expect((hotItems[0] as Map)['rating'], 7.4);
    expect((hotItems[0] as Map)['rating_total'], 520);
    expect((hotItems[1] as Map)['rating'], 7.0);

    final nsfwItems = (root['hot_nsfw'] as Map)['items'] as List;
    expect((nsfwItems[0] as Map)['rating'], 7.4);
    expect((nsfwItems[0] as Map)['rating_total'], 520);

    final day1 = ((root['calendar'] as Map)['days'] as Map)['1'] as List;
    final day2 = ((root['calendar'] as Map)['days'] as Map)['2'] as List;
    expect((day1[0] as Map)['rating'], 7.4);
    expect((day2[0] as Map)['rating'], 8.2);

    // Calling again with identical values returns false.
    expect(
      patchDiscoveryCacheMapRating(
        root,
        subjectId: 101,
        rating: 7.4,
        ratingTotal: 520,
      ),
      isFalse,
    );
  });

  test('syncCachedSubjectRating updates peekFreshRating and avoids duplicate revision bumps', () async {
    final svc = BangumiDiscoveryService.instance;
    const testId = 999888777;
    final initialRev = svc.airingStatusRevision.value;

    await svc.syncCachedSubjectRating(
      subjectId: testId,
      rating: 8.1,
      ratingTotal: 250,
      persistDisk: false,
    );
    expect(svc.peekFreshRating(testId), 8.1);
    expect(svc.airingStatusRevision.value, initialRev + 1);

    // Same rating should not bump revision again.
    await svc.syncCachedSubjectRating(
      subjectId: testId,
      rating: 8.1,
      ratingTotal: 250,
      persistDisk: false,
    );
    expect(svc.airingStatusRevision.value, initialRev + 1);

    // New rating bumps revision again.
    await svc.syncCachedSubjectRating(
      subjectId: testId,
      rating: 8.3,
      ratingTotal: 260,
      persistDisk: false,
    );
    expect(svc.peekFreshRating(testId), 8.3);
    expect(svc.airingStatusRevision.value, initialRev + 2);
  });

  test('parse115OfflineTaskList and parse115FileEntries handle String numeric fields safely', () {
    final offline = parse115OfflineTaskList({
      'quota': '48',
      'total': '50',
      'tasks': [
        {
          'name': '[ANi] Test Anime - 01',
          'status': '2',
          'percentDone': '100.0',
          'size': '987654321',
          'url': 'magnet:?xt=urn:btih:0123456789abcdef',
          'info_hash': '0123456789ABCDEF',
          'file_id': '12345',
          'wp_path_id': '67890',
          'peers': '12',
        },
        {
          'name': '[ANi] Test Anime - 02',
          'status': '1',
          'display_percent': '42.5',
          'size': '123456',
          'peers': '',
        },
      ],
    });
    expect(offline.quota?.remaining, 48);
    expect(offline.quota?.total, 50);
    expect(offline.tasks.length, 2);
    expect(offline.tasks[0].status, CloudOfflineTaskStatus.finished);
    expect(offline.tasks[0].percentDone, 100.0);
    expect(offline.tasks[0].size, 987654321);
    expect(offline.tasks[0].peers, 12);
    expect(offline.tasks[1].status, CloudOfflineTaskStatus.downloading);
    expect(offline.tasks[1].percentDone, 42.5);
    expect(offline.tasks[1].peers, 0);

    final files = parse115FileEntries([
      {'n': 'ep01.mkv', 'fid': '111', 'cid': '0', 's': '4096', 'pc': 'abc'},
    ], parentPath: '/anime');
    expect(files.length, 1);
    expect(files[0].size, 4096);
  });

  test('MagnetOfflineOrganizer does not resurrect removed task on late upsert', () async {
    SharedPreferences.setMockInitialValues({});
    final org = MagnetOfflineOrganizer.instance;
    const taskId = 'test-removed-task-bug9';
    final now = DateTime(2026, 12, 29, 15, 0);
    final task = OfflineQueueTask(
      id: taskId,
      subjectId: 123,
      animeTitle: 'Test Anime',
      season: 1,
      magnetUri: 'magnet:?xt=urn:btih:deadbeef',
      infoHash: 'deadbeef',
      magnetTitle: 'Test Magnet',
      subgroup: '',
      resolution: '',
      workDir: '/staging',
      targetDir: '/target',
      useStaging: true,
      status: OfflineQueueStatus.downloading,
      statusMessage: 'downloading',
      createdAt: now,
      updatedAt: now,
    );

    org.debugInsertTaskForTest(task);
    expect(org.tasks.any((t) => t.id == taskId), isTrue);
    expect(org.debugIsTaskRemovedForTest(taskId), isFalse);

    await org.removeQueueTask(taskId);
    expect(org.tasks.any((t) => t.id == taskId), isFalse);
    expect(org.debugIsTaskRemovedForTest(taskId), isTrue);

    // Late background callback attempts to update the removed task.
    org.debugUpsertTaskForTest(
      task.copyWith(status: OfflineQueueStatus.organizing, statusMessage: 'late'),
    );
    expect(org.tasks.any((t) => t.id == taskId), isFalse);
  });

  test('magnet parsers do not fall back to uploader/author name as subgroup', () {
    final ag = parseAnimeGardenJson('''
{
  "resources": [
    {
      "title": "愚者之夜「フールナイト」Fool Night S01E01~12 1080p",
      "magnet": "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
      "provider": "dmhy",
      "publisher": {"name": "YAYOI"}
    },
    {
      "title": "[NEST] 愚者之夜 [01-12Fin][1080p]",
      "magnet": "magnet:?xt=urn:btih:abcdef0123456789abcdef0123456789abcdef01",
      "provider": "dmhy",
      "publisher": {"name": "YAYOI"}
    }
  ]
}
''');
    expect(ag, hasLength(2));
    expect(ag[0].subgroup, '');
    expect(ag[1].subgroup, 'NEST');

    final rss = parseRssItems('''
<rss><channel><item>
  <title>愚者之夜 S01E01~12 1080p</title>
  <link>magnet:?xt=urn:btih:1111111111111111111111111111111111111111</link>
  <author>YAYOI</author>
</item></channel></rss>
''', sourceLabel: '动漫花园');
    expect(rss, hasLength(1));
    expect(rss[0].subgroup, '');
  });

  test('MagnetOfflineConfig defaults unknown subgroup to 未知字幕组 and supports hiding', () {
    const defCfg = MagnetOfflineConfig(
      renameTemplate: r'[${subgroup}] ${title} S${seasonFormat}E${episodeFormat}',
    );
    expect(defCfg.showUnknownSubgroup, isTrue);
    expect(defCfg.resolveEffectiveSubgroup(''), '未知字幕组');
    expect(defCfg.resolveEffectiveSubgroup('LoliHouse'), 'LoliHouse');

    final planShown = planOrganization(
      files: const [
        CloudFileEntry(
          id: '1',
          name: 'ep01.mkv',
          fullPath: '/staging/ep01.mkv',
          size: 500 * 1024 * 1024,
          isDirectory: false,
        ),
      ],
      animeTitle: '愚者之夜',
      mediaKind: OfflineMediaKind.tv,
      season: 1,
      subgroup: '',
      resolution: '1080p',
      targetFolder: '/动画区/追番库/愚者之夜',
      config: defCfg,
    );
    expect(planShown.keepActions.first.targetName, '[未知字幕组] 愚者之夜 S01E01.mkv');

    final hiddenCfg = defCfg.copyWith(showUnknownSubgroup: false);
    expect(hiddenCfg.resolveEffectiveSubgroup(''), '');
    final planHidden = planOrganization(
      files: const [
        CloudFileEntry(
          id: '1',
          name: 'ep01.mkv',
          fullPath: '/staging/ep01.mkv',
          size: 500 * 1024 * 1024,
          isDirectory: false,
        ),
      ],
      animeTitle: '愚者之夜',
      mediaKind: OfflineMediaKind.tv,
      season: 1,
      subgroup: '',
      resolution: '1080p',
      targetFolder: '/动画区/追番库/愚者之夜',
      config: hiddenCfg,
    );
    expect(planHidden.keepActions.first.targetName, '愚者之夜 S01E01.mkv');
  });

  test('MagnetOfflineConfig migrates legacy TV root and /115open/ movie prefix cleanly', () {
    final cfg = MagnetOfflineConfig.fromPrefsJson({
      'native115TargetRootPath': '/动画区/追番库/TV版',
      'native115StagingPath': '/115open/动画区/暂存区',
      'separateOvaDir': true,
      'ovaRootPath': '/115open/动画区/追番库/剧场版',
    });
    expect(cfg.native115TargetRootPath, '/动画区/追番库');
    expect(cfg.native115StagingPath, '/动画区/暂存区');
    expect(cfg.tvSubPath, 'TV版');
    expect(cfg.ovaRootPath, '剧场版');
    expect(cfg.effectiveTvRootPath, '/动画区/追番库/TV版');
    expect(cfg.effectiveMovieRootPath, '/动画区/追番库/剧场版');
  });

  test('pruneCloud115CacheMapForPaths drops target, children, and optional ancestors while keeping siblings', () {
    Map<String, dynamic> sampleMap() => {
      '/动画区': {},
      '/动画区/追番库': {},
      '/动画区/追番库/TV版': {},
      '/动画区/追番库/TV版/ReZero': {},
      '/动画区/追番库/TV版/ReZero/Season 01': {},
      '/动画区/追番库/TV版/OtherAnime': {},
      '/动画区/追番库/剧场版/Movie': {},
    };

    final scanMap = sampleMap();
    final removedScan = pruneCloud115CacheMapForPaths(
      scanMap,
      ['/动画区/追番库/TV版/ReZero'],
      includeAncestors: true,
    );
    expect(removedScan, containsAll([
      '/动画区',
      '/动画区/追番库',
      '/动画区/追番库/TV版',
      '/动画区/追番库/TV版/ReZero',
      '/动画区/追番库/TV版/ReZero/Season 01',
    ]));
    expect(scanMap.keys, unorderedEquals([
      '/动画区/追番库/TV版/OtherAnime',
      '/动画区/追番库/剧场版/Movie',
    ]));

    final subMap = sampleMap();
    pruneCloud115CacheMapForPaths(
      subMap,
      ['/动画区/追番库/TV版/ReZero'],
      includeAncestors: false,
    );
    expect(subMap.containsKey('/动画区/追番库/TV版/ReZero'), isFalse);
    expect(subMap.containsKey('/动画区/追番库/TV版/ReZero/Season 01'), isFalse);
    expect(subMap.containsKey('/动画区/追番库/TV版'), isTrue);
    expect(subMap.containsKey('/动画区/追番库/TV版/OtherAnime'), isTrue);
  });
}

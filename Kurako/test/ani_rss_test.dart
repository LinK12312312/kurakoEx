import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/services/ani_rss_service.dart';

void main() {
  group('AniRssService', () {
    test('normalizes baseUrl with scheme and strips trailing slash', () {
      const c1 = AniRssConfig(baseUrl: '192.168.31.1:7789/');
      expect(c1.normalizedBaseUrl, 'http://192.168.31.1:7789');

      const c2 = AniRssConfig(baseUrl: 'https://ani.example.com///');
      expect(c2.normalizedBaseUrl, 'https://ani.example.com');
    });

    test('parses weekList payload and extracts bgmSubjectId and weekday', () {
      final list = AniRssService.parseListAniPayload({
        'total': 1,
        'weekList': [
          {
            'weekLabel': '星期六',
            'items': [
              {
                'id': 'sub-1',
                'title': '学生会也有洞！',
                'subgroup': '喵萌奶茶屋',
                'week': 6,
                'season': 1,
                'cover': 'cover.jpg',
                'image': 'https://lain.bgm.tv/pic/cover/l/17/c7/554779_oPitO.jpg',
                'enable': true,
                'currentEpisodeNumber': 8,
                'totalEpisodeNumber': 12,
                'bgmUrl': 'https://bgm.tv/subject/554779',
                'customDownloadPathTemplate': '/动画区/追番库/学生会也有洞！',
                'score': 7.9,
              },
            ],
          },
        ],
      });

      expect(list.length, 1);
      final sub = list.first;
      expect(sub.id, 'sub-1');
      expect(sub.title, '学生会也有洞！');
      expect(sub.bgmSubjectId, 554779);
      expect(sub.weekdayDisplay, '周六');
      expect(sub.episodeProgressLabel, '8 / 12 集');
      expect(sub.downloadPath, '/动画区/追番库/学生会也有洞！');
    });

    test('parses legacy flat list payload cleanly', () {
      final list = AniRssService.parseListAniPayload([
        {
          'id': 'sub-2',
          'title': '更衣人偶坠入爱河 第二季',
          'subgroup': '樱都字幕组',
          'week': 6,
          'enable': false,
          'currentEpisodeNumber': 12,
          'totalEpisodeNumber': 12,
          'bgmUrl': 'https://bgm.tv/subject/398951',
        },
      ]);
      expect(list.length, 1);
      expect(list.first.enable, isFalse);
      expect(list.first.weekdayDisplay, '周六');
    });

    test('extracts bgmSubjectId from URL', () {
      expect(
        extractBgmSubjectIdFromUrl('https://bgm.tv/subject/515759'),
        515759,
      );
      expect(extractBgmSubjectIdFromUrl('https://example.com/no-id'), isNull);
    });

    test('parses Ani-RSS 3.3.4 mikanGroup payload', () {
      final group = AniRssSourceGroup.fromJson({
        'label': 'H-Enc',
        'rss': 'https://mikanani.me/RSS/Bangumi?bangumiId=3821&subgroupid=1212',
        'bgmUrl': 'https://bgm.tv/subject/515759',
        'updateDay': '8/12/2026',
        'items': [
          {
            'title': '[H-Enc] 葬送的芙莉莲 第二季',
            'formatSize': '26.3 GB',
            'createdAt': '2026-08-12 06:12:00',
            'magnet': 'magnet:?xt=urn:btih:f7f11b17b95b00313ededdeb0d2c2057c13309e9',
          },
        ],
      }, sourceType: 'mikan');

      expect(group.name, 'H-Enc');
      expect(group.sourceType, 'mikan');
      expect(group.sourceLabel, '蜜柑计划');
      expect(group.updateDay, '8/12/2026');
      expect(group.bgmUrl, 'https://bgm.tv/subject/515759');
      expect(group.items.first.size, '26.3 GB');
      expect(group.items.first.pubDate, '2026-08-12 06:12:00');
    });

    test('parses Ani-RSS 3.3.4 animeGardenGroup payload with numeric size', () {
      final group = AniRssSourceGroup.fromJson({
        'id': '665',
        'name': 'H-Enc',
        'lastUpdatedAt': '2026-08-12 06:07:00',
        'rss': 'https://api.animes.garden/feed.xml?subject=515759&fansub=H-Enc',
        'bgmId': '515759',
        'items': [
          {
            'title': '[H-Enc] Demo',
            'size': 28239409152,
            'createdAt': '2026-08-12 06:07:00',
          },
        ],
      }, sourceType: 'animeGarden');

      expect(group.name, 'H-Enc');
      expect(group.sourceType, 'animeGarden');
      expect(group.sourceLabel, 'AnimeGarden 兜底');
      expect(group.updateDay, '2026-08-12 06:07:00');
      expect(group.bgmUrl, 'https://bgm.tv/subject/515759');
      expect(group.items.first.size, '26.30 GB');
    });
  });
}

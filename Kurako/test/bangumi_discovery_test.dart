import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/pages/bangumi_search_page.dart';
import 'package:kurako/src/services/bangumi_discovery_service.dart';
import 'package:kurako/src/services/bangumi_mirror.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('DiscoveryAnimeItem', () {
    test('parses v0 search subject JSON and picks displayTitle and cover', () {
      final item = DiscoveryAnimeItem.fromSearchJson({
        'id': 5001,
        'name': 'Original Title',
        'name_cn': '学生会也有洞！',
        'date': '2026-07-04',
        'total_episodes': 12,
        'rating': {'score': 8.8, 'total': 1200},
        'images': {
          'large': 'https://lain.bgm.tv/pic/cover/l/test.jpg',
          'medium': 'https://lain.bgm.tv/r/800/pic/cover/l/test.jpg',
          'common': 'https://lain.bgm.tv/pic/cover/c/test.jpg',
        },
      });
      expect(item.id, 5001);
      expect(item.displayTitle, '学生会也有洞！');
      expect(item.eps, 12);
      expect(item.rating, 8.8);
      expect(item.coverUrl, 'https://lain.bgm.tv/r/800/pic/cover/l/test.jpg');
    });

    test('parses calendar item JSON and falls back to Japanese name', () {
      final item = DiscoveryAnimeItem.fromCalendarJson({
        'id': 5002,
        'name': 'フールナイト',
        'name_cn': '',
        'air_date': '2026-10-03',
        'eps_count': 24,
        'rating': {'score': 8.8, 'total': 500},
        'images': {
          'large': 'http://lain.bgm.tv/pic/cover/l/fool.jpg',
          'medium': 'http://lain.bgm.tv/pic/cover/m/fool.jpg',
          'common': 'http://lain.bgm.tv/pic/cover/c/fool.jpg',
        },
      }, weekdayFallback: 6);
      expect(item.displayTitle, 'フールナイト');
      expect(item.airWeekday, 6);
      expect(item.eps, 24);
      expect(
        item.coverUrl,
        'https://lain.bgm.tv/r/800/pic/cover/l/fool.jpg',
      );
    });

    test('auto-estimates airing status and formats meta line', () {
      final now = DateTime(2026, 12, 18);

      final upcoming = DiscoveryAnimeItem.fromSearchJson({
        'id': 1,
        'name': 'Upcoming',
        'date': '2027-01-05',
        'total_episodes': 12,
      });
      expect(upcoming.estimateAiringStatus(now), '未开播');
      expect(upcoming.formattedMetaLine(now), '暂无评分 · 未开播');

      final ongoing = DiscoveryAnimeItem.fromSearchJson({
        'id': 2,
        'name': 'Ongoing',
        'date': '2026-10-10',
        'total_episodes': 12,
        'rating': {'score': 8.8, 'total': 100},
      });
      expect(ongoing.estimateAiringStatus(now), '连载中');
      expect(ongoing.formattedMetaLine(now), '★ 8.8 · 连载中');

      final finished = DiscoveryAnimeItem.fromSearchJson({
        'id': 3,
        'name': 'Finished',
        'date': '2026-04-04',
        'total_episodes': 12,
        'rating': {'score': 9.0, 'total': 100},
      });
      expect(finished.estimateAiringStatus(now), '已完结');
      expect(finished.formattedMetaLine(now), '★ 9.0 · 已完结');
    });

    test('round-trips cache JSON and sorts seasonal items by score then doingCount', () {
      final unratedPopular = DiscoveryAnimeItem.fromCalendarJson({
        'id': 10,
        'name': 'Popular New',
        'rating': {'score': 0, 'total': 0},
        'collection': {'doing': 5200},
      });
      final unratedSmall = DiscoveryAnimeItem.fromCalendarJson({
        'id': 11,
        'name': 'Small New',
        'rating': {'score': 0, 'total': 0},
        'collection': {'doing': 300},
      });
      final rated = DiscoveryAnimeItem.fromCalendarJson({
        'id': 12,
        'name': 'Rated Show',
        'rating': {'score': 8.2, 'total': 400},
        'collection': {'doing': 900},
      });

      final roundTripped = DiscoveryAnimeItem.fromCacheJson(
        unratedPopular.toCacheJson(),
      );
      expect(roundTripped.id, 10);
      expect(roundTripped.doingCount, 5200);

      final list = [unratedSmall, unratedPopular, rated]
        ..sort(DiscoveryAnimeItem.compareSeasonal);
      expect(list.map((e) => e.id).toList(), [12, 10, 11]);
    });

    test('parses and round-trips nsfw flag', () {
      final nsfwItem = DiscoveryAnimeItem.fromSearchJson({
        'id': 9001,
        'name': 'NSFW Sample',
        'nsfw': true,
      });
      expect(nsfwItem.nsfw, isTrue);
      final cached = DiscoveryAnimeItem.fromCacheJson(nsfwItem.toCacheJson());
      expect(cached.nsfw, isTrue);

      final sfwItem = DiscoveryAnimeItem.fromSearchJson({
        'id': 9002,
        'name': 'SFW Sample',
      });
      expect(sfwItem.nsfw, isFalse);
    });
  });

  group('parseBangumiSearchInput', () {
    test('supports explicit tag: prefix and space-separated multi-tags', () {
      final explicit = parseBangumiSearchInput('tag:后宫 tag:肉番');
      expect(explicit.keyword, isEmpty);
      expect(explicit.tags, ['后宫', '肉番']);

      final shorthand = parseBangumiSearchInput('tag:后宫 肉番');
      expect(shorthand.keyword, isEmpty);
      expect(shorthand.tags, ['后宫', '肉番']);

      final three = parseBangumiSearchInput('tag:后宫 肉番 轻改');
      expect(three.keyword, isEmpty);
      expect(three.tags, ['后宫', '肉番', '轻改']);

      final mixed = parseBangumiSearchInput('孤独摇滚 tag:音乐');
      expect(mixed.keyword, '孤独摇滚');
      expect(mixed.tags, ['音乐']);
    });
  });

  group('BangumiCharacterItem & BangumiRelationItem', () {
    test('parses and round-trips character and relation JSON', () {
      final ch = BangumiCharacterItem.fromApiJson({
        'id': 133201,
        'name': '陸奥こまろ',
        'relation': '主角',
        'images': {
          'medium': 'http://lain.bgm.tv/r/400/pic/crt/l/ed/03/133201.jpg',
        },
        'actors': [
          {'name': '富田美憂'},
        ],
      });
      expect(ch.avatarUrl, 'https://lain.bgm.tv/r/400/pic/crt/l/ed/03/133201.jpg');
      expect(ch.actorName, '富田美憂');
      final ch2 = BangumiCharacterItem.fromJson(ch.toJson());
      expect(ch2.name, '陸奥こまろ');
      expect(ch2.actorName, '富田美憂');

      final rel = BangumiRelationItem.fromApiJson({
        'id': 502809,
        'type': 2,
        'name': '生徒会にも穴はある！アニメCM',
        'name_cn': '学生会也有洞！动画CM',
        'relation': '其他',
        'images': {
          'large': 'http://lain.bgm.tv/pic/cover/l/7e/79/502809_jH0mM.jpg',
        },
      });
      expect(rel.isAnime, isTrue);
      expect(rel.displayTitle, '学生会也有洞！动画CM');
      expect(
        rel.coverUrl,
        'https://lain.bgm.tv/r/800/pic/cover/l/7e/79/502809_jH0mM.jpg',
      );
      final rel2 = BangumiRelationItem.fromJson(rel.toJson());
      expect(rel2.id, 502809);
      expect(rel2.relation, '其他');
    });

    test('parses and round-trips character detail infobox and featured works', () {
      final detail = BangumiCharacterDetail.fromApiJson({
        'id': 133201,
        'name': '陸奥こまろ',
        'gender': 'female',
        'birth_mon': 11,
        'birth_day': 18,
        'blood_type': 4,
        'summary': '学生会庶务。[mask]其实是天才。[/mask]',
        'images': {
          'large': 'http://lain.bgm.tv/pic/crt/l/ed/03/133201_crt_WJ85d.jpg',
          'medium': 'http://lain.bgm.tv/r/400/pic/crt/l/ed/03/133201_crt_WJ85d.jpg',
        },
        'stat': {'collects': 275},
        'infobox': [
          {'key': '简体中文名', 'value': '陆奥驹絽'},
          {
            'key': '别名',
            'value': [
              {'k': '罗马字', 'v': 'Michinoku Komaro'},
              {'k': '纯假名', 'v': 'みちのく こまろ'},
            ],
          },
          {'key': '性别', 'value': '女'},
          {'key': '生日', 'value': '11月18日'},
          {'key': '血型', 'value': 'O'},
          {'key': '身高', 'value': '131cm'},
          {'key': '体重', 'value': '36.22kg'},
        ],
      });
      expect(detail.displayName, '陆奥驹絽');
      expect(detail.gender, '女');
      expect(detail.birthday, '11月18日');
      expect(detail.bloodType, 'O');
      expect(detail.collects, 275);
      expect(detail.aliases.length, 2);
      expect(detail.facts, [('身高', '131cm'), ('体重', '36.22kg')]);
      expect(detail.largeImageUrl, startsWith('https://'));

      final detail2 = BangumiCharacterDetail.fromJson(detail.toJson());
      expect(detail2.displayName, '陆奥驹絽');
      expect(detail2.aliases.first, ('罗马字', 'Michinoku Komaro'));
      expect(detail2.facts.last, ('体重', '36.22kg'));

      final subj = BangumiCharacterSubjectItem.fromApiJson({
        'id': 502809,
        'type': 2,
        'name': '生徒会にも穴はある！アニメCM',
        'name_cn': '学生会也有洞！动画CM',
        'staff': '主角',
        'image': 'https://lain.bgm.tv/pic/cover/l/7e/79/502809_jH0mM.jpg',
      });
      expect(subj.isAnime, isTrue);
      expect(subj.displayTitle, '学生会也有洞！动画CM');
      expect(
        subj.coverUrl,
        'https://lain.bgm.tv/r/800/pic/cover/l/7e/79/502809_jH0mM.jpg',
      );
      final subj2 = BangumiCharacterSubjectItem.fromJson(subj.toJson());
      expect(subj2.staff, '主角');
      expect(subj2.typeLabel, '动画');
    });

    test('isGeneralGenreTag accepts reusable genre tags and rejects non-genre tags', () {
      for (final ok in [
        '恋爱',
        '校园',
        '轻小说改',
        'GAL改',
        '白毛',
        '悬疑',
        '奇幻',
        '治愈',
        'TV',
        'OVA',
        'NTR',
        '里番',
        '后宫',
      ]) {
        expect(isGeneralGenreTag(ok), isTrue, reason: 'Expected $ok to be general');
      }
      for (final bad in [
        '2024年7月',
        '2026年10月',
        '2021',
        'TROYCA',
        'Passione',
        'Engi',
        'ATRI',
        '花田十辉',
        '富田美憂',
        '坂田将吾',
        '日本',
        '第二季',
      ]) {
        expect(isGeneralGenreTag(bad), isFalse, reason: 'Expected $bad to be non-general');
      }
    });

    test('BangumiPersonCastItem parses p1 cast subject and round-trips cache JSON', () {
      final cast = BangumiPersonCastItem.fromP1Subject({
        'id': 366793,
        'name': 'プリマドール',
        'nameCN': '天籁人偶',
        'type': 2,
        'info': '12话 / 2022年7月8日 / 天衝 / Key',
        'metaTags': ['TV', '日本', '原创', '萌系'],
        'rating': {'rank': 9693, 'score': 5.32, 'total': 1712},
        'nsfw': false,
        'images': {
          'large': 'https://lain.bgm.tv/pic/cover/l/ac/26/366793_y3V9C.jpg',
        },
      }, roleType: 1);

      expect(cast.item.id, 366793);
      expect(cast.item.displayTitle, '天籁人偶');
      expect(cast.item.airDate, '2022-07-08');
      expect(cast.item.eps, 12);
      expect(cast.item.rating, 5.32);
      expect(cast.item.ratingTotal, 1712);
      expect(cast.rank, 9693);
      expect(cast.roleType, 1);
      expect(cast.metaTags, contains('原创'));
      expect(
        cast.item.coverUrl,
        'https://lain.bgm.tv/r/800/pic/cover/l/ac/26/366793_y3V9C.jpg',
      );

      final roundTrip = BangumiPersonCastItem.fromJson(cast.toJson());
      expect(roundTrip.item.id, 366793);
      expect(roundTrip.rank, 9693);
      expect(roundTrip.roleType, 1);
      expect(roundTrip.metaTags, contains('萌系'));
    });

    test('parses p1 subject characters and relations cleanly', () {
      final ch = BangumiCharacterItem.fromP1Json({
        'type': 1,
        'character': {
          'id': 102090,
          'name': '喜多川海夢',
          'nameCN': '喜多川海梦',
          'images': {
            'large': 'https://lain.bgm.tv/pic/crt/l/a6/d9/102090_crt_QHm2U.jpg',
          },
        },
        'casts': [
          {
            'person': {
              'id': 37185,
              'name': '直田姫奈',
              'nameCN': '直田姬奈',
              'images': {
                'medium':
                    'https://lain.bgm.tv/r/200/pic/crt/l/73/0d/37185_prsn_cZ0h3.jpg',
              },
            },
          },
        ],
      });
      expect(ch.id, 102090);
      expect(ch.name, '喜多川海梦');
      expect(ch.relation, '主角');
      expect(ch.actorName, '直田姫奈');
      expect(ch.actorId, 37185);
      expect(ch.actorAvatarUrl, contains('37185_prsn_cZ0h3'));

      final rel = BangumiRelationItem.fromP1Json({
        'relation': {'id': 2, 'en': 'Prequel', 'cn': '前传'},
        'subject': {
          'id': 333158,
          'type': 2,
          'name': 'その着せ替え人形は恋をする',
          'nameCN': '更衣人偶坠入爱河',
          'images': {
            'large': 'https://lain.bgm.tv/pic/cover/l/9c/4d/333158_PA0F4.jpg',
          },
        },
      });
      expect(rel.id, 333158);
      expect(rel.isAnime, isTrue);
      expect(rel.displayTitle, '更衣人偶坠入爱河');
      expect(rel.relation, '前传');
      expect(
        rel.coverUrl,
        'https://lain.bgm.tv/r/800/pic/cover/l/9c/4d/333158_PA0F4.jpg',
      );
    });

    test('parses p1 character detail and character casts cleanly', () {
      final detail = BangumiCharacterDetail.fromP1Json({
        'id': 133201,
        'name': '陸奥こまろ',
        'nameCN': '陆奥驹絽',
        'summary': '学生会庶务。',
        'collects': 275,
        'images': {
          'large': 'https://lain.bgm.tv/pic/crt/l/ed/03/133201_crt_WJ85d.jpg',
        },
        'infobox': [
          {
            'key': '别名',
            'values': [
              {'k': '第二中文名', 'v': '陆奥小麻吕'},
              {'k': '英文名', 'v': ''},
              {'k': '罗马字', 'v': 'Michinoku Komaro'},
            ],
          },
          {
            'key': '性别',
            'values': [
              {'v': '女'},
            ],
          },
          {
            'key': '生日',
            'values': [
              {'v': '11月18日'},
            ],
          },
          {
            'key': '身高',
            'values': [
              {'v': '131cm'},
            ],
          },
          {
            'key': 'BWH',
            'values': [
              {'v': ''},
            ],
          },
        ],
      });
      expect(detail.displayName, '陆奥驹絽');
      expect(detail.gender, '女');
      expect(detail.birthday, '11月18日');
      expect(detail.aliases.length, 2);
      expect(detail.facts, [('身高', '131cm')]);

      final castSubj = BangumiCharacterSubjectItem.fromP1Json({
        'type': 1,
        'subject': {
          'id': 554779,
          'type': 2,
          'name': '生徒会にも穴はある！',
          'nameCN': '学生会也有洞！',
          'images': {
            'large': 'https://lain.bgm.tv/pic/cover/l/17/c7/554779_oPitO.jpg',
          },
        },
      });
      expect(castSubj.isAnime, isTrue);
      expect(castSubj.displayTitle, '学生会也有洞！');
      expect(castSubj.staff, '主角');
      expect(
        castSubj.coverUrl,
        'https://lain.bgm.tv/r/800/pic/cover/l/17/c7/554779_oPitO.jpg',
      );
    });
  });

  group('Multi-route auth & mirror cover normalization', () {
    test('normalizes lain.agm.lat covers for both official and mirror modes', () {
      const agmUrl =
          'https://lain.agm.lat/r/800/pic/cover/l/17/c7/554779_oPitO.jpg';
      expect(
        normalizeBangumiCoverUrl(agmUrl, mirror: false),
        'https://lain.bgm.tv/r/800/pic/cover/l/17/c7/554779_oPitO.jpg',
      );
      expect(
        normalizeBangumiCoverUrl(agmUrl, mirror: true),
        'https://lain.bgm.lat/r/800/pic/cover/l/17/c7/554779_oPitO.jpg',
      );
    });

    test('recognizes OAuth access token for discovery auth and NSFW gate', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      expect(await BangumiDiscoveryService.instance.hasAuthToken(), isFalse);
      expect(
        await BangumiDiscoveryService.instance.hasNsfwAuthAvailable(),
        isFalse,
      );

      SharedPreferences.setMockInitialValues({
        'bangumi_auth_kind': 'oauth',
        'bangumi_token': 'oauth_sample_token_123',
      });
      expect(await BangumiDiscoveryService.instance.hasAuthToken(), isTrue);
      expect(
        await BangumiDiscoveryService.instance.hasNsfwAuthAvailable(),
        isTrue,
      );
    });
  });
}

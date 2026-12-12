import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/rust/models.dart';
import 'package:kurako/src/services/assrt_service.dart';

Episode _ep(int epNo, String fileName, {String? filePath}) => Episode(
  id: epNo,
  animeId: 1,
  filePath: filePath ?? 'http://192.168.31.2:19798/dav/Anime/$fileName',
  fileName: fileName,
  episodeNo: epNo,
  watched: false,
  lastPositionMs: 0,
  durationMs: 1440000,
  sourceType: 'webdav',
  isNewFile: false,
  isDownloaded: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AssrtService parsing & sorting', () {
    test('parses Map and String langlist and sorts SC collections first', () {
      final enSub = AssrtSubSummary.fromJson({
        'id': 10,
        'native_name': 'Makeine S01E01 English',
        'subtype': 'SRT',
        'vote_score': 5,
        'lang': {'desc': 'English', 'langlist': 'eng'},
      });
      final tcSingle = AssrtSubSummary.fromJson({
        'id': 11,
        'native_name': '敗北女角太多了 EP01 繁體',
        'subtype': 'ASS',
        'lang': {
          'desc': '繁体',
          'langlist': {'langcht': true},
        },
      });
      final scBatch = AssrtSubSummary.fromJson({
        'id': 12,
        'native_name': '[Nekomoe] 败犬女主太多了 01-12 合集 [简日双语]',
        'subtype': 'ASS',
        'lang': {
          'desc': '简日双语',
          'langlist': {'langchs': true},
        },
      });

      expect(enSub.isChinese, isFalse);
      expect(tcSingle.isTraditional, isTrue);
      expect(tcSingle.isLikelyCollection, isFalse);
      expect(scBatch.isChinese, isTrue);
      expect(scBatch.isSimplified, isTrue);
      expect(scBatch.isLikelyCollection, isTrue);

      final list = [enSub, tcSingle, scBatch]..sort(AssrtService.compareSummaries);
      expect(list.map((e) => e.id).toList(), [12, 11, 10]);
    });

    test('parses detail from both sub.subs[0] and sub.detail with mixed filelist sizes', () {
      final fromSubs = AssrtSubDetail.fromResponseJson({
        'status': 0,
        'sub': {
          'subs': [
            {
              'id': 99,
              'native_name': 'Makeine 01-12',
              'filename': 'Makeine.zip',
              'subtype': 'ASS',
              'url': 'https://assrt.net/download/99',
              'filelist': [
                {'f': 'S01/01.sc.ass', 's': 45000},
                {'f': 'S01/02.sc.ass', 's': '42KB'},
              ],
            },
          ],
        },
      });
      expect(fromSubs.id, 99);
      expect(fromSubs.downloadUrl, 'https://assrt.net/download/99');
      expect(fromSubs.filelist.length, 2);
      expect(fromSubs.filelist[0].sizeLabel, '43.9 KB');
      expect(fromSubs.filelist[1].sizeLabel, '42KB');

      final fromDetail = AssrtSubDetail.fromResponseJson({
        'status': 0,
        'sub': {
          'detail': {
            'id': 100,
            'native_name': 'Single',
            'filename': 'single.ass',
            'subtype': 'ASS',
            'url': 'https://assrt.net/download/100',
            'filelist': [],
          },
        },
      });
      expect(fromDetail.id, 100);
      expect(fromDetail.filelist, isEmpty);
    });
  });

  group('Subtitle rename & episode auto-mapping', () {
    test('buildRenamedFileName preserves .sc and .tc suffixes', () {
      final sc = AssrtService.parseExtractedEntry(
        relativePath: 'CHS/[Group] Show 01.chs.ass',
        localPath: '/tmp/01.ass',
        sizeBytes: 100,
      );
      final tc = AssrtService.parseExtractedEntry(
        relativePath: 'CHT/[Group] Show 01 [繁体].srt',
        localPath: '/tmp/01.srt',
        sizeBytes: 100,
      );
      final plain = AssrtService.parseExtractedEntry(
        relativePath: 'Show 01.ass',
        localPath: '/tmp/plain.ass',
        sizeBytes: 100,
      );

      expect(
        AssrtService.buildRenamedFileName(
          videoFileName: '[LoliHouse] Makeine - 01 [1080p].mkv',
          subtitle: sc,
        ),
        '[LoliHouse] Makeine - 01 [1080p].sc.ass',
      );
      expect(
        AssrtService.buildRenamedFileName(
          videoFileName: '[LoliHouse] Makeine - 01 [1080p].mkv',
          subtitle: tc,
        ),
        '[LoliHouse] Makeine - 01 [1080p].tc.srt',
      );
      expect(
        AssrtService.buildRenamedFileName(
          videoFileName: '[LoliHouse] Makeine - 01 [1080p].mkv',
          subtitle: plain,
        ),
        '[LoliHouse] Makeine - 01 [1080p].ass',
      );
    });

    test('autoMapEpisodes respects season filter, SC preference, and skips NCOP', () {
      final eps = [
        _ep(
          1,
          'Show S02E01.mkv',
          filePath: 'http://nas/dav/Anime/Show/S02/Show S02E01.mkv',
        ),
        _ep(
          2,
          'Show S02E02.mkv',
          filePath: 'http://nas/dav/Anime/Show/S02/Show S02E02.mkv',
        ),
      ];
      final pool = [
        AssrtService.parseExtractedEntry(
          relativePath: 'S01/Show S01E01.sc.ass',
          localPath: '/tmp/s1e1.ass',
          sizeBytes: 100,
        ),
        AssrtService.parseExtractedEntry(
          relativePath: 'S02/Show S02E01.tc.ass',
          localPath: '/tmp/s2e1_tc.ass',
          sizeBytes: 100,
        ),
        AssrtService.parseExtractedEntry(
          relativePath: 'S02/Show S02E01.sc.ass',
          localPath: '/tmp/s2e1_sc.ass',
          sizeBytes: 100,
        ),
        AssrtService.parseExtractedEntry(
          relativePath: 'S02/Show NCOP 01.sc.ass',
          localPath: '/tmp/ncop.ass',
          sizeBytes: 100,
        ),
        AssrtService.parseExtractedEntry(
          relativePath: 'S02/Show S02E02.sc.ass',
          localPath: '/tmp/s2e2.ass',
          sizeBytes: 100,
        ),
      ];

      final mapped = AssrtService.autoMapEpisodes(
        episodes: eps,
        pool: pool,
        preferTraditional: false,
      );
      expect(mapped.length, 2);
      expect(mapped[0].subtitle?.localPath, '/tmp/s2e1_sc.ass');
      expect(mapped[0].targetFileName, 'Show S02E01.sc.ass');
      expect(mapped[0].confidence, MatchConfidence.exact);
      expect(mapped[1].subtitle?.localPath, '/tmp/s2e2.ass');
      expect(mapped[1].targetFileName, 'Show S02E02.sc.ass');
    });

    test('autoMapEpisodes matches Seed-Raws malformed .FLAC] tails cleanly', () {
      final eps = [
        _ep(1, '[未知字幕组] 无良公会 S01E01.mkv'),
        _ep(2, '[未知字幕组] 无良公会 S01E02.mkv'),
        _ep(3, '[未知字幕组] 无良公会 S01E03.mkv'),
      ];
      final pool = [
        AssrtService.parseExtractedEntry(
          relativePath: '[Seed-Raws] Futoku no Guild - 01 (BD 1280x720 AVC AAC).FLAC].ass',
          localPath: '/tmp/01.ass',
          sizeBytes: 100,
        ),
        AssrtService.parseExtractedEntry(
          relativePath: '[Seed-Raws] Futoku no Guild - 02 (BD 1280x720 AVC AAC).FLAC].ass',
          localPath: '/tmp/02.ass',
          sizeBytes: 100,
        ),
        AssrtService.parseExtractedEntry(
          relativePath: '[Seed-Raws] Futoku no Guild - 03 (BD 1280x720 AVC AAC).FLAC].ass',
          localPath: '/tmp/03.ass',
          sizeBytes: 100,
        ),
      ];

      final mapped = AssrtService.autoMapEpisodes(episodes: eps, pool: pool);
      expect(mapped.map((e) => e.subtitle?.localPath).toList(), [
        '/tmp/01.ass',
        '/tmp/02.ass',
        '/tmp/03.ass',
      ]);
      expect(mapped[0].targetFileName, '[未知字幕组] 无良公会 S01E01.ass');
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/rust/models.dart';
import 'package:kurako/src/services/subtitle_matcher.dart';

SubtitleCandidate _sub(String name) =>
    SubtitleCandidate(fileName: name, uri: 'https://example.test/dav/$name');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SubtitleMatcher', () {
    test('exact stem and prefix matching', () {
      final subs = [
        _sub('Show 01.ass'),
        _sub('Show 01.sc.ass'),
        _sub('Show 01 [简体].srt'),
        _sub('Show 010.ass'),
      ];
      final result = SubtitleMatcher.match(
        videoFileName: 'Show 01.mkv',
        allDirSubtitles: subs,
        config: const SubtitleMatchConfig(
          exactStemMatch: true,
          prefixMatch: true,
          titleAndEpisodeMatch: false,
          trailingEpisodeOnlyMatch: false,
        ),
      );
      expect(
        result.map((e) => e.fileName).toList(),
        containsAll(['Show 01.ass', 'Show 01.sc.ass', 'Show 01 [简体].srt']),
      );
      expect(result.any((e) => e.fileName == 'Show 010.ass'), isFalse);
    });

    test('title and episode smart matching strips fansub and codec tags', () {
      final subs = [
        _sub('Frieren 03.ass'),
        _sub('[Someone] Frieren - 04.ass'),
      ];
      final result = SubtitleMatcher.match(
        videoFileName: '[VCB-Studio] Frieren 03 [Ma10p_1080p][x265].mkv',
        allDirSubtitles: subs,
        config: const SubtitleMatchConfig(
          exactStemMatch: false,
          prefixMatch: false,
          titleAndEpisodeMatch: true,
          trailingEpisodeOnlyMatch: false,
        ),
      );
      expect(result.map((e) => e.fileName).toList(), ['Frieren 03.ass']);
    });

    test(
      'trailing episode only ignores mid-title numbers, years, and resolution',
      () {
        expect(
          SubtitleMatcher.extractTrailingEpisode(
            '[DBD-Raws] 86 -不存在的战区- 05 [1080p][HEVC]',
          ),
          5,
        );
        expect(
          SubtitleMatcher.extractTrailingEpisode('路人超能100 第12话 [简日]'),
          12,
        );
        expect(
          SubtitleMatcher.extractTrailingEpisode('亚托莉 -我挚爱的时光- (2024)'),
          isNull,
        );
        expect(SubtitleMatcher.extractTrailingEpisode('05.sc'), 5);
        expect(
          SubtitleMatcher.extractTrailingEpisode(
            '[Seed-Raws] Futoku no Guild - 01 (BD 1280x720 AVC AAC).FLAC]',
          ),
          1,
        );
        expect(
          SubtitleMatcher.extractTrailingEpisode(
            '[VCB-Studio] Futoku no Guild [01][Ma10p_1080p][x265_flac]',
          ),
          1,
        );

        final vcbSubs = [
          _sub('[VCB-Studio] Futoku no Guild [01][Ma10p_1080p][x265_flac].ass'),
          _sub('[VCB-Studio] Futoku no Guild [02][Ma10p_1080p][x265_flac].ass'),
        ];
        final vcbMatched = SubtitleMatcher.match(
          videoFileName: '[未知字幕组] 无良公会 S01E01.mkv',
          allDirSubtitles: vcbSubs,
          config: const SubtitleMatchConfig(
            exactStemMatch: false,
            prefixMatch: false,
            titleAndEpisodeMatch: false,
            trailingEpisodeOnlyMatch: true,
          ),
        );
        expect(
          vcbMatched.map((e) => e.fileName).toList(),
          ['[VCB-Studio] Futoku no Guild [01][Ma10p_1080p][x265_flac].ass'],
        );

        final subs = [
          _sub('05.sc.ass'),
          _sub('86不存在的战区 EP05 [TC].ass'),
          _sub('06.sc.ass'),
        ];
        final result = SubtitleMatcher.match(
          videoFileName: '[Fansub] Eighty-Six S01E05 [1080p].mkv',
          allDirSubtitles: subs,
          config: const SubtitleMatchConfig(
            exactStemMatch: false,
            prefixMatch: false,
            titleAndEpisodeMatch: false,
            trailingEpisodeOnlyMatch: true,
            scriptPreference: 'sc',
          ),
        );
        expect(
          result.map((e) => e.fileName).toList(),
          ['05.sc.ass', '86不存在的战区 EP05 [TC].ass'],
        );
      },
    );

    test('single video directory fallback matches standalone movie subtitles', () {
      final subs = [
        _sub('Movie_Commentary.ass'),
        _sub('中文特效字幕.srt'),
      ];
      final disabled = SubtitleMatcher.match(
        videoFileName: '[Studio] Gekijouban (2024).mkv',
        allDirSubtitles: subs,
        config: const SubtitleMatchConfig(singleVideoFallback: false),
        videoCountInDir: 1,
      );
      expect(disabled, isEmpty);

      final enabledOne = SubtitleMatcher.match(
        videoFileName: '[Studio] Gekijouban (2024).mkv',
        allDirSubtitles: subs,
        config: const SubtitleMatchConfig(singleVideoFallback: true),
        videoCountInDir: 1,
      );
      expect(enabledOne.length, 2);

      final enabledMulti = SubtitleMatcher.match(
        videoFileName: '[Studio] Gekijouban (2024).mkv',
        allDirSubtitles: subs,
        config: const SubtitleMatchConfig(singleVideoFallback: true),
        videoCountInDir: 2,
      );
      expect(enabledMulti, isEmpty);
    });

    test('master switch disables all auto matching', () {
      final result = SubtitleMatcher.match(
        videoFileName: 'Show 01.mkv',
        allDirSubtitles: [_sub('Show 01.ass')],
        config: const SubtitleMatchConfig(autoLoadEnabled: false),
        videoCountInDir: 1,
      );
      expect(result, isEmpty);
    });

    test(
      'orders multiple subtitles by SC > TC > generic Chinese > other without ASCII false positives',
      () {
        final subs = [
          _sub('Witch School 01.eng.ass'),
          _sub('Witch School 01.zh.ass'),
          _sub('Witch School 01.tc.ass'),
          _sub('Witch School 01.sc.ass'),
        ];
        final scFirst = SubtitleMatcher.match(
          videoFileName: 'Witch School 01.mkv',
          allDirSubtitles: subs,
          config: const SubtitleMatchConfig(scriptPreference: 'sc'),
        );
        expect(scFirst.map((e) => e.fileName).toList(), [
          'Witch School 01.sc.ass',
          'Witch School 01.tc.ass',
          'Witch School 01.zh.ass',
          'Witch School 01.eng.ass',
        ]);

        // "Witch" and "School" must not be misclassified as TC/SC.
        final ambiguousOnly = SubtitleMatcher.match(
          videoFileName: 'Witch School 01.mkv',
          allDirSubtitles: [
            _sub('Witch School 01.eng.ass'),
            _sub('Witch School 01.中文.ass'),
          ],
          config: const SubtitleMatchConfig(scriptPreference: 'sc'),
        );
        expect(ambiguousOnly.map((e) => e.fileName).toList(), [
          'Witch School 01.中文.ass',
          'Witch School 01.eng.ass',
        ]);
      },
    );
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:kurako/src/rust/models.dart';
import 'package:kurako/src/services/library_folder_deleter.dart';
import 'package:kurako/src/services/magnet_offline_settings.dart';

Episode _ep({
  required int id,
  required String filePath,
  String sourceType = 'webdav',
}) => Episode(
  id: id,
  animeId: 1,
  filePath: filePath,
  fileName: filePath.split('/').last,
  watched: false,
  lastPositionMs: 0,
  durationMs: 0,
  sourceType: sourceType,
  isNewFile: false,
  isDownloaded: false,
);

LibraryFolder _folder(String path, {String sourceType = 'webdav'}) =>
    LibraryFolder(
      id: 1,
      path: path,
      addedAt: 0,
      priority: 0,
      sourceType: sourceType,
    );

void main() {
  const cfg = MagnetOfflineConfig(
    cd2TargetRootPath: '/115open/动画区/追番库/TV版',
    ovaRootPath: '/115open/动画区/追番库/剧场版',
    cd2StagingPath: '/115open/动画区/暂存区',
  );

  group('resolveAnimeDeletionPlan', () {
    test('resolves a normal WebDAV anime subfolder safely', () {
      final plan = resolveAnimeDeletionPlan(
        episodes: [
          _ep(
            id: 1,
            filePath:
                'http://192.168.31.2:19798/dav/动画区/追番库/TV版/小林家的龙女仆 (2017)/ep01.mkv',
          ),
          _ep(
            id: 2,
            filePath:
                'http://192.168.31.2:19798/dav/动画区/追番库/TV版/小林家的龙女仆 (2017)/ep02.mkv',
          ),
        ],
        libraryFolders: [_folder('webdav://192.168.31.2:19798/dav/动画区/追番库')],
        offlineConfig: cfg,
      );

      expect(plan.canDelete, isTrue);
      expect(plan.targets, hasLength(1));
      expect(plan.targets.first.kind, DeletionSourceKind.webdav);
      expect(
        plan.targets.first.displayPath,
        '/dav/动画区/追番库/TV版/小林家的龙女仆 (2017)',
      );
      expect(plan.targets.first.episodeCount, 2);
    });

    test('blocks deleting library root or TV版 root directory', () {
      final plan = resolveAnimeDeletionPlan(
        episodes: [
          _ep(
            id: 1,
            filePath: 'http://192.168.31.2:19798/dav/动画区/追番库/TV版/ep01.mkv',
          ),
        ],
        libraryFolders: [_folder('webdav://192.168.31.2:19798/dav/动画区/追番库')],
        offlineConfig: cfg,
      );

      expect(plan.canDelete, isFalse);
      expect(plan.blockedReason, contains('根目录'));
    });

    test('blocks unsupported SMB source cleanly', () {
      final plan = resolveAnimeDeletionPlan(
        episodes: [
          _ep(
            id: 1,
            filePath: 'smb://192.168.31.2/share/anime/show/ep01.mkv',
            sourceType: 'smb',
          ),
        ],
        libraryFolders: [_folder('smb://192.168.31.2/share/anime', sourceType: 'smb')],
        offlineConfig: cfg,
      );

      expect(plan.canDelete, isFalse);
      expect(plan.blockedReason, contains('smb'));
    });
  });

  group('mapWebDavPathToCd2Candidates', () {
    test('maps /dav path to /115open mount candidate first', () {
      final candidates = mapWebDavPathToCd2Candidates(
        '/dav/动画区/追番库/TV版/小林家的龙女仆 (2017)',
        config: cfg,
        cd2RootMounts: const ['/115open'],
      );
      expect(
        candidates.first,
        '/115open/动画区/追番库/TV版/小林家的龙女仆 (2017)',
      );
    });
  });

  group('empty season parent cleanup', () {
    test('isSeasonSubfolderName matches season folders only', () {
      expect(isSeasonSubfolderName('Season 01'), isTrue);
      expect(isSeasonSubfolderName('Season 2'), isTrue);
      expect(isSeasonSubfolderName('S02'), isTrue);
      expect(isSeasonSubfolderName('第二季'), isTrue);
      expect(isSeasonSubfolderName('第11季'), isTrue);
      expect(isSeasonSubfolderName('小林家的龙女仆 (2017)'), isFalse);
    });

    test('canDeleteEmptyParentFolder allows anime parent and blocks roots', () {
      final plan = resolveAnimeDeletionPlan(
        episodes: [
          _ep(
            id: 1,
            filePath:
                'http://192.168.31.2:19798/dav/动画区/追番库/TV版/某番/Season 01/ep01.mkv',
          ),
        ],
        libraryFolders: [_folder('webdav://192.168.31.2:19798/dav/动画区/追番库')],
        offlineConfig: cfg,
      );
      expect(plan.canDelete, isTrue);
      expect(
        canDeleteEmptyParentFolder(
          '/115open/动画区/追番库/TV版/某番',
          plan.protectedPaths,
        ),
        isTrue,
      );
      expect(
        canDeleteEmptyParentFolder(
          '/115open/动画区/追番库/TV版',
          plan.protectedPaths,
        ),
        isFalse,
      );
      expect(
        canDeleteEmptyParentFolder('/dav', plan.protectedPaths),
        isFalse,
      );
    });
  });
}

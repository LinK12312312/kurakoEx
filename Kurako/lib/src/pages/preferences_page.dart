import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/app_viewport.dart';
import '../ui/settings_pane_scope.dart';

import '../widgets/window_caption.dart';
import 'about_page.dart';
import 'appearance_settings_page.dart';
import 'keyboard_settings_page.dart';
import 'magnet_offline_settings_page.dart';
import 'maintenance_page.dart';
import 'media_sources_page.dart';
import 'player_settings_page.dart';
import 'subtitle_settings_page.dart';

class PreferencesPage extends ConsumerStatefulWidget {
  const PreferencesPage({super.key, this.initialIndex = 0});
  final int initialIndex;

  static const int kTabPlayer = 0;
  static const int kTabSubtitles = 1;
  static const int kTabKeyboard = 2;
  static const int kTabAppearance = 3;
  static const int kTabMagnetConnection = 4;
  static const int kTabMagnetOrganize = 5;
  static const int kTabMagnetNaming = 6;
  static const int kTabMagnetSources = 7;
  static const int kTabMagnetOffline = 4;
  static const int kTabMediaSources = 8;
  static const int kTabMaintenance = 9;
  static const int kTabAbout = 10;

  @override
  ConsumerState<PreferencesPage> createState() => _PreferencesPageState();
}

class _PreferencesPageState extends ConsumerState<PreferencesPage> {
  late int _index = widget.initialIndex;
  bool _compactDetail = false;
  final _detailKey = GlobalKey<NavigatorState>();
  static const _items = [
    ('播放', '播放器', Icons.play_circle_outline_rounded),
    ('播放', '字幕', Icons.subtitles_outlined),
    ('播放', '键盘快捷键', Icons.keyboard_alt_outlined),
    ('应用', '外观', Icons.palette_outlined),
    ('磁力与离线入库', '通道与目录', Icons.cloud_sync_outlined),
    ('磁力与离线入库', '剥离与整理', Icons.auto_fix_high_outlined),
    ('磁力与离线入库', '命名规则', Icons.drive_file_rename_outline),
    ('磁力与离线入库', '磁力搜索源', Icons.travel_explore_outlined),
    ('资源', '媒体来源', Icons.folder_outlined),
    ('资源', '维护', Icons.build_outlined),
    ('其他', '关于 Kurako', Icons.info_outline),
  ];

  Widget _page(int index, {bool embedded = false}) => switch (index) {
    0 => PlayerSettingsPage(embedded: embedded),
    1 => SubtitleSettingsPage(embedded: embedded),
    2 => const KeyboardSettingsPage(),
    3 => AppearanceSettingsPage(embedded: embedded),
    4 => MagnetOfflineSettingsPage(
      key: const ValueKey('magnet-connection'),
      embedded: embedded,
      section: MagnetOfflineSettingsSection.connection,
    ),
    5 => MagnetOfflineSettingsPage(
      key: const ValueKey('magnet-organize'),
      embedded: embedded,
      section: MagnetOfflineSettingsSection.organize,
    ),
    6 => MagnetOfflineSettingsPage(
      key: const ValueKey('magnet-naming'),
      embedded: embedded,
      section: MagnetOfflineSettingsSection.naming,
    ),
    7 => MagnetOfflineSettingsPage(
      key: const ValueKey('magnet-sources'),
      embedded: embedded,
      section: MagnetOfflineSettingsSection.sources,
    ),
    8 => MediaSourcesPage(embedded: embedded),
    9 => MaintenancePage(embedded: embedded),
    _ => AboutPage(embedded: embedded),
  };

  @override
  Widget build(BuildContext context) {
    ref.listen(portraitPreviewProvider, (previous, next) {
      if (previous != next) setState(() => _compactDetail = next);
    });
    return Scaffold(
      appBar: const SysAppBar(title: Text('偏好设置')),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 840;
          final selectedCategory = _index;
          final detail = SettingsPaneScope(
            child: Navigator(
              key: _detailKey,
              onGenerateRoute: (_) => MaterialPageRoute(
                builder: (_) => _page(selectedCategory, embedded: true),
              ),
            ),
          );
          final categories = ListView(
            padding: const EdgeInsets.all(16),
            children: [
              for (var i = 0; i < _items.length; i++) ...[
                if (i == 0 || _items[i].$1 != _items[i - 1].$1)
                  Padding(
                    padding: EdgeInsets.fromLTRB(16, i == 0 ? 8 : 18, 16, 6),
                    child: Text(
                      _items[i].$1,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: ListTile(
                    shape: const StadiumBorder(),
                    selected: wide && _index == i,
                    selectedTileColor: Theme.of(context)
                        .colorScheme
                        .secondaryContainer,
                    leading: Icon(_items[i].$3),
                    title: Text(_items[i].$2),
                    trailing: wide ? null : const Icon(Icons.chevron_right),
                    onTap: () {
                      if (wide) {
                        setState(() => _index = i);
                        _detailKey.currentState!.pushAndRemoveUntil(
                          MaterialPageRoute(
                            builder: (_) => _page(i, embedded: true),
                          ),
                          (_) => false,
                        );
                      } else {
                        Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => _page(i)));
                      }
                    },
                  ),
                ),
              ],
            ],
          );
          if (!wide) {
            if (!ref.watch(portraitPreviewProvider) || !_compactDetail) {
              return categories;
            }
            return Column(
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    tooltip: '返回设置分类',
                    onPressed: () => setState(() => _compactDetail = false),
                    icon: const Icon(Icons.arrow_back),
                  ),
                ),
                Expanded(child: detail),
              ],
            );
          }
          return Row(
            children: [
              SizedBox(width: 248, child: categories),
              const VerticalDivider(width: 1),
              Expanded(child: detail),
            ],
          );
        },
      ),
    );
  }
}

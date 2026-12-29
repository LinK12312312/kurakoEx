import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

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
  static const int kTabAppearance = 2;
  static const int kTabMagnetConnection = 3;
  static const int kTabMediaSources = 4;
  static const int kTabMagnetOrganizeNaming = 5;
  static const int kTabMagnetSources = 6;
  static const int kTabMaintenance = 7;
  static const int kTabKeyboard = 8;
  static const int kTabAbout = 9;
  static const int kTabMagnetOffline = kTabMagnetConnection;

  @override
  ConsumerState<PreferencesPage> createState() => _PreferencesPageState();
}

class _PreferencesPageState extends ConsumerState<PreferencesPage> {
  late int _index = widget.initialIndex;
  bool _compactDetail = false;
  final _detailKey = GlobalKey<NavigatorState>();

  static List<(String, String, IconData, int)> get _items {
    final isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    return [
      ('播放与外观', '播放器', Icons.play_circle_outline_rounded, PreferencesPage.kTabPlayer),
      ('播放与外观', '字幕', Icons.subtitles_outlined, PreferencesPage.kTabSubtitles),
      if (isDesktop)
        (
          '播放与外观',
          '键盘快捷键',
          Icons.keyboard_alt_outlined,
          PreferencesPage.kTabKeyboard,
        ),
      ('播放与外观', '外观', Icons.palette_outlined, PreferencesPage.kTabAppearance),
      (
        '网盘与追番',
        '115 与目录',
        Icons.cloud_sync_outlined,
        PreferencesPage.kTabMagnetConnection,
      ),
      (
        '网盘与追番',
        '媒体来源',
        Icons.folder_outlined,
        PreferencesPage.kTabMediaSources,
      ),
      (
        '网盘与追番',
        '整理与命名',
        Icons.auto_fix_high_outlined,
        PreferencesPage.kTabMagnetOrganizeNaming,
      ),
      (
        '网盘与追番',
        '磁力搜索源',
        Icons.travel_explore_outlined,
        PreferencesPage.kTabMagnetSources,
      ),
      ('其他', '维护', Icons.build_outlined, PreferencesPage.kTabMaintenance),
      if (!isDesktop)
        (
          '其他',
          '键盘快捷键',
          Icons.keyboard_alt_outlined,
          PreferencesPage.kTabKeyboard,
        ),
      ('其他', '关于 KurakoEx', Icons.info_outline, PreferencesPage.kTabAbout),
    ];
  }

  Widget _page(int tabId, {bool embedded = false}) => switch (tabId) {
    PreferencesPage.kTabPlayer => PlayerSettingsPage(embedded: embedded),
    PreferencesPage.kTabSubtitles => SubtitleSettingsPage(embedded: embedded),
    PreferencesPage.kTabAppearance => AppearanceSettingsPage(
      embedded: embedded,
    ),
    PreferencesPage.kTabMagnetConnection => MagnetOfflineSettingsPage(
      key: const ValueKey('magnet-connection'),
      embedded: embedded,
      section: MagnetOfflineSettingsSection.connection,
    ),
    PreferencesPage.kTabMediaSources => MediaSourcesPage(embedded: embedded),
    PreferencesPage.kTabMagnetOrganizeNaming => MagnetOfflineSettingsPage(
      key: const ValueKey('magnet-organize-naming'),
      embedded: embedded,
      section: MagnetOfflineSettingsSection.organizeAndNaming,
    ),
    PreferencesPage.kTabMagnetSources => MagnetOfflineSettingsPage(
      key: const ValueKey('magnet-sources'),
      embedded: embedded,
      section: MagnetOfflineSettingsSection.sources,
    ),
    PreferencesPage.kTabMaintenance => MaintenancePage(embedded: embedded),
    PreferencesPage.kTabKeyboard => const KeyboardSettingsPage(),
    _ => AboutPage(embedded: embedded),
  };

  @override
  Widget build(BuildContext context) {
    ref.listen(portraitPreviewProvider, (previous, next) {
      if (previous != next) setState(() => _compactDetail = next);
    });
    final items = _items;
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
              for (var i = 0; i < items.length; i++) ...[
                if (i == 0 || items[i].$1 != items[i - 1].$1)
                  Padding(
                    padding: EdgeInsets.fromLTRB(16, i == 0 ? 8 : 18, 16, 6),
                    child: Text(
                      items[i].$1,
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
                    selected: wide && _index == items[i].$4,
                    selectedTileColor: Theme.of(
                      context,
                    ).colorScheme.secondaryContainer,
                    leading: Icon(items[i].$3),
                    title: Text(items[i].$2),
                    trailing: wide ? null : const Icon(Icons.chevron_right),
                    onTap: () {
                      final tabId = items[i].$4;
                      if (wide) {
                        setState(() => _index = tabId);
                        _detailKey.currentState!.pushAndRemoveUntil(
                          MaterialPageRoute(
                            builder: (_) => _page(tabId, embedded: true),
                          ),
                          (_) => false,
                        );
                      } else {
                        Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => _page(tabId)),
                        );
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

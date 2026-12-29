import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../build_info.dart';
import '../ui/grouped_card.dart';
import '../ui/page_components.dart';
import '../widgets/settings_scaffold.dart';
import '../widgets/window_caption.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, this.embedded = false});
  final bool embedded;

  @override
  Widget build(BuildContext context) => SettingsScaffold(
    title: '关于 KurakoEx',
    embedded: embedded,
    body: const KurakoPageList(maxWidth: 840, children: [AboutPanel()]),
  );
}

class AboutPanel extends StatefulWidget {
  const AboutPanel({super.key});
  @override
  State<AboutPanel> createState() => _AboutPanelState();
}

class _AboutPanelState extends State<AboutPanel> {
  late final Future<PackageInfo> _packageInfo = PackageInfo.fromPlatform();

  static final Uri _kurakoExUri = Uri.parse(
    'https://github.com/LinK12312312/kurakoEx',
  );

  static final Uri _upstreamUri = Uri.parse(
    'https://github.com/Tesget512/Kurako',
  );

  bool get _hasBuildTime =>
      kBuildTime.trim().isNotEmpty && !kBuildTime.contains('未写入');

  Future<void> _openUri(BuildContext context, Uri uri, String label) async {
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('无法打开 $label')));
    }
  }

  Future<void> _openLicenses(BuildContext context) async {
    final packageInfo = await _packageInfo;
    if (!context.mounted) return;
    showLicensePage(
      context: context,
      applicationName: 'KurakoEx',
      applicationVersion: packageInfo.version,
      applicationIcon: const Image(
        image: AssetImage('assets/images/kurako_icon.png'),
        width: 64,
        height: 64,
      ),
      applicationLegalese:
          'KurakoEx 基于原版 Kurako（Tesget512）二次开发，延续采用 GNU General Public License v3.0 only 协议。',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                const Image(
                  image: AssetImage('assets/images/kurako_icon.png'),
                  width: 56,
                  height: 56,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('KurakoEx', style: theme.textTheme.titleLarge),
                      const SizedBox(height: 4),
                      Text(
                        '基于 Kurako（Tesget512）深度定制',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      FutureBuilder<PackageInfo>(
                        future: _packageInfo,
                        builder: (context, snapshot) {
                          final version = snapshot.data?.version;
                          final versionLine = version == null
                              ? '版本读取中'
                              : '版本 $version';
                          final meta = _hasBuildTime
                              ? '$versionLine · 编译于 $kBuildTime'
                              : versionLine;
                          return Text(
                            meta,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        KurakoCardGrid(
          children: [
            _link(
              Icons.code_rounded,
              'KurakoEx 项目主页',
              subtitle: 'LinK12312312/kurakoEx',
              onTap: () => _openUri(context, _kurakoExUri, 'KurakoEx GitHub'),
              external: true,
            ),
            _link(
              Icons.source_outlined,
              '原版 Kurako 项目',
              subtitle: 'Tesget512/Kurako',
              onTap: () => _openUri(context, _upstreamUri, '原版 Kurako GitHub'),
              external: true,
            ),
            _link(
              Icons.balance_outlined,
              '开源许可',
              subtitle: 'GPL-3.0 与第三方组件许可',
              onTap: () => _openLicenses(context),
            ),
            _link(
              Icons.favorite_outline,
              '致谢',
              subtitle: '原作者与开源社区',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const AcknowledgementsPage()),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _link(
    IconData icon,
    String title, {
    required String subtitle,
    required VoidCallback onTap,
    bool external = false,
  }) => Card(
    margin: EdgeInsets.zero,
    child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Icon(external ? Icons.open_in_new : Icons.chevron_right),
      onTap: onTap,
    ),
  );
}

class AcknowledgementsPage extends StatelessWidget {
  const AcknowledgementsPage({super.key});

  @override
  Widget build(BuildContext context) => const Scaffold(
    appBar: SysAppBar(title: Text('致谢')),
    body: KurakoPageList(
      maxWidth: 840,
      children: [
        _AcknowledgementGroup(
          title: '原版项目',
          entries: ['Kurako（Tesget512）— 原版项目作者与核心架构基础'],
        ),
        _AcknowledgementGroup(
          title: '播放与图像',
          entries: [
            'mpvex / mpv / media_kit — 视频播放内核',
            'Anime4K（bloc97）— 超分辨率着色器',
            '霞鹜文楷 GB 屏幕阅读版 — 应用字体（OFL-1.1）',
          ],
        ),
        _AcknowledgementGroup(
          title: '数据与网络服务',
          entries: [
            'Bangumi 番组计划 — 番剧元数据与评分',
            'Mirrox（bgm.lat，作者 sakurairo）— 社区反向代理',
            '蜜柑计划 / AnimeGarden — 番剧订阅与 BT 索引',
          ],
        ),
        _AcknowledgementGroup(
          title: '跨平台基础',
          entries: ['Flutter — 应用界面', 'Rust / flutter_rust_bridge — 跨平台核心与桥接'],
        ),
      ],
    ),
  );
}

class _AcknowledgementGroup extends StatelessWidget {
  final String title;
  final List<String> entries;
  const _AcknowledgementGroup({required this.title, required this.entries});

  @override
  Widget build(BuildContext context) => SettingsGroupCard(
    title: title,
    children: [
      for (final entry in entries)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Text(entry),
        ),
    ],
  );
}

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../services/webdav_scan_rules.dart';
import '../ui/grouped_card.dart';
import '../ui/page_components.dart';
import '../widgets/media_source_manager.dart';
import '../widgets/settings_scaffold.dart';

/// Media source management: the anime folders (local / SMB / WebDAV) that
/// feed the library, plus fine-grained WebDAV scan rules.
class MediaSourcesPage extends StatelessWidget {
  const MediaSourcesPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context) => SettingsScaffold(
    title: '媒体来源',
    embedded: embedded,
    body: const KurakoPageList(
      maxWidth: 840,
      children: [
        MediaSourceManager(),
        SizedBox(height: 12),
        WebDavScanRulesCard(),
      ],
    ),
  );
}

class WebDavScanRulesCard extends ConsumerStatefulWidget {
  const WebDavScanRulesCard({super.key});

  @override
  ConsumerState<WebDavScanRulesCard> createState() =>
      _WebDavScanRulesCardState();
}

class _WebDavScanRulesCardState extends ConsumerState<WebDavScanRulesCard> {
  final _keywordsController = TextEditingController();
  final _minSizeController = TextEditingController();
  String _lastSyncedKeywords = '';
  int _lastSyncedMinSize = -1;

  @override
  void dispose() {
    _keywordsController.dispose();
    _minSizeController.dispose();
    super.dispose();
  }

  void _syncControllers(WebDavScanRules rules) {
    final kwText = rules.excludeKeywords.join(', ');
    if (kwText != _lastSyncedKeywords && !_keywordsController.selection.isValid) {
      _lastSyncedKeywords = kwText;
      _keywordsController.text = kwText;
    } else if (_lastSyncedKeywords.isEmpty && _keywordsController.text.isEmpty && kwText.isNotEmpty) {
      _lastSyncedKeywords = kwText;
      _keywordsController.text = kwText;
    }
    if (rules.minVideoSizeMb != _lastSyncedMinSize &&
        !_minSizeController.selection.isValid) {
      _lastSyncedMinSize = rules.minVideoSizeMb;
      _minSizeController.text = '${rules.minVideoSizeMb}';
    } else if (_lastSyncedMinSize == -1 && _minSizeController.text.isEmpty) {
      _lastSyncedMinSize = rules.minVideoSizeMb;
      _minSizeController.text = '${rules.minVideoSizeMb}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final rules = ref.watch(webDavScanRulesProvider);
    final notifier = ref.read(webDavScanRulesProvider.notifier);
    _syncControllers(rules);

    return SettingsGroupCard(
      title: '云端与网络扫描规则（115 / WebDAV）',
      children: [
        Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            initiallyExpanded: false,
            leading: const Icon(Icons.filter_alt_outlined),
            title: const Text('高级扫描过滤'),
            subtitle: const Text('按需过滤隐藏目录、小视频与杂项'),
            children: [
        SwitchListTile(
          secondary: const Icon(Icons.visibility_off_outlined),
          title: const Text('跳过隐藏文件夹'),
          subtitle: const Text('忽略 .Trash、.@__thumb 等点开头目录'),
          value: rules.skipDotDirs,
          onChanged: (v) => notifier.update(rules.copyWith(skipDotDirs: v)),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.cleaning_services_outlined),
          title: const Text('跳过系统与回收站目录'),
          subtitle: const Text('忽略 @eaDir、#recycle、__MACOSX 等目录'),
          value: rules.skipSystemDirs,
          onChanged: (v) => notifier.update(rules.copyWith(skipSystemDirs: v)),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.data_usage_outlined),
              title: const Text('过滤小体积视频'),
              subtitle: const Text('仅过滤视频文件，不影响外挂字幕加载'),
              value: rules.minVideoSizeEnabled,
              onChanged: (v) =>
                  notifier.update(rules.copyWith(minVideoSizeEnabled: v)),
            ),
            if (rules.minVideoSizeEnabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(56, 4, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final preset in const [5, 10, 20, 50, 100])
                          ChoiceChip(
                            label: Text('$preset MB'),
                            selected: rules.minVideoSizeMb == preset,
                            onSelected: (_) {
                              _lastSyncedMinSize = preset;
                              _minSizeController.text = '$preset';
                              notifier.update(
                                rules.copyWith(minVideoSizeMb: preset),
                              );
                            },
                          ),
                        SizedBox(
                          width: 132,
                          child: TextField(
                            controller: _minSizeController,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            decoration: const InputDecoration(
                              isDense: true,
                              hintText: '自定义',
                              suffixText: 'MB',
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                            ),
                            onSubmitted: (raw) {
                              final mb = int.tryParse(raw.trim());
                              if (mb != null) {
                                final clamped = mb.clamp(0, 102400);
                                _lastSyncedMinSize = clamped;
                                notifier.update(
                                  rules.copyWith(minVideoSizeMb: clamped),
                                );
                              }
                            },
                            onChanged: (raw) {
                              final mb = int.tryParse(raw.trim());
                              if (mb != null) {
                                final clamped = mb.clamp(0, 102400);
                                _lastSyncedMinSize = clamped;
                                notifier.update(
                                  rules.copyWith(minVideoSizeMb: clamped),
                                );
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('跳过未返回大小的文件'),
                      subtitle: const Text('部分网盘会返回 0 字节，开启后一并跳过'),
                      value: rules.skipUnknownSize,
                      onChanged: (v) =>
                          notifier.update(rules.copyWith(skipUnknownSize: v)),
                    ),
                  ],
                ),
              ),
          ],
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.video_file_outlined),
              title: const Text('限定扫描的视频格式'),
              subtitle: const Text('仅按勾选的扩展名收录视频'),
              value: rules.customVideoExtsEnabled,
              onChanged: (v) =>
                  notifier.update(rules.copyWith(customVideoExtsEnabled: v)),
            ),
            if (rules.customVideoExtsEnabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(56, 4, 16, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final ext in kDefaultVideoExts)
                      FilterChip(
                        label: Text('.$ext'),
                        selected: rules.allowedVideoExts.contains(ext),
                        onSelected: (selected) {
                          final next = List<String>.from(
                            rules.allowedVideoExts,
                          );
                          if (selected) {
                            if (!next.contains(ext)) next.add(ext);
                          } else if (next.length > 1) {
                            next.remove(ext);
                          }
                          notifier.update(
                            rules.copyWith(allowedVideoExts: next),
                          );
                        },
                      ),
                  ],
                ),
              ),
          ],
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.block_outlined),
              title: const Text('按关键词排除目录或视频'),
              subtitle: const Text('名称包含任意关键词（不区分大小写）时跳过，如 Sample、PV'),
              value: rules.excludeKeywordsEnabled,
              onChanged: (v) =>
                  notifier.update(rules.copyWith(excludeKeywordsEnabled: v)),
            ),
            if (rules.excludeKeywordsEnabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(56, 4, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '排除关键词（用英文逗号或中文逗号分隔）',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _keywordsController,
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'Sample, NCOP, NCED, PV, CM',
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                      ),
                      onChanged: (raw) {
                        final list = raw
                            .split(RegExp(r'[,，\n]'))
                            .map((s) => s.trim())
                            .where((s) => s.isNotEmpty)
                            .toList();
                        _lastSyncedKeywords = raw;
                        notifier.update(rules.copyWith(excludeKeywords: list));
                      },
                    ),
                  ],
                ),
              ),
          ],
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.account_tree_outlined),
              title: const Text('限制最大扫描深度'),
              subtitle: Text(
                rules.maxDepthEnabled
                    ? '最多向下递归 ${rules.maxDepth} 层子目录'
                    : '防止深层杂物目录拖慢扫描（当前不限制层数）',
              ),
              value: rules.maxDepthEnabled,
              onChanged: (v) =>
                  notifier.update(rules.copyWith(maxDepthEnabled: v)),
            ),
            if (rules.maxDepthEnabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(56, 4, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Slider(
                        min: 1,
                        max: 10,
                        divisions: 9,
                        value: rules.maxDepth.clamp(1, 10).toDouble(),
                        label: '${rules.maxDepth} 层',
                        onChanged: (v) =>
                            notifier.update(rules.copyWith(maxDepth: v.round())),
                      ),
                    ),
                    SizedBox(
                      width: 52,
                      child: Text(
                        '${rules.maxDepth} 层',
                        textAlign: TextAlign.end,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
            ],
          ),
        ),
      ],
    );
  }
}

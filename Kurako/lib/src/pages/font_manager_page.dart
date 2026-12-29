import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../services/subtitle_font_service.dart';
import '../ui/grouped_card.dart';
import '../ui/page_components.dart';
import '../widgets/settings_scaffold.dart';

class FontManagerPage extends ConsumerStatefulWidget {
  const FontManagerPage({super.key});

  @override
  ConsumerState<FontManagerPage> createState() => _FontManagerPageState();
}

class _FontManagerPageState extends ConsumerState<FontManagerPage> {
  final _searchController = TextEditingController();
  List<InstalledFont> _fonts = const [];
  bool _loading = true;
  bool _importing = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final items = await SubtitleFontService.instance.listFonts();
      if (mounted) {
        setState(() {
          _fonts = items;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('读取字体目录失败: $e')),
        );
      }
    }
  }

  Future<void> _pickAndImport() async {
    final config = ref.read(subtitleFontConfigProvider);
    if (config.enabledFontExts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请至少开启一种字体格式（TTF / OTF / TTC）')),
      );
      return;
    }

    final picked = await FilePicker.pickFiles(
      dialogTitle: '选择字体文件或字体压缩包',
      type: FileType.any,
    );
    if (!mounted || picked.isEmpty) return;

    final paths = picked
        .map((f) => f.path)
        .whereType<String>()
        .where((p) => p.isNotEmpty)
        .toList();
    if (paths.isEmpty) {
      unawaited(FilePicker.clearTemporaryFiles().catchError((_) {}));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未能获取所选文件的本地路径，请重试')),
      );
      return;
    }

    setState(() => _importing = true);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(
          canPop: false,
          child: AlertDialog(
            title: Text('正在导入字体'),
            content: Row(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                SizedBox(width: 16),
                Expanded(
                  child: Text('正在解析压缩包并复制字体到 mpvex 字体目录，大字体包可能需要数十秒…'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    try {
      final res = await SubtitleFontService.instance.importPaths(paths, config);
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      await _refresh();
      if (!mounted) return;

      final parts = <String>[
        '新增 ${res.importedCount} 个',
        if (res.skippedCount > 0) '跳过已存在 ${res.skippedCount} 个',
        if (res.ignoredCount > 0) '忽略非字体/未开启格式 ${res.ignoredCount} 个',
      ];
      if (res.failedFiles.isNotEmpty) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('导入结果（部分文件失败）'),
            content: SingleChildScrollView(
              child: Text(
                '${parts.join('，')}\n\n失败列表：\n${res.failedFiles.join('\n')}',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('字体导入完成：${parts.join('，')}；下次播放时生效')),
        );
      }
    } catch (e) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导入字体失败: $e')),
        );
      }
    } finally {
      unawaited(FilePicker.clearTemporaryFiles().catchError((_) {}));
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _deleteOne(InstalledFont font) async {
    await SubtitleFontService.instance.deleteFont(font.path);
    await _refresh();
  }

  Future<void> _clearAll() async {
    if (_fonts.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空所有已导入字体'),
        content: Text(
          '确定删除全部 ${_fonts.length} 个已导入字体吗？删除后 ASS 字幕将回退到系统默认字体。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final removed = await SubtitleFontService.instance.clearAllFonts();
    await _refresh();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已删除 $removed 个字体')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(subtitleFontConfigProvider);
    final notifier = ref.read(subtitleFontConfigProvider.notifier);
    final totalBytes = _fonts.fold<int>(0, (sum, f) => sum + f.sizeBytes);
    final filtered = _query.trim().isEmpty
        ? _fonts
        : _fonts
              .where(
                (f) => f.name.toLowerCase().contains(_query.trim().toLowerCase()),
              )
              .toList();

    return SettingsScaffold(
      title: '字幕字体管理',
      body: KurakoPageList(
        maxWidth: 840,
        children: [
          SettingsGroupCard(
            title: '字体库概览',
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.font_download_outlined,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '已导入 ${_fonts.length} 个字体',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '总占用空间 ${SubtitleFontService.formatBytes(totalBytes)} · 自动作用于 mpvex ASS 特效字幕渲染',
                                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: _importing ? null : _pickAndImport,
                          icon: const Icon(Icons.upload_file_outlined),
                          label: const Text('导入字体 / 压缩包'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _fonts.isEmpty || _importing
                              ? null
                              : _clearAll,
                          icon: const Icon(Icons.delete_sweep_outlined),
                          label: const Text('清空全部'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          SettingsGroupCard(
            title: '允许导入的格式',
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.text_fields_outlined),
                title: const Text('TTF 字体（.ttf）'),
                value: config.allowTtf,
                onChanged: (v) => notifier.update(config.copyWith(allowTtf: v)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.text_fields_outlined),
                title: const Text('OTF 字体（.otf）'),
                value: config.allowOtf,
                onChanged: (v) => notifier.update(config.copyWith(allowOtf: v)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.text_fields_outlined),
                title: const Text('TTC 字体合集（.ttc）'),
                value: config.allowTtc,
                onChanged: (v) => notifier.update(config.copyWith(allowTtc: v)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.folder_zip_outlined),
                title: const Text('ZIP 压缩包（.zip）'),
                subtitle: const Text('自动递归解包并仅提取上方已开启的字体文件'),
                value: config.allowZip,
                onChanged: (v) => notifier.update(config.copyWith(allowZip: v)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.folder_zip_outlined),
                title: const Text('RAR 压缩包（.rar，含 RAR5）'),
                subtitle: const Text('支持字幕组常见的分包与新版 RAR5 格式'),
                value: config.allowRar,
                onChanged: (v) => notifier.update(config.copyWith(allowRar: v)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.folder_zip_outlined),
                title: const Text('7Z 压缩包（.7z）'),
                value: config.allow7z,
                onChanged: (v) => notifier.update(config.copyWith(allow7z: v)),
              ),
            ],
          ),
          SettingsGroupCard(
            title: '已导入字体列表',
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search),
                    hintText: '搜索字体文件名…',
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _query = '');
                            },
                            icon: const Icon(Icons.clear),
                          )
                        : null,
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                  child: Text(
                    _fonts.isEmpty
                        ? '尚未导入任何字体。点击上方「导入字体 / 压缩包」导入后，下次打开播放即可自动渲染对应字体。'
                        : '没有匹配「$_query」的字体。',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (final font in filtered)
                  ListTile(
                    leading: const Icon(Icons.font_download_outlined),
                    title: Text(font.name),
                    subtitle: Text(
                      SubtitleFontService.formatBytes(font.sizeBytes),
                    ),
                    trailing: IconButton(
                      tooltip: '删除字体',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _deleteOne(font),
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }
}

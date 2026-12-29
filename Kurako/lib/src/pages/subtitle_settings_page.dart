import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../services/assrt_service.dart';
import '../services/mpvex_player_bridge.dart';
import '../services/subtitle_font_service.dart';
import '../services/subtitle_matcher.dart';
import '../ui/grouped_card.dart';
import '../ui/page_components.dart';
import '../widgets/settings_scaffold.dart';
import 'font_manager_page.dart';

class SubtitleSettingsPage extends ConsumerStatefulWidget {
  const SubtitleSettingsPage({super.key, this.embedded = false});
  final bool embedded;

  @override
  ConsumerState<SubtitleSettingsPage> createState() =>
      _SubtitleSettingsPageState();
}

class _SubtitleSettingsPageState extends ConsumerState<SubtitleSettingsPage>
    with WidgetsBindingObserver {
  bool? _hasAllFilesAccess;
  final _assrtTokenController = TextEditingController();
  bool _obscureToken = true;
  bool _testingToken = false;
  AssrtQuotaResult? _quotaResult;
  int? _fontCount;
  int _fontTotalBytes = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAssrtToken());
    unawaited(_refreshFontSummary());
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      unawaited(_refreshAllFilesAccess());
    }
  }

  @override
  void dispose() {
    _assrtTokenController.dispose();
    if (Platform.isAndroid) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  Future<void> _loadAssrtToken() async {
    final token = await AssrtService.instance.loadToken();
    if (mounted) {
      _assrtTokenController.text = token;
    }
  }

  Future<void> _saveAssrtToken() async {
    await AssrtService.instance.saveToken(_assrtTokenController.text);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已保存射手网（伪）API Token')),
      );
    }
  }

  Future<void> _testAssrtToken() async {
    setState(() {
      _testingToken = true;
      _quotaResult = null;
    });
    await AssrtService.instance.saveToken(_assrtTokenController.text);
    final res = await AssrtService.instance.testQuota(_assrtTokenController.text);
    if (mounted) {
      setState(() {
        _testingToken = false;
        _quotaResult = res;
      });
    }
  }

  Future<void> _refreshFontSummary() async {
    try {
      final fonts = await SubtitleFontService.instance.listFonts();
      final bytes = fonts.fold<int>(0, (s, f) => s + f.sizeBytes);
      if (mounted) {
        setState(() {
          _fontCount = fonts.length;
          _fontTotalBytes = bytes;
        });
      }
    } catch (_) {}
  }

  Future<void> _openFontManager() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const FontManagerPage()),
    );
    if (mounted) {
      unawaited(_refreshFontSummary());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (Platform.isAndroid && state == AppLifecycleState.resumed) {
      unawaited(_refreshAllFilesAccess());
    }
  }

  Future<void> _refreshAllFilesAccess() async {
    try {
      final granted = await MpvexPlayerBridge.instance.hasAllFilesAccess();
      if (mounted) {
        setState(() => _hasAllFilesAccess = granted);
      }
    } catch (_) {}
  }

  Future<void> _requestAllFilesAccess() async {
    try {
      await MpvexPlayerBridge.instance.requestAllFilesAccess();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法打开权限设置: $e')),
        );
      }
    }
  }

  Future<void> _openMpvexSubtitlesSettings() async {
    try {
      await MpvexPlayerBridge.instance.openSettings('subtitles');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法打开 mpvex 字幕设置: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(subtitleMatchConfigProvider);
    final notifier = ref.read(subtitleMatchConfigProvider.notifier);
    final rulesEnabled = config.autoLoadEnabled;

    return SettingsScaffold(
      title: '字幕',
      embedded: widget.embedded,
      body: KurakoPageList(
        maxWidth: 840,
        children: [
          SettingsGroupCard(
            title: '自动匹配外挂字幕',
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.subtitles_outlined),
                title: const Text('自动加载同目录字幕'),
                value: config.autoLoadEnabled,
                onChanged: (v) =>
                    notifier.update(config.copyWith(autoLoadEnabled: v)),
              ),
              ListTile(
                leading: const Icon(Icons.translate_outlined),
                title: const Text('简繁优先'),
                trailing: DropdownButton<String>(
                  value: config.scriptPreference,
                  underline: const SizedBox.shrink(),
                  onChanged: rulesEnabled
                      ? (v) {
                          if (v != null) {
                            notifier.update(
                              config.copyWith(scriptPreference: v),
                            );
                          }
                        }
                      : null,
                  items: const [
                    DropdownMenuItem(value: 'auto', child: Text('跟随系统')),
                    DropdownMenuItem(value: 'sc', child: Text('简体优先')),
                    DropdownMenuItem(value: 'tc', child: Text('繁体优先')),
                  ],
                ),
              ),
              Theme(
                data: Theme.of(
                  context,
                ).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  initiallyExpanded: false,
                  leading: const Icon(Icons.tune_rounded),
                  title: const Text('高级匹配规则'),
                  children: [
                    SwitchListTile(
                      secondary: const Icon(Icons.check_circle_outline),
                      title: const Text('完全同名匹配'),
                      value: config.exactStemMatch,
                      onChanged: rulesEnabled
                          ? (v) => notifier.update(
                              config.copyWith(exactStemMatch: v),
                            )
                          : null,
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.segment_outlined),
                      title: const Text('前缀与语言后缀匹配'),
                      value: config.prefixMatch,
                      onChanged: rulesEnabled
                          ? (v) => notifier.update(
                              config.copyWith(prefixMatch: v),
                            )
                          : null,
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.auto_fix_high_outlined),
                      title: const Text('番名与集数智能匹配'),
                      value: config.titleAndEpisodeMatch,
                      onChanged: rulesEnabled
                          ? (v) => notifier.update(
                              config.copyWith(titleAndEpisodeMatch: v),
                            )
                          : null,
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.pin_outlined),
                      title: const Text('仅匹配末尾集数'),
                      subtitle: const Text('适合中/日/英不同译名'),
                      value: config.trailingEpisodeOnlyMatch,
                      onChanged: rulesEnabled
                          ? (v) => notifier.update(
                              config.copyWith(trailingEpisodeOnlyMatch: v),
                            )
                          : null,
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.movie_outlined),
                      title: const Text('单视频目录兜底'),
                      subtitle: const Text('剧场版 / OVA 自动加载同目录全部字幕'),
                      value: config.singleVideoFallback,
                      onChanged: rulesEnabled
                          ? (v) => notifier.update(
                              config.copyWith(singleVideoFallback: v),
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
          SettingsGroupCard(
            title: '在线字幕（射手网伪 / Assrt）',
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'API Token',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _assrtTokenController,
                            obscureText: _obscureToken,
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '粘贴你的 Assrt API Token',
                              suffixIcon: IconButton(
                                tooltip: _obscureToken ? '显示 Token' : '隐藏 Token',
                                icon: Icon(
                                  _obscureToken
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                                onPressed: () => setState(
                                  () => _obscureToken = !_obscureToken,
                                ),
                              ),
                            ),
                            onSubmitted: (_) => _saveAssrtToken(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: _saveAssrtToken,
                          child: const Text('保存'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          onPressed: _testingToken ? null : _testAssrtToken,
                          child: _testingToken
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('测试'),
                        ),
                      ],
                    ),
                    if (_quotaResult != null) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Icon(
                            _quotaResult!.ok
                                ? Icons.check_circle_outline
                                : Icons.error_outline,
                            size: 18,
                            color: _quotaResult!.ok
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).colorScheme.error,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _quotaResult!.message,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          SettingsGroupCard(
            title: '字幕字体',
            children: [
              ListTile(
                leading: const Icon(Icons.font_download_outlined),
                title: const Text('字幕字体管理'),
                subtitle: Text(
                  _fontCount == null
                      ? '支持导入字体文件及 ZIP / RAR / 7Z 字体包'
                      : '已导入 $_fontCount 个字体（${SubtitleFontService.formatBytes(_fontTotalBytes)}）',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _openFontManager,
              ),
            ],
          ),
          if (Platform.isAndroid) ...[
            SettingsGroupCard(
              title: '本机字幕文件权限',
              children: [
                ListTile(
                  leading: Icon(
                    _hasAllFilesAccess == true
                        ? Icons.verified_user_outlined
                        : Icons.folder_open_outlined,
                  ),
                  title: const Text('所有文件访问权限'),
                  subtitle: Text(
                    _hasAllFilesAccess == true
                        ? '已授权'
                        : '授权后内置选择器可直接浏览本机字幕文件',
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: _requestAllFilesAccess,
                    child: Text(
                      _hasAllFilesAccess == true ? '已授权' : '前往授权',
                    ),
                  ),
                ),
              ],
            ),
            SettingsGroupCard(
              title: 'mpvex 字幕渲染与字体',
              children: [
                ListTile(
                  leading: const Icon(Icons.text_fields_rounded),
                  title: const Text('mpvex 原生字幕外观设置'),
                  subtitle: const Text('字体大小、描边阴影、字幕语言与位置微调'),
                  trailing: const Icon(Icons.open_in_new),
                  onTap: _openMpvexSubtitlesSettings,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

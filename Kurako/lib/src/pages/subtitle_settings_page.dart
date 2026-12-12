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
            title: '同目录字幕自动匹配',
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.subtitles_outlined),
                title: const Text('自动加载同目录外挂字幕'),
                subtitle: const Text(
                  '仅匹配视频同一级目录下的字幕文件，不扫描子目录',
                ),
                value: config.autoLoadEnabled,
                onChanged: (v) =>
                    notifier.update(config.copyWith(autoLoadEnabled: v)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.check_circle_outline),
                title: const Text('完全同名匹配'),
                subtitle: const Text('如「第01集.mkv」匹配「第01集.ass」'),
                value: config.exactStemMatch,
                onChanged: rulesEnabled
                    ? (v) => notifier.update(config.copyWith(exactStemMatch: v))
                    : null,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.segment_outlined),
                title: const Text('同名前缀与语言后缀匹配'),
                subtitle: const Text(
                  '如「Show 01.mkv」匹配「Show 01.sc.ass」「Show 01 [简体].ass」',
                ),
                value: config.prefixMatch,
                onChanged: rulesEnabled
                    ? (v) => notifier.update(config.copyWith(prefixMatch: v))
                    : null,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.auto_fix_high_outlined),
                title: const Text('番名与集数智能匹配'),
                subtitle: const Text(
                  '自动剥离字幕组、分辨率与编码标签，番名与集数一致即匹配',
                ),
                value: config.titleAndEpisodeMatch,
                onChanged: rulesEnabled
                    ? (v) => notifier.update(
                          config.copyWith(titleAndEpisodeMatch: v),
                        )
                    : null,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.pin_outlined),
                title: const Text('仅匹配末尾集数（防番名数字干扰）'),
                subtitle: const Text(
                  '仅比对末尾集数，自动跳过番名中间数字（如 86、100）、年份与分辨率；适合中/日/英不同译名',
                ),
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
                subtitle: const Text(
                  '同目录仅有 1 个视频时，自动加载该目录下全部字幕文件（适合剧场版/OVA）',
                ),
                value: config.singleVideoFallback,
                onChanged: rulesEnabled
                    ? (v) => notifier.update(
                          config.copyWith(singleVideoFallback: v),
                        )
                    : null,
              ),
              ListTile(
                leading: const Icon(Icons.translate_outlined),
                title: const Text('简繁字幕优先排序'),
                subtitle: const Text('有多个匹配字幕时默认优先选中的语言变体'),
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
                    DropdownMenuItem(value: 'sc', child: Text('简体中文优先')),
                    DropdownMenuItem(value: 'tc', child: Text('繁体中文优先')),
                  ],
                ),
              ),
              const ListTile(
                leading: Icon(Icons.info_outline),
                title: Text('找不到自动匹配的字幕？'),
                subtitle: Text(
                  '播放时点击字幕轨的「添加外挂字幕」，可直接从「当前目录字幕」列表中一键选择并保留原始字幕名称。',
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
                      'API Token（加密存储在系统安全凭据库中）',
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
                      ? '导入 TTF / OTF / TTC 或 ZIP / RAR / 7Z 字体包以渲染 ASS 特效字幕'
                      : '已导入 $_fontCount 个字体（${SubtitleFontService.formatBytes(_fontTotalBytes)}）· 支持直接导入 ZIP / RAR / 7Z 字体包',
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
                        ? '已授予：mpv 内置文件选择器可直接浏览本机 .ass / .srt 等字幕文件'
                        : '未授予：Android 11+ 会对内置选择器隐藏非媒体文件，授权后无需再跳转系统文件管理器',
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

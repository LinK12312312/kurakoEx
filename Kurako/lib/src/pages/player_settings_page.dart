import 'dart:async';
import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/external_player.dart';
import '../services/mac_player_picker.dart';
import '../services/decoder_policy.dart';
import '../services/mpvex_player_bridge.dart';
import 'decoder_settings_page.dart';
import '../state/providers.dart';
import '../ui/grouped_card.dart';
import '../ui/page_components.dart';
import '../ui/segmented_control.dart';
import '../widgets/settings_scaffold.dart';

class PlayerSettingsPage extends ConsumerStatefulWidget {
  const PlayerSettingsPage({super.key, this.embedded = false});
  final bool embedded;

  @override
  ConsumerState<PlayerSettingsPage> createState() => _PlayerSettingsPageState();
}

class _PlayerSettingsPageState extends ConsumerState<PlayerSettingsPage>
    with WidgetsBindingObserver {
  Map<String, dynamic> _mpvexSummary = const {};

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      unawaited(_refreshMpvexSummary(syncIntoKurako: false));
    }
  }

  @override
  void dispose() {
    if (Platform.isAndroid) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (Platform.isAndroid && state == AppLifecycleState.resumed) {
      unawaited(_refreshMpvexSummary(syncIntoKurako: true));
    }
  }

  Future<void> _refreshMpvexSummary({required bool syncIntoKurako}) async {
    try {
      final summary = await MpvexPlayerBridge.instance.getSettingsSummary();
      if (!mounted) return;
      setState(() => _mpvexSummary = summary);
      if (syncIntoKurako && summary.isNotEmpty) {
        final notifier = ref.read(settingsProvider.notifier);
        final current = ref.read(settingsProvider);
        final savePos = summary['savePosition'] as bool?;
        final autoplayNext = summary['autoplayNext'] as bool?;
        if (savePos != null && savePos != current.autoResumePlayback) {
          await notifier.setAutoResumePlayback(savePos);
        }
        if (autoplayNext != null && autoplayNext != current.autoPlayNext) {
          await notifier.setAutoPlayNext(autoplayNext);
        }
      }
    } catch (_) {}
  }

  Future<void> _openMpvexScreen(String screen) async {
    try {
      await MpvexPlayerBridge.instance.openSettings(screen);
      if (mounted) {
        await _refreshMpvexSummary(syncIntoKurako: true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法打开 mpvex 设置: $e')),
        );
      }
    }
  }

  String _decoderSubtitle() {
    if (_mpvexSummary.isEmpty) {
      return '硬件解码、Vulkan / GPU Next、Anime4K 超分与画质滤镜';
    }
    final hw = _mpvexSummary['tryHwDecoding'] == true ? '硬解开启' : '纯软解';
    final vulkanSupported = _mpvexSummary['vulkanSupported'] == true;
    final useVulkan = _mpvexSummary['useVulkan'] == true;
    final gpuNext = _mpvexSummary['gpuNext'] == true;
    final renderer = useVulkan && vulkanSupported
        ? 'Vulkan 1.3'
        : gpuNext
        ? 'GPU Next'
        : 'OpenGL GPU';
    final enableA4k = _mpvexSummary['enableAnime4k'] == true;
    final a4kMode = (_mpvexSummary['anime4kMode'] as String?) ?? 'OFF';
    final a4kQuality = (_mpvexSummary['anime4kQuality'] as String?) ?? 'FAST';
    final qualityLabel = switch (a4kQuality) {
      'HIGH' => '高画质',
      'BALANCED' => '均衡',
      _ => '轻量',
    };
    final modeLabel = a4kMode.replaceAll('_PLUS', '+');
    final a4kText = enableA4k && modeLabel != 'OFF'
        ? 'Anime4K: 模式 $modeLabel ($qualityLabel)'
        : 'Anime4K: 已关闭';
    return '$hw · $renderer · $a4kText';
  }

  String _playerSubtitle() {
    final speedNum = (_mpvexSummary['defaultSpeed'] as num?)?.toDouble() ?? 1.0;
    final speedStr = speedNum == speedNum.roundToDouble()
        ? '${speedNum.toStringAsFixed(1)}x'
        : '${speedNum.toStringAsFixed(2)}x';
    return '默认倍速 $speedStr · 精细倍率预设、缩放比例、自动画中画与方向';
  }

  String _subtitlesSubtitle() {
    final fontSize = (_mpvexSummary['subFontSize'] as num?)?.toInt() ?? 55;
    final langs = (_mpvexSummary['subLanguages'] as String?)?.trim() ?? '';
    final langText = langs.isNotEmpty ? ' · 语言偏好 $langs' : '';
    return '字号 $fontSize$langText · ASS 特效覆盖、自定义字体与位置调整';
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    return SettingsScaffold(
      title: '播放器设置',
      embedded: widget.embedded,
      body: KurakoPageList(
        maxWidth: 840,
        children: [
          SettingsGroupCard(
            title: '播放行为',
            children: [
              SwitchListTile(
                title: const Text('自动续播'),
                subtitle: const Text('从上次观看位置继续'),
                value: settings.autoResumePlayback,
                onChanged: (value) async {
                  await ref
                      .read(settingsProvider.notifier)
                      .setAutoResumePlayback(value);
                  if (Platform.isAndroid) {
                    await MpvexPlayerBridge.instance.setBehaviorPrefs(
                      savePosition: value,
                    );
                    await _refreshMpvexSummary(syncIntoKurako: false);
                  }
                },
              ),
              SwitchListTile(
                title: const Text('自动连播'),
                subtitle: const Text('本集结束后自动播放下一集'),
                value: settings.autoPlayNext,
                onChanged: (value) async {
                  await ref
                      .read(settingsProvider.notifier)
                      .setAutoPlayNext(value);
                  if (Platform.isAndroid) {
                    await MpvexPlayerBridge.instance.setBehaviorPrefs(
                      autoplayNext: value,
                    );
                    await _refreshMpvexSummary(syncIntoKurako: false);
                  }
                },
              ),
              SwitchListTile(
                title: Text(Platform.isAndroid ? '使用外部播放器' : '使用外置播放器'),
                subtitle: Text(
                  Platform.isAndroid
                      ? '调用系统中的其他播放器（如 MX Player / VLC）'
                      : Platform.isIOS
                      ? '交给 VLC、Infuse 等应用播放'
                      : '关闭则使用内置播放器',
                ),
                value: settings.useExternalPlayer,
                onChanged: (value) => ref
                    .read(settingsProvider.notifier)
                    .setUseExternalPlayer(value),
              ),
              if (Platform.isAndroid)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '单集边播边缓存上限',
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '仅缓存当前正在播放的单集，退出或切集自动清理',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(
                            context,
                          ).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final option in const <(int, String)>[
                            (0, '关闭'),
                            (512, '512 MB'),
                            (1024, '1 GB'),
                            (2048, '2 GB'),
                            (4096, '4 GB'),
                          ])
                            ChoiceChip(
                              label: Text(option.$2),
                              showCheckmark: false,
                              selected:
                                  ((_mpvexSummary['streamDiskCacheMb'] as num?)
                                          ?.toInt() ??
                                      2048) ==
                                  option.$1,
                              onSelected: (_) async {
                                setState(() {
                                  _mpvexSummary = {
                                    ..._mpvexSummary,
                                    'streamDiskCacheMb': option.$1,
                                  };
                                });
                                await MpvexPlayerBridge.instance
                                    .setBehaviorPrefs(
                                      streamDiskCacheMb: option.$1,
                                    );
                                await _refreshMpvexSummary(
                                  syncIntoKurako: false,
                                );
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              if (settings.useExternalPlayer &&
                  !Platform.isAndroid &&
                  !Platform.isIOS) ...[
                ListTile(
                  contentPadding: const EdgeInsets.only(left: 16),
                  leading: const Icon(Icons.smart_display_outlined),
                  title: const Text('选择播放器程序'),
                  subtitle: Text(
                    settings.externalPlayerPath.isEmpty
                        ? '未选择，使用系统默认程序'
                        : settings.externalPlayerPath,
                  ),
                  trailing: Wrap(
                    children: [
                      if (settings.externalPlayerPath.isNotEmpty)
                        IconButton(
                          tooltip: '清除固定程序',
                          icon: const Icon(Icons.clear),
                          onPressed: () => ref
                              .read(settingsProvider.notifier)
                              .setExternalPlayerPath(''),
                        ),
                      IconButton(
                        tooltip: '选择播放器程序',
                        icon: const Icon(Icons.folder_open),
                        onPressed: () => _pickPlayer(ref),
                      ),
                    ],
                  ),
                ),
                if (Platform.isWindows)
                  ListTile(
                    contentPadding: const EdgeInsets.only(left: 16),
                    leading: const Icon(Icons.settings_applications_outlined),
                    title: const Text('重选系统默认程序'),
                    subtitle: const Text('打开 Windows“打开方式”选择器'),
                    trailing: const Icon(Icons.open_in_new, size: 18),
                    onTap: openWindowsProgramChooser,
                  ),
              ],
            ],
          ),
          if (Platform.isAndroid) ...[
            SettingsGroupCard(
              title: 'mpvex 播放引擎与界面设置',
              children: [
                ListTile(
                  leading: const Icon(Icons.auto_awesome_outlined),
                  title: const Text('解码器与 Anime4K 滤镜'),
                  subtitle: Text(_decoderSubtitle()),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openMpvexScreen('decoder'),
                ),
                ListTile(
                  leading: const Icon(Icons.play_circle_outline_rounded),
                  title: const Text('播放器与精细倍率'),
                  subtitle: Text(_playerSubtitle()),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openMpvexScreen('player'),
                ),
                ListTile(
                  leading: const Icon(Icons.touch_app_outlined),
                  title: const Text('手势与双击跳转'),
                  subtitle: const Text('亮度/音量/进度滑动手势、灵敏度、双击跳转区间与长按倍速'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openMpvexScreen('gestures'),
                ),
                ListTile(
                  leading: const Icon(Icons.view_quilt_outlined),
                  title: const Text('播放界面布局定制'),
                  subtitle: const Text('自定义播放界面顶部与底部控制栏按钮排布'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openMpvexScreen('layout'),
                ),
                ListTile(
                  leading: const Icon(Icons.subtitles_outlined),
                  title: const Text('字幕样式与双语字幕'),
                  subtitle: Text(_subtitlesSubtitle()),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openMpvexScreen('subtitles'),
                ),
                ListTile(
                  leading: const Icon(Icons.audiotrack_outlined),
                  title: const Text('音频与声道输出'),
                  subtitle: const Text('后台播放、音轨语言偏好、音频延迟与声道输出'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openMpvexScreen('audio'),
                ),
                ListTile(
                  leading: const Icon(Icons.palette_outlined),
                  title: const Text('播放器主题与外观'),
                  subtitle: const Text('深色模式、AMOLED 纯黑背景与动态取色'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openMpvexScreen('appearance'),
                ),
                ListTile(
                  leading: const Icon(Icons.code_outlined),
                  title: const Text('高级 mpv 配置 (mpv.conf / Lua)'),
                  subtitle: const Text('自定义 mpv.conf / input.conf、配置缓存与 Lua 脚本'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openMpvexScreen('advanced'),
                ),
              ],
            ),
            SettingsGroupCard(
              children: [
                ListTile(
                  leading: const Icon(Icons.tune_outlined),
                  title: const Text('打开完整 mpvex 设置中心（含搜索）'),
                  subtitle: const Text('浏览或搜索 mpvex 全部播放参数与高级开关'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openMpvexScreen('hub'),
                ),
              ],
            ),
          ] else ...[
            SettingsGroupCard(
              title: '快进与手势',
              children: [
                _durationSlider(
                  context,
                  title: '快进按钮：${ref.watch(seekDurationProvider)} 秒',
                  description: '播放器顶部快进按钮每次跳转的时长',
                  value: ref.watch(seekDurationProvider),
                  onChanged: (value) =>
                      ref.read(seekDurationProvider.notifier).set(value),
                ),
                _durationSlider(
                  context,
                  title: '双击快进/快退：${settings.gestureSeekDurationSec} 秒',
                  description: '双击画面左侧或右侧时跳转的时长，与快进按钮相互独立',
                  value: settings.gestureSeekDurationSec,
                  onChanged: (value) => ref
                      .read(settingsProvider.notifier)
                      .setGestureSeekDurationSec(value),
                ),
              ],
            ),
            SettingsGroupCard(
              title: '解码与画质',
              children: [
                ValueListenableBuilder<String?>(
                  valueListenable: DecoderSettingsPage.runtimeHwdec,
                  builder: (context, runtimeHwdec, _) => ListTile(
                    leading: const Icon(Icons.memory_outlined),
                    title: const Text('视频解码器'),
                    subtitle: Text(
                      decoderSelectionSummary(
                        ref.watch(decodeModeProvider),
                        currentDecoderPlatform(),
                        runtimeHwdec: runtimeHwdec,
                      ),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const DecoderSettingsPage(),
                      ),
                    ),
                  ),
                ),
                _superResolution(context, ref, settings),
              ],
            ),
            if (Platform.isIOS)
              SettingsGroupCard(
                title: '后台与系统控制',
                children: [
                  SwitchListTile(
                    title: const Text('后台播放'),
                    subtitle: const Text('切到后台或锁屏后继续播放音频'),
                    value: settings.backgroundPlayback,
                    onChanged: (value) => ref
                        .read(settingsProvider.notifier)
                        .setBackgroundPlayback(value),
                  ),
                  SwitchListTile(
                    title: const Text('系统媒体会话与锁屏控制'),
                    subtitle: Text(
                      settings.backgroundPlayback
                          ? '后台播放依赖此功能，需先关闭后台播放才能单独关闭'
                          : '在系统通知、控制中心和锁屏界面显示播放控制',
                    ),
                    value: settings.mediaSessionEnabled,
                    onChanged: settings.backgroundPlayback
                        ? null
                        : (value) => ref
                              .read(settingsProvider.notifier)
                              .setMediaSessionEnabled(value),
                  ),
                ],
              ),
            SettingsGroupCard(
              children: [
                ListTile(
                  leading: const Icon(Icons.restart_alt),
                  title: const Text('恢复初始设置'),
                  subtitle: const Text('仅重置本页面中的播放器选项'),
                  onTap: () => _confirmReset(context, ref),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  static Widget _durationSlider(
    BuildContext context, {
    required String title,
    required String description,
    required int value,
    required ValueChanged<int> onChanged,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title),
        const SizedBox(height: 2),
        Text(
          description,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        Slider(
          value: value.toDouble(),
          min: 5,
          max: 90,
          divisions: 17,
          label: '$value 秒',
          onChanged: (next) => onChanged(next.round()),
        ),
      ],
    ),
  );

  static Widget _superResolution(
    BuildContext context,
    WidgetRef ref,
    Settings settings,
  ) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Anime4K 超分辨率'),
        const SizedBox(height: 2),
        Text(
          '轻度适合续航优先；标准会使用更多 GPU。两者都会增加耗电、发热与掉帧风险。',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        KurakoSegmentedControl<String>(
          value: settings.superResolutionMode,
          segments: const [
            KurakoSegment(value: 'off', label: '关闭'),
            KurakoSegment(value: 'anime4k-light', label: '轻度'),
            KurakoSegment(value: 'anime4k-balanced', label: '标准'),
          ],
          onChanged: (mode) =>
              ref.read(settingsProvider.notifier).setSuperResolutionMode(mode),
        ),
      ],
    ),
  );

  static Future<void> _pickPlayer(WidgetRef ref) async {
    final String? path;
    if (Platform.isMacOS) {
      path = await MacPlayerPicker().pickApplication();
    } else {
      final files = await FilePicker.pickFiles(
        type: FileType.any,
        allowedExtensions: Platform.isWindows ? const ['exe'] : null,
      );
      path = files.isEmpty ? null : files.first.path;
    }
    if (path == null) return;
    await ref.read(settingsProvider.notifier).setExternalPlayerPath(path);
  }

  static Future<void> _confirmReset(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('恢复播放器初始设置？'),
        content: const Text('将重置播放行为、快进手势、解码、画质、后台播放与系统控制。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(settingsProvider.notifier).resetPlayerSettings();
    await ref.read(seekDurationProvider.notifier).set(40);
    await ref.read(decodeModeProvider.notifier).set('auto');
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已恢复播放器初始设置')));
    }
  }
}

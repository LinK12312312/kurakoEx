import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/ani_rss_service.dart';
import '../services/bangumi_discovery_service.dart';
import '../ui/responsive_spacing.dart';
import '../widgets/cover_image.dart';
import '../widgets/mikan_icon.dart';
import 'bangumi_subject_detail_page.dart';

/// Standalone Ani-RSS subscription management & connection config page,
/// placed between 「首页」 and 「番剧库」 in the main navigation.
class AniRssPage extends StatefulWidget {
  const AniRssPage({super.key, this.active = true});

  final bool active;

  @override
  State<AniRssPage> createState() => _AniRssPageState();
}

class _AniRssPageState extends State<AniRssPage> {
  final _service = AniRssService.instance;
  List<AniRssSubscription> _subs = const [];
  bool _loading = false;
  bool _refreshingAll = false;
  String? _error;
  bool _bootstrapped = false;

  // 0 = 追番中, 1 = 已暂停, 2 = 全部
  int _statusFilter = 0;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onServiceChanged);
    unawaited(_bootstrap());
  }

  @override
  void didUpdateWidget(covariant AniRssPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.active && widget.active && _service.config.isConfigured) {
      unawaited(_loadSubscriptions(silent: _subs.isNotEmpty));
    }
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (!mounted) return;
    final cached = _service.cachedSubscriptions;
    if (cached != null) {
      setState(() => _subs = cached);
    } else {
      setState(() {});
    }
  }

  Future<void> _bootstrap() async {
    await _service.loadConfig();
    final disk = await _service.loadDiskCache();
    if (mounted && disk != null && disk.isNotEmpty) {
      setState(() => _subs = disk);
    }
    _bootstrapped = true;
    if (_service.config.isConfigured) {
      await _loadSubscriptions(silent: _subs.isNotEmpty);
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadSubscriptions({bool silent = false}) async {
    if (!_service.config.isConfigured) return;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final list = await _service.fetchSubscriptions();
      if (!mounted) return;
      setState(() {
        _subs = list;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('HttpException: ', '');
      });
    }
  }

  Future<void> _refreshAll() async {
    if (_refreshingAll || !_service.config.isConfigured) return;
    setState(() => _refreshingAll = true);
    try {
      await _service.refreshAllSubscriptions();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已触发路由器 Ani-RSS 立即检查全部订阅')),
      );
      await _loadSubscriptions(silent: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '刷新失败：${e.toString().replaceFirst('HttpException: ', '')}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _refreshingAll = false);
    }
  }

  Future<void> _toggleEnable(AniRssSubscription sub, bool value) async {
    try {
      await _service.setSubscriptionEnabled(sub.id, value);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '切换状态失败：${e.toString().replaceFirst('HttpException: ', '')}',
          ),
        ),
      );
    }
  }

  Future<void> _refreshOne(AniRssSubscription sub) async {
    try {
      await _service.refreshSubscription(sub.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已刷新「${sub.title}」RSS')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '刷新失败：${e.toString().replaceFirst('HttpException: ', '')}',
          ),
        ),
      );
    }
  }

  Future<void> _confirmDelete(AniRssSubscription sub) async {
    var deleteFiles = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
          title: const Text('删除订阅'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('确定要从路由器 Ani-RSS 删除「${sub.title}」吗？'),
              const SizedBox(height: 12),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('同时删除本地/下载器中的已下载文件'),
                value: deleteFiles,
                onChanged: (v) => setDialogState(() => deleteFiles = v ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
                foregroundColor: Theme.of(ctx).colorScheme.onError,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('确认删除'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _service.deleteSubscription(sub.id, deleteFiles: deleteFiles);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已删除「${sub.title}」')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '删除失败：${e.toString().replaceFirst('HttpException: ', '')}',
          ),
        ),
      );
    }
  }

  Future<void> _openConfigDialog() async {
    final saved = await showAniRssConfigDialog(context);
    if (saved == true && mounted) {
      await _loadSubscriptions(silent: false);
    }
  }

  void _openDetail(AniRssSubscription sub) {
    final bgmId = sub.bgmSubjectId;
    if (bgmId == null) return;
    final cover = _service.resolveCover(sub);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BangumiSubjectDetailPage(
          item: DiscoveryAnimeItem(
            id: bgmId,
            name: sub.title,
            nameCn: sub.title,
            airDate: '',
            airWeekday: sub.week >= 1 && sub.week <= 7 ? sub.week : null,
            eps: sub.totalEpisodeNumber,
            rating: sub.score > 0 ? sub.score : null,
            ratingTotal: 0,
            doingCount: 0,
            coverUrl: cover.isBangumiCover ? cover.url : '',
          ),
          coverHeroTag: 'anirss-cover-${sub.id}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final inset = adaptiveContentInset(context);
    final cfg = _service.config;
    final enabledCount = _subs.where((s) => s.enable).length;
    final pausedCount = _subs.length - enabledCount;
    final visible = _subs.where((s) {
      if (_statusFilter == 0) return s.enable;
      if (_statusFilter == 1) return !s.enable;
      return true;
    }).toList();

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () => _loadSubscriptions(silent: false),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              // Top bar
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, 14, inset, 10),
                  child: Row(
                    children: [
                      MikanIcon(size: 26, color: cs.primary, filled: true),
                      const SizedBox(width: 10),
                      Text(
                        'Ani-RSS',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      if (cfg.isConfigured)
                        FilledButton.tonalIcon(
                          onPressed: _refreshingAll ? null : _refreshAll,
                          icon: _refreshingAll
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('全部刷新'),
                        ),
                    ],
                  ),
                ),
              ),

              // Connection status banner with right-side config button
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, 2, inset, 14),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: cfg.isConfigured && _error == null
                          ? cs.primaryContainer.withValues(alpha: 0.45)
                          : cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          cfg.isConfigured
                              ? (_error == null
                                    ? Icons.router_rounded
                                    : Icons.cloud_off_rounded)
                              : Icons.settings_ethernet_rounded,
                          color: _error != null ? cs.error : cs.primary,
                          size: 26,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                !cfg.isConfigured
                                    ? '尚未连接路由器 Ani-RSS'
                                    : (_error != null
                                          ? 'Ani-RSS 连接异常'
                                          : '路由器 Ani-RSS 已连接'),
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                !cfg.isConfigured
                                    ? '点击右侧按钮填入局域网地址与账号密码即可管理自动追番'
                                    : (_error != null
                                          ? _error!
                                          : '追番中 $enabledCount 部 · 共 ${_subs.length} 部订阅 · ${cfg.normalizedBaseUrl}'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: _error != null
                                      ? cs.error
                                      : cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        FilledButton.tonalIcon(
                          onPressed: _openConfigDialog,
                          icon: const Icon(Icons.tune_rounded, size: 18),
                          label: Text(cfg.isConfigured ? '连接设置' : '立即配置'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              if (cfg.isConfigured) ...[
                // Status filter chips
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(inset, 0, inset, 14),
                    child: Row(
                      children: [
                        for (final (idx, label) in [
                          (0, '追番中 ($enabledCount)'),
                          (1, '已暂停 ($pausedCount)'),
                          (2, '全部 (${_subs.length})'),
                        ]) ...[
                          if (idx > 0) const SizedBox(width: 8),
                          ChoiceChip(
                            label: Text(label),
                            selected: _statusFilter == idx,
                            showCheckmark: false,
                            onSelected: (_) =>
                                setState(() => _statusFilter = idx),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),

                // Content area
                if (_loading && _subs.isEmpty)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 64),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  )
                else if (visible.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 64),
                      child: Center(
                        child: Column(
                          children: [
                            MikanIcon(
                              size: 44,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.45),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _subs.isEmpty
                                  ? '暂无订阅任务，可在首页番剧详情页一键推送至 Ani-RSS'
                                  : '当前筛选下暂无订阅',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(inset, 0, inset, 32),
                    sliver: SliverToBoxAdapter(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final cols = constraints.maxWidth >= 760 ? 2 : 1;
                          const spacing = 14.0;
                          final rowCount = (visible.length + cols - 1) ~/ cols;
                          return Column(
                            children: [
                              for (var r = 0; r < rowCount; r++) ...[
                                if (r > 0) const SizedBox(height: 14),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (var c = 0; c < cols; c++) ...[
                                      if (c > 0) const SizedBox(width: spacing),
                                      Expanded(
                                        child: r * cols + c < visible.length
                                            ? _AniRssPosterCard(
                                                sub: visible[r * cols + c],
                                                coverInfo: _service
                                                    .resolveCover(
                                                      visible[r * cols + c],
                                                    ),
                                                onTapPoster: () => _openDetail(
                                                  visible[r * cols + c],
                                                ),
                                                onToggleEnable: (v) =>
                                                    _toggleEnable(
                                                      visible[r * cols + c],
                                                      v,
                                                    ),
                                                onRefresh: () => _refreshOne(
                                                  visible[r * cols + c],
                                                ),
                                                onDelete: () => _confirmDelete(
                                                  visible[r * cols + c],
                                                ),
                                              )
                                            : const SizedBox.shrink(),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ],
                          );
                        },
                      ),
                    ),
                  ),
              ] else if (_bootstrapped)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(inset, 40, inset, 32),
                    child: Center(
                      child: Column(
                        children: [
                          MikanIcon(
                            size: 56,
                            color: cs.primary.withValues(alpha: 0.75),
                            filled: true,
                          ),
                          const SizedBox(height: 14),
                          Text(
                            '连接路由器上的 Ani-RSS',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '配置后可直接在此管理追番订阅，并在首页详情页一键推送连载新番',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 18),
                          FilledButton.icon(
                            onPressed: _openConfigDialog,
                            icon: const Icon(Icons.link_rounded),
                            label: const Text('填写地址与账号密码'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Poster-style subscription card matching Home / Library visual design,
/// keeping all subscription info (group, episode progress, update time, path,
/// enable switch, refresh & delete) plus weekday update badge.
class _AniRssPosterCard extends StatelessWidget {
  const _AniRssPosterCard({
    required this.sub,
    required this.coverInfo,
    required this.onTapPoster,
    required this.onToggleEnable,
    required this.onRefresh,
    required this.onDelete,
  });

  final AniRssSubscription sub;
  final ({String url, Map<String, String> headers, bool isBangumiCover})
  coverInfo;
  final VoidCallback onTapPoster;
  final ValueChanged<bool> onToggleEnable;
  final VoidCallback onRefresh;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final weekday = sub.weekdayDisplay;

    Widget posterChild;
    if (coverInfo.url.isEmpty) {
      posterChild = ColoredBox(
        color: cs.surfaceContainerHighest,
        child: Center(
          child: MikanIcon(size: 28, color: cs.onSurfaceVariant),
        ),
      );
    } else if (coverInfo.isBangumiCover) {
      posterChild = CoverImage(
        url: coverInfo.url,
        fit: BoxFit.cover,
        cacheWidth: 280,
        fadeIn: true,
      );
    } else {
      posterChild = Image.network(
        coverInfo.url,
        headers: coverInfo.headers.isEmpty ? null : coverInfo.headers,
        fit: BoxFit.cover,
        cacheWidth: 280,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => ColoredBox(
          color: cs.surfaceContainerHighest,
          child: Center(
            child: MikanIcon(size: 28, color: cs.onSurfaceVariant),
          ),
        ),
      );
    }

    final metaParts = <String>[
      if (sub.subgroup.isNotEmpty) sub.subgroup,
      sub.episodeProgressLabel,
    ];
    final subLines = <String>[
      if (sub.lastDownloadLabel.isNotEmpty) '最近更新：${sub.lastDownloadLabel}',
      if (sub.downloadPath.isNotEmpty) sub.downloadPath,
    ];

    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 3:4 Anime Poster with weekday badge overlay
            GestureDetector(
              onTap: sub.bgmSubjectId != null ? onTapPoster : null,
              child: Hero(
                tag: 'anirss-cover-${sub.id}',
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 88,
                    height: 122,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        posterChild,
                        if (weekday.isNotEmpty)
                          Positioned(
                            top: 6,
                            left: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.68),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '$weekday更新',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        if (!sub.enable)
                          Positioned.fill(
                            child: ColoredBox(
                              color: Colors.black.withValues(alpha: 0.35),
                              child: const Center(
                                child: Icon(
                                  Icons.pause_circle_outline_rounded,
                                  color: Colors.white,
                                  size: 28,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),

            // Right details column (keeps all 图2 info + weekday pill)
            Expanded(
              child: SizedBox(
                height: 122,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: sub.bgmSubjectId != null ? onTapPoster : null,
                            child: Text(
                              sub.title.isNotEmpty ? sub.title : '未命名订阅',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                height: 1.25,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        SizedBox(
                          height: 30,
                          child: Switch(
                            value: sub.enable,
                            onChanged: onToggleEnable,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            metaParts.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (weekday.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: cs.secondaryContainer.withValues(
                                alpha: 0.75,
                              ),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '$weekday更新',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onSecondaryContainer,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (subLines.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        subLines.join('\n'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    ],
                    const Spacer(),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: onRefresh,
                          icon: const Icon(Icons.sync_rounded, size: 15),
                          label: const Text('刷新'),
                        ),
                        const SizedBox(width: 4),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: onDelete,
                          icon: Icon(
                            Icons.delete_outline,
                            size: 15,
                            color: cs.error,
                          ),
                          label: Text(
                            '删除',
                            style: TextStyle(color: cs.error),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Reusable connection setup dialog for router Ani-RSS (address + account + password + test).
Future<bool?> showAniRssConfigDialog(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => const _AniRssConfigDialog(),
  );
}

class _AniRssConfigDialog extends StatefulWidget {
  const _AniRssConfigDialog();

  @override
  State<_AniRssConfigDialog> createState() => _AniRssConfigDialogState();
}

class _AniRssConfigDialogState extends State<_AniRssConfigDialog> {
  final _service = AniRssService.instance;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _userCtrl;
  late final TextEditingController _passCtrl;
  bool _obscure = true;
  bool _testing = false;
  bool _saving = false;
  String? _testMessage;
  bool _testOk = false;

  @override
  void initState() {
    super.initState();
    final cfg = _service.config;
    _urlCtrl = TextEditingController(text: cfg.baseUrl);
    _userCtrl = TextEditingController(text: cfg.username);
    _passCtrl = TextEditingController(text: cfg.password);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  AniRssConfig _currentDraft() => AniRssConfig(
    baseUrl: _urlCtrl.text.trim(),
    username: _userCtrl.text.trim(),
    password: _passCtrl.text,
  );

  Future<void> _test() async {
    final draft = _currentDraft();
    if (!draft.isConfigured) {
      setState(() {
        _testOk = false;
        _testMessage = '请先输入 Ani-RSS 地址';
      });
      return;
    }
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    try {
      final res = await _service.testConnection(draft);
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testOk = true;
        _testMessage = res.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testOk = false;
        _testMessage = e.toString().replaceFirst('HttpException: ', '');
      });
    }
  }

  Future<void> _save() async {
    final draft = _currentDraft();
    if (!draft.isConfigured) {
      setState(() {
        _testOk = false;
        _testMessage = '请先输入 Ani-RSS 地址';
      });
      return;
    }
    setState(() => _saving = true);
    try {
      await _service.saveConfig(draft);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Row(
        children: [
          MikanIcon(size: 22, color: cs.primary, filled: true),
          const SizedBox(width: 8),
          const Text('路由器 Ani-RSS 连接配置'),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _urlCtrl,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Ani-RSS 地址',
                  hintText: 'http://192.168.31.1:7789',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _userCtrl,
                decoration: const InputDecoration(
                  labelText: '用户名（若局域网已加白名单可留空）',
                  hintText: 'admin',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passCtrl,
                obscureText: _obscure,
                decoration: InputDecoration(
                  labelText: '密码',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              if (_testMessage != null) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      _testOk
                          ? Icons.check_circle_rounded
                          : Icons.error_outline_rounded,
                      size: 16,
                      color: _testOk ? cs.primary : cs.error,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _testMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: _testOk ? cs.primary : cs.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (_service.config.isConfigured)
          TextButton(
            onPressed: () async {
              await _service.clearConfig();
              if (context.mounted) Navigator.of(context).pop(true);
            },
            child: Text('清除配置', style: TextStyle(color: cs.error)),
          ),
        OutlinedButton.icon(
          onPressed: _testing ? null : _test,
          icon: _testing
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.wifi_tethering_rounded, size: 16),
          label: const Text('测试连接'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('保存并连接'),
        ),
      ],
    );
  }
}

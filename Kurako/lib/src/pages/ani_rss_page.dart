import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../services/auto_chase_service.dart';
import '../services/bangumi_discovery_service.dart';
import '../services/magnet_offline_organizer.dart';
import '../services/magnet_offline_settings.dart';
import '../services/native_115_client.dart';
import '../services/scan_coordinator.dart';
import '../ui/responsive_spacing.dart';
import '../widgets/cover_image.dart';
import '../widgets/mikan_icon.dart';
import '../widgets/subject_resource_workbench.dart';
import 'bangumi_subject_detail_page.dart';
import 'downloads_page.dart';
import 'magnet_offline_settings_page.dart';

/// Standalone built-in auto-chase management page placed between 「首页」 and
/// 「番剧库」 in the main navigation. Powered purely by Mikanani direct RSS +
/// native 115 Direct (zero external deployment required).
class AniRssPage extends ConsumerStatefulWidget {
  const AniRssPage({super.key, this.active = true});

  final bool active;

  @override
  ConsumerState<AniRssPage> createState() => _AniRssPageState();
}

class _AniRssPageState extends ConsumerState<AniRssPage> {
  final _autoChase = AutoChaseService.instance;
  final _offlineSettings = MagnetOfflineSettingsService.instance;
  final _organizer = MagnetOfflineOrganizer.instance;
  final _rateLimiter = Native115RateLimiter.instance;

  // 0 = 追番中, 1 = 已暂停, 2 = 全部
  int _statusFilter = 0;

  @override
  void initState() {
    super.initState();
    _autoChase.addListener(_onStateChanged);
    _offlineSettings.addListener(_onStateChanged);
    _organizer.addListener(_onStateChanged);
    _rateLimiter.addListener(_onStateChanged);
    unawaited(_bootstrap());
  }

  @override
  void didUpdateWidget(covariant AniRssPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.active && widget.active) {
      unawaited(_offlineSettings.load());
      unawaited(_autoChase.load());
    }
  }

  @override
  void dispose() {
    _autoChase.removeListener(_onStateChanged);
    _offlineSettings.removeListener(_onStateChanged);
    _organizer.removeListener(_onStateChanged);
    _rateLimiter.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _bootstrap() async {
    await Future.wait([
      _autoChase.load(),
      _offlineSettings.load(),
      _organizer.loadQueue(),
    ]);
    if (mounted) setState(() {});
  }

  Future<void> _triggerIncrementalScan() async {
    if (!mounted) return;
    await ref
        .read(scanCoordinatorProvider.notifier)
        .start(
          incremental: true,
          preferredCloudPath: _offlineSettings.config.activeTargetRootPath,
        );
  }

  Future<void> _checkAllBuiltin() async {
    if (_autoChase.checkingAll) return;
    final report = await _autoChase.checkAllEnabled(
      autoTrigger: false,
      onOrganizeCompleted: _triggerIncrementalScan,
    );
    if (!mounted) return;
    final msg = report.skippedCooldown
        ? '115 正处于风控保护冷却期，已暂停提交'
        : report.submittedCount > 0
        ? '已检查 ${report.checkedCount} 部，推送新剧集 ${report.submittedCount} 集（入库完成 ${report.completedCount} 集）'
        : report.errors.isNotEmpty
        ? '检查完成：${report.errors.first}'
        : '已检查 ${report.checkedCount} 部，暂无新剧集';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _checkOneBuiltin(AutoChaseSubscription sub) async {
    final report = await _autoChase.checkSubscription(
      sub.id,
      onOrganizeCompleted: _triggerIncrementalScan,
    );
    if (!mounted) return;
    final msg = report.skippedCooldown
        ? '115 正处于风控保护冷却期，暂不提交'
        : report.submittedCount > 0
        ? '「${sub.title}」已推送 ${report.submittedCount} 集新剧集'
        : report.errors.isNotEmpty
        ? '「${sub.title}」${report.errors.first}'
        : '「${sub.title}」已是最新，暂无新剧集';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _confirmDeleteBuiltin(AutoChaseSubscription sub) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Text('移除追更订阅'),
        content: Text('确定不再自动追更「${sub.title}」吗？已入库的云端文件不会被删除。'),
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
            child: const Text('确认移除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _autoChase.deleteSubscription(sub.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已移除「${sub.title}」追更订阅')),
    );
  }

  void _openEditBuiltin(AutoChaseSubscription sub) {
    showAniRssSubscribeDialog(
      context,
      subjectId: sub.subjectId,
      animeTitle: sub.title,
      originalTitle: sub.originalTitle,
      airDate: sub.airDate.isEmpty ? null : sub.airDate,
      airWeekday: sub.airWeekday,
      totalEps: sub.totalEps > 0 ? sub.totalEps : null,
      coverUrl: sub.coverUrl,
      existingBuiltinSub: sub,
      onOrganizeCompleted: _triggerIncrementalScan,
    );
  }

  void _openBuiltinDetail(AutoChaseSubscription sub) {
    if (sub.subjectId <= 0) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BangumiSubjectDetailPage(
          item: DiscoveryAnimeItem(
            id: sub.subjectId,
            name: sub.originalTitle.isNotEmpty ? sub.originalTitle : sub.title,
            nameCn: sub.title,
            airDate: sub.airDate,
            airWeekday: sub.airWeekday,
            eps: sub.totalEps,
            rating: null,
            ratingTotal: 0,
            doingCount: 0,
            coverUrl: sub.coverUrl,
          ),
          coverHeroTag: 'autochase-cover-${sub.id}',
        ),
      ),
    );
  }

  Future<void> _openOfflineSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const MagnetOfflineSettingsPage(embedded: false),
      ),
    );
    if (mounted) {
      await _offlineSettings.load(force: true);
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final inset = adaptiveContentInset(context);
    final offlineCfg = _offlineSettings.config;
    final channelReady = offlineCfg.isActiveChannelConfigured;
    final coolingDown = _rateLimiter.isCoolingDown;
    final cooldownMins = (_rateLimiter.remainingCooldown.inSeconds / 60)
        .ceil()
        .clamp(1, 60);

    final allSubs = _autoChase.subscriptions;
    final enabledCount = allSubs.where((s) => s.enabled).length;
    final pausedCount = allSubs.length - enabledCount;
    final visible = allSubs.where((s) {
      if (_statusFilter == 0) return s.enabled;
      if (_statusFilter == 1) return !s.enabled;
      return true;
    }).toList();

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _checkAllBuiltin,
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
                        '追更',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: '离线整理队列',
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const DownloadsPage(initialTab: 0),
                          ),
                        ),
                        icon: Badge.count(
                          isLabelVisible: _organizer.pendingCount > 0,
                          count: _organizer.pendingCount,
                          child: const Icon(Icons.downloading_rounded),
                        ),
                      ),
                      const SizedBox(width: 4),
                      FilledButton.tonalIcon(
                        onPressed: _autoChase.checkingAll
                            ? null
                            : _checkAllBuiltin,
                        icon: _autoChase.checkingAll
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('立即检查全部'),
                      ),
                    ],
                  ),
                ),
              ),

              // Active 115 channel & auto-check status card
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, 2, inset, 12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: channelReady
                          ? cs.primaryContainer.withValues(alpha: 0.42)
                          : cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              channelReady
                                  ? Icons.cloud_done_rounded
                                  : Icons.cloud_off_rounded,
                              color: channelReady ? cs.primary : cs.error,
                              size: 26,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    channelReady
                                        ? '入库通道：${offlineCfg.channelLabel}'
                                        : '尚未登录 115 网盘',
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    channelReady
                                        ? '追番中 $enabledCount 部 · 共 ${allSubs.length} 部 · 规则与离线入库设置完全同步'
                                        : '扫码登录 115 后，新番更新将自动离线并整理入库',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: channelReady
                                          ? cs.onSurfaceVariant
                                          : cs.error,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilledButton.tonalIcon(
                              onPressed: _openOfflineSettings,
                              icon: const Icon(Icons.tune_rounded, size: 18),
                              label: Text(channelReady ? '离线设置' : '去登录'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Divider(
                          height: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.35),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '启动时自动检查',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    '仅扫描蜜柑公开 RSS，有新集才按离线设置自动入库',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Switch(
                              value: _autoChase.autoCheckOnLaunch,
                              onChanged: (v) =>
                                  unawaited(_autoChase.setAutoCheckOnLaunch(v)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              if (coolingDown)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: cs.errorContainer.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.shield_outlined,
                            size: 18,
                            color: cs.error,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '115 已触发风控保护冷却（${_rateLimiter.cooldownReason ?? '频率限制'}），'
                              '剩余约 $cooldownMins 分钟；冷却期间暂停自动离线提交',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onErrorContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // Filter chips
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, 0, inset, 14),
                  child: Row(
                    children: [
                      for (final (idx, label) in [
                        (0, '追番中 ($enabledCount)'),
                        (1, '已暂停 ($pausedCount)'),
                        (2, '全部 (${allSubs.length})'),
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

              if (visible.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(inset, 44, inset, 32),
                    child: Center(
                      child: Column(
                        children: [
                          MikanIcon(
                            size: 52,
                            color: cs.primary.withValues(alpha: 0.65),
                            filled: true,
                          ),
                          const SizedBox(height: 14),
                          Text(
                            allSubs.isEmpty
                                ? '免部署自动追更已就绪'
                                : '当前筛选下暂无追更订阅',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            allSubs.isEmpty
                                ? '在「首页」或「搜索」点击任意连载番剧海报，点击「自动追番」即可添加。'
                                : '切换上方筛选条件即可查看其他订阅。',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              height: 1.5,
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
                                          ? () {
                                              final sub = visible[r * cols + c];
                                              final targetPreview =
                                                  MagnetOfflineOrganizer
                                                      .instance
                                                      .computeTargetFolder(
                                                        config: offlineCfg,
                                                        animeTitle: sub.title,
                                                        originalTitle:
                                                            sub.originalTitle,
                                                        airDate:
                                                            sub.airDate.isEmpty
                                                            ? null
                                                            : sub.airDate,
                                                        mediaKind:
                                                            OfflineMediaKind.tv,
                                                        totalEps:
                                                            sub.totalEps > 0
                                                            ? sub.totalEps
                                                            : null,
                                                        season: sub.season,
                                                        subgroup: sub.subgroup,
                                                        resolution: sub
                                                            .preferredResolution,
                                                      );
                                              return _AutoChasePosterCard(
                                                sub: sub,
                                                targetPreview: targetPreview,
                                                checking: _autoChase.isChecking(
                                                  sub.id,
                                                ),
                                                onTapPoster: () =>
                                                    _openBuiltinDetail(sub),
                                                onToggleEnable: (v) =>
                                                    unawaited(
                                                      _autoChase.setEnabled(
                                                        sub.id,
                                                        v,
                                                      ),
                                                    ),
                                                onCheck: () => unawaited(
                                                  _checkOneBuiltin(sub),
                                                ),
                                                onEdit: () =>
                                                    _openEditBuiltin(sub),
                                                onDelete: () => unawaited(
                                                  _confirmDeleteBuiltin(sub),
                                                ),
                                              );
                                            }()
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
            ],
          ),
        ),
      ),
    );
  }
}

/// Poster-style built-in auto-chase card matching Home / Library visual design.
class _AutoChasePosterCard extends StatelessWidget {
  const _AutoChasePosterCard({
    required this.sub,
    required this.targetPreview,
    required this.checking,
    required this.onTapPoster,
    required this.onToggleEnable,
    required this.onCheck,
    required this.onEdit,
    required this.onDelete,
  });

  final AutoChaseSubscription sub;
  final String targetPreview;
  final bool checking;
  final VoidCallback onTapPoster;
  final ValueChanged<bool> onToggleEnable;
  final VoidCallback onCheck;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final weekday = sub.weekdayDisplay;
    final groupLabel = sub.subgroup.trim().isEmpty ? '不限字幕组' : sub.subgroup;
    final metaParts = <String>[
      groupLabel,
      '第 ${sub.season} 季',
      sub.progressLabel,
    ];
    final statusLine = sub.lastStatus.trim().isNotEmpty
        ? sub.lastStatus.trim()
        : targetPreview;

    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GestureDetector(
              onTap: sub.subjectId > 0 ? onTapPoster : null,
              child: Hero(
                tag: 'autochase-cover-${sub.id}',
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 88,
                    height: 122,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        sub.coverUrl.isNotEmpty
                            ? CoverImage(
                                url: sub.coverUrl,
                                fit: BoxFit.cover,
                                cacheWidth: 280,
                                fadeIn: true,
                              )
                            : ColoredBox(
                                color: cs.surfaceContainerHighest,
                                child: Center(
                                  child: MikanIcon(
                                    size: 28,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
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
                        if (!sub.enabled)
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
                            onTap: sub.subjectId > 0 ? onTapPoster : null,
                            child: Text(
                              sub.title.isNotEmpty ? sub.title : '未命名追更',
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
                            value: sub.enabled,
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
                    if (statusLine.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        statusLine,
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
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: checking ? null : onCheck,
                          icon: checking
                              ? const SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.sync_rounded, size: 15),
                          label: const Text('检查'),
                        ),
                        const SizedBox(width: 2),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: onEdit,
                          icon: const Icon(Icons.tune_rounded, size: 15),
                          label: const Text('规则'),
                        ),
                        const SizedBox(width: 2),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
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

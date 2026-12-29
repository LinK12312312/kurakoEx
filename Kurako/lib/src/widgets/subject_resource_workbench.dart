import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../pages/magnet_offline_settings_page.dart';
import '../pages/preferences_page.dart';
import '../services/auto_chase_service.dart';
import '../services/magnet_offline_organizer.dart';
import '../services/magnet_offline_settings.dart';
import '../services/magnet_search_service.dart';
import '../services/mikan_direct_source.dart';
import 'mikan_icon.dart';

/// Badge displayed when a Bangumi subject is already present in the user's
/// local WebDAV library, helping prevent duplicate downloads.
class InLibraryStatusPill extends StatelessWidget {
  const InLibraryStatusPill({
    super.key,
    required this.episodeCount,
    this.onTap,
  });

  final int episodeCount;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final label = onTap != null
        ? (episodeCount > 0 ? '已在库中 · $episodeCount 集' : '已在库中')
        : (episodeCount > 0 ? '已在库中 · $episodeCount 集' : '已在库中');
    final inner = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            onTap != null
                ? Icons.play_arrow_rounded
                : Icons.check_circle_rounded,
            size: onTap != null ? 15 : 14,
            color: cs.onTertiaryContainer,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: cs.onTertiaryContainer,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
    if (onTap == null) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: cs.tertiaryContainer.withValues(alpha: 0.8),
          borderRadius: BorderRadius.circular(999),
        ),
        child: inner,
      );
    }
    return Material(
      color: cs.tertiaryContainer.withValues(alpha: 0.9),
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Tooltip(
          message: '直达番剧库播放',
          child: inner,
        ),
      ),
    );
  }
}

/// Fixed-order, uniformly soft tonal action pills placed next to the collection
/// button in the detail page Hero section:
/// `[收藏]` → `[搜索磁力]` → `[追更]` (never swaps regardless of airing status).
class SubjectResourceHeroActions extends StatelessWidget {
  const SubjectResourceHeroActions({
    super.key,
    required this.collectionButton,
    required this.onOpenMagnetSearch,
    required this.onOpenAniRss,
    this.libraryEpisodeCount,
    this.onOpenLibraryDetail,
    this.isSubscribedInAniRss = false,
    this.showAniRssButton = true,
  });

  final Widget collectionButton;
  final VoidCallback onOpenMagnetSearch;
  final VoidCallback onOpenAniRss;
  final int? libraryEpisodeCount;
  final VoidCallback? onOpenLibraryDetail;
  final bool isSubscribedInAniRss;
  final bool showAniRssButton;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final compactStyle = narrow
        ? FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            visualDensity: VisualDensity.compact,
          )
        : null;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        collectionButton,
        FilledButton.tonalIcon(
          style: compactStyle,
          onPressed: onOpenMagnetSearch,
          icon: const Icon(Icons.bolt_rounded, size: 18),
          label: const Text('搜索磁力'),
        ),
        if (showAniRssButton)
          FilledButton.tonalIcon(
            style: compactStyle,
            onPressed: onOpenAniRss,
            icon: MikanIcon(
              size: 17,
              color: cs.onSecondaryContainer,
              filled: isSubscribedInAniRss,
            ),
            label: Text(isSubscribedInAniRss ? '已追更' : '自动追番'),
          ),
        if (libraryEpisodeCount != null)
          InLibraryStatusPill(
            episodeCount: libraryEpisodeCount!,
            onTap: onOpenLibraryDetail,
          ),
      ],
    );
  }
}

// ===========================================================================
// 1. Standalone Magnet Search & 115 Offline Dialog (ZERO Ani-RSS dependency)
// ===========================================================================

Future<void> showMagnetSearchDialog(
  BuildContext context, {
  required int subjectId,
  required String animeTitle,
  required String originalTitle,
  String? airDate,
  String? tags,
  int? totalEps,
  bool nsfwMode = false,
  int? libraryEpisodeCount,
  Future<void> Function()? onOrganizeCompleted,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _MagnetSearchDialog(
      subjectId: subjectId,
      animeTitle: animeTitle,
      originalTitle: originalTitle,
      airDate: airDate,
      tags: tags,
      totalEps: totalEps,
      nsfwMode: nsfwMode,
      libraryEpisodeCount: libraryEpisodeCount,
      onOrganizeCompleted: onOrganizeCompleted,
    ),
  );
}

class _MagnetSearchDialog extends StatefulWidget {
  const _MagnetSearchDialog({
    required this.subjectId,
    required this.animeTitle,
    required this.originalTitle,
    this.airDate,
    this.tags,
    this.totalEps,
    required this.nsfwMode,
    this.libraryEpisodeCount,
    this.onOrganizeCompleted,
  });

  final int subjectId;
  final String animeTitle;
  final String originalTitle;
  final String? airDate;
  final String? tags;
  final int? totalEps;
  final bool nsfwMode;
  final int? libraryEpisodeCount;
  final Future<void> Function()? onOrganizeCompleted;

  @override
  State<_MagnetSearchDialog> createState() => _MagnetSearchDialogState();
}

class _MagnetSearchDialogState extends State<_MagnetSearchDialog> {
  final _settings = MagnetOfflineSettingsService.instance;
  final _organizer = MagnetOfflineOrganizer.instance;
  final _search = MagnetSearchService.instance;
  late final TextEditingController _queryCtrl = TextEditingController(
    text: widget.animeTitle,
  );
  late int _season = detectSeasonFromTitles(
    widget.animeTitle,
    widget.originalTitle,
  );
  OfflineMediaKind? _mediaKindOverride;

  OfflineMediaKind get _effectiveMediaKind =>
      _mediaKindOverride ??
      detectMediaKind(
        title: widget.animeTitle,
        originalTitle: widget.originalTitle,
        tags: widget.tags,
        magnetTitle: _selectedItems.firstOrNull?.title ?? '',
      );

  bool _showQueueView = false;
  bool _searching = false;
  String? _searchError;
  MagnetSearchResponse? _response;
  int _filter = 0; // 0=全部 1=合集 2=单集
  bool _chineseSubOnly = true;
  int _queryMode = 0; // 0=中+原双搜 1=仅中文 2=仅原文 3=自定义
  final Set<String> _selectedHashes = {};

  bool get _hasDistinctOriginalTitle =>
      widget.originalTitle.trim().isNotEmpty &&
      widget.originalTitle.trim().toLowerCase() !=
          widget.animeTitle.trim().toLowerCase();

  bool _submitting = false;
  bool _clearingCloudRecords = false;
  OfflineQueueTask? _activeTask;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await _settings.load();
    await _organizer.loadQueue();
    if (!mounted) return;
    setState(() {});
    if (_hasDistinctOriginalTitle) {
      unawaited(_runDualSearch());
    } else {
      unawaited(_runSearch(widget.animeTitle, mode: 1));
    }
  }

  Future<void> _runDualSearch() async {
    final queries = [widget.animeTitle, widget.originalTitle];
    _queryCtrl.text = widget.animeTitle;
    await _executeQueries(queries, mode: 0);
  }

  Future<void> _runSearch(String raw, {int mode = 3}) async {
    final kw = raw.trim();
    if (kw.isEmpty) return;
    await _executeQueries([kw], mode: mode);
  }

  Future<void> _executeQueries(List<String> queries, {required int mode}) async {
    setState(() {
      _searching = true;
      _searchError = null;
      _showQueueView = false;
      _queryMode = mode;
    });
    try {
      final res = await _search.searchMultiple(
        queries: queries,
        nsfwMode: widget.nsfwMode,
        enabledSources: _settings.config.enabledSources,
      );
      if (!mounted) return;
      setState(() {
        _response = res;
        _searching = false;
        _selectedHashes.clear();
        // Auto-select first visible single-season collection (respecting the
        // default-ON Chinese subtitle filter) to avoid picking hidden items.
        final visible = _filteredItems;
        final firstSingleBatch = visible
            .where((e) => e.isCollection && !e.isMultiSeason && !e.includesMovieOrOva)
            .firstOrNull;
        final firstBatch =
            firstSingleBatch ?? visible.where((e) => e.isCollection).firstOrNull;
        if (firstBatch != null) {
          _selectedHashes.add(firstBatch.infoHash);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _searchError = e.toString();
      });
    }
  }

  List<MagnetSearchItem> get _filteredItems {
    final items = _response?.items ?? const [];
    final byType = switch (_filter) {
      1 => items.where((e) => e.isCollection),
      2 => items.where((e) => !e.isCollection),
      _ => items,
    };
    if (_chineseSubOnly) {
      return byType.where((e) => e.hasChineseSubtitle).toList();
    }
    return byType.toList();
  }

  Future<void> _openMagnetSettings() async {
    final isWide = MediaQuery.sizeOf(context).width >= 840;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => isWide
            ? const PreferencesPage(
                initialIndex: PreferencesPage.kTabMagnetConnection,
              )
            : const MagnetOfflineSettingsPage(),
      ),
    );
    if (mounted) setState(() {});
  }

  List<MagnetSearchItem> get _selectedItems {
    final items = _response?.items ?? const [];
    return items.where((e) => _selectedHashes.contains(e.infoHash)).toList();
  }

  Future<void> _submitSelected() async {
    final selected = _selectedItems;
    if (selected.isEmpty || _submitting) return;
    await _settings.load();
    final cfg = _settings.config;
    if (!cfg.isActiveChannelConfigured) {
      if (!mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('尚未配置入库通道'),
          content: Text(
            '尚未登录 ${cfg.channelLabel}，请先在「磁力与离线入库设置」中扫码登录 115 账号。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('去设置'),
            ),
          ],
        ),
      );
      if (go == true && mounted) {
        await _openMagnetSettings();
      }
      return;
    }

    HapticFeedback.lightImpact();
    setState(() => _submitting = true);
    final mediaKind = _effectiveMediaKind;
    for (final item in selected) {
      final task = await _organizer.submitAndOrganize(
        config: cfg,
        subjectId: widget.subjectId,
        animeTitle: widget.animeTitle,
        originalTitle: widget.originalTitle,
        airDate: widget.airDate,
        mediaKind: mediaKind,
        totalEps: widget.totalEps,
        season: _season,
        magnetUri: item.magnetUri,
        infoHash: item.infoHash,
        magnetTitle: item.title,
        subgroup: item.subgroup,
        resolution: item.resolution,
        onProgress: (t) {
          if (mounted) setState(() => _activeTask = t);
        },
        onOrganizeCompleted: widget.onOrganizeCompleted,
        onConfirmMultiSeason: (buckets, candidates, {mergeSingleDraft}) =>
            _confirmMultiSeasonBuckets(
              buckets,
              candidates,
              cfg,
              mergeSingleDraft: mergeSingleDraft,
            ),
      );
      if (mounted) setState(() => _activeTask = task);
    }
    if (mounted) setState(() => _submitting = false);
  }

  Future<List<MultiSeasonBucketDraft>?> _confirmMultiSeasonBuckets(
    List<MultiSeasonBucketDraft> buckets,
    List<RelatedSubjectCandidate> candidates,
    MagnetOfflineConfig cfg, {
    MultiSeasonBucketDraft? mergeSingleDraft,
  }) {
    if (!mounted) return Future.value(null);
    return showDialog<List<MultiSeasonBucketDraft>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _MultiSeasonConfirmDialog(
        initialBuckets: buckets,
        candidates: candidates,
        config: cfg,
        mergeSingleDraft: mergeSingleDraft,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width >= 780;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      backgroundColor: cs.surface,
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(size.width * 0.90, 1020),
          maxHeight: math.min(size.height * 0.88, 720),
        ),
        child: Column(
          children: [
            // Header: Pure magnet search (NO Ani-RSS toggle)
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 12, 12),
              child: Row(
                children: [
                  Icon(Icons.bolt_rounded, color: cs.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                widget.animeTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (widget.libraryEpisodeCount != null) ...[
                              const SizedBox(width: 10),
                              InLibraryStatusPill(
                                episodeCount: widget.libraryEpisodeCount!,
                              ),
                            ],
                          ],
                        ),
                        if (widget.originalTitle.isNotEmpty &&
                            widget.originalTitle != widget.animeTitle)
                          Text(
                            widget.originalTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  ListenableBuilder(
                    listenable: _organizer,
                    builder: (context, _) {
                      final pending = _organizer.pendingCount;
                      return IconButton(
                        tooltip: '离线整理队列',
                        isSelected: _showQueueView,
                        icon: Badge(
                          isLabelVisible: pending > 0,
                          label: Text('$pending'),
                          child: const Icon(Icons.playlist_play_rounded),
                        ),
                        onPressed: () =>
                            setState(() => _showQueueView = !_showQueueView),
                      );
                    },
                  ),
                  IconButton(
                    tooltip: '磁力与离线入库设置',
                    icon: const Icon(Icons.tune_rounded),
                    onPressed: _openMagnetSettings,
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.45)),
            Expanded(
              child: _showQueueView
                  ? _buildQueuePane(context)
                  : isWide
                  ? Row(
                      children: [
                        Expanded(flex: 6, child: _buildResultsPane(context)),
                        VerticalDivider(
                          width: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                        Expanded(flex: 4, child: _buildPreviewPane(context)),
                      ],
                    )
                  : SingleChildScrollView(
                      child: Column(
                        children: [
                          SizedBox(
                            height: 360,
                            child: _buildResultsPane(context),
                          ),
                          Divider(
                            height: 1,
                            color: cs.outlineVariant.withValues(alpha: 0.45),
                          ),
                          _buildPreviewPane(context),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultsPane(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final filtered = _filteredItems;
    final res = _response;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _queryCtrl,
                      decoration: InputDecoration(
                        hintText: '输入关键词搜索磁力...',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        isDense: true,
                        filled: true,
                        fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.55),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      onSubmitted: _runSearch,
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: _searching
                        ? null
                        : () => _runSearch(_queryCtrl.text),
                    child: const Text('搜索'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_hasDistinctOriginalTitle) ...[
                    ChoiceChip(
                      label: const Text('中+原双搜'),
                      selected: _queryMode == 0,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      onSelected: _searching ? null : (_) => _runDualSearch(),
                    ),
                    ChoiceChip(
                      label: const Text('仅中文'),
                      selected: _queryMode == 1,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      onSelected: _searching
                          ? null
                          : (_) {
                              _queryCtrl.text = widget.animeTitle;
                              unawaited(_runSearch(widget.animeTitle, mode: 1));
                            },
                    ),
                    ChoiceChip(
                      label: const Text('仅原文'),
                      selected: _queryMode == 2,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      onSelected: _searching
                          ? null
                          : (_) {
                              _queryCtrl.text = widget.originalTitle;
                              unawaited(
                                _runSearch(widget.originalTitle, mode: 2),
                              );
                            },
                    ),
                  ],
                  ChoiceChip(
                    label: Text('全部 (${res?.items.length ?? 0})'),
                    selected: _filter == 0,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _filter = 0),
                  ),
                  ChoiceChip(
                    label: Text(
                      '仅合集 (${res?.items.where((e) => e.isCollection).length ?? 0})',
                    ),
                    selected: _filter == 1,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _filter = 1),
                  ),
                  ChoiceChip(
                    label: Text(
                      '仅单集 (${res?.items.where((e) => !e.isCollection).length ?? 0})',
                    ),
                    selected: _filter == 2,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _filter = 2),
                  ),
                  FilterChip(
                    label: Text(
                      '中文字幕 (${res?.items.where((e) => e.hasChineseSubtitle).length ?? 0})',
                    ),
                    selected: _chineseSubOnly,
                    visualDensity: VisualDensity.compact,
                    onSelected: (v) => setState(() => _chineseSubOnly = v),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '已选 ${_selectedHashes.length} 项',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              if (res != null &&
                  (res.sourceHits.isNotEmpty || res.sourceErrors.isNotEmpty)) ...[
                const SizedBox(height: 6),
                Text(
                  [
                    for (final e in res.sourceHits.entries)
                      if (e.value > 0) '${e.key} ${e.value}',
                    if (res.sourceErrors.isNotEmpty)
                      '超时/失败：${res.sourceErrors.keys.join('、')}',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _searching
              ? const Center(child: CircularProgressIndicator())
              : _searchError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      '搜索失败：$_searchError',
                      style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
                    ),
                  ),
                )
              : filtered.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: _chineseSubOnly && (res?.items.isNotEmpty ?? false)
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '当前「中文字幕」筛选下暂无结果（共找到 ${res!.items.length} 条其他字幕或生肉资源）',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 10),
                              FilledButton.tonal(
                                onPressed: () =>
                                    setState(() => _chineseSubOnly = false),
                                child: const Text('关闭中文字幕筛选，查看全部'),
                              ),
                            ],
                          )
                        : Text(
                            '未找到匹配的磁力资源，可尝试缩短关键词或切换「中+原双搜 / 仅原文」',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, i) {
                    final item = filtered[i];
                    final checked = _selectedHashes.contains(item.infoHash);
                    return Material(
                      color: checked
                          ? cs.primaryContainer.withValues(alpha: 0.35)
                          : cs.surfaceContainerLow,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: checked
                              ? cs.primary.withValues(alpha: 0.65)
                              : cs.outlineVariant.withValues(alpha: 0.35),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => setState(() {
                          if (checked) {
                            _selectedHashes.remove(item.infoHash);
                          } else {
                            _selectedHashes.add(item.infoHash);
                          }
                        }),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 10, 10, 10),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Checkbox(
                                value: checked,
                                onChanged: (v) => setState(() {
                                  if (v == true) {
                                    _selectedHashes.add(item.infoHash);
                                  } else {
                                    _selectedHashes.remove(item.infoHash);
                                  }
                                }),
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            height: 1.25,
                                          ),
                                    ),
                                    const SizedBox(height: 6),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        _miniTag(
                                          context,
                                          item.isCollection ? '合集' : '单集',
                                          highlight: item.isCollection,
                                        ),
                                        if (item.isMultiSeason)
                                          _miniTag(
                                            context,
                                            '多季合集',
                                            warning: true,
                                          ),
                                        if (item.includesMovieOrOva)
                                          _miniTag(
                                            context,
                                            '含剧场版/OVA',
                                            warning: true,
                                          ),
                                        if (item.resolution.isNotEmpty)
                                          _miniTag(context, item.resolution),
                                        if (item.subtitleHint.isNotEmpty)
                                          _miniTag(context, item.subtitleHint),
                                        for (final src in item.sources.take(2))
                                          _miniTag(context, src),
                                        if (item.sizeLabel.isNotEmpty)
                                          Text(
                                            item.sizeLabel,
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                                  color: cs.onSurfaceVariant,
                                                ),
                                          ),
                                        if (item.seeders != null)
                                          Text(
                                            '↑${item.seeders}',
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                                  color: cs.primary,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: '复制磁力链接',
                                icon: const Icon(
                                  Icons.content_copy_rounded,
                                  size: 18,
                                ),
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(text: item.magnetUri),
                                  );
                                  ScaffoldMessenger.of(context)
                                    ..hideCurrentSnackBar()
                                    ..showSnackBar(
                                      const SnackBar(
                                        content: Text('已复制磁力链接'),
                                        duration: Duration(seconds: 2),
                                      ),
                                    );
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _miniTag(
    BuildContext context,
    String text, {
    bool highlight = false,
    bool warning = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final bg = warning
        ? cs.tertiaryContainer
        : (highlight
              ? cs.primaryContainer
              : cs.surfaceContainerHighest.withValues(alpha: 0.85));
    final fg = warning
        ? cs.onTertiaryContainer
        : (highlight ? cs.onPrimaryContainer : cs.onSurfaceVariant);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: fg,
          fontWeight: (highlight || warning) ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildPreviewPane(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final cfg = _settings.config;
    final selected = _selectedItems;
    final mediaKind = _effectiveMediaKind;
    final isMovieLike = mediaKind == OfflineMediaKind.movie;
    final rawSampleSubgroup = selected.isNotEmpty
        ? selected.first.subgroup
        : 'LoliHouse';
    final sampleSubgroup = cfg.resolveEffectiveSubgroup(rawSampleSubgroup);
    final sampleResolution = selected.firstOrNull?.resolution ?? '1080p';
    final airMeta = parseAirDateMeta(widget.airDate);
    final targetDir = _organizer.computeTargetFolder(
      config: cfg,
      animeTitle: widget.animeTitle,
      originalTitle: widget.originalTitle,
      airDate: widget.airDate,
      mediaKind: mediaKind,
      season: _season,
      subgroup: sampleSubgroup,
      resolution: sampleResolution,
    );
    final sampleName = renderRenameTemplate(
      template: isMovieLike ? cfg.movieRenameTemplate : cfg.renameTemplate,
      title: sanitizeCloudFolderName(
        widget.animeTitle,
        stripYearAndIds: cfg.stripYearAndIdsFromTitle,
      ),
      originalTitle: widget.originalTitle.trim().isEmpty
          ? ''
          : sanitizeCloudFolderName(
              widget.originalTitle,
              stripYearAndIds: cfg.stripYearAndIdsFromTitle,
            ),
      year: airMeta.year,
      quarter: airMeta.quarter,
      season: _season,
      episode: isMovieLike ? null : 1,
      subgroup: sampleSubgroup,
      resolution: sampleResolution,
      maxLength: cfg.maxFileNameLength,
    );

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '离线入库预览',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _kvRow(
                  context,
                  '入库通道',
                  cfg.isActiveChannelConfigured
                      ? cfg.channelLabel
                      : '${cfg.channelLabel}（未登录）',
                  highlight: cfg.isActiveChannelConfigured,
                ),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 68,
                      child: Text(
                        '类型',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final kind in OfflineMediaKind.values)
                            ChoiceChip(
                              label: Text(
                                kind == OfflineMediaKind.tv ? 'TV' : kind.label,
                              ),
                              selected: mediaKind == kind,
                              showCheckmark: false,
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              onSelected: (_) =>
                                  setState(() => _mediaKindOverride = kind),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (mediaKind == OfflineMediaKind.tv) ...[
                  Row(
                    children: [
                      SizedBox(
                        width: 68,
                        child: Text(
                          '季数',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        padding: EdgeInsets.zero,
                        tooltip: '减少季数',
                        onPressed: _season > 1
                            ? () => setState(() => _season--)
                            : null,
                        icon: const Icon(Icons.remove_circle_outline, size: 18),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          '第 $_season 季',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: cs.primary,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        padding: EdgeInsets.zero,
                        tooltip: '增加季数',
                        onPressed: _season < 99
                            ? () => setState(() => _season++)
                            : null,
                        icon: const Icon(Icons.add_circle_outline, size: 18),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                ],
                if (cfg.useStagingFolder) ...[
                  _kvRow(context, '暂存区', cfg.activeStagingPath),
                  const SizedBox(height: 6),
                ],
                _kvRow(context, '目标目录', targetDir),
                const SizedBox(height: 6),
                _kvRow(
                  context,
                  '命名效果',
                  cfg.enableAutoRename ? '$sampleName.mkv' : '保留原文件名',
                ),
                const SizedBox(height: 6),
                _kvRow(
                  context,
                  '剥离规则',
                  [
                    if (cfg.keepOnlyVideoAndSubtitle) '仅视频与字幕',
                    if (cfg.stripExtrasAndAds) '去 NCOP/PV/广告',
                    if (cfg.minVideoSizeMb > 0) '视频≥${cfg.minVideoSizeMb}MB',
                    if (cfg.flattenCollection) '合集扁平化',
                  ].join(' · '),
                ),
              ],
            ),
          ),
          if (_activeTask != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _activeTask!.status == OfflineQueueStatus.failed
                    ? cs.errorContainer.withValues(alpha: 0.6)
                    : cs.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (_submitting)
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        Icon(
                          _activeTask!.status == OfflineQueueStatus.completed
                              ? Icons.check_circle_rounded
                              : (_activeTask!.status ==
                                        OfflineQueueStatus.failed
                                    ? Icons.error_outline_rounded
                                    : Icons.cloud_sync_rounded),
                          size: 16,
                          color: _activeTask!.status ==
                                  OfflineQueueStatus.failed
                              ? cs.onErrorContainer
                              : cs.primary,
                        ),
                      const SizedBox(width: 6),
                      Text(
                        _activeTask!.status.label,
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _activeTask!.statusMessage,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
          const Spacer(),
          if (!cfg.isActiveChannelConfigured) ...[
            OutlinedButton.icon(
              onPressed: _openMagnetSettings,
              icon: const Icon(Icons.settings_outlined, size: 18),
              label: const Text('前往配置 CD2 / OpenList'),
            ),
            const SizedBox(height: 8),
          ],
          FilledButton.icon(
            onPressed: (_submitting || selected.isEmpty) ? null : _submitSelected,
            icon: _submitting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.cloud_download_rounded, size: 18),
            label: Text(
              selected.isEmpty
                  ? '请先勾选磁力资源'
                  : '推送 ${selected.length} 项离线并自动整理',
            ),
          ),
        ],
      ),
    );
  }

  Widget _kvRow(
    BuildContext context,
    String k,
    String v, {
    bool highlight = false,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 64,
          child: Text(
            k,
            style: theme.textTheme.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: Text(
            v,
            style: theme.textTheme.bodySmall?.copyWith(
              color: highlight ? cs.primary : cs.onSurface,
              fontWeight: highlight ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _handleClearCloudOfflineRecords() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理云端离线记录'),
        content: const Text(
          '将清除云端（115）「已完成」与「异常/失败」的离线任务记录，避免重复离线时提示“任务已存在”。\n\n'
          '仅清除任务记录，绝不删除网盘中已下载的文件，也不会影响正在下载中的任务。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _clearingCloudRecords = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await _settings.load();
      await _organizer.clearCloudOfflineRecords(_settings.config);
      messenger?.showSnackBar(
        const SnackBar(
          content: Text('已清理云端已完成与失败离线记录（未删除任何文件）'),
        ),
      );
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('清理云端离线记录失败：$e')),
      );
    } finally {
      if (mounted) {
        setState(() => _clearingCloudRecords = false);
      }
    }
  }

  Widget _buildQueuePane(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return ListenableBuilder(
      listenable: _organizer,
      builder: (context, _) {
        final tasks = _organizer.tasks;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '本地持久化离线整理队列（${tasks.length}）',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        TextButton.icon(
                          onPressed: _clearingCloudRecords
                              ? null
                              : _handleClearCloudOfflineRecords,
                          icon: _clearingCloudRecords
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(
                                  Icons.cloud_done_outlined,
                                  size: 16,
                                ),
                          label: const Text('清理云端记录'),
                        ),
                        if (tasks.isNotEmpty)
                          TextButton(
                            onPressed: _organizer.clearFinishedTasks,
                            child: const Text('清理已完成/失败'),
                          ),
                        TextButton.icon(
                          onPressed: () =>
                              setState(() => _showQueueView = false),
                          icon: const Icon(Icons.arrow_back, size: 16),
                          label: const Text('返回搜索'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: tasks.isEmpty
                  ? Center(
                      child: Text(
                        '暂无离线任务记录',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(14),
                      itemCount: tasks.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, i) {
                        final t = tasks[i];
                        return Card(
                          margin: EdgeInsets.zero,
                          color: cs.surfaceContainerLow,
                          child: ListTile(
                            title: Text(
                              t.animeTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              '${t.status.label} · ${t.statusMessage}\n${t.magnetTitle}',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Wrap(
                              spacing: 4,
                              children: [
                                if (t.status == OfflineQueueStatus.downloading ||
                                    t.status == OfflineQueueStatus.failed)
                                  FilledButton.tonal(
                                    onPressed: () async {
                                      await _settings.load();
                                      final cfg = _settings.config;
                                      await _organizer.resumeTask(
                                        t.id,
                                        config: cfg,
                                        onOrganizeCompleted:
                                            widget.onOrganizeCompleted,
                                        onConfirmMultiSeason:
                                            (
                                              buckets,
                                              candidates, {
                                              mergeSingleDraft,
                                            }) => _confirmMultiSeasonBuckets(
                                              buckets,
                                              candidates,
                                              cfg,
                                              mergeSingleDraft:
                                                  mergeSingleDraft,
                                            ),
                                      );
                                    },
                                    child: const Text('继续整理'),
                                  ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline, size: 18),
                                  onPressed: () =>
                                      _organizer.removeQueueTask(t.id),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

// ===========================================================================
// 1b. Multi-Season / Movie Collection Split Confirmation Dialog
// ===========================================================================

class _MultiSeasonConfirmDialog extends StatefulWidget {
  const _MultiSeasonConfirmDialog({
    required this.initialBuckets,
    required this.candidates,
    required this.config,
    this.mergeSingleDraft,
  });

  final List<MultiSeasonBucketDraft> initialBuckets;
  final List<RelatedSubjectCandidate> candidates;
  final MagnetOfflineConfig config;
  final MultiSeasonBucketDraft? mergeSingleDraft;

  @override
  State<_MultiSeasonConfirmDialog> createState() =>
      _MultiSeasonConfirmDialogState();
}

class _MultiSeasonConfirmDialogState extends State<_MultiSeasonConfirmDialog> {
  late final List<MultiSeasonBucketDraft> _buckets = List.of(
    widget.initialBuckets,
  );

  void _updateBucket(int index, MultiSeasonBucketDraft updated) {
    final recomputed = MagnetOfflineOrganizer.instance.computeTargetFolder(
      config: widget.config,
      animeTitle: updated.animeTitle,
      originalTitle: updated.originalTitle,
      airDate: updated.airDate,
      mediaKind: updated.mediaKind,
      season: updated.season,
    );
    setState(() {
      _buckets[index] = updated.copyWith(targetDir: recomputed);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final includedCount = _buckets.where((b) => b.included).length;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Row(
        children: [
          Icon(Icons.folder_copy_outlined, color: cs.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.mergeSingleDraft != null
                  ? '检测到分割放送 / 上下部合集（${_buckets.length} 部）'
                  : '检测到多季 / 混合合集（${_buckets.length} 组）',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 460),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: _buckets.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, i) {
              final b = _buckets[i];
              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: b.included
                      ? cs.surfaceContainerLow
                      : cs.surfaceContainerHighest.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: b.highConfidence
                        ? cs.outlineVariant.withValues(alpha: 0.4)
                        : cs.tertiary.withValues(alpha: 0.65),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Checkbox(
                          value: b.included,
                          onChanged: (v) => _updateBucket(
                            i,
                            b.copyWith(included: v ?? false),
                          ),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                b.folderLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                '视频 ${b.videoCount} 个 · 字幕 ${b.subtitleCount} 个',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: b.highConfidence
                                ? cs.primaryContainer
                                : cs.tertiaryContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            b.highConfidence ? '自动匹配' : '需确认',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: b.highConfidence
                                  ? cs.onPrimaryContainer
                                  : cs.onTertiaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (widget.candidates.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        initialValue:
                            widget.candidates.any(
                              (c) => c.subjectId == b.matchedSubject?.subjectId,
                            )
                            ? b.matchedSubject!.subjectId
                            : widget.candidates.first.subjectId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: '对应 Bangumi 条目',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final c in widget.candidates)
                            DropdownMenuItem(
                              value: c.subjectId,
                              child: Text(
                                c.displayLabel,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (id) {
                          if (id == null) return;
                          final c = widget.candidates
                              .where((e) => e.subjectId == id)
                              .firstOrNull;
                          if (c == null) return;
                          _updateBucket(
                            i,
                            b.copyWith(
                              matchedSubject: c,
                              highConfidence: true,
                              animeTitle: c.title,
                              originalTitle: c.originalTitle,
                              airDate: c.airDate,
                              mediaKind: c.mediaKind,
                              season: c.season,
                            ),
                          );
                        },
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final kind in OfflineMediaKind.values)
                          ChoiceChip(
                            label: Text(
                              kind == OfflineMediaKind.tv ? 'TV' : kind.label,
                            ),
                            selected: b.mediaKind == kind,
                            showCheckmark: false,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => _updateBucket(
                              i,
                              b.copyWith(mediaKind: kind),
                            ),
                          ),
                        if (b.mediaKind == OfflineMediaKind.tv) ...[
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: b.season > 1
                                ? () => _updateBucket(
                                    i,
                                    b.copyWith(season: b.season - 1),
                                  )
                                : null,
                            icon: const Icon(
                              Icons.remove_circle_outline,
                              size: 18,
                            ),
                          ),
                          Text(
                            '第 ${b.season} 季',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: cs.primary,
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: b.season < 99
                                ? () => _updateBucket(
                                    i,
                                    b.copyWith(season: b.season + 1),
                                  )
                                : null,
                            icon: const Icon(
                              Icons.add_circle_outline,
                              size: 18,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '目标目录：${b.targetDir}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('保留暂存稍后处理'),
        ),
        if (widget.mergeSingleDraft != null)
          OutlinedButton(
            onPressed: () =>
                Navigator.of(context).pop([widget.mergeSingleDraft!]),
            child: const Text('不拆分，合并入库'),
          ),
        FilledButton.icon(
          onPressed: includedCount == 0
              ? null
              : () => Navigator.of(context).pop(_buckets),
          icon: const Icon(Icons.check_rounded, size: 18),
          label: Text(
            widget.mergeSingleDraft != null
                ? '确认拆分入库 ($includedCount 部)'
                : '确认分别入库 ($includedCount 组)',
          ),
        ),
      ],
    );
  }
}

// ===========================================================================
// 2. Auto-Chase Subscribe Dialog (Option A: Built-in default + External Ani-RSS)
// ===========================================================================

Future<void> showAniRssSubscribeDialog(
  BuildContext context, {
  required int subjectId,
  required String animeTitle,
  required String originalTitle,
  int? libraryEpisodeCount,
  String? airDate,
  int? airWeekday,
  int? totalEps,
  String? coverUrl,
  bool nsfwMode = false,
  Future<void> Function()? onOrganizeCompleted,
  AutoChaseSubscription? existingBuiltinSub,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _AniRssSubscribeDialog(
      subjectId: subjectId,
      animeTitle: animeTitle,
      originalTitle: originalTitle,
      libraryEpisodeCount: libraryEpisodeCount,
      airDate: airDate,
      airWeekday: airWeekday,
      totalEps: totalEps,
      coverUrl: coverUrl,
      nsfwMode: nsfwMode,
      onOrganizeCompleted: onOrganizeCompleted,
      existingBuiltinSub: existingBuiltinSub,
    ),
  );
}

class _AniRssSubscribeDialog extends StatefulWidget {
  const _AniRssSubscribeDialog({
    required this.subjectId,
    required this.animeTitle,
    required this.originalTitle,
    this.libraryEpisodeCount,
    this.airDate,
    this.airWeekday,
    this.totalEps,
    this.coverUrl,
    this.nsfwMode = false,
    this.onOrganizeCompleted,
    this.existingBuiltinSub,
  });

  final int subjectId;
  final String animeTitle;
  final String originalTitle;
  final int? libraryEpisodeCount;
  final String? airDate;
  final int? airWeekday;
  final int? totalEps;
  final String? coverUrl;
  final bool nsfwMode;
  final Future<void> Function()? onOrganizeCompleted;
  final AutoChaseSubscription? existingBuiltinSub;

  @override
  State<_AniRssSubscribeDialog> createState() => _AniRssSubscribeDialogState();
}

class _AniRssSubscribeDialogState extends State<_AniRssSubscribeDialog> {
  final _autoChase = AutoChaseService.instance;
  final _offlineSettings = MagnetOfflineSettingsService.instance;

  // --- Built-in Mikan-direct state ---
  final _mikanDirect = MikanDirectSource.instance;
  bool _discoveringGroups = false;
  String? _builtinGroupsError;
  MikanBangumiDiscoveryResult? _mikanResult;
  MikanSubgroupFeed? _selectedFeed;
  bool _useCustomRss = false;
  bool _testingCustomRss = false;
  List<MagnetSearchItem> _customRssItems = const [];
  String? _customRssError;
  bool _builtinInitialized = false;
  String _selectedSubgroup = ''; // empty = 不限字幕组（自动择优）
  AutoChaseSubtitleMode _subtitleMode = AutoChaseSubtitleMode.simplifiedOnly;
  bool _singleEpisodeOnly = true;
  String _preferredResolution = ''; // '' | '1080p' | '2160p'
  final Set<String> _manualIncludedHashes = {};
  final Set<String> _manualExcludedHashes = {};
  late int _season =
      widget.existingBuiltinSub?.season ??
      detectSeasonFromTitles(widget.animeTitle, widget.originalTitle);
  late int _episodeOffset = widget.existingBuiltinSub?.episodeOffset ?? 0;
  late final TextEditingController _customRssCtrl = TextEditingController(
    text: widget.existingBuiltinSub?.sourceType == 'customRss'
        ? (widget.existingBuiltinSub?.rssUrl ?? '')
        : '',
  );
  late final TextEditingController _startAfterCtrl = TextEditingController(
    text:
        (widget.existingBuiltinSub?.startAfterEpisode ??
                widget.libraryEpisodeCount ??
                0)
            .toString(),
  );
  late final TextEditingController _includeKwCtrl = TextEditingController(
    text: (widget.existingBuiltinSub?.includeKeywords ?? const []).join(', '),
  );
  late final TextEditingController _excludeKwCtrl = TextEditingController(
    text: (widget.existingBuiltinSub?.excludeKeywords ?? const []).join(', '),
  );
  bool _checkImmediately = true;
  bool _savingBuiltin = false;
  String? _builtinStatus;
  bool _builtinDone = false;

  @override
  void initState() {
    super.initState();
    for (final c in [_startAfterCtrl, _includeKwCtrl, _excludeKwCtrl]) {
      c.addListener(_onRuleTextChanged);
    }
    unawaited(_bootstrapBuiltin());
  }

  void _onRuleTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in [_startAfterCtrl, _includeKwCtrl, _excludeKwCtrl]) {
      c.removeListener(_onRuleTextChanged);
    }
    _customRssCtrl.dispose();
    _startAfterCtrl.dispose();
    _includeKwCtrl.dispose();
    _excludeKwCtrl.dispose();
    super.dispose();
  }

  Future<void> _bootstrapBuiltin() async {
    await Future.wait([_autoChase.load(), _offlineSettings.load()]);
    if (!mounted) return;
    final existing =
        widget.existingBuiltinSub ??
        _autoChase.findBySubject(
          subjectId: widget.subjectId,
          title: widget.animeTitle,
        );
    if (existing != null && !_builtinInitialized) {
      _selectedSubgroup = existing.subgroup;
      _subtitleMode = existing.subtitleMode;
      _singleEpisodeOnly = existing.singleEpisodeOnly;
      _preferredResolution = existing.preferredResolution;
      _season = existing.season;
      _episodeOffset = existing.episodeOffset;
      _startAfterCtrl.text = existing.startAfterEpisode.toString();
      _includeKwCtrl.text = existing.includeKeywords.join(', ');
      _excludeKwCtrl.text = existing.excludeKeywords.join(', ');
      if (existing.sourceType == 'customRss' && existing.rssUrl.isNotEmpty) {
        _useCustomRss = true;
        _customRssCtrl.text = existing.rssUrl;
      }
    }
    _builtinInitialized = true;
    _checkImmediately = _offlineSettings.config.isActiveChannelConfigured;
    setState(() {});
    if (_useCustomRss && _customRssCtrl.text.trim().isNotEmpty) {
      unawaited(_fetchCustomRss());
    } else {
      unawaited(
        _discoverMikanFeeds(
          forceBangumiId: existing?.mikanBangumiId.isNotEmpty == true
              ? existing!.mikanBangumiId
              : null,
        ),
      );
    }
  }

  Future<void> _discoverMikanFeeds({String? forceBangumiId}) async {
    setState(() {
      _discoveringGroups = true;
      _builtinGroupsError = null;
    });
    try {
      final res = await _mikanDirect.discoverForSubject(
        bgmSubjectId: widget.subjectId,
        title: widget.animeTitle,
        originalTitle: widget.originalTitle,
        customMirrorHost: _offlineSettings.config.mikanMirrorHost,
        forceBangumiId: forceBangumiId,
      );
      if (!mounted) return;
      final existing =
          widget.existingBuiltinSub ??
          _autoChase.findBySubject(
            subjectId: widget.subjectId,
            title: widget.animeTitle,
          );
      MikanSubgroupFeed? picked;
      if (res.groups.isNotEmpty) {
        if (existing != null && existing.mikanSubgroupId.isNotEmpty) {
          picked = res.groups
              .where((g) => g.subgroupId == existing.mikanSubgroupId)
              .firstOrNull;
        }
        if (picked == null && _selectedSubgroup.isNotEmpty) {
          picked = res.groups
              .where(
                (g) =>
                    g.subgroupName.toLowerCase() ==
                    _selectedSubgroup.toLowerCase(),
              )
              .firstOrNull;
        }
        picked ??= res.groups.first;
      }
      setState(() {
        _mikanResult = res;
        _selectedFeed = picked;
        _manualIncludedHashes.clear();
        _manualExcludedHashes.clear();
        if (picked != null && picked.subgroupId != 'all') {
          _selectedSubgroup = picked.subgroupName;
        } else if (picked != null && picked.subgroupId == 'all') {
          _selectedSubgroup = '';
        }
        _discoveringGroups = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _discoveringGroups = false;
        _builtinGroupsError = e.toString().replaceFirst('HttpException: ', '');
      });
    }
  }

  Future<void> _fetchCustomRss() async {
    final url = _customRssCtrl.text.trim();
    if (url.isEmpty) {
      setState(() {
        _customRssError = '请输入有效的 RSS 地址';
        _customRssItems = const [];
      });
      return;
    }
    setState(() {
      _testingCustomRss = true;
      _customRssError = null;
    });
    try {
      final items = await _mikanDirect.fetchFeedItems(
        rssUrl: url,
        sourceType: 'customRss',
        customMirrorHost: _offlineSettings.config.mikanMirrorHost,
      );
      if (!mounted) return;
      setState(() {
        _customRssItems = items;
        _manualIncludedHashes.clear();
        _manualExcludedHashes.clear();
        _testingCustomRss = false;
        if (items.isEmpty) {
          _customRssError = '未从该 RSS 中解析到可用条目';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testingCustomRss = false;
        _customRssError = e.toString().replaceFirst('HttpException: ', '');
      });
    }
  }

  List<String> _splitKeywords(String raw) => raw
      .split(RegExp(r'[,，、;；]'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  AutoChaseSubscription _buildDraftSubscription(
    AutoChaseSubscription? existing,
  ) {
    final startAfter = int.tryParse(_startAfterCtrl.text.trim()) ?? 0;
    final activeRss = _useCustomRss
        ? _customRssCtrl.text.trim()
        : (_selectedFeed?.rssUrl ?? existing?.rssUrl ?? '');
    final activeSourceType = _useCustomRss
        ? 'customRss'
        : (_selectedFeed?.sourceType ??
              _mikanResult?.sourceType ??
              existing?.sourceType ??
              'mikan');
    final activeBangumiId = _useCustomRss
        ? ''
        : (_mikanResult?.selectedCandidate?.bangumiId ??
              existing?.mikanBangumiId ??
              '');
    final activeSubgroupId = _useCustomRss
        ? 'custom'
        : (_selectedFeed?.subgroupId ?? existing?.mikanSubgroupId ?? '');
    final activeSubgroupName = _useCustomRss
        ? '自定义 RSS'
        : (_selectedFeed != null
              ? (_selectedFeed!.subgroupId == 'all'
                    ? ''
                    : _selectedFeed!.subgroupName)
              : _selectedSubgroup.trim());

    return AutoChaseSubscription(
      id: existing?.id ?? 'bgm_${widget.subjectId}',
      subjectId: widget.subjectId,
      title: widget.animeTitle,
      originalTitle: widget.originalTitle,
      coverUrl: widget.coverUrl ?? existing?.coverUrl ?? '',
      airDate: widget.airDate ?? existing?.airDate ?? '',
      airWeekday: widget.airWeekday ?? existing?.airWeekday,
      totalEps: widget.totalEps ?? existing?.totalEps ?? 0,
      season: _season,
      subgroup: activeSubgroupName,
      rssUrl: activeRss,
      sourceType: activeSourceType,
      mikanBangumiId: activeBangumiId,
      mikanSubgroupId: activeSubgroupId,
      subtitleMode: _subtitleMode,
      preferredResolution: _preferredResolution,
      singleEpisodeOnly: _singleEpisodeOnly,
      includeKeywords: _splitKeywords(_includeKwCtrl.text),
      excludeKeywords: _splitKeywords(_excludeKwCtrl.text),
      episodeOffset: _episodeOffset,
      startAfterEpisode: startAfter < 0 ? 0 : startAfter,
      downloadedEpisodes: existing?.downloadedEpisodes ?? const {},
      downloadedHashes: existing?.downloadedHashes ?? const {},
      skippedEpisodes: existing?.skippedEpisodes ?? const {},
      skippedHashes: existing?.skippedHashes ?? const {},
      enabled: true,
      lastCheckedAt: existing?.lastCheckedAt,
      lastStatus: existing?.lastStatus ?? '',
      createdAt: existing?.createdAt ?? DateTime.now(),
    );
  }

  bool _isPreviewChecked(AutoChasePreviewItem pv) {
    final h = pv.item.infoHash.trim().toLowerCase();
    if (_manualIncludedHashes.contains(h)) return true;
    if (_manualExcludedHashes.contains(h)) return false;
    return pv.willDownload;
  }

  Future<void> _saveBuiltin() async {
    if (_savingBuiltin) return;
    HapticFeedback.lightImpact();
    final existing =
        widget.existingBuiltinSub ??
        _autoChase.findBySubject(
          subjectId: widget.subjectId,
          title: widget.animeTitle,
        );
    final baseSub = _buildDraftSubscription(existing);
    final rawItems = _useCustomRss
        ? _customRssItems
        : (_selectedFeed?.items ?? const <MagnetSearchItem>[]);
    final previews = evaluateAutoChasePreview(sub: baseSub, items: rawItems);

    final checkedItems = <AutoChaseMatchedEpisode>[];
    final nextSkippedEps = Set<int>.from(existing?.skippedEpisodes ?? const {});
    final nextSkippedHashes = Set<String>.from(
      existing?.skippedHashes ?? const {},
    );

    for (final pv in previews) {
      final h = pv.item.infoHash.trim().toLowerCase();
      final checked = _isPreviewChecked(pv);
      if (checked) {
        checkedItems.add(
          AutoChaseMatchedEpisode(episodeNo: pv.parsedEpisode, item: pv.item),
        );
        if (pv.parsedEpisode != null) nextSkippedEps.remove(pv.parsedEpisode);
        if (h.isNotEmpty) nextSkippedHashes.remove(h);
      } else if (pv.willDownload || _manualExcludedHashes.contains(h)) {
        if (pv.parsedEpisode != null) nextSkippedEps.add(pv.parsedEpisode!);
        if (h.isNotEmpty) nextSkippedHashes.add(h);
      }
    }

    // Also keep any episode un-skipped if the user checked at least one release
    // for that episode number (e.g. checked simplified, unchecked traditional).
    for (final c in checkedItems) {
      if (c.episodeNo != null) nextSkippedEps.remove(c.episodeNo);
    }

    checkedItems.sort((a, b) {
      if (a.episodeNo == null && b.episodeNo == null) return 0;
      if (a.episodeNo == null) return 1;
      if (b.episodeNo == null) return -1;
      return a.episodeNo!.compareTo(b.episodeNo!);
    });

    final sub = baseSub.copyWith(
      skippedEpisodes: nextSkippedEps,
      skippedHashes: nextSkippedHashes,
    );

    setState(() {
      _savingBuiltin = true;
      _builtinDone = false;
      _builtinStatus = _checkImmediately && checkedItems.isNotEmpty
          ? '已保存追更规则，正在推送所选 ${checkedItems.length} 项...'
          : '正在保存追更规则...';
    });

    final saved = await _autoChase.upsertSubscription(sub);
    if (!mounted) return;

    if (!_checkImmediately ||
        !_offlineSettings.config.isActiveChannelConfigured) {
      setState(() {
        _savingBuiltin = false;
        _builtinDone = true;
        _builtinStatus = existing != null ? '已更新内置追更规则' : '已加入内置追更列表';
      });
      return;
    }

    if (checkedItems.isEmpty) {
      setState(() {
        _savingBuiltin = false;
        _builtinDone = true;
        _builtinStatus = '已保存追更规则，已跳过当前旧集，后续有新集将自动入库';
      });
      return;
    }

    final report = await _autoChase.submitSelectedItems(
      saved.id,
      checkedItems,
      onOrganizeCompleted: widget.onOrganizeCompleted,
    );
    if (!mounted) return;
    setState(() {
      _savingBuiltin = false;
      _builtinDone = true;
      if (report.skippedCooldown) {
        _builtinStatus = '已保存追更规则；当前 115 处于风控冷却期，稍后自动恢复提交';
      } else if (report.submittedCount > 0) {
        _builtinStatus =
            '已保存并自动推送所选 ${report.submittedCount} 项（已入库 ${report.completedCount} 项）';
      } else if (report.errors.isNotEmpty) {
        _builtinStatus = '已保存追更规则；推送提示：${report.errors.first}';
      } else {
        _builtinStatus = '已保存追更规则';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width >= 760;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      backgroundColor: cs.surface,
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(size.width * 0.92, 1040),
          maxHeight: math.min(size.height * 0.9, 760),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 12, 10),
              child: Row(
                children: [
                  MikanIcon(size: 20, color: cs.primary, filled: true),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                '${widget.animeTitle} · 自动追番',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (widget.libraryEpisodeCount != null) ...[
                              const SizedBox(width: 10),
                              InLibraryStatusPill(
                                episodeCount: widget.libraryEpisodeCount!,
                              ),
                            ],
                          ],
                        ),
                        if (widget.originalTitle.isNotEmpty &&
                            widget.originalTitle != widget.animeTitle)
                          Text(
                            widget.originalTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.45)),
            Expanded(
              child: isWide
                  ? Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: _buildBuiltinRulePane(context),
                        ),
                        VerticalDivider(
                          width: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                        Expanded(
                          flex: 5,
                          child: _buildBuiltinSummaryPane(context),
                        ),
                      ],
                    )
                  : SingleChildScrollView(
                      child: Column(
                        children: [
                          _buildBuiltinRulePane(context, shrinkWrap: true),
                          Divider(
                            height: 1,
                            color: cs.outlineVariant.withValues(alpha: 0.45),
                          ),
                          _buildBuiltinSummaryPane(context, shrinkWrap: true),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatPreviewDate(DateTime? dt) {
    if (dt == null) return '';
    final y = dt.year.toString();
    final mo = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final h = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    return '$y/$mo/$d $h:$mi';
  }

  Widget _buildBuiltinRulePane(
    BuildContext context, {
    bool shrinkWrap = false,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final res = _mikanResult;
    final groups = res?.groups ?? const <MikanSubgroupFeed>[];
    final candidates = res?.candidates ?? const <MikanBangumiCandidate>[];

    final sourceBadge = res == null
        ? '连接蜜柑计划中...'
        : res.sourceType == 'animeGarden'
        ? 'AnimeGarden 兜底'
        : res.exactBgmMatch
        ? '蜜柑计划 · 精准匹配 bgm'
        : '蜜柑计划';

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Source header + custom RSS switch
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: (res?.exactBgmMatch ?? false)
                    ? cs.primaryContainer
                    : cs.secondaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _useCustomRss ? '自定义 RSS' : sourceBadge,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: (res?.exactBgmMatch ?? false)
                      ? cs.onPrimaryContainer
                      : cs.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (_discoveringGroups || _testingCustomRss)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            const Spacer(),
            TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: () {
                setState(() => _useCustomRss = !_useCustomRss);
                if (!_useCustomRss && _mikanResult == null) {
                  unawaited(_discoverMikanFeeds());
                }
              },
              icon: Icon(
                _useCustomRss ? Icons.auto_awesome_rounded : Icons.rss_feed,
                size: 15,
              ),
              label: Text(_useCustomRss ? '返回蜜柑源' : '自定义 RSS'),
            ),
            if (!_useCustomRss)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '重新拉取蜜柑字幕组',
                onPressed: _discoveringGroups
                    ? null
                    : () => _discoverMikanFeeds(),
                icon: const Icon(Icons.refresh_rounded, size: 18),
              ),
          ],
        ),
        const SizedBox(height: 8),

        if (_useCustomRss) ...[
          TextField(
            controller: _customRssCtrl,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: '自定义 RSS 地址',
              hintText: 'https://mikanani.me/RSS/Bangumi?bangumiId=...',
              floatingLabelBehavior: FloatingLabelBehavior.always,
              contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              FilledButton.tonalIcon(
                onPressed: _testingCustomRss ? null : _fetchCustomRss,
                icon: const Icon(Icons.preview_rounded, size: 16),
                label: const Text('拉取并预览 RSS'),
              ),
              if (_customRssError != null) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _customRssError!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(color: cs.error),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
        ] else ...[
          // Candidate entry switcher when Mikan returns multiple seasons/entries
          if (candidates.length > 1) ...[
            DropdownButtonFormField<String>(
              initialValue: candidates.any(
                (c) => c.bangumiId == res?.selectedCandidate?.bangumiId,
              )
                  ? res!.selectedCandidate!.bangumiId
                  : candidates.first.bangumiId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: '切换蜜柑条目',
                floatingLabelBehavior: FloatingLabelBehavior.always,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(),
              ),
              items: [
                for (final c in candidates)
                  DropdownMenuItem<String>(
                    value: c.bangumiId,
                    child: Text(
                      '${c.title} (#${c.bangumiId})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (bid) {
                if (bid == null ||
                    bid == res?.selectedCandidate?.bangumiId) {
                  return;
                }
                unawaited(_discoverMikanFeeds(forceBangumiId: bid));
              },
            ),
            const SizedBox(height: 10),
          ] else if (res?.selectedCandidate != null) ...[
            Text(
              '条目：${res!.selectedCandidate!.title} (蜜柑 #${res.selectedCandidate!.bangumiId})',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
          ],

          if (_builtinGroupsError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '拉取失败：$_builtinGroupsError（可重试或切换自定义 RSS）',
                style: theme.textTheme.labelSmall?.copyWith(color: cs.error),
              ),
            ),

          if (_discoveringGroups && groups.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (groups.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '蜜柑计划与 AnimeGarden 暂未找到可用字幕组，可点击右上角「自定义 RSS」手动粘贴订阅链接。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            )
          else
            Column(
              children: [
                for (var i = 0; i < groups.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  Builder(
                    builder: (_) {
                      final g = groups[i];
                      final selected = _selectedFeed?.subgroupId == g.subgroupId;
                      final metaTags = <String>[
                        if (g.updateDate.isNotEmpty) '更新 ${g.updateDate}',
                        '${g.items.length} 条',
                        if (g.singleCount > 0 && g.collectionCount > 0)
                          '${g.singleCount}单集/${g.collectionCount}合集'
                        else if (g.collectionCount > 0 && g.singleCount == 0)
                          '全为合集',
                        ...g.resolutions.take(2),
                      ];
                      return Material(
                        color: selected
                            ? cs.primaryContainer.withValues(alpha: 0.42)
                            : cs.surfaceContainerLow,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(
                            color: selected
                                ? cs.primary.withValues(alpha: 0.65)
                                : cs.outlineVariant.withValues(alpha: 0.35),
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => setState(() {
                            _selectedFeed = g;
                            _manualIncludedHashes.clear();
                            _manualExcludedHashes.clear();
                            _selectedSubgroup = g.subgroupId == 'all'
                                ? ''
                                : g.subgroupName;
                          }),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  selected
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_off,
                                  size: 18,
                                  color: selected
                                      ? cs.primary
                                      : cs.onSurfaceVariant,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        g.subgroupName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        metaTags.join(' · '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: cs.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ],
            ),
          const SizedBox(height: 12),
        ],

        // Collapsible / cleanly spaced rule section
        Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 4),
            childrenPadding: const EdgeInsets.only(top: 6, bottom: 4),
            initiallyExpanded: true,
            title: Text(
              '过滤与命名规则',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '字幕语言',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final mode in AutoChaseSubtitleMode.values)
                          ChoiceChip(
                            label: Text(mode.label),
                            selected: _subtitleMode == mode,
                            showCheckmark: false,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => setState(() {
                              _subtitleMode = mode;
                              _manualIncludedHashes.clear();
                              _manualExcludedHashes.clear();
                            }),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: FilterChip(
                  label: const Text('仅单集（跳过合集）'),
                  selected: _singleEpisodeOnly,
                  onSelected: (v) => setState(() => _singleEpisodeOnly = v),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Text(
                    '画质偏好：',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 6),
                  for (final (val, label) in [
                    ('', '不限'),
                    ('1080p', '1080p'),
                    ('2160p', '2160p'),
                  ]) ...[
                    ChoiceChip(
                      label: Text(label),
                      selected: _preferredResolution == val,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          setState(() => _preferredResolution = val),
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 14,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('季数：', style: theme.textTheme.bodySmall),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: _season > 1
                              ? () => setState(() => _season--)
                              : null,
                          icon: const Icon(
                            Icons.remove_circle_outline,
                            size: 18,
                          ),
                        ),
                        Text(
                          '第 $_season 季',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: _season < 99
                              ? () => setState(() => _season++)
                              : null,
                          icon: const Icon(Icons.add_circle_outline, size: 18),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('集数偏移：', style: theme.textTheme.bodySmall),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: _episodeOffset > -100
                              ? () => setState(() => _episodeOffset--)
                              : null,
                          icon: const Icon(
                            Icons.remove_circle_outline,
                            size: 18,
                          ),
                        ),
                        Text(
                          _episodeOffset >= 0
                              ? '+$_episodeOffset'
                              : '$_episodeOffset',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: _episodeOffset < 100
                              ? () => setState(() => _episodeOffset++)
                              : null,
                          icon: const Icon(Icons.add_circle_outline, size: 18),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _startAfterCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '跳过前 N 集（已看/已入库起始集）',
                  helperText: '仅追更大于此集数的新剧集，0 表示从第 1 集起追',
                  floatingLabelBehavior: FloatingLabelBehavior.always,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _includeKwCtrl,
                decoration: const InputDecoration(
                  labelText: '必须包含关键词（逗号分隔，可留空）',
                  hintText: '例如：简日, WEB-DL',
                  floatingLabelBehavior: FloatingLabelBehavior.always,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _excludeKwCtrl,
                decoration: const InputDecoration(
                  labelText: '排除关键词（逗号分隔，可留空）',
                  hintText: '例如：720p, raw, BIG5',
                  floatingLabelBehavior: FloatingLabelBehavior.always,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ],
    );

    if (shrinkWrap) {
      return Padding(padding: const EdgeInsets.all(14), child: content);
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(14),
      child: content,
    );
  }

  Widget _buildBuiltinSummaryPane(
    BuildContext context, {
    bool shrinkWrap = false,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final offlineCfg = _offlineSettings.config;
    final channelReady = offlineCfg.isActiveChannelConfigured;
    final existing =
        widget.existingBuiltinSub ??
        _autoChase.findBySubject(
          subjectId: widget.subjectId,
          title: widget.animeTitle,
        );
    final draftSub = _buildDraftSubscription(existing);
    final targetDir = MagnetOfflineOrganizer.instance.computeTargetFolder(
      config: offlineCfg,
      animeTitle: widget.animeTitle,
      originalTitle: widget.originalTitle,
      airDate: widget.airDate,
      mediaKind: OfflineMediaKind.tv,
      totalEps: widget.totalEps,
      season: _season,
      subgroup: draftSub.subgroup,
      resolution: _preferredResolution,
    );

    final rawItems = _useCustomRss
        ? _customRssItems
        : (_selectedFeed?.items ?? const <MagnetSearchItem>[]);
    final previews = evaluateAutoChasePreview(
      sub: draftSub,
      items: rawItems,
    );
    final hitCount = previews.where((p) => p.willDownload).length;
    final checkedCount = previews.where(_isPreviewChecked).length;
    final skipCount = previews.length - hitCount;
    final onlyCollectionsBlocked =
        _singleEpisodeOnly &&
        rawItems.isNotEmpty &&
        rawItems.every((i) => i.isCollection);

    final previewList = previews.isEmpty
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text(
                _discoveringGroups || _testingCustomRss
                    ? '正在读取字幕组种子列表...'
                    : '暂无可预览的种子条目',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          )
        : ListView.separated(
            shrinkWrap: shrinkWrap,
            physics: shrinkWrap
                ? const NeverScrollableScrollPhysics()
                : const AlwaysScrollableScrollPhysics(),
            itemCount: previews.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, idx) {
              final pv = previews[idx];
              final it = pv.item;
              final h = it.infoHash.trim().toLowerCase();
              final checked = _isPreviewChecked(pv);
              final epTag = it.isCollection
                  ? '合集'
                  : (pv.parsedEpisode != null
                        ? '第 ${pv.parsedEpisode!.toString().padLeft(2, '0')} 集'
                        : '未识别');
              final metaParts = <String>[
                epTag,
                if (it.resolution.isNotEmpty) it.resolution,
                if (it.subtitleHint.isNotEmpty) it.subtitleHint,
                if (it.sizeLabel.isNotEmpty) it.sizeLabel,
                if (it.publishedAt != null) _formatPreviewDate(it.publishedAt),
              ];
              final badgeLabel = checked
                  ? (pv.willDownload ? '已勾选 · 将立即下载' : '手动勾选 · 将下载')
                  : (pv.willDownload ? '已取消勾选 · 保存后跳过' : pv.statusLabel);

              void toggleCheck() {
                setState(() {
                  if (checked) {
                    _manualIncludedHashes.remove(h);
                    _manualExcludedHashes.add(h);
                  } else {
                    _manualExcludedHashes.remove(h);
                    _manualIncludedHashes.add(h);
                  }
                });
              }

              return Material(
                color: checked
                    ? cs.primaryContainer.withValues(alpha: 0.25)
                    : cs.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(
                    color: checked
                        ? cs.primary.withValues(alpha: 0.55)
                        : cs.outlineVariant.withValues(alpha: 0.3),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: toggleCheck,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(6, 8, 10, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Checkbox(
                          value: checked,
                          visualDensity: VisualDensity.compact,
                          onChanged: (_) => toggleCheck(),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                it.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontWeight: checked
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                  color: checked
                                      ? cs.onSurface
                                      : cs.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: checked
                                          ? Colors.green.withValues(alpha: 0.16)
                                          : cs.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      badgeLabel,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: checked
                                                ? Colors.green.shade700
                                                : cs.onSurfaceVariant,
                                            fontWeight: FontWeight.w600,
                                            fontSize: 10.5,
                                          ),
                                    ),
                                  ),
                                  Text(
                                    metaParts.join(' · '),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                      fontSize: 10.5,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );

    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Summary card
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '通道：${offlineCfg.channelLabel}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: channelReady ? cs.primary : cs.error,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (!channelReady)
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        onPressed: () async {
                          await Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const MagnetOfflineSettingsPage(
                                embedded: false,
                              ),
                            ),
                          );
                          await _offlineSettings.load(force: true);
                          if (mounted) {
                            setState(() {
                              _checkImmediately = _offlineSettings
                                  .config
                                  .isActiveChannelConfigured;
                            });
                          }
                        },
                        child: const Text('去配置'),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '目标：$targetDir',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                if (draftSub.rssUrl.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'RSS：${draftSub.rssUrl}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 26,
                          minHeight: 26,
                        ),
                        padding: EdgeInsets.zero,
                        tooltip: '复制 RSS 地址',
                        icon: const Icon(Icons.copy_rounded, size: 14),
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(text: draftSub.rssUrl),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('已复制 RSS 地址')),
                          );
                        },
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  '共 ${previews.length} 条 · 规则命中 $hitCount 项 · 已选 $checkedCount 项 · 跳过 $skipCount 项',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: cs.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (previews.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => setState(() {
                          _manualIncludedHashes.clear();
                          _manualExcludedHashes.clear();
                        }),
                        icon: const Icon(Icons.done_all_rounded, size: 14),
                        label: const Text(
                          '全选命中',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => setState(() {
                          _manualIncludedHashes.clear();
                          _manualExcludedHashes
                            ..clear()
                            ..addAll(
                              previews.map(
                                (p) => p.item.infoHash.trim().toLowerCase(),
                              ),
                            );
                        }),
                        icon: const Icon(Icons.fast_forward_rounded, size: 14),
                        label: const Text(
                          '仅追后续（清空旧集）',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),

          if (onlyCollectionsBlocked) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: cs.tertiaryContainer.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '该字幕组当前仅有合集资源，已按「仅单集」规则跳过',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onTertiaryContainer,
                      ),
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () =>
                        setState(() => _singleEpisodeOnly = false),
                    child: const Text('允许合集'),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 8),
          if (shrinkWrap) previewList else Expanded(child: previewList),

          const SizedBox(height: 6),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
            title: const Text('保存后立即检查一次并下载新剧集'),
            value: _checkImmediately && channelReady,
            onChanged: channelReady
                ? (v) => setState(() => _checkImmediately = v ?? false)
                : null,
          ),
          if (_builtinStatus != null) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: _builtinDone
                    ? cs.primaryContainer.withValues(alpha: 0.5)
                    : cs.secondaryContainer.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(_builtinStatus!, style: theme.textTheme.bodySmall),
            ),
          ],
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _savingBuiltin ? null : _saveBuiltin,
            icon: _savingBuiltin
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.auto_awesome_rounded, size: 18),
            label: Text(existing != null ? '更新追更规则' : '保存自动追番'),
          ),
        ],
      ),
    );
  }
}

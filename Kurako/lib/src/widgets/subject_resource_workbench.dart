import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../pages/ani_rss_page.dart';
import '../pages/magnet_offline_settings_page.dart';
import '../pages/preferences_page.dart';
import '../services/ani_rss_service.dart';
import '../services/magnet_offline_organizer.dart';
import '../services/magnet_offline_settings.dart';
import '../services/magnet_search_service.dart';
import 'mikan_icon.dart';

/// Badge displayed when a Bangumi subject is already present in the user's
/// local WebDAV library, helping prevent duplicate downloads.
class InLibraryStatusPill extends StatelessWidget {
  const InLibraryStatusPill({super.key, required this.episodeCount});

  final int episodeCount;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: cs.tertiaryContainer.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.check_circle_rounded,
            size: 14,
            color: cs.onTertiaryContainer,
          ),
          const SizedBox(width: 5),
          Text(
            episodeCount > 0 ? '已在库中 · $episodeCount 集' : '已在库中',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: cs.onTertiaryContainer,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Fixed-order, uniformly soft tonal action pills placed next to the collection
/// button in the detail page Hero section:
/// `[收藏]` → `[搜索磁力]` → `[Ani-RSS]` (never swaps regardless of airing status).
class SubjectResourceHeroActions extends StatelessWidget {
  const SubjectResourceHeroActions({
    super.key,
    required this.collectionButton,
    required this.onOpenMagnetSearch,
    required this.onOpenAniRss,
    this.libraryEpisodeCount,
    this.isSubscribedInAniRss = false,
  });

  final Widget collectionButton;
  final VoidCallback onOpenMagnetSearch;
  final VoidCallback onOpenAniRss;
  final int? libraryEpisodeCount;
  final bool isSubscribedInAniRss;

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
        FilledButton.tonalIcon(
          style: compactStyle,
          onPressed: onOpenAniRss,
          icon: MikanIcon(
            size: 17,
            color: cs.onSecondaryContainer,
            filled: isSubscribedInAniRss,
          ),
          label: Text(isSubscribedInAniRss ? '已托管' : 'Ani-RSS'),
        ),
        if (libraryEpisodeCount != null)
          InLibraryStatusPill(episodeCount: libraryEpisodeCount!),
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
            '当前首选通道为 ${cfg.channel.label}，请先在「磁力与离线入库设置」中填写地址与账号信息。',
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
    final sampleSubgroup = selected.firstOrNull?.subgroup ?? 'LoliHouse';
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
                      ? cfg.channel.label
                      : '${cfg.channel.label}（未配置）',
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
// 2. Standalone Ani-RSS Subscription Dialog (ZERO magnet search UI)
// ===========================================================================

Future<void> showAniRssSubscribeDialog(
  BuildContext context, {
  required int subjectId,
  required String animeTitle,
  required String originalTitle,
  int? libraryEpisodeCount,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _AniRssSubscribeDialog(
      subjectId: subjectId,
      animeTitle: animeTitle,
      originalTitle: originalTitle,
      libraryEpisodeCount: libraryEpisodeCount,
    ),
  );
}

class _AniRssSubscribeDialog extends StatefulWidget {
  const _AniRssSubscribeDialog({
    required this.subjectId,
    required this.animeTitle,
    required this.originalTitle,
    this.libraryEpisodeCount,
  });

  final int subjectId;
  final String animeTitle;
  final String originalTitle;
  final int? libraryEpisodeCount;

  @override
  State<_AniRssSubscribeDialog> createState() => _AniRssSubscribeDialogState();
}

class _AniRssSubscribeDialogState extends State<_AniRssSubscribeDialog> {
  final _aniRss = AniRssService.instance;

  bool _loadingGroups = false;
  String? _groupsError;
  List<AniRssSourceGroup>? _groups;
  AniRssSourceGroup? _selectedGroup;
  bool _subscribing = false;
  String? _subscribeStatus;
  bool _subscribeDone = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAniRssGroups());
  }

  Future<void> _loadAniRssGroups() async {
    await _aniRss.loadConfig();
    if (!_aniRss.config.isConfigured) {
      if (mounted) setState(() => _groups = null);
      return;
    }
    setState(() {
      _loadingGroups = true;
      _groupsError = null;
    });
    try {
      final fetched = await _aniRss.fetchMikanGroupsForSubject(
        bgmSubjectId: widget.subjectId,
        title: widget.animeTitle,
        originalTitle: widget.originalTitle,
      );
      if (!mounted) return;
      setState(() {
        _groups = fetched;
        _selectedGroup = fetched.isNotEmpty ? fetched.first : null;
        _loadingGroups = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingGroups = false;
        _groupsError = e.toString().replaceFirst('HttpException: ', '');
      });
    }
  }

  Future<void> _subscribeSelectedGroup() async {
    final group = _selectedGroup;
    if (group == null || _subscribing) return;
    HapticFeedback.lightImpact();
    setState(() {
      _subscribing = true;
      _subscribeDone = false;
      _subscribeStatus = '正在解析「${group.name}」RSS 并推送至路由器 Ani-RSS...';
    });
    try {
      await _aniRss.subscribeMikanGroup(
        group: group,
        bgmSubjectId: widget.subjectId,
      );
      if (!mounted) return;
      setState(() {
        _subscribing = false;
        _subscribeDone = true;
        _subscribeStatus = '已推送至路由器 Ani-RSS（${group.name}）';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _subscribing = false;
        _subscribeDone = false;
        _subscribeStatus =
            '推送失败：${e.toString().replaceFirst('HttpException: ', '')}';
      });
    }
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
          maxWidth: math.min(size.width * 0.86, 920),
          maxHeight: math.min(size.height * 0.84, 660),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 12, 12),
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
                                '${widget.animeTitle} · Ani-RSS 追更',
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
                    tooltip: 'Ani-RSS 连接设置',
                    icon: const Icon(Icons.tune_rounded),
                    onPressed: () async {
                      final ok = await showAniRssConfigDialog(context);
                      if (ok == true && mounted) {
                        unawaited(_loadAniRssGroups());
                      }
                    },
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
                        Expanded(flex: 6, child: _buildGroupListPane(context)),
                        VerticalDivider(
                          width: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                        Expanded(flex: 4, child: _buildSummaryPane(context)),
                      ],
                    )
                  : SingleChildScrollView(
                      child: Column(
                        children: [
                          SizedBox(
                            height: 320,
                            child: _buildGroupListPane(context),
                          ),
                          Divider(
                            height: 1,
                            color: cs.outlineVariant.withValues(alpha: 0.45),
                          ),
                          _buildSummaryPane(context),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupListPane(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (!_aniRss.config.isConfigured) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              MikanIcon(
                size: 44,
                color: cs.primary.withValues(alpha: 0.8),
                filled: true,
              ),
              const SizedBox(height: 12),
              Text(
                '尚未配置路由器 Ani-RSS',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '配置局域网地址与账号密码后，即可在此拉取蜜柑字幕组并一键推送追更',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                onPressed: () async {
                  final ok = await showAniRssConfigDialog(context);
                  if (ok == true && mounted) {
                    unawaited(_loadAniRssGroups());
                  }
                },
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: const Text('立即配置 Ani-RSS'),
              ),
            ],
          ),
        ),
      );
    }

    if (_loadingGroups) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_groupsError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '拉取蜜柑字幕组失败：$_groupsError',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: _loadAniRssGroups,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    final groups = _groups ?? const [];
    if (groups.isEmpty) {
      return Center(
        child: Text(
          '蜜柑计划与 AnimeGarden 暂未找到该番剧的字幕组 RSS',
          style: theme.textTheme.bodySmall?.copyWith(
            color: cs.onSurfaceVariant,
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: groups.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final g = groups[i];
        final selected = _selectedGroup?.rss == g.rss;
        return Material(
          color: selected
              ? cs.primaryContainer.withValues(alpha: 0.4)
              : cs.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: selected
                  ? cs.primary.withValues(alpha: 0.6)
                  : cs.outlineVariant.withValues(alpha: 0.3),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => setState(() {
              _selectedGroup = g;
              _subscribeStatus = null;
              _subscribeDone = false;
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    color: selected ? cs.primary : cs.onSurfaceVariant,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          g.name,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (g.updateDay.isNotEmpty || g.items.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            [
                              if (g.updateDay.isNotEmpty) g.updateDay,
                              if (g.items.isNotEmpty)
                                '最新 ${g.items.length} 条 · ${g.items.first.size}',
                            ].where((s) => s.isNotEmpty).join(' · '),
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
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSummaryPane(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final group = _selectedGroup;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '订阅推送预览',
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
                Text(
                  '路由器地址：${_aniRss.config.isConfigured ? _aniRss.config.normalizedBaseUrl : '未配置'}',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 6),
                Text(
                  '所选字幕组：${group?.name ?? '请在左侧选择'}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: group != null ? cs.primary : cs.onSurfaceVariant,
                    fontWeight: group != null ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
                if (group != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'RSS 来源：${group.sourceLabel}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  '提交后将由路由器 Ani-RSS 托管自动追更，按其自身设置完成下载与整理。',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (_subscribeStatus != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _subscribeDone
                    ? cs.primaryContainer.withValues(alpha: 0.5)
                    : cs.errorContainer.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _subscribeStatus!,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
          const Spacer(),
          FilledButton.icon(
            onPressed: (_subscribing || group == null)
                ? null
                : _subscribeSelectedGroup,
            icon: _subscribing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : MikanIcon(
                    size: 18,
                    color: cs.onPrimary,
                    filled: true,
                  ),
            label: Text(_subscribeDone ? '已推送至 Ani-RSS' : '一键推送追更'),
          ),
        ],
      ),
    );
  }
}

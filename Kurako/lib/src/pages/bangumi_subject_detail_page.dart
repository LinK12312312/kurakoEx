import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../rust/models.dart';
import '../services/auto_chase_service.dart';
import '../services/bangumi_discovery_service.dart';
import '../services/bangumi_mirror.dart';
import '../services/magnet_offline_settings.dart';
import '../services/scan_coordinator.dart';
import '../state/providers.dart';
import '../ui/cover_hero.dart';
import '../ui/menu_item.dart';
import '../widgets/cover_header.dart';
import '../widgets/mikan_icon.dart';
import '../widgets/subject_detail_tabs.dart';
import '../widgets/subject_resource_workbench.dart';
import '../widgets/window_caption.dart';
import 'bangumi_search_page.dart';
import 'detail_page.dart';
import 'online_subtitle_page.dart';
import 'settings_page.dart';

/// Detail page opened when tapping a poster on Home or Search.
/// Reuses [CoverHeaderHero] / [CoverRatingSection] / [CoverHeaderBody] from
/// the Library detail page so future edits to the info block stay in sync.
/// Omits the local episode list and the play FAB (left blank for now).
class BangumiSubjectDetailPage extends ConsumerStatefulWidget {
  const BangumiSubjectDetailPage({
    super.key,
    required this.item,
    this.nsfwMode = false,
    this.collections = const {},
    this.coverHeroTag,
    this.onCollectionChanged,
  });

  final DiscoveryAnimeItem item;
  final bool nsfwMode;
  final Map<int, int> collections;
  final Object? coverHeroTag;
  final void Function(int subjectId, int collectionType)? onCollectionChanged;

  @override
  ConsumerState<BangumiSubjectDetailPage> createState() =>
      _BangumiSubjectDetailPageState();
}

class _BangumiSubjectDetailPageState
    extends ConsumerState<BangumiSubjectDetailPage>
    with SingleTickerProviderStateMixin {
  final _service = BangumiDiscoveryService.instance;
  final _autoChase = AutoChaseService.instance;
  final _scrollController = ScrollController();
  final _collapsed = ValueNotifier<bool>(false);
  final _prefetchCancel = BangumiCancelToken();
  late final TabController _tabController = TabController(
    length: 3,
    vsync: this,
  );

  void _openMagnetSearch() {
    final libraryMatch = _findLibraryMatch();
    showMagnetSearchDialog(
      context,
      subjectId: widget.item.id,
      animeTitle: _displayTitle,
      originalTitle: _anime.name ?? _displayTitle,
      airDate: _anime.airDate,
      tags: _anime.tags,
      totalEps: _anime.totalEps?.toInt(),
      nsfwMode: widget.nsfwMode,
      libraryEpisodeCount: libraryMatch?.episodeCount,
      onOrganizeCompleted: () async {
        if (!mounted) return;
        await ref
            .read(scanCoordinatorProvider.notifier)
            .start(
              incremental: true,
              preferredCloudPath:
                  MagnetOfflineSettingsService.instance.config.activeTargetRootPath,
            );
      },
    );
  }

  void _openAniRssSubscribe() {
    final libraryMatch = _findLibraryMatch();
    showAniRssSubscribeDialog(
      context,
      subjectId: widget.item.id,
      animeTitle: _displayTitle,
      originalTitle: _anime.name ?? _displayTitle,
      libraryEpisodeCount: libraryMatch?.episodeCount,
      airDate: _anime.airDate,
      airWeekday: _anime.airWeekday,
      totalEps: _anime.totalEps?.toInt(),
      coverUrl: _anime.coverUrl ?? widget.item.coverUrl,
      nsfwMode: widget.nsfwMode,
      onOrganizeCompleted: () async {
        if (!mounted) return;
        await ref
            .read(scanCoordinatorProvider.notifier)
            .start(
              incremental: true,
              preferredCloudPath:
                  MagnetOfflineSettingsService.instance.config.activeTargetRootPath,
            );
      },
    );
  }

  Anime? _findLibraryMatch() {
    final list = ref.read(animeListProvider).asData?.value;
    if (list == null) return null;
    for (final a in list) {
      if (a.bangumiId?.toInt() == widget.item.id) return a;
    }
    return null;
  }

  late int _collection = widget.collections[widget.item.id] ?? 0;
  late Anime _anime =
      _service.peekSubjectDetail(widget.item.id, collection: _collection) ??
      widget.item.toPreviewAnime(collection: _collection);
  late final Map<int, int> _collections = Map.of(widget.collections);
  bool _refreshing = false;
  int _tabRefreshGen = 0;
  double _titleRevealOffset = 160;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _service.airingStatusRevision.addListener(_onAiringVerified);
    unawaited(_autoChase.load());
    unawaited(_service.loadVerifiedAiringCache());
    unawaited(
      _service.verifySubjectAiringStatus(
        widget.item.id,
        expectedEps: _anime.totalEps?.toInt() ?? widget.item.eps,
      ),
    );
    if (_service.peekSubjectDetail(widget.item.id) == null) {
      unawaited(_loadDetail(forceRefresh: false));
    }
    unawaited(
      _service.prefetchSubjectTabs(
        widget.item.id,
        cancelToken: _prefetchCancel,
      ),
    );
  }

  void _onAiringVerified() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _service.airingStatusRevision.removeListener(_onAiringVerified);
    _prefetchCancel.cancel();
    _tabController.dispose();
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _collapsed.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    _collapsed.value = _scrollController.offset > _titleRevealOffset;
  }

  Future<void> _loadDetail({
    bool showToast = false,
    bool forceRefresh = false,
  }) async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final fetched = await _service.fetchSubjectDetail(
        widget.item.id,
        collection: _collection,
        forceRefresh: forceRefresh,
        cancelToken: _prefetchCancel,
      );
      if (!mounted) return;
      setState(() {
        _anime = fetched;
        if (forceRefresh) _tabRefreshGen++;
      });
      unawaited(
        _service.verifySubjectAiringStatus(
          widget.item.id,
          expectedEps: fetched.totalEps?.toInt() ?? widget.item.eps,
          force: forceRefresh,
        ),
      );
      if (showToast) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('元数据已刷新')));
      }
    } catch (e) {
      if (!mounted) return;
      if (showToast) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('刷新失败: $e')));
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _promptLoginForCollection(int pendingType) async {
    final goLogin = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('登录 Bangumi 账号'),
        content: const Text(
          '登录后即可同步「想看 / 在看 / 看过」等追番状态，不登录也可以正常浏览海报和搜索磁力。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('暂不登录'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('去登录'),
          ),
        ],
      ),
    );
    if (goLogin != true || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const SettingsPage(active: true, embedded: false),
      ),
    );
    if (!mounted) return;
    if (await _service.hasAuthToken()) {
      await _setCollection(pendingType);
    }
  }

  Future<void> _setCollection(int type) async {
    if (!(await _service.hasAuthToken())) {
      if (!mounted) return;
      await _promptLoginForCollection(type);
      return;
    }
    try {
      await _service.updateUserCollection(widget.item.id, type);
      if (!mounted) return;
      setState(() {
        _collection = type;
        _collections[widget.item.id] = type;
        _anime = _copyAnimeWithCollection(_anime, type);
      });
      widget.onCollectionChanged?.call(widget.item.id, type);
    } on BangumiAuthRequiredException {
      if (!mounted) return;
      await _promptLoginForCollection(type);
    } catch (e) {
      if (!mounted) return;
      final clean = '$e'.replaceFirst(RegExp(r'^HttpException:\s*'), '');
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('更新收藏状态失败：$clean')));
    }
  }

  Future<void> _clearCollection() async {
    await _service.removeLocalCollectionCache(widget.item.id);
    if (!mounted) return;
    setState(() {
      _collection = 0;
      _collections.remove(widget.item.id);
      _anime = _copyAnimeWithCollection(_anime, 0);
    });
    widget.onCollectionChanged?.call(widget.item.id, 0);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已在本地取消收藏（Bangumi 网页端收藏不受影响，如需彻底取消请前往网页端）'),
        duration: Duration(seconds: 4),
      ),
    );
  }

  Anime _copyAnimeWithCollection(Anime a, int type) => Anime(
    id: a.id,
    titleRaw: a.titleRaw,
    bangumiId: a.bangumiId,
    name: a.name,
    nameCn: a.nameCn,
    summary: a.summary,
    coverUrl: a.coverUrl,
    airDate: a.airDate,
    totalEps: a.totalEps,
    rating: a.rating,
    ratingTotal: a.ratingTotal,
    ratingRank: a.ratingRank,
    ratingCounts: a.ratingCounts,
    airWeekday: a.airWeekday,
    tags: a.tags,
    tagCounts: a.tagCounts,
    hasNewFiles: a.hasNewFiles,
    collection: type,
    matchConfidence: a.matchConfidence,
    corrected: a.corrected,
    episodeCount: a.episodeCount,
    watchedCount: a.watchedCount,
    specialCount: a.specialCount,
  );

  Future<void> _openBangumi() async {
    final uri = bangumiSubjectUri(
      widget.item.id,
      mirror: BangumiMirrorService.instance.enabled,
      siteHost: BangumiMirrorService.instance.siteHost,
    );
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _openOnlineSubtitles() async {
    final list = ref.read(animeListProvider).asData?.value ??
        (await ref.read(animeListProvider.future)) ??
        const <Anime>[];
    Anime? matched;
    for (final a in list) {
      if (a.bangumiId?.toInt() == widget.item.id) {
        matched = a;
        break;
      }
    }
    if (!mounted) return;
    if (matched == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前番剧暂未入库，暂无可匹配剧集')),
      );
      return;
    }
    final eps = ref.read(episodesProvider(matched.id)).asData?.value ??
        (await ref.read(episodesProvider(matched.id).future)) ??
        const <Episode>[];
    if (!mounted) return;
    if (eps.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前番剧暂无可匹配剧集')),
      );
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OnlineSubtitlePage(anime: matched!, episodes: eps),
      ),
    );
  }

  String get _displayTitle {
    if (_anime.nameCn != null && _anime.nameCn!.isNotEmpty) {
      return _anime.nameCn!;
    }
    if (_anime.name != null && _anime.name!.isNotEmpty) return _anime.name!;
    return _anime.titleRaw;
  }

  @override
  Widget build(BuildContext context) {
    final libraryList = ref.watch(animeListProvider).asData?.value;
    Anime? libraryMatch;
    if (libraryList != null) {
      for (final a in libraryList) {
        if (a.bangumiId?.toInt() == widget.item.id) {
          libraryMatch = a;
          break;
        }
      }
    }
    final int? libraryEpisodeCount = libraryMatch?.episodeCount;

    final expandedHeight = coverHeaderExpandedHeight(
      context,
      _anime,
      hasMultiActions: true,
      hasInLibraryBadge: libraryEpisodeCount != null,
    );
    final collapsedHeight = MediaQuery.paddingOf(context).top + kToolbarHeight;
    _titleRevealOffset = (expandedHeight - collapsedHeight - 24).clamp(
      160.0,
      double.infinity,
    );

    final titleTheme = Theme.of(context);
    final titleBaseStyle =
        titleTheme.textTheme.titleMedium ?? const TextStyle(fontSize: 16);
    final titleBaseColor =
        titleBaseStyle.color ?? titleTheme.colorScheme.onSurface;
    Widget title = ValueListenableBuilder<bool>(
      valueListenable: _collapsed,
      builder: (context, collapsed, _) => Align(
        alignment: Alignment.centerLeft,
        child: AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 150),
          style: titleBaseStyle.copyWith(
            color: collapsed
                ? titleBaseColor
                : titleBaseColor.withValues(alpha: 0),
          ),
          child: Text(
            _displayTitle,
            key: const ValueKey('discovery-detail-collapsed-title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
    title = SizedBox(width: double.infinity, height: kToolbarHeight, child: title);
    if (useCustomCaption) title = WindowDragArea(child: title);

    final isAiring = isAnimeAiringOrUpcoming(
      airDate: _anime.airDate ?? widget.item.airDate,
      eps: _anime.totalEps?.toInt() ?? widget.item.eps,
      endDate: widget.item.endDate,
      subjectId: widget.item.id,
    );
    final isSubscribedAny =
        _autoChase.findBySubject(
          subjectId: widget.item.id,
          title: _displayTitle,
        ) !=
        null;
    final showChaseInHero = isAiring || isSubscribedAny;

    final heroControl = ListenableBuilder(
      listenable: _autoChase,
      builder: (context, _) {
        final isSubscribedInAniRss =
            _autoChase.findBySubject(
              subjectId: widget.item.id,
              title: _displayTitle,
            ) !=
            null;
        return SubjectResourceHeroActions(
          collectionButton: _DiscoveryCollectionButton(
            current: _collection,
            onChanged: _setCollection,
            onClear: _clearCollection,
          ),
          onOpenMagnetSearch: _openMagnetSearch,
          onOpenAniRss: _openAniRssSubscribe,
          libraryEpisodeCount: libraryEpisodeCount,
          onOpenLibraryDetail: libraryMatch == null
              ? null
              : () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => DetailPage(
                      animeId: libraryMatch!.id,
                      initialAnime: libraryMatch,
                    ),
                  ),
                ),
          isSubscribedInAniRss: isSubscribedInAniRss,
          showAniRssButton: isAiring || isSubscribedInAniRss,
        );
      },
    );

    return Scaffold(
      body: NestedScrollView(
        controller: _scrollController,
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          SliverOverlapAbsorber(
            handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            sliver: SliverAppBar(
              pinned: true,
              stretch: false,
              expandedHeight: expandedHeight + kDetailTabBarHeight,
              automaticallyImplyLeading: false,
              scrolledUnderElevation: 0,
              backgroundColor: Theme.of(context).colorScheme.surface,
              surfaceTintColor: Colors.transparent,
              leading: IconButton(
                tooltip: '返回',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              titleSpacing: 0,
              title: title,
              actions: [
                IconButton(
                  tooltip: '在线搜索字幕',
                  icon: const Icon(Icons.subtitles_outlined),
                  onPressed: _openOnlineSubtitles,
                ),
                IconButton(
                  tooltip: '打开 Bangumi 主页',
                  icon: const Icon(Icons.open_in_new),
                  onPressed: _openBangumi,
                ),
                if (_refreshing)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else
                  IconButton(
                    tooltip: '刷新 Bangumi 数据',
                    icon: const Icon(Icons.cloud_sync_outlined),
                    onPressed: () =>
                        _loadDetail(showToast: true, forceRefresh: true),
                  ),
                if (!showChaseInHero)
                  PopupMenuButton<String>(
                    tooltip: '更多操作',
                    icon: const Icon(Icons.more_vert),
                    onSelected: (value) {
                      if (value == 'force_chase') {
                        _openAniRssSubscribe();
                      }
                    },
                    itemBuilder: (ctx) => [
                      PopupMenuItem<String>(
                        value: 'force_chase',
                        child: Row(
                          children: [
                            MikanIcon(
                              size: 18,
                              color: Theme.of(ctx).colorScheme.primary,
                              filled: true,
                            ),
                            const SizedBox(width: 10),
                            const Text('强制开启自动追番（已完结）'),
                          ],
                        ),
                      ),
                    ],
                  ),
                if (useCustomCaption) ...[
                  const SizedBox(width: 4),
                  const WindowButtons(),
                ],
              ],
              bottom: DetailSectionTabBar(controller: _tabController),
              flexibleSpace: DetailFlexibleSpace(
                heroHeight: expandedHeight + MediaQuery.paddingOf(context).top,
                background: CoverHeroDetailBoundary(
                  top: MediaQuery.paddingOf(context).top + kToolbarHeight,
                  child: CoverHeaderHero(
                    anime: _anime,
                    heroTag:
                        widget.coverHeroTag ??
                        'discovery-cover-${widget.item.id}',
                    topInset:
                        MediaQuery.paddingOf(context).top + kToolbarHeight,
                    layoutHeight:
                        expandedHeight + MediaQuery.paddingOf(context).top,
                    collectionControl: heroControl,
                    placeControlBelowCoverOnNarrow: true,
                  ),
                ),
              ),
            ),
          ),
        ],
        body: TabBarView(
          controller: _tabController,
          children: [
            DetailTabScrollView(
              storageKey: 'discovery-${widget.item.id}-overview',
              slivers: [
                if (!coverHeaderShowsInlineRating(context))
                  SliverToBoxAdapter(child: CoverRatingSection(anime: _anime)),
                SliverToBoxAdapter(
                  child: CoverHeaderBody(
                    anime: _anime,
                    onTagTap: (tag) {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => BangumiSearchPage(
                            collections: _collections,
                            nsfwOnly: widget.nsfwMode,
                            initialTag: tag,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
            SubjectCharactersPanel(
              storageKey: 'discovery-${widget.item.id}-characters',
              subjectId: widget.item.id,
              nsfwMode: widget.nsfwMode,
              collections: _collections,
              refreshGeneration: _tabRefreshGen,
              onCollectionChanged: (id, type) {
                setState(() {
                  if (type == 0) {
                    _collections.remove(id);
                  } else {
                    _collections[id] = type;
                  }
                });
                widget.onCollectionChanged?.call(id, type);
              },
            ),
            SubjectRelationsPanel(
              storageKey: 'discovery-${widget.item.id}-relations',
              subjectId: widget.item.id,
              nsfwMode: widget.nsfwMode,
              collections: _collections,
              refreshGeneration: _tabRefreshGen,
              onCollectionChanged: (id, type) {
                setState(() {
                  if (type == 0) {
                    _collections.remove(id);
                  } else {
                    _collections[id] = type;
                  }
                });
                widget.onCollectionChanged?.call(id, type);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _DiscoveryCollectionButton extends StatelessWidget {
  const _DiscoveryCollectionButton({
    required this.current,
    required this.onChanged,
    required this.onClear,
  });

  final int current;
  final void Function(int) onChanged;
  final VoidCallback onClear;

  static const _items = {
    1: ('想看', Icons.visibility_outlined),
    3: ('在看', Icons.play_circle_outline),
    2: ('看过', Icons.check_circle_outline),
    4: ('搁置', Icons.pause_circle_outline),
    5: ('抛弃', Icons.cancel_outlined),
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isCollected = _items.containsKey(current);
    final selected = _items[current];
    return MenuAnchor(
      consumeOutsideTap: true,
      crossAxisUnconstrained: false,
      menuChildren: [
        for (final entry in _items.entries)
          MenuItemButton(
            style: kurakoMenuItemStyle(context),
            onPressed: current == entry.key ? null : () => onChanged(entry.key),
            leadingIcon: Icon(
              entry.value.$2,
              color: current == entry.key ? theme.colorScheme.primary : null,
            ),
            trailingIcon: current == entry.key
                ? Icon(Icons.check, color: theme.colorScheme.primary)
                : null,
            child: Text(
              entry.value.$1,
              style: current == entry.key
                  ? TextStyle(color: theme.colorScheme.primary)
                  : null,
            ),
          ),
        if (isCollected) ...[
          const Divider(),
          MenuItemButton(
            style: kurakoMenuItemStyle(context),
            onPressed: onClear,
            leadingIcon: const Icon(Icons.bookmark_remove_outlined),
            child: const Text('取消收藏（仅本地）'),
          ),
        ],
      ],
      builder: (context, controller, _) => FilledButton.tonalIcon(
        onPressed: () {
          if (controller.isOpen) {
            controller.close();
          } else {
            controller.open();
          }
        },
        icon: Icon(selected?.$2 ?? Icons.bookmark_add_outlined, size: 18),
        label: Text(selected?.$1 ?? '追番'),
      ),
    );
  }
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../pages/bangumi_search_page.dart';
import '../pages/bangumi_subject_detail_page.dart';
import '../services/bangumi_discovery_service.dart';
import '../services/bangumi_mirror.dart';
import '../services/cover_repository.dart';
import '../ui/responsive_spacing.dart';
import 'cover_image.dart';

/// Keep-alive tab body wrapper for `NestedScrollView` + `TabBarView`.
/// Injects the outer `SliverOverlapAbsorber` offset so pinned headers never
/// overlap the tab's content, while preserving scroll position across swipes.
class DetailTabScrollView extends StatefulWidget {
  const DetailTabScrollView({
    super.key,
    required this.storageKey,
    required this.slivers,
  });

  final String storageKey;
  final List<Widget> slivers;

  @override
  State<DetailTabScrollView> createState() => _DetailTabScrollViewState();
}

/// Suppresses leading-edge overscroll stretch on inner `NestedScrollView`
/// tab scrollables so pulling down stretches only the outer view.
class _SuppressLeadingOverscroll extends StatelessWidget {
  const _SuppressLeadingOverscroll({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return NotificationListener<OverscrollIndicatorNotification>(
      onNotification: (notification) {
        if (notification.leading) {
          notification.disallowIndicator();
        }
        return false;
      },
      child: child,
    );
  }
}

class _DetailTabScrollViewState extends State<DetailTabScrollView>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final pad = MediaQuery.paddingOf(context);
    return RepaintBoundary(
      child: _SuppressLeadingOverscroll(
        child: CustomScrollView(
          key: PageStorageKey<String>(widget.storageKey),
          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
          slivers: [
            SliverOverlapInjector(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            ),
            SliverPadding(
              padding: EdgeInsets.only(left: pad.left, right: pad.right),
              sliver: SliverMainAxisGroup(slivers: widget.slivers),
            ),
            SliverToBoxAdapter(child: SizedBox(height: 112 + pad.bottom)),
          ],
        ),
      ),
    );
  }
}

/// Height of [DetailSectionTabBar] when pinned inside `SliverAppBar.bottom`.
const double kDetailTabBarHeight = 46.0;

/// Lightweight swipe-synced tab bar rendered right below [CoverHeaderHero] in
/// both Home/Search detail and Library detail pages (`概览` / `角色` / `关联`).
class DetailSectionTabBar extends StatelessWidget
    implements PreferredSizeWidget {
  const DetailSectionTabBar({
    super.key,
    required this.controller,
    this.tabs = defaultTabs,
  });

  final TabController controller;
  final List<String> tabs;

  static const defaultTabs = ['概览', '角色', '关联'];

  @override
  Size get preferredSize => const Size.fromHeight(kDetailTabBarHeight);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final inset = adaptiveContentInset(context);

    return ColoredBox(
      color: scheme.surface,
      child: SizedBox(
        height: kDetailTabBarHeight,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Expanded(
              child: TabBar(
                controller: controller,
                isScrollable: true,
                tabAlignment: TabAlignment.center,
                dividerColor: Colors.transparent,
                splashBorderRadius: BorderRadius.circular(8),
                labelColor: scheme.primary,
                unselectedLabelColor: scheme.onSurfaceVariant,
                labelPadding: const EdgeInsets.symmetric(horizontal: 20),
                labelStyle: (theme.textTheme.titleSmall ??
                        const TextStyle(fontSize: 14))
                    .copyWith(fontWeight: FontWeight.w600),
                unselectedLabelStyle: (theme.textTheme.titleSmall ??
                        const TextStyle(fontSize: 14))
                    .copyWith(fontWeight: FontWeight.w500),
                indicatorSize: TabBarIndicatorSize.label,
                indicatorWeight: 2.5,
                indicator: UnderlineTabIndicator(
                  borderRadius: BorderRadius.circular(2),
                  borderSide: BorderSide(color: scheme.primary, width: 2.5),
                  insets: const EdgeInsets.symmetric(horizontal: 4),
                ),
                tabs: [for (final label in tabs) Tab(text: label)],
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: inset),
              child: Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.30),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Fast long-press wrapper (280ms vs Flutter's default 500ms).
class _FastLongPressRegion extends StatelessWidget {
  const _FastLongPressRegion({
    required this.onLongPress,
    required this.child,
  });

  final VoidCallback onLongPress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: <Type, GestureRecognizerFactory>{
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(
                duration: const Duration(milliseconds: 280),
              ),
              (instance) {
                instance.onLongPress = () {
                  HapticFeedback.lightImpact();
                  onLongPress();
                };
              },
            ),
      },
      child: child,
    );
  }
}

/// Lazy-loaded, RAM+disk cached, sliver-virtualized Characters tab view.
/// Renders its own `CustomScrollView` + `SliverList.builder` so large casts
/// (50–100+ characters) only build/decode visible rows instead of stalling
/// horizontal TabBarView swipes or vertical scroll frames.
class SubjectCharactersPanel extends StatefulWidget {
  const SubjectCharactersPanel({
    super.key,
    required this.subjectId,
    this.storageKey,
    this.nsfwMode = false,
    this.collections = const {},
    this.onCollectionChanged,
    this.refreshGeneration = 0,
  });

  final int subjectId;
  final String? storageKey;
  final bool nsfwMode;
  final Map<int, int> collections;
  final void Function(int subjectId, int collectionType)? onCollectionChanged;
  final int refreshGeneration;

  @override
  State<SubjectCharactersPanel> createState() => _SubjectCharactersPanelState();
}

String _friendlyTabError(Object error) {
  final msg = error.toString();
  if (error is TimeoutException || msg.contains('TimeoutException')) {
    return 'Bangumi 响应超时，请点击重试';
  }
  if (msg.contains('SocketException') || msg.contains('HandshakeException')) {
    return '网络连接异常，请检查网络后重试';
  }
  return msg;
}

class _SubjectCharactersPanelState extends State<SubjectCharactersPanel>
    with AutomaticKeepAliveClientMixin {
  final _service = BangumiDiscoveryService.instance;
  BangumiCancelToken _cancelToken = BangumiCancelToken();
  List<BangumiCharacterItem>? _items;
  bool _loading = false;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _items = _service.peekSubjectCharacters(widget.subjectId);
    if (_items == null) {
      unawaited(_load(forceRefresh: false));
    }
  }

  @override
  void didUpdateWidget(SubjectCharactersPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.subjectId != widget.subjectId) {
      _cancelToken.cancel();
      _cancelToken = BangumiCancelToken();
      _items = _service.peekSubjectCharacters(widget.subjectId);
      _error = null;
      if (_items == null) unawaited(_load(forceRefresh: false));
    } else if (oldWidget.refreshGeneration != widget.refreshGeneration) {
      unawaited(_load(forceRefresh: true));
    }
  }

  @override
  void dispose() {
    _cancelToken.cancel();
    super.dispose();
  }

  Future<void> _load({required bool forceRefresh}) async {
    if (!forceRefresh && _loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final fetched = await _service.fetchSubjectCharacters(
        widget.subjectId,
        forceRefresh: forceRefresh,
        cancelToken: _cancelToken,
      );
      if (!mounted) return;
      setState(() {
        _items = fetched;
        _loading = false;
      });
      CoverRepository.instance.warmLibrary(
        fetched.take(24).map((e) => e.avatarUrl),
        BangumiMirrorService.instance,
      );
    } on BangumiCancelledException {
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _friendlyTabError(e);
      });
    }
  }

  void _copy(String text) {
    if (text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已复制「$text」'),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  void _openCharacterDialog(BangumiCharacterItem item) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => _CharacterDetailDialog(
        character: item,
        nsfwMode: widget.nsfwMode,
        collections: widget.collections,
        onCollectionChanged: widget.onCollectionChanged,
        parentContext: context,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final pad = MediaQuery.paddingOf(context);
    final inset = adaptiveContentInset(context);
    final viewportWidth = MediaQuery.sizeOf(context).width - pad.left - pad.right - inset * 2;
    final cols = viewportWidth >= 560 ? 3 : 2;
    const spacing = 12.0;
    final items = _items;

    Widget bodySliver;
    if (_loading && items == null) {
      bodySliver = const SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 48),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    } else if (_error != null && items == null) {
      bodySliver = SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Text(
                '加载角色失败：$_error',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: () => _load(forceRefresh: true),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    } else if (items == null || items.isEmpty) {
      bodySliver = SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 48),
          child: Center(
            child: Text(
              '暂无角色信息',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );
    } else {
      final rowCount = (items.length + cols - 1) ~/ cols;
      bodySliver = SliverPadding(
        padding: EdgeInsets.fromLTRB(inset, 12, inset, 16),
        sliver: SliverList.builder(
          itemCount: rowCount,
          itemBuilder: (context, r) => RepaintBoundary(
            child: Padding(
              padding: EdgeInsets.only(top: r > 0 ? 12 : 0),
              child: Row(
                children: [
                  for (var c = 0; c < cols; c++) ...[
                    if (c > 0) const SizedBox(width: spacing),
                    Expanded(
                      child: r * cols + c < items.length
                          ? _CharacterCard(
                              item: items[r * cols + c],
                              onTap: () =>
                                  _openCharacterDialog(items[r * cols + c]),
                              onLongPress: () =>
                                  _copy(items[r * cols + c].name),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    return RepaintBoundary(
      child: _SuppressLeadingOverscroll(
        child: CustomScrollView(
          key: PageStorageKey<String>(
            widget.storageKey ?? 'characters-${widget.subjectId}',
          ),
          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
          slivers: [
            SliverOverlapInjector(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            ),
            SliverPadding(
              padding: EdgeInsets.only(left: pad.left, right: pad.right),
              sliver: bodySliver,
            ),
            SliverToBoxAdapter(child: SizedBox(height: 112 + pad.bottom)),
          ],
        ),
      ),
    );
  }
}

class _CharacterCard extends StatelessWidget {
  const _CharacterCard({
    required this.item,
    required this.onTap,
    required this.onLongPress,
  });

  final BangumiCharacterItem item;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isMain = item.relation == '主角';
    return _FastLongPressRegion(
      onLongPress: onLongPress,
      child: Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                // 3:4 portrait ratio (60 x 80), top-aligned so character faces
                // are framed rather than cropped to torsos.
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: 60,
                    height: 80,
                    child: item.avatarUrl.isNotEmpty
                        ? CoverImage(
                            url: item.avatarUrl,
                            fit: BoxFit.cover,
                            alignment: Alignment.topCenter,
                            cacheWidth: 160,
                            fadeIn: false,
                          )
                        : ColoredBox(
                            color: scheme.surfaceContainerHighest,
                            child: Icon(
                              Icons.person_outline,
                              size: 26,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 80,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              item.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                height: 1.25,
                              ),
                            ),
                            if (item.actorName.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                'CV: ${item.actorName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (item.relation.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: isMain
                                  ? scheme.primaryContainer.withValues(
                                      alpha: 0.75,
                                    )
                                  : scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              item.relation,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: isMain
                                    ? scheme.onPrimaryContainer
                                    : scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Wide tablet-adapted Character Profile modal (without comments/吐槽),
/// featuring full portrait + zoomable original viewer, basic & extended
/// infobox fields, tap-to-reveal `[mask]` spoilers, aliases, and featured works.
class _CharacterDetailDialog extends StatefulWidget {
  const _CharacterDetailDialog({
    required this.character,
    required this.nsfwMode,
    required this.collections,
    required this.parentContext,
    this.onCollectionChanged,
  });

  final BangumiCharacterItem character;
  final bool nsfwMode;
  final Map<int, int> collections;
  final BuildContext parentContext;
  final void Function(int subjectId, int collectionType)? onCollectionChanged;

  @override
  State<_CharacterDetailDialog> createState() => _CharacterDetailDialogState();
}

class _CharacterDetailDialogState extends State<_CharacterDetailDialog> {
  final _service = BangumiDiscoveryService.instance;
  final _cancelToken = BangumiCancelToken();
  BangumiCharacterDetail? _detail;
  List<BangumiCharacterSubjectItem>? _subjects;
  bool _loadingDetail = false;
  bool _loadingSubjects = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _detail = _service.peekCharacterDetail(widget.character.id);
    _subjects = _service.peekCharacterSubjects(widget.character.id);
    if (_detail == null) {
      unawaited(_loadDetail());
    }
    if (_subjects == null) {
      unawaited(_loadSubjects());
    }
  }

  @override
  void dispose() {
    _cancelToken.cancel();
    super.dispose();
  }

  Future<void> _loadDetail() async {
    setState(() {
      _loadingDetail = true;
      _error = null;
    });
    try {
      final fetched = await _service.fetchCharacterDetail(
        widget.character.id,
        cancelToken: _cancelToken,
      );
      if (!mounted) return;
      setState(() {
        _detail = fetched;
        _loadingDetail = false;
      });
    } on BangumiCancelledException {
      if (!mounted) return;
      setState(() => _loadingDetail = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingDetail = false;
        _error = _friendlyTabError(e);
      });
    }
  }

  Future<void> _loadSubjects() async {
    setState(() => _loadingSubjects = true);
    try {
      final fetched = await _service.fetchCharacterSubjects(
        widget.character.id,
        cancelToken: _cancelToken,
      );
      if (!mounted) return;
      setState(() {
        _subjects = fetched;
        _loadingSubjects = false;
      });
      CoverRepository.instance.warmLibrary(
        fetched.take(12).map((e) => e.coverUrl),
        BangumiMirrorService.instance,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingSubjects = false);
    }
  }

  void _copy(String text) {
    if (text.isEmpty) return;
    HapticFeedback.lightImpact();
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(widget.parentContext)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已复制「$text」'),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  void _openFullImage(String imageUrl, String title) {
    if (imageUrl.isEmpty) return;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (ctx) => Dialog.fullscreen(
        backgroundColor: Colors.black87,
        child: Stack(
          children: [
            Center(
              child: InteractiveViewer(
                minScale: 0.7,
                maxScale: 4.0,
                child: CoverImage(
                  url: imageUrl,
                  fit: BoxFit.contain,
                  fadeIn: true,
                ),
              ),
            ),
            Positioned(
              top: MediaQuery.paddingOf(ctx).top + 12,
              left: 16,
              right: 16,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width >= 720;

    final detail = _detail;
    final displayName = detail?.displayName.isNotEmpty == true
        ? detail!.displayName
        : widget.character.name;
    final originalName = detail?.name.isNotEmpty == true
        ? detail!.name
        : widget.character.name;
    final portraitUrl = detail?.largeImageUrl.isNotEmpty == true
        ? detail!.largeImageUrl
        : (widget.character.largeImageUrl.isNotEmpty
              ? widget.character.largeImageUrl
              : widget.character.avatarUrl);
    final summary = detail?.summary.isNotEmpty == true
        ? detail!.summary
        : widget.character.summary;

    final dialogWidth = isWide
        ? math.min(size.width * 0.80, 920.0)
        : math.min(size.width * 0.94, 520.0);
    final dialogMaxHeight = math.min(size.height * 0.86, 720.0);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      backgroundColor: scheme.surface,
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: dialogWidth,
          maxHeight: dialogMaxHeight,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Title bar
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 16, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: GestureDetector(
                                onTap: () => _copy(displayName),
                                child: Text(
                                  displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                            if (widget.character.relation.isNotEmpty) ...[
                              const SizedBox(width: 10),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: widget.character.relation == '主角'
                                      ? scheme.primaryContainer
                                      : scheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  widget.character.relation,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: widget.character.relation == '主角'
                                        ? scheme.onPrimaryContainer
                                        : scheme.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (originalName.isNotEmpty &&
                            originalName != displayName) ...[
                          const SizedBox(height: 2),
                          GestureDetector(
                            onTap: () => _copy(originalName),
                            child: Text(
                              originalName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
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
            Divider(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.45),
            ),
            // Main body
            Flexible(
              child: isWide
                  ? _buildWideLayout(
                      context,
                      portraitUrl: portraitUrl,
                      displayName: displayName,
                      summary: summary,
                    )
                  : _buildNarrowLayout(
                      context,
                      portraitUrl: portraitUrl,
                      displayName: displayName,
                      summary: summary,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWideLayout(
    BuildContext context, {
    required String portraitUrl,
    required String displayName,
    required String summary,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 248,
            child: _buildPortraitPanel(
              context,
              portraitUrl: portraitUrl,
              displayName: displayName,
              tall: true,
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: SingleChildScrollView(
              child: _buildInfoColumn(context, summary: summary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNarrowLayout(
    BuildContext context, {
    required String portraitUrl,
    required String displayName,
    required String summary,
  }) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: SizedBox(
              width: 220,
              child: _buildPortraitPanel(
                context,
                portraitUrl: portraitUrl,
                displayName: displayName,
                tall: false,
              ),
            ),
          ),
          const SizedBox(height: 16),
          _buildInfoColumn(context, summary: summary),
        ],
      ),
    );
  }

  Widget _buildPortraitPanel(
    BuildContext context, {
    required String portraitUrl,
    required String displayName,
    required bool tall,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: portraitUrl.isEmpty
            ? null
            : () => _openFullImage(portraitUrl, displayName),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: double.infinity,
              height: tall ? 380 : 280,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: portraitUrl.isNotEmpty
                    ? CoverImage(
                        url: portraitUrl,
                        fit: BoxFit.contain,
                        cacheWidth: 600,
                        fadeIn: true,
                      )
                    : Icon(
                        Icons.person_outline,
                        size: 64,
                        color: scheme.onSurfaceVariant,
                      ),
              ),
            ),
            if (portraitUrl.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.zoom_in_rounded,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '查看原图',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoColumn(BuildContext context, {required String summary}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final detail = _detail;

    // Combine core basic fields + all extra infobox fields cleanly.
    final infoItems = <(String, String)>[
      if (detail != null && detail.gender.isNotEmpty) ('性别', detail.gender),
      if (detail != null && detail.birthday.isNotEmpty) ('生日', detail.birthday),
      if (detail != null && detail.bloodType.isNotEmpty)
        ('血型', detail.bloodType),
      if (detail != null) ...detail.facts,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // CV pill card: tap to search this CV's anime (heat sort), long-press to copy CV name
        if (widget.character.actorName.isNotEmpty) ...[
          _FastLongPressRegion(
            onLongPress: () => _copy(widget.character.actorName),
            child: Material(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () {
                  final cvName = widget.character.actorName;
                  final cvId = widget.character.actorId;
                  Navigator.of(context).pop();
                  Navigator.of(widget.parentContext).push(
                    MaterialPageRoute<void>(
                      builder: (_) => BangumiSearchPage(
                        collections: widget.collections,
                        nsfwOnly: widget.nsfwMode,
                        initialPersonId: cvId > 0 ? cvId : null,
                        initialPersonName: cvName,
                        persistInitialTag: false,
                      ),
                    ),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      if (widget.character.actorAvatarUrl.isNotEmpty) ...[
                        ClipOval(
                          child: SizedBox(
                            width: 34,
                            height: 34,
                            child: CoverImage(
                              url: widget.character.actorAvatarUrl,
                              fit: BoxFit.cover,
                              alignment: Alignment.topCenter,
                              cacheWidth: 100,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ] else ...[
                        Icon(
                          Icons.mic_none_rounded,
                          size: 20,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '配音 (CV)',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              widget.character.actorName,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],

        // Basic & extended infobox grid
        if (_loadingDetail && detail == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (_error != null && detail == null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '加载详细资料失败',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ),
                TextButton(onPressed: _loadDetail, child: const Text('重试')),
              ],
            ),
          ),

        if (infoItems.isNotEmpty) ...[
          _SectionLabel(title: '基本资料', color: scheme.primary),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final cols = constraints.maxWidth >= 420 ? 3 : 2;
                const spacing = 12.0;
                final cellWidth =
                    (constraints.maxWidth - spacing * (cols - 1)) / cols;
                return Wrap(
                  spacing: spacing,
                  runSpacing: 10,
                  children: [
                    for (final item in infoItems)
                      SizedBox(
                        width: item.$2.length > 18
                            ? constraints.maxWidth
                            : cellWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              item.$1,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.$2,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 14),
        ],

        // Character summary with tap-to-reveal [mask]...[/mask] spoilers
        if (summary.isNotEmpty) ...[
          _SectionLabel(title: '人物简介', color: scheme.primary),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
            ),
            child: _SpoilerRichText(
              text: summary,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
            ),
          ),
          const SizedBox(height: 14),
        ],

        // Aliases
        if (detail != null && detail.aliases.isNotEmpty) ...[
          _SectionLabel(title: '别名', color: scheme.primary),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final alias in detail.aliases)
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _copy(alias.$2),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Text.rich(
                        TextSpan(
                          style: theme.textTheme.bodySmall,
                          children: [
                            if (alias.$1.isNotEmpty)
                              TextSpan(
                                text: '${alias.$1}: ',
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            TextSpan(
                              text: alias.$2,
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // Featured works (/v0/characters/{id}/subjects)
        if (_loadingSubjects && _subjects == null) ...[
          _SectionLabel(title: '登场作品', color: scheme.primary),
          const SizedBox(height: 8),
          const SizedBox(
            height: 76,
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
        ] else if (_subjects != null && _subjects!.isNotEmpty) ...[
          _SectionLabel(
            title: '登场作品 (${_subjects!.length})',
            color: scheme.primary,
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 86,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _subjects!.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final subj = _subjects![index];
                return SizedBox(
                  width: 220,
                  child: Material(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () {
                        if (subj.isAnime) {
                          Navigator.of(context).pop();
                          Navigator.of(widget.parentContext).push(
                            MaterialPageRoute<void>(
                              builder: (_) => BangumiSubjectDetailPage(
                                item: subj.toDiscoveryItem(),
                                nsfwMode: widget.nsfwMode,
                                collections: widget.collections,
                                onCollectionChanged: widget.onCollectionChanged,
                              ),
                            ),
                          );
                        } else {
                          _copy(subj.displayTitle);
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: SizedBox(
                                width: 52,
                                height: 70,
                                child: subj.coverUrl.isNotEmpty
                                    ? CoverImage(
                                        url: subj.coverUrl,
                                        fit: BoxFit.cover,
                                        cacheWidth: 160,
                                        fadeIn: true,
                                      )
                                    : ColoredBox(
                                        color: scheme.surfaceContainerHighest,
                                        child: Icon(
                                          Icons.movie_outlined,
                                          size: 20,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    subj.displayTitle,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      height: 1.25,
                                    ),
                                  ),
                                  Row(
                                    children: [
                                      Text(
                                        [
                                          subj.typeLabel,
                                          if (subj.staff.isNotEmpty) subj.staff,
                                        ].join(' · '),
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: subj.isAnime
                                                  ? scheme.primary
                                                  : scheme.onSurfaceVariant,
                                              fontWeight: FontWeight.w500,
                                            ),
                                      ),
                                      const Spacer(),
                                      Icon(
                                        subj.isAnime
                                            ? Icons.chevron_right
                                            : Icons.content_copy_rounded,
                                        size: subj.isAnime ? 15 : 13,
                                        color: scheme.onSurfaceVariant
                                            .withValues(alpha: 0.7),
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
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.title, required this.color});

  final String title;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: color,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

/// Renders Bangumi text containing `[mask]...[/mask]` spoiler tags as
/// tap-to-reveal black spoiler blocks (hidden by default).
class _SpoilerRichText extends StatelessWidget {
  const _SpoilerRichText({required this.text, this.style});

  final String text;
  final TextStyle? style;

  static final _maskRegex = RegExp(
    r'\[mask\](.*?)\[/mask\]',
    dotAll: true,
    caseSensitive: false,
  );

  static String _stripMinorBbcode(String input) {
    return input
        .replaceAll(RegExp(r'\[/?(b|i|u|s)\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\[url=[^\]]*\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\[/url\]', caseSensitive: false), '');
  }

  @override
  Widget build(BuildContext context) {
    final cleaned = _stripMinorBbcode(text);
    final matches = _maskRegex.allMatches(cleaned).toList();
    if (matches.isEmpty) {
      return Text(cleaned, style: style);
    }

    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final m in matches) {
      if (m.start > cursor) {
        spans.add(TextSpan(text: cleaned.substring(cursor, m.start)));
      }
      final secret = (m.group(1) ?? '').trim();
      if (secret.isNotEmpty) {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: _TapToRevealSpoiler(text: secret, style: style),
          ),
        );
      }
      cursor = m.end;
    }
    if (cursor < cleaned.length) {
      spans.add(TextSpan(text: cleaned.substring(cursor)));
    }

    return Text.rich(TextSpan(style: style, children: spans));
  }
}

class _TapToRevealSpoiler extends StatefulWidget {
  const _TapToRevealSpoiler({required this.text, this.style});

  final String text;
  final TextStyle? style;

  @override
  State<_TapToRevealSpoiler> createState() => _TapToRevealSpoilerState();
}

class _TapToRevealSpoilerState extends State<_TapToRevealSpoiler> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = _revealed
        ? scheme.primaryContainer.withValues(alpha: 0.45)
        : scheme.onSurface;
    final fg = _revealed ? scheme.onSurface : Colors.transparent;
    return GestureDetector(
      onTap: () => setState(() => _revealed = !_revealed),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        margin: const EdgeInsets.symmetric(horizontal: 1),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(4),
        ),
        child: AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 180),
          style: (widget.style ?? const TextStyle()).copyWith(color: fg),
          child: Text(widget.text),
        ),
      ),
    );
  }
}

/// Lazy-loaded, RAM+disk cached, sliver-virtualized Relations tab view.
/// Defaults to showing all relations (`全部关联` on the left, `仅看动画` on the right).
/// Tapping anime relations navigates to their detail page; tapping non-anime
/// relations copies their title with a `已复制「xxx」` prompt.
class SubjectRelationsPanel extends StatefulWidget {
  const SubjectRelationsPanel({
    super.key,
    required this.subjectId,
    this.storageKey,
    this.nsfwMode = false,
    this.collections = const {},
    this.onCollectionChanged,
    this.refreshGeneration = 0,
  });

  final int subjectId;
  final String? storageKey;
  final bool nsfwMode;
  final Map<int, int> collections;
  final void Function(int subjectId, int collectionType)? onCollectionChanged;
  final int refreshGeneration;

  @override
  State<SubjectRelationsPanel> createState() => _SubjectRelationsPanelState();
}

class _SubjectRelationsPanelState extends State<SubjectRelationsPanel>
    with AutomaticKeepAliveClientMixin {
  final _service = BangumiDiscoveryService.instance;
  BangumiCancelToken _cancelToken = BangumiCancelToken();
  List<BangumiRelationItem>? _items;
  bool _loading = false;
  String? _error;
  bool _animeOnly = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _items = _service.peekSubjectRelations(widget.subjectId);
    if (_items == null) {
      unawaited(_load(forceRefresh: false));
    }
  }

  @override
  void didUpdateWidget(SubjectRelationsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.subjectId != widget.subjectId) {
      _cancelToken.cancel();
      _cancelToken = BangumiCancelToken();
      _items = _service.peekSubjectRelations(widget.subjectId);
      _error = null;
      _animeOnly = false;
      if (_items == null) unawaited(_load(forceRefresh: false));
    } else if (oldWidget.refreshGeneration != widget.refreshGeneration) {
      unawaited(_load(forceRefresh: true));
    }
  }

  @override
  void dispose() {
    _cancelToken.cancel();
    super.dispose();
  }

  Future<void> _load({required bool forceRefresh}) async {
    if (!forceRefresh && _loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final fetched = await _service.fetchSubjectRelations(
        widget.subjectId,
        forceRefresh: forceRefresh,
        cancelToken: _cancelToken,
      );
      if (!mounted) return;
      setState(() {
        _items = fetched;
        if (!fetched.any((e) => e.isAnime)) {
          _animeOnly = false;
        }
        _loading = false;
      });
      CoverRepository.instance.warmLibrary(
        fetched.take(20).map((e) => e.coverUrl),
        BangumiMirrorService.instance,
      );
    } on BangumiCancelledException {
      if (!mounted) return;
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _friendlyTabError(e);
      });
    }
  }

  void _copyRelationTitle(String title) {
    if (title.isEmpty) return;
    HapticFeedback.lightImpact();
    Clipboard.setData(ClipboardData(text: title));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已复制「$title」'),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final pad = MediaQuery.paddingOf(context);
    final inset = adaptiveContentInset(context);
    final viewportWidth = MediaQuery.sizeOf(context).width - pad.left - pad.right - inset * 2;
    final cols = viewportWidth >= 960
        ? 3
        : (viewportWidth >= 560 ? 2 : 1);
    const spacing = 12.0;
    final items = _items;

    final slivers = <Widget>[];
    if (_loading && items == null) {
      slivers.add(
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: CircularProgressIndicator()),
          ),
        ),
      );
    } else if (_error != null && items == null) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                Text(
                  '加载关联作品失败：$_error',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                FilledButton.tonalIcon(
                  onPressed: () => _load(forceRefresh: true),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      );
    } else if (items == null || items.isEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 48),
            child: Center(
              child: Text(
                '暂无关联作品',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      );
    } else {
      final animeCount = items.where((e) => e.isAnime).length;
      final visible = _animeOnly
          ? items.where((e) => e.isAnime).toList()
          : items;
      final rowCount = (visible.length + cols - 1) ~/ cols;

      if (animeCount > 0 && animeCount < items.length) {
        slivers.add(
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
              child: Row(
                children: [
                  ChoiceChip(
                    label: Text('全部关联 (${items.length})'),
                    selected: !_animeOnly,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _animeOnly = false),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text('仅看动画 ($animeCount)'),
                    selected: _animeOnly,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _animeOnly = true),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      slivers.add(
        SliverPadding(
          padding: EdgeInsets.fromLTRB(inset, 12, inset, 16),
          sliver: SliverList.builder(
            itemCount: rowCount,
            itemBuilder: (context, r) => RepaintBoundary(
              child: Padding(
                padding: EdgeInsets.only(top: r > 0 ? 12 : 0),
                child: Row(
                  children: [
                    for (var c = 0; c < cols; c++) ...[
                      if (c > 0) const SizedBox(width: spacing),
                      Expanded(
                        child: r * cols + c < visible.length
                            ? _RelationCard(
                                item: visible[r * cols + c],
                                onTap: () {
                                  final rel = visible[r * cols + c];
                                  if (rel.isAnime) {
                                    Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder: (_) =>
                                            BangumiSubjectDetailPage(
                                              item: rel.toDiscoveryItem(),
                                              nsfwMode: widget.nsfwMode,
                                              collections: widget.collections,
                                              onCollectionChanged:
                                                  widget.onCollectionChanged,
                                            ),
                                      ),
                                    );
                                  } else {
                                    _copyRelationTitle(rel.displayTitle);
                                  }
                                },
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return RepaintBoundary(
      child: _SuppressLeadingOverscroll(
        child: CustomScrollView(
          key: PageStorageKey<String>(
            widget.storageKey ?? 'relations-${widget.subjectId}',
          ),
          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
          slivers: [
            SliverOverlapInjector(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            ),
            SliverPadding(
              padding: EdgeInsets.only(left: pad.left, right: pad.right),
              sliver: SliverMainAxisGroup(slivers: slivers),
            ),
            SliverToBoxAdapter(child: SizedBox(height: 112 + pad.bottom)),
          ],
        ),
      ),
    );
  }
}

class _RelationCard extends StatelessWidget {
  const _RelationCard({required this.item, required this.onTap});

  final BangumiRelationItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 64,
                  height: 88,
                  child: item.coverUrl.isNotEmpty
                      ? CoverImage(
                          url: item.coverUrl,
                          fit: BoxFit.cover,
                          cacheWidth: 200,
                          fadeIn: false,
                        )
                      : ColoredBox(
                          color: scheme.surfaceContainerHighest,
                          child: Icon(
                            Icons.movie_outlined,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 88,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        item.displayTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                      Row(
                        children: [
                          Text(
                            item.relation.isNotEmpty ? item.relation : '关联',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: item.isAnime
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          Icon(
                            item.isAnime
                                ? Icons.chevron_right
                                : Icons.content_copy_rounded,
                            size: item.isAnime ? 16 : 14,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.75,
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
      ),
    );
  }
}

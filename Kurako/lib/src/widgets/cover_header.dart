import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../rust/models.dart';
import '../ui/cover_hero.dart';
import '../ui/responsive_spacing.dart';
import 'cover_image.dart';
import 'window_caption.dart' show useCustomCaption;

String _titleOf(Anime a) {
  if (a.nameCn != null && a.nameCn!.isNotEmpty) return a.nameCn!;
  if (a.name != null && a.name!.isNotEmpty) return a.name!;
  return a.titleRaw;
}

const detailBackdropCoverKey = ValueKey<String>('detail-backdrop-cover');

/// Responsive expanded extent for the detail header. The bounds leave room for
/// large text without turning the fixed header into a full-screen surface.
double coverHeaderExpandedHeight(
  BuildContext context,
  Anime anime, {
  bool hasMultiActions = false,
  bool hasInLibraryBadge = false,
}) {
  if (coverHeaderUsesNarrowLayout(context)) {
    const coverHeight = 152.0 * 214 / 150;
    final contentWidth = adaptiveContentWidth(context);
    final theme = Theme.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    double measuredHeight(String text, TextStyle? style, int maxLines) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: textScaler,
        maxLines: maxLines,
        ellipsis: '…',
      )..layout(maxWidth: contentWidth);
      return painter.height;
    }

    var titleHeight = measuredHeight(
      _titleOf(anime),
      theme.textTheme.titleLarge,
      2,
    );
    if (anime.name != null &&
        anime.name!.isNotEmpty &&
        anime.name != _titleOf(anime)) {
      titleHeight +=
          2 + measuredHeight(anime.name!, theme.textTheme.bodySmall, 1);
    }
    // SliverAppBar adds the system top padding itself. Count only the toolbar
    // here, otherwise phones reserve the status-bar height twice and leave a
    // conspicuous blank strip below the cover.
    final factsHeight = _coverFactsHeight(
      context,
      anime,
      contentWidth - 152 - 12,
      desktop: false,
      showTitle: false,
      includeFooter: !hasMultiActions,
    );
    var extraBelowCover = 0.0;
    if (hasMultiActions) {
      final scale = textScaler.scale(1.0);
      final singleRowMinWidth = 318.0 * scale;
      final rowHeight = math.max(48.0, 48.0 * scale);
      final pillHeight = math.max(30.0, 28.0 * scale);
      final double actionHeight;
      if (contentWidth >= singleRowMinWidth) {
        actionHeight = hasInLibraryBadge
            ? rowHeight + 6 + pillHeight
            : rowHeight;
      } else {
        actionHeight =
            rowHeight * 2 + 6 + (hasInLibraryBadge ? 6 + pillHeight : 0);
      }
      extraBelowCover = 10 + actionHeight + 4;
    }
    return kToolbarHeight +
        8 +
        titleHeight +
        10 +
        math.max(coverHeight, factsHeight) +
        extraBelowCover +
        8;
  }
  final coverWidth = useCustomCaption ? 196.0 : 168.0;
  final coverHeight = coverWidth * 214 / 150;
  final contentWidth = adaptiveContentWidth(context);
  final histogramWidth =
      _histogramCounts(anime) != null && coverHeaderShowsInlineRating(context)
      ? (useCustomCaption ? 360.0 : 320.0) + 16
      : 0.0;
  final factsWidth = contentWidth - coverWidth - 16 - histogramWidth;
  final factsHeight = _coverFactsHeight(
    context,
    anime,
    factsWidth,
    desktop: useCustomCaption,
    showTitle: true,
  );
  return kToolbarHeight + 8 + math.max(coverHeight, factsHeight) + 8;
}

double _coverFactsHeight(
  BuildContext context,
  Anime anime,
  double factsWidth, {
  required bool desktop,
  required bool showTitle,
  bool includeFooter = true,
}) {
  final theme = Theme.of(context);
  final textScaler = MediaQuery.textScalerOf(context);
  double measuredHeight(
    String text,
    TextStyle? style,
    int? maxLines,
    double maxWidth,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: textScaler,
      maxLines: maxLines,
      ellipsis: maxLines == null ? null : '…',
    )..layout(maxWidth: maxWidth);
    return painter.height;
  }

  final titleStyle = desktop
      ? theme.textTheme.headlineSmall
      : theme.textTheme.titleLarge;
  var factsHeight = showTitle
      ? measuredHeight(_titleOf(anime), titleStyle, 2, factsWidth) + 10
      : 0.0;
  final labelStyle = desktop
      ? theme.textTheme.bodyMedium
      : theme.textTheme.bodySmall;
  final valueStyle = desktop
      ? theme.textTheme.titleMedium
      : theme.textTheme.titleSmall;
  if (showTitle &&
      anime.name != null &&
      anime.name!.isNotEmpty &&
      anime.name != _titleOf(anime)) {
    factsHeight +=
        2 +
        measuredHeight(
          anime.name!,
          desktop ? theme.textTheme.bodyMedium : theme.textTheme.bodySmall,
          1,
          factsWidth,
        );
  }
  double lineHeight(String label, String value, double width) =>
      measuredHeight(label, labelStyle, null, width) +
      measuredHeight(value, valueStyle, null, width);
  if (anime.airDate != null) {
    factsHeight += lineHeight('放送开始', anime.airDate!, factsWidth) + 6;
  }
  if (anime.rating != null) {
    factsHeight +=
        measuredHeight(
          anime.ratingTotal == null ? '评分' : '${anime.ratingTotal} 人评分',
          labelStyle,
          null,
          factsWidth,
        ) +
        math.max(
          measuredHeight(
            anime.rating!.toStringAsFixed(1),
            valueStyle,
            1,
            factsWidth,
          ),
          desktop ? 18 : 15,
        ) +
        6;
  }
  if (anime.ratingRank != null) {
    factsHeight +=
        lineHeight('Bangumi Ranked', '#${anime.ratingRank}', factsWidth) + 6;
  }
  final scheduleCount =
      (anime.airWeekday == null ? 0 : 1) + (anime.totalEps == null ? 0 : 1);
  if (scheduleCount > 0) {
    final width = (factsWidth - 16 * (scheduleCount - 1)) / scheduleCount;
    factsHeight +=
        math.max(
          anime.airWeekday == null ? 0 : lineHeight('更新', '周一', width),
          anime.totalEps == null
              ? 0
              : lineHeight('话数', '${anime.totalEps} 话', width),
        ) +
        4;
  }
  // Both the collection button and unmatched chip keep a 48dp touch extent.
  if (includeFooter) {
    factsHeight += math.max(
      48,
      measuredHeight('待匹配', theme.textTheme.labelLarge, 1, factsWidth) + 20,
    );
  }
  return factsHeight;
}

bool coverHeaderShowsInlineRating(BuildContext context) {
  final contentWidth = adaptiveContentWidth(context);
  final coverWidth = useCustomCaption ? 196.0 : 168.0;
  final chartWidth = useCustomCaption ? 360.0 : 320.0;
  final minimumFactsWidth = MediaQuery.textScalerOf(context).scale(260);
  return contentWidth >= coverWidth + 16 + minimumFactsWidth + 16 + chartWidth;
}

bool coverHeaderUsesNarrowLayout(BuildContext context) {
  final contentWidth = adaptiveContentWidth(context);
  return contentWidth < 560;
}

/// The detail-page hero: a blurred cover backdrop with the cover and facts,
/// plus the rating histogram on wide layouts. It fills the expanded area of
/// the pinned detail app bar, while [topInset] keeps content clear of the
/// toolbar and safe area. Inspired by Kazumi (GPL-3.0), reimplemented
/// independently; see the credits in settings.
class CoverHeaderHero extends StatelessWidget {
  final Anime anime;
  final Object? heroTag;
  final double topInset;
  final double? layoutHeight;
  final Widget? collectionControl;
  final bool placeControlBelowCoverOnNarrow;
  const CoverHeaderHero({
    super.key,
    required this.anime,
    this.heroTag,
    this.topInset = 0,
    this.layoutHeight,
    this.collectionControl,
    this.placeControlBelowCoverOnNarrow = false,
  });

  @override
  Widget build(BuildContext context) {
    final inset = adaptiveContentInset(context);
    // The blurred backdrop stays full-bleed; only content avoids the
    // landscape notch / cutout side.
    final safe = MediaQuery.paddingOf(context);
    final content = RepaintBoundary(
      child: Stack(
        children: [
          Positioned.fill(child: _Backdrop(imageUrl: anime.coverUrl)),
          Padding(
            padding: EdgeInsets.only(
              top: topInset + 8,
              left: inset + safe.left,
              right: inset + safe.right,
              bottom: 8,
            ),
            child: _HeaderCard(
              anime: anime,
              heroTag: heroTag,
              collectionControl: collectionControl,
              placeControlBelowCoverOnNarrow: placeControlBelowCoverOnNarrow,
            ),
          ),
        ],
      ),
    );
    if (layoutHeight != null) {
      // Avoid LayoutBuilder on scroll: FlexibleSpaceBar shrinks maxHeight on
      // every scroll pixel; OverflowBox + RepaintBoundary keeps the header
      // subtree completely untouched so vertical scrolling stays 120fps.
      return ClipRect(
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: layoutHeight,
          maxHeight: layoutHeight,
          child: content,
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) => ClipRect(
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minWidth: constraints.maxWidth,
          maxWidth: constraints.maxWidth,
          minHeight: constraints.maxHeight,
          maxHeight: constraints.maxHeight,
          child: content,
        ),
      ),
    );
  }
}

/// Lightweight replacement for `FlexibleSpaceBar` inside pinned detail
/// `SliverAppBar`s. Avoids both `FlexibleSpaceBar`'s per-frame `LayoutBuilder`
/// and `_FlexibleSpaceHeaderOpacity` (`saveLayer`) by fading a solid surface
/// scrim on top of the fixed-height [background] instead.
class DetailFlexibleSpace extends StatelessWidget {
  const DetailFlexibleSpace({
    super.key,
    required this.background,
    required this.heroHeight,
    this.collapseScrimColor,
  });

  final Widget background;
  final double heroHeight;
  final Color? collapseScrimColor;

  @override
  Widget build(BuildContext context) {
    final settings = context
        .dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
    double fadeT = 0.0;
    double scrollOffset = 0.0;
    if (settings != null && settings.maxExtent > settings.minExtent) {
      final deltaExtent = settings.maxExtent - settings.minExtent;
      scrollOffset = (settings.maxExtent - settings.currentExtent)
          .clamp(0.0, double.infinity);
      final t = (1.0 - (settings.currentExtent - settings.minExtent) / deltaExtent)
          .clamp(0.0, 1.0);
      final fadeStart = math.max(0.0, 1.0 - kToolbarHeight / deltaExtent);
      const fadeEnd = 1.0;
      fadeT = fadeEnd <= fadeStart
          ? (t >= fadeEnd ? 1.0 : 0.0)
          : ((t - fadeStart) / (fadeEnd - fadeStart)).clamp(0.0, 1.0);
    }
    final surface =
        collapseScrimColor ?? Theme.of(context).colorScheme.surface;
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: -scrollOffset,
            left: 0,
            right: 0,
            height: heroHeight,
            child: background,
          ),
          if (fadeT > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: surface.withValues(alpha: fadeT),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Blurred, dimmed, downsampled cover filling the header, dissolved into the
/// page background color via a single painted gradient scrim. Uses a one-time
/// pre-baked Gaussian blur at 320px width (`ImageCache`-backed) to preserve
/// smooth high-res bokeh with zero per-frame `ImageFilter.blur` or `saveLayer`.
class _Backdrop extends StatelessWidget {
  final String? imageUrl;
  const _Backdrop({required this.imageUrl});

  @override
  Widget build(BuildContext context) {
    final url = imageUrl;
    final bg = Theme.of(context).colorScheme.surface;
    if (url == null || url.isEmpty) {
      return ColoredBox(color: bg);
    }
    return RepaintBoundary(
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: bg),
            CoverImage(
              key: detailBackdropCoverKey,
              url: url,
              fit: BoxFit.cover,
              cacheWidth: 320,
              filterQuality: FilterQuality.medium,
              preBlurSigma: 4.5,
              fadeIn: true,
              waitForRouteTransition: true,
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    bg.withValues(alpha: 0.65),
                    bg.withValues(alpha: 0.65),
                    bg.withValues(alpha: 0.88),
                    bg,
                  ],
                  stops: const [0.0, 0.55, 0.85, 1.0],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Cover + facts (+ rating histogram). Responsive: on wide viewports the
/// histogram sits to the right of the facts; on narrow ones the detail page
/// places it in a separate scrolling section so the fixed header cannot clip it.
class _HeaderCard extends StatelessWidget {
  final Anime anime;
  final Object? heroTag;
  final Widget? collectionControl;
  final bool placeControlBelowCoverOnNarrow;
  const _HeaderCard({
    required this.anime,
    this.collectionControl,
    this.heroTag,
    this.placeControlBelowCoverOnNarrow = false,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 560;
        final controlBelowCover = narrow && placeControlBelowCoverOnNarrow;
        // Desktop windows are typically viewed from further away / at higher
        // resolutions than a phone in hand, so bump the cover, histogram and
        // facts text up a notch there. Row uses crossAxisAlignment.start
        // throughout, so the enlarged cover/facts/histogram all still line up
        // along the same top edge — only their relative heights change.
        final desktop = !narrow && useCustomCaption;
        final coverW = narrow ? 152.0 : (desktop ? 196.0 : 168.0);
        final coverH = coverW * 214 / 150;
        final counts = _histogramCounts(anime);

        final coverRow = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Hero(
              tag: heroTag ?? heroTagForAnime(anime.id),
              transitionOnUserGestures: true,
              createRectTween: createCoverHeroRectTween,
              flightShuttleBuilder: coverHeroFlightShuttleBuilder,
              child: ClipRRect(
                key: const ValueKey('detail-header-cover'),
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: coverW,
                  height: coverH,
                  // Decode to ~2× the display width (crisp on hi-DPI) rather
                  // than Bangumi's full-res original — keeps each detail-page
                  // visit from adding a multi-MB full decode to the cache.
                  child: CoverImage(
                    url: anime.coverUrl,
                    cacheWidth: kCoverDecodeWidth,
                  ),
                ),
              ),
            ),
            SizedBox(width: narrow ? 12 : 16),
            Expanded(
              child: SizedBox(
                height: narrow
                    ? math.max(
                        coverH,
                        _coverFactsHeight(
                          context,
                          anime,
                          constraints.maxWidth - coverW - 12,
                          desktop: false,
                          showTitle: false,
                          includeFooter: !controlBelowCover,
                        ),
                      )
                    : null,
                child: _Facts(
                  anime: anime,
                  desktop: desktop,
                  showTitle: !narrow,
                  collectionControl: controlBelowCover
                      ? null
                      : collectionControl,
                  showFooter: !controlBelowCover,
                  alignControlToBottom: narrow && !controlBelowCover,
                ),
              ),
            ),
            // Histogram beside facts only when there's room.
            if (!narrow &&
                counts != null &&
                coverHeaderShowsInlineRating(context)) ...[
              const SizedBox(width: 16),
              SizedBox(
                width: desktop ? 360.0 : 320.0,
                child: RatingHistogram(
                  counts: counts,
                  height: desktop ? 124 : 112,
                  desktop: desktop,
                ),
              ),
            ],
          ],
        );

        if (narrow) {
          final hasFooterBelow =
              controlBelowCover &&
              (collectionControl != null || anime.bangumiId == null);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _HeaderTitles(anime: anime),
              const SizedBox(height: 10),
              coverRow,
              if (hasFooterBelow) ...[
                const SizedBox(height: 10),
                Align(
                  key: const ValueKey('detail-collection-control'),
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ?collectionControl,
                      if (anime.bangumiId == null)
                        Chip(
                          label: const Text('待匹配'),
                          backgroundColor:
                              Theme.of(context).colorScheme.errorContainer,
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                ),
              ],
            ],
          );
        }
        return coverRow;
      },
    );
  }
}

class _FastLongPress extends StatelessWidget {
  const _FastLongPress({
    required this.onLongPress,
    required this.child,
  });

  static const duration = Duration(milliseconds: 280);

  final VoidCallback onLongPress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(duration: duration),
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

class _HeaderTitles extends StatelessWidget {
  final Anime anime;
  final bool desktop;
  const _HeaderTitles({required this.anime, this.desktop = false});

  void _copyTitle(
    BuildContext context,
    String text, {
    required bool isTranslated,
  }) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(isTranslated ? '已复制译文标题' : '已复制原文标题'),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primaryTitle = _titleOf(anime);
    final hasTranslated =
        anime.nameCn != null && anime.nameCn!.trim().isNotEmpty;
    return Column(
      key: const ValueKey('detail-header-titles'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _FastLongPress(
          onLongPress: () => _copyTitle(
            context,
            primaryTitle,
            isTranslated: hasTranslated,
          ),
          child: Text(
            primaryTitle,
            style: desktop
                ? theme.textTheme.headlineSmall
                : theme.textTheme.titleLarge,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (anime.name != null &&
            anime.name!.isNotEmpty &&
            anime.name != primaryTitle) ...[
          const SizedBox(height: 2),
          _FastLongPress(
            onLongPress: () => _copyTitle(
              context,
              anime.name!,
              isTranslated: false,
            ),
            child: Text(
              anime.name!,
              style:
                  (desktop
                          ? theme.textTheme.bodyMedium
                          : theme.textTheme.bodySmall)
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ],
    );
  }
}

/// On phones the histogram lives outside the fixed app-bar extent so expanding
/// it participates in the normal scroll layout instead of overflowing.
class CoverRatingSection extends StatelessWidget {
  final Anime anime;
  const CoverRatingSection({super.key, required this.anime});

  @override
  Widget build(BuildContext context) {
    final counts = _histogramCounts(anime);
    if (counts == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.fromLTRB(
        adaptiveContentInset(context),
        0,
        adaptiveContentInset(context),
        0,
      ),
      child: _CollapsibleHistogram(counts: counts),
    );
  }
}

/// "评分透视" as a collapsible tile — collapsed by default on phones to save
/// vertical space.
class _CollapsibleHistogram extends StatelessWidget {
  final List<int> counts;
  const _CollapsibleHistogram({required this.counts});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      // Strip the ExpansionTile dividers so it blends into the header.
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: const PageStorageKey<String>('cover-rating-histogram'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        title: Text(
          '评分透视',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        children: [
          RatingHistogram(counts: counts, height: 112, showLabel: false),
        ],
      ),
    );
  }
}

class _Facts extends StatelessWidget {
  final Anime anime;
  final bool desktop;
  final bool showTitle;
  final Widget? collectionControl;
  final bool showFooter;
  final bool alignControlToBottom;
  const _Facts({
    required this.anime,
    this.desktop = false,
    this.showTitle = true,
    this.collectionControl,
    this.showFooter = true,
    this.alignControlToBottom = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const weekdays = ['', '周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final schedule = <(String, String)>[
      if (anime.airWeekday != null) ('更新', weekdays[anime.airWeekday!.toInt()]),
      if (anime.totalEps != null) ('话数', '${anime.totalEps} 话'),
    ];
    final hasFooter =
        showFooter && (collectionControl != null || anime.bangumiId == null);
    final footer = hasFooter
        ? Align(
            key: const ValueKey('detail-collection-control'),
            alignment: Alignment.bottomLeft,
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ?collectionControl,
                if (anime.bangumiId == null)
                  Chip(
                    label: const Text('待匹配'),
                    backgroundColor: theme.colorScheme.errorContainer,
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          )
        : null;
    final lines = <Widget>[
      if (showTitle) ...[
        _HeaderTitles(anime: anime, desktop: desktop),
        const SizedBox(height: 10),
      ],
      if (anime.airDate != null) _line('放送开始', anime.airDate!, theme),
      if (anime.rating != null) _ratingLine(context),
      if (anime.ratingRank != null)
        _line('Bangumi Ranked', '#${anime.ratingRank!.toInt()}', theme),
      if (schedule.isNotEmpty) _scheduleLine(schedule, theme),
    ];

    if (alignControlToBottom) {
      // Fill short headers to the cover's baseline; taller facts expand the
      // header itself, without introducing a second scrollable region.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [...lines, const Spacer(), ?footer],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [...lines, ?footer],
    );
  }

  Widget _scheduleLine(List<(String, String)> schedule, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          for (var i = 0; i < schedule.length; i++) ...[
            if (i > 0) const SizedBox(width: 16),
            Flexible(
              child: _line(
                schedule[i].$1,
                schedule[i].$2,
                theme,
                bottomPadding: 0,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _line(
    String label,
    String value,
    ThemeData theme, {
    double bottomPadding = 6,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: bottomPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style:
                (desktop
                        ? theme.textTheme.bodyMedium
                        : theme.textTheme.bodySmall)
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          Text(
            value,
            style:
                (desktop
                        ? theme.textTheme.titleMedium
                        : theme.textTheme.titleSmall)
                    ?.copyWith(color: theme.colorScheme.primary),
          ),
        ],
      ),
    );
  }

  Widget _ratingLine(BuildContext context) {
    final theme = Theme.of(context);
    final score = anime.rating!;
    final stars = (score / 2).round();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            anime.ratingTotal != null
                ? '${anime.ratingTotal!.toInt()} 人评分'
                : '评分',
            style:
                (desktop
                        ? theme.textTheme.bodyMedium
                        : theme.textTheme.bodySmall)
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          Row(
            children: [
              Text(
                score.toStringAsFixed(1),
                style:
                    (desktop
                            ? theme.textTheme.titleMedium
                            : theme.textTheme.titleSmall)
                        ?.copyWith(color: theme.colorScheme.primary),
              ),
              const SizedBox(width: 6),
              for (var i = 0; i < 5; i++)
                Icon(
                  i < stars ? Icons.star : Icons.star_border,
                  size: desktop ? 18 : 15,
                  color: theme.colorScheme.primary,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Tags + summary section, shown below the hero in the scrolling body.
class CoverHeaderBody extends StatelessWidget {
  final Anime anime;
  final void Function(String tag)? onTagTap;
  const CoverHeaderBody({super.key, required this.anime, this.onTagTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tags = (anime.tags ?? '')
        .split(',')
        .where((t) => t.trim().isNotEmpty)
        .take(10)
        .toList();
    final tagCounts = _tagCountMap(anime);
    final inset = adaptiveContentInset(context);
    return RepaintBoundary(
      child: Padding(
        padding: EdgeInsets.fromLTRB(inset, 8, inset, 0),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (tags.isNotEmpty) ...[
            Text('标签', style: theme.textTheme.titleMedium),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final t in tags)
                  Material(
                    color: theme.colorScheme.surfaceContainerLowest,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(
                        color: theme.colorScheme.outlineVariant.withValues(
                          alpha: 0.75,
                        ),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onTagTap == null
                          ? null
                          : () => onTagTap!(t.trim()),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Text.rich(
                          TextSpan(
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontSize: 13.5,
                              height: 1.2,
                            ),
                            children: [
                              TextSpan(
                                text: t.trim(),
                                style: TextStyle(
                                  color: theme.colorScheme.onSurface,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              if (tagCounts[t.trim()] != null) ...[
                                const TextSpan(text: ' '),
                                TextSpan(
                                  text: '${tagCounts[t.trim()]}',
                                  style: TextStyle(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (anime.summary != null && anime.summary!.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('简介', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            _ExpandableSummary(text: anime.summary!),
          ],
        ],
      ),
    ),
    );
  }
}

/// Summary shown inline when within 4 lines (no button, no extra whitespace),
/// and collapsed to 4 lines with a compact 加载更多/收起 toggle when longer.
class _ExpandableSummary extends StatefulWidget {
  final String text;
  const _ExpandableSummary({required this.text});

  @override
  State<_ExpandableSummary> createState() => _ExpandableSummaryState();
}

class _ExpandableSummaryState extends State<_ExpandableSummary> {
  static const _collapsedMaxLines = 4;
  bool _expanded = false;
  late String _normalized = _normalize(widget.text);
  String? _cachedText;
  TextStyle? _cachedStyle;
  double? _cachedMaxWidth;
  TextScaler? _cachedTextScaler;
  TextDirection? _cachedTextDirection;
  bool _cachedExceeds = false;

  static String _normalize(String text) => text
      .replaceAll('\r\n', '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();

  @override
  void didUpdateWidget(_ExpandableSummary oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _normalized = _normalize(widget.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium?.copyWith(height: 1.5);
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final normalized = _normalized;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final bool exceeds;
        if (_cachedText == normalized &&
            _cachedStyle == style &&
            _cachedMaxWidth == maxWidth &&
            _cachedTextScaler == textScaler &&
            _cachedTextDirection == textDirection) {
          exceeds = _cachedExceeds;
        } else {
          final painter = TextPainter(
            text: TextSpan(text: normalized, style: style),
            textDirection: textDirection,
            textScaler: textScaler,
            maxLines: _collapsedMaxLines,
          )..layout(maxWidth: maxWidth);
          exceeds = painter.didExceedMaxLines;
          _cachedText = normalized;
          _cachedStyle = style;
          _cachedMaxWidth = maxWidth;
          _cachedTextScaler = textScaler;
          _cachedTextDirection = textDirection;
          _cachedExceeds = exceeds;
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: Text(
                normalized,
                style: style,
                maxLines: (!exceeds || _expanded) ? null : _collapsedMaxLines,
                overflow: (!exceeds || _expanded)
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
              ),
            ),
            if (exceeds) ...[
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                  ),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Text(_expanded ? '收起' : '加载更多'),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// The "评分透视" bar chart: 10 bars (score 1→10) scaled to the peak vote count.
class RatingHistogram extends StatefulWidget {
  final List<int> counts;
  final double height;
  final bool showLabel;
  final bool desktop;
  const RatingHistogram({
    super.key,
    required this.counts,
    this.height = 64,
    this.showLabel = true,
    this.desktop = false,
  });

  @override
  State<RatingHistogram> createState() => _RatingHistogramState();
}

class _RatingHistogramState extends State<RatingHistogram> {
  int? _activeIndex;

  void _updateActive(Offset localPosition, double width) {
    if (width <= 0) return;
    final index = (localPosition.dx * 10 / width).floor().clamp(0, 9).toInt();
    if (_activeIndex != index) setState(() => _activeIndex = index);
  }

  void _clearActive() {
    if (_activeIndex != null) setState(() => _activeIndex = null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final counts = widget.counts;
    final peak = counts.reduce((a, b) => a > b ? a : b);
    if (peak == 0) return const SizedBox.shrink();
    final total = counts.fold<int>(0, (sum, count) => sum + count);
    final active = _activeIndex;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showLabel) ...[
          Text(
            '评分透视',
            style:
                (widget.desktop
                        ? theme.textTheme.bodyMedium
                        : theme.textTheme.bodySmall)
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 6),
        ],
        SizedBox(
          height: 24,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 120),
            child: active == null
                ? const SizedBox.shrink()
                : Text(
                    '${active + 1} 分 · ${counts[active]} 人 · '
                    '${(counts[active] * 100 / total).toStringAsFixed(1)}%',
                    key: ValueKey('rating-detail-$active'),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
          ),
        ),
        SizedBox(
          height: widget.height,
          child: LayoutBuilder(
            builder: (context, constraints) => MouseRegion(
              cursor: SystemMouseCursors.basic,
              onHover: (event) =>
                  _updateActive(event.localPosition, constraints.maxWidth),
              onExit: (_) => _clearActive(),
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (event) =>
                    _updateActive(event.localPosition, constraints.maxWidth),
                onPointerMove: (event) =>
                    _updateActive(event.localPosition, constraints.maxWidth),
                onPointerUp: (_) => _clearActive(),
                onPointerCancel: (_) => _clearActive(),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < 10; i++)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: FractionallySizedBox(
                            heightFactor: counts[i] / peak,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 100),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.primary.withValues(
                                  alpha: active == i ? 0.9 : 0.52,
                                ),
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(4),
                                ),
                              ),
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
        const SizedBox(height: 2),
        Row(
          children: [
            for (var i = 1; i <= 10; i++)
              Expanded(
                child: Text(
                  '$i',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: widget.desktop ? 11 : 9,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

Map<String, int> _tagCountMap(Anime anime) {
  final raw = anime.tagCounts;
  if (raw == null || raw.isEmpty) return const {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const {};
    return {
      for (final item in decoded)
        if (item is Map && item['name'] is String && item['count'] is num)
          item['name'] as String: (item['count'] as num).toInt(),
    };
  } catch (_) {
    return const {};
  }
}

/// Parsed "n1,...,n10" vote histogram, or null when absent/malformed.
List<int>? _histogramCounts(Anime anime) {
  final raw = anime.ratingCounts;
  if (raw == null || raw.isEmpty) return null;
  final parts = raw.split(',');
  if (parts.length != 10) return null;
  final nums = parts.map((p) => int.tryParse(p.trim()) ?? 0).toList();
  return nums.any((n) => n > 0) ? nums : null;
}

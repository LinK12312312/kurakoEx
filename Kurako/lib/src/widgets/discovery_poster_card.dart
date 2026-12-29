import 'package:material_ui/material_ui.dart';

import '../services/bangumi_discovery_service.dart';
import '../ui/cover_hero.dart';
import 'cover_image.dart';

const double kDiscoveryGridAspectRatio = 0.55;
const double kDiscoveryPosterAspectRatio = 0.71;
const double kDiscoveryGridCrossSpacing = 14;
const double kDiscoveryGridMainSpacing = 16;

int discoveryGridColumnsForWidth(double width) {
  if (width >= 1060) return 6;
  if (width >= 820) return 5;
  if (width >= 580) return 4;
  return 3;
}

/// Builds a sliver of poster rows where each row independently decides whether
/// to reserve 1 line or 2 lines for titles:
/// - All titles fit on 1 line -> 1-line height (no wasted blank space).
/// - Any title wraps to 2 lines -> 2-line height for the whole row (all
///   posters, titles, and metadata lines remain aligned).
Widget buildDiscoveryPosterSliver({
  required BuildContext context,
  required double maxWidth,
  required List<DiscoveryAnimeItem> items,
  required DateTime now,
  required Map<int, int> collections,
  void Function(DiscoveryAnimeItem item)? onItemTap,
  Object Function(DiscoveryAnimeItem item)? heroTagBuilder,
  EdgeInsets padding = const EdgeInsets.fromLTRB(20, 4, 20, 12),
}) {
  final cols = discoveryGridColumnsForWidth(maxWidth);
  final availableWidth =
      (maxWidth - padding.horizontal - (cols - 1) * kDiscoveryGridCrossSpacing)
          .clamp(1.0, double.infinity);
  final cardWidth = availableWidth / cols;
  final posterHeight = cardWidth / kDiscoveryPosterAspectRatio;

  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  final textScaler = MediaQuery.textScalerOf(context);
  final titleStyle = theme.textTheme.bodyMedium?.copyWith(
    fontWeight: FontWeight.w600,
    color: scheme.onSurface,
    height: 1.28,
  );

  final metricPainter = TextPainter(
    text: TextSpan(text: '测', style: titleStyle),
    maxLines: 1,
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
  )..layout();
  final singleLineHeight = metricPainter.height.ceilToDouble();
  final twoLineHeight = (metricPainter.height * 2).ceilToDouble();
  metricPainter.dispose();

  bool rowNeedsTwoLines(int startIndex, int endIndex) {
    for (var i = startIndex; i < endIndex; i++) {
      final painter = TextPainter(
        text: TextSpan(text: items[i].displayTitle, style: titleStyle),
        maxLines: 1,
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout(maxWidth: cardWidth);
      final exceeds = painter.didExceedMaxLines;
      painter.dispose();
      if (exceeds) return true;
    }
    return false;
  }

  final rowCount = (items.length + cols - 1) ~/ cols;

  return SliverPadding(
    padding: padding,
    sliver: SliverList(
      delegate: SliverChildBuilderDelegate(
        (ctx, rowIdx) {
          final start = rowIdx * cols;
          final end = (start + cols).clamp(0, items.length);
          final titleSlotHeight =
              rowNeedsTwoLines(start, end) ? twoLineHeight : singleLineHeight;

          return Padding(
            padding: EdgeInsets.only(
              bottom: rowIdx < rowCount - 1 ? kDiscoveryGridMainSpacing : 0,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var col = 0; col < cols; col++) ...[
                  if (col > 0)
                    const SizedBox(width: kDiscoveryGridCrossSpacing),
                  Expanded(
                    child: start + col < end
                        ? DiscoveryPosterCard(
                            item: items[start + col],
                            now: now,
                            collectionType: collections[items[start + col].id],
                            posterHeight: posterHeight,
                            titleSlotHeight: titleSlotHeight,
                            heroTag: heroTagBuilder?.call(items[start + col]),
                            onTap: onItemTap == null
                                ? null
                                : () => onItemTap(items[start + col]),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          );
        },
        childCount: rowCount,
      ),
    ),
  );
}

/// Shared poster card used across Home (最近热门 / 本季番) and Search pages so
/// titles, metadata lines, badges, and grid alignment stay identical everywhere.
class DiscoveryPosterCard extends StatelessWidget {
  const DiscoveryPosterCard({
    super.key,
    required this.item,
    required this.now,
    required this.posterHeight,
    required this.titleSlotHeight,
    this.collectionType,
    this.heroTag,
    this.onTap,
  });

  final DiscoveryAnimeItem item;
  final DateTime now;
  final double posterHeight;
  final double titleSlotHeight;
  final int? collectionType;
  final Object? heroTag;
  final VoidCallback? onTap;

  String? get _statusBadgeLabel => switch (collectionType) {
    1 => '想看',
    2 => '看过',
    3 => '在看',
    _ => null,
  };

  String _buildMetaLine() {
    final effectiveRating =
        BangumiDiscoveryService.instance.peekFreshRating(item.id) ??
        item.rating;
    final score = (effectiveRating != null && effectiveRating > 0)
        ? '★ ${effectiveRating.toStringAsFixed(1)}'
        : '暂无评分';
    final year = item.airDate.length >= 4 ? item.airDate.substring(0, 4) : '';
    final status = item.estimateAiringStatus(now);
    return [
      score,
      if (year.isNotEmpty) year,
      status,
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final badge = _statusBadgeLabel;

    final (Color bg, Color fg) = switch (collectionType) {
      3 => (scheme.primaryContainer, scheme.onPrimaryContainer),
      2 => (scheme.secondaryContainer, scheme.onSecondaryContainer),
      _ => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
    };

    Widget poster = CoverImage(
      url: item.coverUrl,
      fit: BoxFit.cover,
      cacheWidth: kCoverDecodeWidth,
      fadeIn: true,
    );
    if (heroTag != null) {
      poster = Hero(
        tag: heroTag!,
        transitionOnUserGestures: true,
        createRectTween: createCoverHeroRectTween,
        flightShuttleBuilder: coverHeroFlightShuttleBuilder,
        child: poster,
      );
    }

    final card = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: posterHeight,
          width: double.infinity,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              fit: StackFit.expand,
              children: [
                poster,
                if (badge != null)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: bg.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        badge,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: fg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: titleSlotHeight,
          child: Align(
            alignment: Alignment.topLeft,
            child: Text(
              item.displayTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
                height: 1.28,
              ),
            ),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          _buildMetaLine(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );

    if (onTap == null) return card;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: card,
    );
  }
}

class DiscoveryPosterSkeletonGrid extends StatelessWidget {
  const DiscoveryPosterSkeletonGrid({
    super.key,
    this.padding = const EdgeInsets.fromLTRB(20, 4, 20, 20),
  });

  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = discoveryGridColumnsForWidth(constraints.maxWidth);
        return GridView.builder(
          padding: padding,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: kDiscoveryGridCrossSpacing,
            mainAxisSpacing: kDiscoveryGridMainSpacing,
            childAspectRatio: kDiscoveryGridAspectRatio,
          ),
          itemCount: cols * 2,
          itemBuilder: (_, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 20,
                child: Container(
                  height: 13,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Container(
                height: 11,
                width: 84,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

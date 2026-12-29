import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/bangumi_discovery_service.dart';
import '../services/bangumi_mirror.dart';
import '../services/cover_repository.dart';
import '../state/providers.dart';
import '../widgets/discovery_poster_card.dart';
import '../widgets/dismissible_hint_banner.dart';
import '../widgets/nsfw_mode_icon.dart';
import 'bangumi_subject_detail_page.dart';
import 'settings_page.dart';

/// Popular Bangumi user tags ordered by community usage (Kazumi-style quick picks).
const List<String> kKazumiHotTags = [
  '日常',
  '原创',
  '校园',
  '搞笑',
  '奇幻',
  '百合',
  '恋爱',
  '悬疑',
  '热血',
  '后宫',
  '机战',
  '轻改',
  '偶像',
  '治愈',
  '异世界',
  '科幻',
  '冒险',
  '战斗',
  '漫画改',
  '游戏改',
  '催泪',
  '推理',
  '运动',
  '音乐',
  '致郁',
  'TV',
  '剧场版',
  'OVA',
  'WEB',
];

/// Default popular user tags for strict NSFW (里) search mode.
const List<String> kNsfwHotTags = [
  '里番',
  'OVA',
  '纯爱',
  '后宫',
  '巨乳',
  'NTR',
  '人妻',
  '校园',
  '姐妹',
  '触手',
  '奇幻',
  '魔物娘',
  '漫画改',
  '游戏改',
  '2D',
  '3D',
];

const List<(String value, String label)> _sortOptions = [
  ('heat', '按热度排序'),
  ('score', '按评分排序'),
  ('rank', '按排名排序'),
  ('match', '按相关度排序'),
];

const List<(double? value, String label)> _ratingOptions = [
  (null, '不限'),
  (6.0, '≥ 6.0'),
  (7.0, '≥ 7.0'),
  (8.0, '≥ 8.0'),
  (8.5, '≥ 8.5'),
];

/// Collection filter values: null=all, 0=uncollected, 3=doing, 1=wish, 2=collect
const List<(int? value, String label)> _collectionFilterOptions = [
  (null, '显示全部'),
  (0, '未收藏'),
  (3, '在看'),
  (1, '想看'),
  (2, '看过'),
];

class _DatePreset {
  const _DatePreset({
    required this.key,
    required this.label,
    required this.start,
    required this.end,
  });

  final String key;
  final String label;
  final String start;
  final String end;
}

String _fmtDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

List<_DatePreset> _buildRangePresets(DateTime now) {
  final y = now.year;
  return [
    const _DatePreset(key: 'all', label: '全部', start: '', end: ''),
    _DatePreset(
      key: 'this_year',
      label: '今年',
      start: '$y-01-01',
      end: '$y-12-31',
    ),
    _DatePreset(
      key: 'last_3y',
      label: '近 3 年',
      start: '${y - 2}-01-01',
      end: '$y-12-31',
    ),
    _DatePreset(
      key: 'last_20y',
      label: '近 20 年',
      start: '${y - 19}-01-01',
      end: '$y-12-31',
    ),
  ];
}

List<_DatePreset> _buildSeasonPresets(DateTime now) {
  final quarterMonths = [1, 4, 7, 10];
  var year = now.year;
  var qIdx = (now.month - 1) ~/ 3; // 0..3
  final list = <_DatePreset>[];
  for (var i = 0; i < 6; i++) {
    final startMonth = quarterMonths[qIdx];
    final start = DateTime(year, startMonth, 1);
    final end = DateTime(year, startMonth + 3, 0);
    list.add(
      _DatePreset(
        key: 'season:$year-$startMonth',
        label: '$year年$startMonth月',
        start: _fmtDate(start),
        end: _fmtDate(end),
      ),
    );
    qIdx--;
    if (qIdx < 0) {
      qIdx = 3;
      year--;
    }
  }
  return list;
}

class _SearchFilterState {
  _SearchFilterState({
    this.sort = 'heat',
    List<String>? tags,
    this.dateKey = 'all',
    this.dateLabel = '不限日期',
    this.dateStart = '',
    this.dateEnd = '',
    this.minRating,
    this.rankedOnly = false,
    this.collectionFilter,
  }) : tags = List.of(tags ?? const []);

  String sort;
  List<String> tags;
  String dateKey;
  String dateLabel;
  String dateStart;
  String dateEnd;
  double? minRating;
  bool rankedOnly;
  int? collectionFilter;

  _SearchFilterState copy() => _SearchFilterState(
    sort: sort,
    tags: tags,
    dateKey: dateKey,
    dateLabel: dateLabel,
    dateStart: dateStart,
    dateEnd: dateEnd,
    minRating: minRating,
    rankedOnly: rankedOnly,
    collectionFilter: collectionFilter,
  );

  bool get hasDateFilter =>
      dateKey != 'all' && (dateStart.isNotEmpty || dateEnd.isNotEmpty);

  bool get hasAnyFilter =>
      tags.isNotEmpty ||
      hasDateFilter ||
      minRating != null ||
      rankedOnly ||
      collectionFilter != null;

  String get tagSummary => tags.isEmpty ? '不限题材' : tags.join('、');

  String get dateSummary => hasDateFilter ? dateLabel : '不限日期';

  String get ratingSummary {
    final parts = <String>[];
    if (minRating != null) parts.add('≥ ${minRating!.toStringAsFixed(1)} 分');
    if (rankedOnly) parts.add('仅看有排名');
    return parts.isEmpty ? '不限' : parts.join(' · ');
  }

  String get collectionSummary => _collectionFilterOptions
      .firstWhere(
        (e) => e.$1 == collectionFilter,
        orElse: () => (null, '显示全部'),
      )
      .$2;
}

class _SearchHistoryEntry {
  const _SearchHistoryEntry({
    this.keyword = '',
    this.tags = const [],
    this.personId,
    this.personName,
    this.sort = 'heat',
    this.dateKey = 'all',
    this.dateLabel = '不限日期',
    this.dateStart = '',
    this.dateEnd = '',
    this.minRating,
    this.rankedOnly = false,
    this.collectionFilter,
  });

  final String keyword;
  final List<String> tags;
  final int? personId;
  final String? personName;
  final String sort;
  final String dateKey;
  final String dateLabel;
  final String dateStart;
  final String dateEnd;
  final double? minRating;
  final bool rankedOnly;
  final int? collectionFilter;

  factory _SearchHistoryEntry.fromSearch(
    String keyword,
    _SearchFilterState filter, {
    int? personId,
    String? personName,
  }) => _SearchHistoryEntry(
    keyword: keyword.trim(),
    tags: List.of(filter.tags),
    personId: personId,
    personName: personName?.trim().isNotEmpty == true ? personName!.trim() : null,
    sort: filter.sort,
    dateKey: filter.dateKey,
    dateLabel: filter.dateLabel,
    dateStart: filter.dateStart,
    dateEnd: filter.dateEnd,
    minRating: filter.minRating,
    rankedOnly: filter.rankedOnly,
    collectionFilter: filter.collectionFilter,
  );

  _SearchFilterState toFilterState() => _SearchFilterState(
    sort: sort,
    tags: List.of(tags),
    dateKey: dateKey,
    dateLabel: dateLabel,
    dateStart: dateStart,
    dateEnd: dateEnd,
    minRating: minRating,
    rankedOnly: rankedOnly,
    collectionFilter: collectionFilter,
  );

  bool get hasDateFilter =>
      dateKey != 'all' && (dateStart.isNotEmpty || dateEnd.isNotEmpty);

  String get displayLabel {
    final parts = <String>[
      if (personName != null && personName!.isNotEmpty) personName!,
      if (keyword.isNotEmpty) keyword,
      if (tags.isNotEmpty) tags.join('、'),
      if (hasDateFilter) dateLabel,
      if (minRating != null) '≥${minRating!.toStringAsFixed(1)}',
      if (rankedOnly) '有排名',
      if (collectionFilter != null)
        _collectionFilterOptions
            .firstWhere(
              (e) => e.$1 == collectionFilter,
              orElse: () => (null, '显示全部'),
            )
            .$2,
    ];
    return parts.join(' · ');
  }

  String get identityKey {
    final map = toJson()..remove('sort');
    return jsonEncode(map);
  }

  Map<String, dynamic> toJson() => {
    'keyword': keyword,
    'tags': tags,
    if (personId != null) 'personId': personId,
    if (personName != null && personName!.isNotEmpty) 'personName': personName,
    'sort': sort,
    'dateKey': dateKey,
    'dateLabel': dateLabel,
    'dateStart': dateStart,
    'dateEnd': dateEnd,
    'minRating': minRating,
    'rankedOnly': rankedOnly,
    'collectionFilter': collectionFilter,
  };

  factory _SearchHistoryEntry.fromRaw(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) {
          return _SearchHistoryEntry(
            keyword: (decoded['keyword'] as String? ?? '').trim(),
            tags: [
              for (final t in decoded['tags'] as List? ?? const [])
                if (t is String && t.trim().isNotEmpty) t.trim(),
            ],
            personId: (decoded['personId'] as num?)?.toInt(),
            personName: (decoded['personName'] as String?)?.trim(),
            sort: (decoded['sort'] as String? ?? 'heat').trim(),
            dateKey: (decoded['dateKey'] as String? ?? 'all').trim(),
            dateLabel: (decoded['dateLabel'] as String? ?? '不限日期').trim(),
            dateStart: (decoded['dateStart'] as String? ?? '').trim(),
            dateEnd: (decoded['dateEnd'] as String? ?? '').trim(),
            minRating: (decoded['minRating'] as num?)?.toDouble(),
            rankedOnly: decoded['rankedOnly'] as bool? ?? false,
            collectionFilter: (decoded['collectionFilter'] as num?)?.toInt(),
          );
        }
      } catch (_) {}
    }
    // Backwards-compatible fallback for older plain-string history entries.
    final kw = trimmed.split(' · ').first.trim();
    return _SearchHistoryEntry(keyword: kw);
  }
}

/// Parses search input supporting both:
/// - `tag:后宫 tag:肉番` (explicit `tag:` prefix on every tag)
/// - `tag:后宫 肉番 轻改` (leading `tag:` followed by space-separated tags)
/// - `孤独摇滚 tag:音乐` (mixed keyword + tagged filter)
@visibleForTesting
({String keyword, List<String> tags}) parseBangumiSearchInput(String raw) {
  final normalized = raw.trim().replaceAll('tag：', 'tag:').replaceAll('TAG：', 'tag:');
  if (normalized.isEmpty) {
    return (keyword: '', tags: const []);
  }
  final tokens = normalized.split(RegExp(r'\s+'));
  final tagPrefix = RegExp(r'^tag:', caseSensitive: false);
  final startsWithTag = tagPrefix.hasMatch(tokens.first);

  final extractedTags = <String>[];
  final keywordParts = <String>[];

  for (final token in tokens) {
    if (token.isEmpty) continue;
    if (tagPrefix.hasMatch(token)) {
      final tag = token.replaceFirst(tagPrefix, '').trim();
      if (tag.isNotEmpty && !extractedTags.contains(tag)) {
        extractedTags.add(tag);
      }
    } else if (startsWithTag) {
      if (!extractedTags.contains(token)) {
        extractedTags.add(token);
      }
    } else {
      keywordParts.add(token);
    }
  }

  return (
    keyword: keywordParts.join(' ').trim(),
    tags: extractedTags,
  );
}

class BangumiSearchPage extends StatefulWidget {
  const BangumiSearchPage({
    super.key,
    this.collections = const {},
    this.nsfwOnly = false,
    this.initialTag,
    this.initialPersonId,
    this.initialPersonName,
    this.persistInitialTag = true,
  });

  final Map<int, int> collections;
  final bool nsfwOnly;
  final String? initialTag;
  final int? initialPersonId;
  final String? initialPersonName;
  final bool persistInitialTag;

  @override
  State<BangumiSearchPage> createState() => _BangumiSearchPageState();
}

class _BangumiSearchPageState extends State<BangumiSearchPage> {
  static const _maxHistory = 15;
  static const _prefetchTargetItems = 60; // Page 1 -> silently buffer to page 3

  String get _historyPrefKey => widget.nsfwOnly
      ? 'bangumi_search_history_nsfw_v1'
      : 'bangumi_search_history_v3';

  String? get _legacyHistoryPrefKey =>
      widget.nsfwOnly ? null : 'bangumi_search_history_v2';

  String get _savedTagsPrefKey => widget.nsfwOnly
      ? 'bangumi_saved_tags_nsfw_v1'
      : 'bangumi_saved_tags_v1';

  List<String> get _defaultTags =>
      widget.nsfwOnly ? kNsfwHotTags : kKazumiHotTags;

  final _service = BangumiDiscoveryService.instance;
  final _searchController = TextEditingController();
  late final FocusNode _searchFocus = FocusNode(
    onKeyEvent: (node, event) {
      if (event is KeyDownEvent &&
          (event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
        _submitFromBox(_searchController.text);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
  );
  final _scrollController = ScrollController();

  bool _showBackToTop = false;
  bool _managingHistory = false;
  late final int _routeHeroScope = identityHashCode(this);
  List<_SearchHistoryEntry> _history = const [];
  late List<String> _savedTags = List.of(_defaultTags);
  late final Map<int, int> _collections = Map.of(widget.collections);

  String _keyword = '';
  int? _activePersonId;
  String? _activePersonName;
  _SearchFilterState _filter = _SearchFilterState();

  final List<DiscoveryAnimeItem> _items = [];
  int _total = 0;
  int _offset = 0;
  int _searchGen = 0;
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasSearched = false;
  String? _error;
  bool _errorNeedsLogin = false;
  bool _errorNeedsDisableMirror = false;

  late final List<_DatePreset> _rangePresets = _buildRangePresets(
    DateTime.now(),
  );
  late final List<_DatePreset> _seasonPresets = _buildSeasonPresets(
    DateTime.now(),
  );

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScrollChanged);
    unawaited(_bootstrapSearch());
  }

  Future<void> _bootstrapSearch() async {
    await _loadHistory();
    await _loadSavedTags();
    if (!mounted) return;

    final personId = widget.initialPersonId;
    final personName = widget.initialPersonName?.trim() ?? '';
    if (personId != null && personId > 0) {
      _searchFocus.unfocus();
      final label = personName.isNotEmpty ? personName : '声优 #$personId';
      final composed = _composeSearchBoxText('', const [], personName: label);
      setState(() {
        _activePersonId = personId;
        _activePersonName = label;
        _keyword = '';
        _filter = _SearchFilterState(sort: 'heat');
        _searchController.text = composed;
        _searchController.selection = TextSelection.fromPosition(
          TextPosition(offset: composed.length),
        );
      });
      await _runSearch(reset: true, saveHistory: true);
      return;
    }

    final tag = widget.initialTag?.trim() ??
        (personName.isNotEmpty ? personName : '');
    if (tag.isEmpty) return;
    _searchFocus.unfocus();
    final composed = 'tag:$tag';
    setState(() {
      _activePersonId = null;
      _activePersonName = personName.isNotEmpty ? personName : null;
      _keyword = '';
      _filter = _SearchFilterState(sort: 'heat', tags: [tag]);
      _searchController.text = composed;
      _searchController.selection = TextSelection.fromPosition(
        TextPosition(offset: composed.length),
      );
    });
    await _runSearch(
      reset: true,
      saveHistory: true,
      persistTags: widget.persistInitialTag && personName.isEmpty,
    );
  }

  Future<void> _loadSavedTags() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getStringList(_savedTagsPrefKey);
      if (!mounted || stored == null) return;
      final cleaned = <String>[];
      for (final t in stored) {
        final v = t.trim();
        if (v.isNotEmpty && !cleaned.contains(v)) cleaned.add(v);
      }
      setState(() => _savedTags = cleaned);
    } catch (_) {}
  }

  Future<void> _updateSavedTags(List<String> tags) async {
    final cleaned = <String>[];
    for (final t in tags) {
      final v = t.trim();
      if (v.isNotEmpty && !cleaned.contains(v)) cleaned.add(v);
    }
    setState(() => _savedTags = cleaned);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_savedTagsPrefKey, cleaned);
    } catch (_) {}
  }

  void _rememberSearchedTags(Iterable<String> tags) {
    final next = List.of(_savedTags);
    var changed = false;
    final skipPerson = _activePersonName?.trim();
    for (final raw in tags) {
      final t = raw.trim();
      if (t.isEmpty) continue;
      // Never persist voice actor names or non-general genre tags (years,
      // studios, staff names, titles, etc.) into the filter tag bar.
      if (skipPerson != null && skipPerson.isNotEmpty && t == skipPerson) {
        continue;
      }
      if (!isGeneralGenreTag(t)) continue;
      if (!next.contains(t)) {
        next.add(t);
        changed = true;
      }
    }
    if (changed) {
      unawaited(_updateSavedTags(next));
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    _scrollController
      ..removeListener(_onScrollChanged)
      ..dispose();
    super.dispose();
  }

  void _onScrollChanged() {
    if (!_scrollController.hasClients) return;
    final show = _scrollController.offset > 900;
    if (show != _showBackToTop && mounted) {
      setState(() => _showBackToTop = show);
    }
  }

  void _scrollToTop() {
    if (!_scrollController.hasClients) return;
    unawaited(
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  Future<void> _loadHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final legacyKey = _legacyHistoryPrefKey;
      final rawList =
          prefs.getStringList(_historyPrefKey) ??
          (legacyKey == null ? null : prefs.getStringList(legacyKey)) ??
          const [];
      final parsed = <_SearchHistoryEntry>[];
      final seen = <String>{};
      for (final raw in rawList) {
        final entry = _SearchHistoryEntry.fromRaw(raw);
        if (entry.displayLabel.isEmpty) continue;
        if (seen.add(entry.identityKey)) parsed.add(entry);
      }
      if (!mounted) return;
      setState(() => _history = parsed);
    } catch (_) {}
  }

  Future<void> _persistHistory(List<_SearchHistoryEntry> list) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _historyPrefKey,
        [for (final e in list) jsonEncode(e.toJson())],
      );
    } catch (_) {}
  }

  Future<void> _recordHistory(_SearchHistoryEntry entry) async {
    if (entry.displayLabel.isEmpty) return;
    final key = entry.identityKey;
    final next = [
      entry,
      ..._history.where((e) => e.identityKey != key),
    ];
    if (next.length > _maxHistory) {
      next.removeRange(_maxHistory, next.length);
    }
    setState(() => _history = next);
    await _persistHistory(next);
  }

  Future<void> _removeHistoryItem(_SearchHistoryEntry entry) async {
    final key = entry.identityKey;
    final next = _history.where((e) => e.identityKey != key).toList();
    setState(() => _history = next);
    await _persistHistory(next);
  }

  Future<void> _clearHistory() async {
    setState(() {
      _history = const [];
      _managingHistory = false;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_historyPrefKey);
      final legacyKey = _legacyHistoryPrefKey;
      if (legacyKey != null) {
        await prefs.remove(legacyKey);
      }
    } catch (_) {}
  }

  /// Parses Kazumi-style inline `tag:xxx` tokens out of the search box, while
  /// stripping an optional leading `cv:<name>` prefix used in voice-actor mode.
  ({String keyword, List<String> tags, String? cvName}) _parseSearchBox(
    String raw,
  ) {
    final normalized = raw
        .trim()
        .replaceAll('cv：', 'cv:')
        .replaceAll('CV：', 'cv:');
    String? cvName;
    final remaining = <String>[];
    final cvPrefix = RegExp(r'^cv:', caseSensitive: false);
    for (final token in normalized.split(RegExp(r'\s+'))) {
      if (token.isEmpty) continue;
      if (cvPrefix.hasMatch(token)) {
        final v = token.replaceFirst(cvPrefix, '').trim();
        if (v.isNotEmpty) cvName = v;
      } else {
        remaining.add(token);
      }
    }
    final parsed = parseBangumiSearchInput(remaining.join(' '));
    return (keyword: parsed.keyword, tags: parsed.tags, cvName: cvName);
  }

  String _composeSearchBoxText(
    String kw,
    List<String> tags, {
    String? personName,
  }) {
    final parts = <String>[
      if (personName != null && personName.trim().isNotEmpty)
        'cv:${personName.trim()}',
      if (kw.trim().isNotEmpty) kw.trim(),
      for (final t in tags) 'tag:$t',
    ];
    return parts.join(' ');
  }

  String _sortLabelShort(String sort) {
    return switch (sort) {
      'heat' => '热度',
      'score' => '评分',
      'rank' => '排名',
      'match' => '相关度',
      _ => '热度',
    };
  }

  void _submitFromBox(String raw) {
    _searchFocus.unfocus();
    final parsed = _parseSearchBox(raw);
    final keepPerson =
        parsed.cvName != null &&
        _activePersonId != null &&
        parsed.cvName == _activePersonName;
    final mergedTags = List.of(parsed.tags);
    if (!keepPerson &&
        parsed.keyword.isEmpty &&
        mergedTags.isEmpty &&
        !_filter.hasAnyFilter) {
      _resetToIdle();
      return;
    }
    setState(() {
      if (!keepPerson) {
        _activePersonId = null;
        _activePersonName = null;
      }
      _keyword = parsed.keyword;
      _filter.tags = mergedTags;
      if (!keepPerson &&
          _keyword.isNotEmpty &&
          _filter.sort == 'heat' &&
          !_hasSearched) {
        _filter.sort = 'match';
      }
    });
    unawaited(_runSearch(reset: true, saveHistory: true));
  }

  void _resetToIdle() {
    _searchGen++;
    setState(() {
      _searchController.clear();
      _activePersonId = null;
      _activePersonName = null;
      _keyword = '';
      _filter = _SearchFilterState();
      _items.clear();
      _total = 0;
      _offset = 0;
      _loading = false;
      _loadingMore = false;
      _hasSearched = false;
      _error = null;
      _errorNeedsLogin = false;
      _errorNeedsDisableMirror = false;
    });
  }

  Future<void> _openFilterSheet() async {
    _searchFocus.unfocus();
    final draft = _filter.copy();
    final parsed = _parseSearchBox(_searchController.text);
    for (final t in parsed.tags) {
      if (!draft.tags.contains(t)) draft.tags.add(t);
    }

    final result = await showModalBottomSheet<_SearchFilterState>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _KazumiFilterSheet(
        initial: draft,
        rangePresets: _rangePresets,
        seasonPresets: _seasonPresets,
        availableTags: _savedTags,
        onTagsChanged: _updateSavedTags,
      ),
    );
    if (result == null || !mounted) return;

    setState(() {
      _keyword = parsed.keyword;
      _filter = result;
      final composed = _composeSearchBoxText(
        _keyword,
        _filter.tags,
        personName: _activePersonId != null ? _activePersonName : null,
      );
      _searchController.text = composed;
      _searchController.selection = TextSelection.fromPosition(
        TextPosition(offset: composed.length),
      );
    });

    if (_activePersonId == null && _keyword.isEmpty && !_filter.hasAnyFilter) {
      _resetToIdle();
      return;
    }
    unawaited(_runSearch(reset: true, saveHistory: true));
  }

  List<DiscoveryAnimeItem> _filterAndSortPersonCasts(
    List<BangumiPersonCastItem> all,
  ) {
    final kw = _keyword.trim().toLowerCase();
    final start = _filter.hasDateFilter ? _filter.dateStart : '';
    final end = _filter.hasDateFilter ? _filter.dateEnd : '';
    final minRating = _filter.minRating;

    final filtered = <BangumiPersonCastItem>[];
    for (final entry in all) {
      final item = entry.item;
      if (item.nsfw != widget.nsfwOnly) continue;
      if (kw.isNotEmpty) {
        final matchKw =
            item.nameCn.toLowerCase().contains(kw) ||
            item.name.toLowerCase().contains(kw);
        if (!matchKw) continue;
      }
      if (_filter.tags.isNotEmpty) {
        final ok = _filter.tags.every((tag) {
          final lower = tag.toLowerCase();
          return entry.metaTags.any((m) => m.toLowerCase() == lower) ||
              item.nameCn.toLowerCase().contains(lower) ||
              item.name.toLowerCase().contains(lower);
        });
        if (!ok) continue;
      }
      if (start.isNotEmpty || end.isNotEmpty) {
        final d = item.airDate;
        if (d.isEmpty) continue;
        if (start.isNotEmpty && d.compareTo(start) < 0) continue;
        if (end.isNotEmpty && d.compareTo(end) > 0) continue;
      }
      if (minRating != null) {
        if ((item.rating ?? 0) < minRating) continue;
      }
      if (_filter.rankedOnly && entry.rank <= 0) continue;
      filtered.add(entry);
    }

    int roleOrder(int r) => r > 0 ? r : 99;
    filtered.sort((a, b) {
      switch (_filter.sort) {
        case 'score':
          final sc = (b.item.rating ?? 0).compareTo(a.item.rating ?? 0);
          if (sc != 0) return sc;
          return b.item.ratingTotal.compareTo(a.item.ratingTotal);
        case 'rank':
          final aRanked = a.rank > 0;
          final bRanked = b.rank > 0;
          if (aRanked != bRanked) return aRanked ? -1 : 1;
          if (aRanked && bRanked) {
            final rc = a.rank.compareTo(b.rank);
            if (rc != 0) return rc;
          }
          return b.item.ratingTotal.compareTo(a.item.ratingTotal);
        case 'match':
          final roleCmp = roleOrder(a.roleType).compareTo(roleOrder(b.roleType));
          if (roleCmp != 0) return roleCmp;
          return b.item.ratingTotal.compareTo(a.item.ratingTotal);
        case 'heat':
        default:
          final hc = b.item.ratingTotal.compareTo(a.item.ratingTotal);
          if (hc != 0) return hc;
          final sc = (b.item.rating ?? 0).compareTo(a.item.rating ?? 0);
          if (sc != 0) return sc;
          final roleCmp = roleOrder(a.roleType).compareTo(roleOrder(b.roleType));
          if (roleCmp != 0) return roleCmp;
          return b.item.airDate.compareTo(a.item.airDate);
      }
    });

    return [for (final e in filtered) e.item];
  }

  Future<void> _runSearch({
    required bool reset,
    required bool saveHistory,
    bool persistTags = true,
  }) async {
    int gen;
    if (reset) {
      gen = ++_searchGen;
      setState(() {
        _loading = true;
        _loadingMore = false;
        _error = null;
        _errorNeedsLogin = false;
        _errorNeedsDisableMirror = false;
        _hasSearched = true;
        _offset = 0;
      });
      if (saveHistory) {
        if (persistTags && _filter.tags.isNotEmpty) {
          _rememberSearchedTags(_filter.tags);
        }
        final entry = _SearchHistoryEntry.fromSearch(
          _keyword,
          _filter,
          personId: _activePersonId,
          personName: _activePersonId != null ? _activePersonName : null,
        );
        if (entry.displayLabel.isNotEmpty) {
          unawaited(_recordHistory(entry));
        }
      }
    } else {
      gen = _searchGen;
      if (_loading || _loadingMore) return;
      if (_activePersonId != null) return; // All CV items already loaded.
      if (_total > 0 && _items.length >= _total) return;
      setState(() => _loadingMore = true);
    }

    // Voice-actor full cast API mode (next.bgm.tv/p1/persons/{id}/casts).
    final personId = _activePersonId;
    if (personId != null && reset) {
      try {
        final allCasts = await _service.fetchPersonCastAnime(personId);
        if (!mounted || gen != _searchGen) return;
        final resolved = _filterAndSortPersonCasts(allCasts);
        setState(() {
          _items
            ..clear()
            ..addAll(resolved);
          _total = resolved.length;
          _offset = resolved.length;
          _loading = false;
          _loadingMore = false;
          _error = null;
        });
        CoverRepository.instance.warmLibrary(
          resolved.take(36).map((e) => e.coverUrl),
          BangumiMirrorService.instance,
        );
        return;
      } catch (_) {
        // Fall through to tag-based search if next.bgm.tv is temporarily unreachable.
        if (!mounted || gen != _searchGen) return;
      }
    }

    const perPage = 20;
    final reqOffset = reset ? 0 : _offset;
    final effectiveTags = List.of(_filter.tags);
    if (personId != null &&
        _activePersonName != null &&
        _activePersonName!.isNotEmpty &&
        !effectiveTags.contains(_activePersonName)) {
      effectiveTags.add(_activePersonName!);
    }

    try {
      if (reset && widget.nsfwOnly && !(await _service.hasNsfwAuthAvailable())) {
        final hasLogin = await _service.hasAuthToken();
        if (!mounted || gen != _searchGen) return;
        setState(() {
          _items.clear();
          _total = 0;
          _loading = false;
          _loadingMore = false;
          _errorNeedsLogin = !hasLogin;
          _errorNeedsDisableMirror = hasLogin;
          _error = !hasLogin
              ? '搜索里番需要登录 Bangumi 账号（支持一键登录或个人 Token）'
              : '搜索里番需直连 Bangumi 官方接口，请先关闭反向代理';
        });
        return;
      }
      final res = await _service.searchSubjects(
        keyword: _keyword,
        tags: effectiveTags,
        dateStart: _filter.hasDateFilter ? _filter.dateStart : null,
        dateEnd: _filter.hasDateFilter ? _filter.dateEnd : null,
        sort: _filter.sort,
        minRating: _filter.minRating,
        rankedOnly: _filter.rankedOnly,
        nsfw: widget.nsfwOnly,
        limit: perPage,
        offset: reqOffset,
      );
      if (!mounted || gen != _searchGen) return;
      setState(() {
        if (reset) {
          _items
            ..clear()
            ..addAll(res.items);
          _offset = res.consumed;
        } else {
          final seen = _items.map((e) => e.id).toSet();
          for (final it in res.items) {
            if (seen.add(it.id)) _items.add(it);
          }
          _offset += res.consumed;
        }
        _total = res.total;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
      CoverRepository.instance.warmLibrary(
        res.items.map((e) => e.coverUrl),
        BangumiMirrorService.instance,
      );
      // Buffer ahead to page 3 (60 items) right after page 1 renders so scrolling
      // feels instant without waiting for spinners.
      if (reset &&
          res.consumed >= perPage &&
          (_total == 0 || _offset < _total) &&
          _offset < _prefetchTargetItems) {
        unawaited(_prefetchAhead(gen));
      }
    } catch (e) {
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (reset) _error = _friendlySearchError(e);
      });
    }
  }

  String _friendlySearchError(Object error) {
    final msg = error.toString();
    if (error is TimeoutException || msg.contains('TimeoutException')) {
      return 'Bangumi 服务器响应超时，请点击重试';
    }
    if (msg.contains('SocketException') || msg.contains('HandshakeException')) {
      return '网络连接异常，请检查网络或代理设置后重试';
    }
    return msg;
  }

  Future<void> _prefetchAhead(int gen) async {
    const perPage = 20;
    while (mounted && gen == _searchGen && _offset < _prefetchTargetItems) {
      if (_total > 0 && _offset >= _total) break;
      if (_loading || _loadingMore) break;
      final reqOffset = _offset;
      try {
        final res = await _service.searchSubjects(
          keyword: _keyword,
          tags: List.of(_filter.tags),
          dateStart: _filter.hasDateFilter ? _filter.dateStart : null,
          dateEnd: _filter.hasDateFilter ? _filter.dateEnd : null,
          sort: _filter.sort,
          minRating: _filter.minRating,
          rankedOnly: _filter.rankedOnly,
          nsfw: widget.nsfwOnly,
          limit: perPage,
          offset: reqOffset,
        );
        if (!mounted || gen != _searchGen) break;
        if (res.consumed == 0) break;
        setState(() {
          final seen = _items.map((e) => e.id).toSet();
          for (final it in res.items) {
            if (seen.add(it.id)) _items.add(it);
          }
          _offset += res.consumed;
          _total = res.total;
        });
        CoverRepository.instance.warmLibrary(
          res.items.map((e) => e.coverUrl),
          BangumiMirrorService.instance,
        );
        if (res.consumed < perPage) break;
      } catch (_) {
        break;
      }
    }
  }

  List<DiscoveryAnimeItem> _visibleItems() {
    final filterType = _filter.collectionFilter;
    if (filterType == null) return _items;
    if (filterType == 0) {
      return _items
          .where((it) => !_collections.containsKey(it.id))
          .toList();
    }
    return _items.where((it) => _collections[it.id] == filterType).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: _showBackToTop
          ? FloatingActionButton.small(
              tooltip: '回到顶部',
              onPressed: _scrollToTop,
              child: const Icon(Icons.arrow_upward_rounded),
            )
          : null,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildTopHeader(context),
            _buildSearchPill(context),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: !_hasSearched
                    ? KeyedSubtree(
                        key: const ValueKey('search-idle'),
                        child: _buildIdleBody(context),
                      )
                    : KeyedSubtree(
                        key: const ValueKey('search-results'),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildResultsHeader(context),
                            Expanded(
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 220),
                                switchInCurve: Curves.easeOutCubic,
                                switchOutCurve: Curves.easeInCubic,
                                child: KeyedSubtree(
                                  key: ValueKey(
                                    'results_${_loading}_${_error != null}_${_items.isEmpty}',
                                  ),
                                  child: _buildResultsBody(context),
                                ),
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
    );
  }

  Widget _buildTopHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 12, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: '返回',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 4),
          Text(
            '番剧搜索',
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          if (widget.nsfwOnly) ...[
            const SizedBox(width: 8),
            const NsfwModeIcon(active: true, size: 20),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchPill(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: TextField(
            controller: _searchController,
            focusNode: _searchFocus,
            autofocus:
                !_hasSearched &&
                (widget.initialTag == null ||
                    widget.initialTag!.trim().isEmpty),
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() {}),
            onSubmitted: _submitFromBox,
            decoration: InputDecoration(
              filled: true,
              fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.65),
              prefixIcon: const Icon(Icons.search),
              hintText: '搜索番剧名称',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(28),
                borderSide: BorderSide.none,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 14,
              ),
              suffixIcon: _searchController.text.isNotEmpty || _hasSearched
                  ? IconButton(
                      tooltip: '清空',
                      icon: const Icon(Icons.close),
                      onPressed: _resetToIdle,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIdleBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            // Kazumi-style "按条件查找" entry
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: _openFilterSheet,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    Icon(Icons.tune, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '按条件查找',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '题材、放送时间与评分',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (_history.isNotEmpty) ...[
              Row(
                children: [
                  Text(
                    '最近搜索',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  if (_managingHistory)
                    TextButton(
                      onPressed: _clearHistory,
                      child: const Text('清空全部'),
                    ),
                  TextButton(
                    onPressed: () =>
                        setState(() => _managingHistory = !_managingHistory),
                    child: Text(_managingHistory ? '完成' : '管理'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              for (final entry in _history)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                  leading: Icon(
                    entry.personId != null
                        ? Icons.record_voice_over_outlined
                        : (entry.keyword.isEmpty && entry.tags.isNotEmpty)
                        ? Icons.tag
                        : (entry.keyword.isEmpty &&
                              entry.tags.isEmpty &&
                              entry.hasDateFilter)
                        ? Icons.calendar_today_outlined
                        : Icons.history,
                    color: scheme.onSurfaceVariant,
                    size: 20,
                  ),
                  title: Text(
                    entry.displayLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: _managingHistory
                      ? IconButton(
                          tooltip: '删除',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => _removeHistoryItem(entry),
                        )
                      : IconButton(
                          tooltip: '填入搜索框',
                          icon: Icon(
                            Icons.north_west,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          ),
                          onPressed: () {
                            final restored = entry.toFilterState();
                            final composed = _composeSearchBoxText(
                              entry.keyword,
                              restored.tags,
                              personName: entry.personId != null
                                  ? entry.personName
                                  : null,
                            );
                            setState(() {
                              _activePersonId = entry.personId;
                              _activePersonName = entry.personName;
                              _keyword = entry.keyword;
                              _filter = restored;
                              _searchController.text = composed;
                              _searchController.selection =
                                  TextSelection.fromPosition(
                                    TextPosition(offset: composed.length),
                                  );
                            });
                            _searchFocus.requestFocus();
                          },
                        ),
                  onTap: () {
                    if (_managingHistory) {
                      unawaited(_removeHistoryItem(entry));
                      return;
                    }
                    final restored = entry.toFilterState();
                    final composed = _composeSearchBoxText(
                      entry.keyword,
                      restored.tags,
                      personName: entry.personId != null
                          ? entry.personName
                          : null,
                    );
                    setState(() {
                      _activePersonId = entry.personId;
                      _activePersonName = entry.personName;
                      _keyword = entry.keyword;
                      _filter = restored;
                      _searchController.text = composed;
                      _searchController.selection = TextSelection.fromPosition(
                        TextPosition(offset: composed.length),
                      );
                    });
                    unawaited(_runSearch(reset: true, saveHistory: true));
                  },
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildResultsHeader(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final visible = _visibleItems();
    final countText = _filter.collectionFilter != null
        ? '${visible.length} 部番剧'
        : '${_total > 0 ? _total : visible.length} 部番剧';

    final summaryParts = <String>[
      if (_activePersonId != null &&
          _activePersonName != null &&
          _activePersonName!.isNotEmpty)
        'CV: $_activePersonName',
      ..._filter.tags,
      if (_filter.hasDateFilter) _filter.dateLabel,
      if (_filter.minRating != null) '≥${_filter.minRating!.toStringAsFixed(1)}',
      if (_filter.rankedOnly) '有排名',
      if (_filter.collectionFilter != null) _filter.collectionSummary,
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '搜索结果',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  countText,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (summaryParts.isNotEmpty)
                  Text(
                    summaryParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            tooltip: '切换排序',
            initialValue: _filter.sort,
            onSelected: (value) {
              if (_filter.sort == value) return;
              setState(() => _filter.sort = value);
              unawaited(_runSearch(reset: true, saveHistory: false));
            },
            itemBuilder: (_) => [
              for (final (val, label) in _sortOptions)
                PopupMenuItem(
                  value: val,
                  child: Row(
                    children: [
                      Icon(
                        _filter.sort == val ? Icons.check : Icons.sort,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(label),
                    ],
                  ),
                ),
            ],
            child: SizedBox(
              height: 40,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      _sortLabelShort(_filter.sort),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.keyboard_arrow_down, size: 18),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '筛选番剧',
            icon: const Icon(Icons.tune),
            onPressed: _openFilterSheet,
          ),
        ],
      ),
    );
  }

  Widget _buildResultsBody(BuildContext context) {
    if (_loading) {
      return const DiscoveryPosterSkeletonGrid(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 20),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _errorNeedsLogin
                    ? Icons.lock_outline_rounded
                    : _errorNeedsDisableMirror
                    ? Icons.route_outlined
                    : Icons.cloud_off_outlined,
                size: 44,
              ),
              const SizedBox(height: 12),
              Text(
                _errorNeedsLogin
                    ? '需要登录 Bangumi 账号'
                    : _errorNeedsDisableMirror
                    ? '需先关闭反向代理'
                    : '搜索失败',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              if (_errorNeedsLogin)
                FilledButton.icon(
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            const SettingsPage(active: true, embedded: false),
                      ),
                    );
                    if (mounted) {
                      unawaited(_runSearch(reset: true, saveHistory: false));
                    }
                  },
                  icon: const Icon(Icons.login_rounded, size: 18),
                  label: const Text('去登录'),
                )
              else if (_errorNeedsDisableMirror)
                FilledButton.tonalIcon(
                  onPressed: () async {
                    final container = ProviderScope.containerOf(
                      context,
                      listen: false,
                    );
                    await BangumiMirrorService.instance.disable();
                    try {
                      await container
                          .read(bangumiMirrorProvider.notifier)
                          .set(false);
                    } catch (_) {}
                    if (mounted) {
                      unawaited(_runSearch(reset: true, saveHistory: false));
                    }
                  },
                  icon: const Icon(Icons.route_outlined, size: 18),
                  label: const Text('关闭反代并重试'),
                )
              else
                FilledButton.tonalIcon(
                  onPressed: () => _runSearch(reset: true, saveHistory: false),
                  icon: const Icon(Icons.refresh),
                  label: const Text('重试'),
                ),
            ],
          ),
        ),
      );
    }

    final visible = _visibleItems();
    if (visible.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '未找到符合条件的番剧，试试放宽筛选条件',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final hasMore = _total <= 0 || _items.length < _total;
    final footerText = _loadingMore
        ? null
        : hasMore
        ? '已加载 ${_items.length} / $_total 部，继续下滑加载更多'
        : '已加载全部 ${_items.length} 部';

    final now = DateTime.now();
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.axis == Axis.vertical &&
            n.metrics.pixels >= n.metrics.maxScrollExtent - 1200) {
          unawaited(_runSearch(reset: false, saveHistory: false));
        }
        return false;
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          return CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              buildDiscoveryPosterSliver(
                context: context,
                maxWidth: constraints.maxWidth,
                items: visible,
                now: now,
                collections: _collections,
                heroTagBuilder: (item) =>
                    'search-$_routeHeroScope-cover-${item.id}',
                onItemTap: (item) {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => BangumiSubjectDetailPage(
                        item: item,
                        nsfwMode: widget.nsfwOnly,
                        collections: _collections,
                        coverHeroTag:
                            'search-$_routeHeroScope-cover-${item.id}',
                        onCollectionChanged: (id, type) {
                          setState(() {
                            if (type == 0) {
                              _collections.remove(id);
                            } else {
                              _collections[id] = type;
                            }
                          });
                        },
                      ),
                    ),
                  );
                },
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                  child: Center(
                    child: _loadingMore
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : Text(
                            footerText ?? '',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                          ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _KazumiFilterSheet extends StatefulWidget {
  const _KazumiFilterSheet({
    required this.initial,
    required this.rangePresets,
    required this.seasonPresets,
    required this.availableTags,
    required this.onTagsChanged,
  });

  final _SearchFilterState initial;
  final List<_DatePreset> rangePresets;
  final List<_DatePreset> seasonPresets;
  final List<String> availableTags;
  final ValueChanged<List<String>> onTagsChanged;

  @override
  State<_KazumiFilterSheet> createState() => _KazumiFilterSheetState();
}

class _KazumiFilterSheetState extends State<_KazumiFilterSheet> {
  late _SearchFilterState _draft = widget.initial.copy();
  late final List<String> _availableTags = List.of(widget.availableTags);
  final _customTagController = TextEditingController();

  bool _tagsExpanded = true;
  bool _editingTags = false;
  bool _yearsExpanded = true;
  bool _ratingExpanded = false;
  bool _collectionExpanded = false;

  @override
  void initState() {
    super.initState();
    // Ensure any tag currently active in the draft appears in the list.
    var changed = false;
    for (final tag in _draft.tags) {
      if (!_availableTags.contains(tag)) {
        _availableTags.add(tag);
        changed = true;
      }
    }
    if (changed) {
      widget.onTagsChanged(List.of(_availableTags));
    }
  }

  @override
  void dispose() {
    _customTagController.dispose();
    super.dispose();
  }

  void _toggleTag(String tag) {
    setState(() {
      if (_draft.tags.contains(tag)) {
        _draft.tags.remove(tag);
      } else {
        _draft.tags.add(tag);
      }
    });
  }

  void _addCustomTag() {
    final tag = _customTagController.text.trim();
    if (tag.isEmpty) return;
    setState(() {
      if (!_availableTags.contains(tag)) {
        _availableTags.add(tag);
        widget.onTagsChanged(List.of(_availableTags));
      }
      if (!_draft.tags.contains(tag)) _draft.tags.add(tag);
      _customTagController.clear();
    });
  }

  void _deleteTag(String tag) {
    setState(() {
      _availableTags.remove(tag);
      _draft.tags.remove(tag);
    });
    widget.onTagsChanged(List.of(_availableTags));
  }

  void _moveTag(String tag, int newIndex) {
    final oldIndex = _availableTags.indexOf(tag);
    if (oldIndex < 0) return;
    final clamped = newIndex.clamp(0, _availableTags.length - 1);
    if (oldIndex == clamped) return;
    setState(() {
      final item = _availableTags.removeAt(oldIndex);
      _availableTags.insert(clamped, item);
    });
    widget.onTagsChanged(List.of(_availableTags));
  }

  void _selectDatePreset(_DatePreset preset) {
    setState(() {
      _draft.dateKey = preset.key;
      _draft.dateLabel = preset.key == 'all' ? '不限日期' : preset.label;
      _draft.dateStart = preset.start;
      _draft.dateEnd = preset.end;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      minChildSize: 0.5,
      maxChildSize: 0.92,
      builder: (ctx, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
            child: Row(
              children: [
                Text(
                  '筛选番剧',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '关闭',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              children: [
                // Sort dropdown card
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.55,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '排序方式',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isExpanded: true,
                          value: _draft.sort,
                          items: [
                            for (final (val, label) in _sortOptions)
                              DropdownMenuItem(value: val, child: Text(label)),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _draft.sort = v);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                // Tags accordion
                _buildAccordionHeader(
                  title: '题材标签',
                  subtitle: _draft.tagSummary,
                  expanded: _tagsExpanded,
                  onTap: () => setState(() => _tagsExpanded = !_tagsExpanded),
                ),
                _buildAnimatedSection(
                  expanded: _tagsExpanded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 4),
                      DismissibleHintBanner(
                        prefKey: _editingTags
                            ? 'search_tags_edit_tip_v1'
                            : 'search_tags_tip_v1',
                        text: _editingTags
                            ? '拖动标签调整顺序，点右上角 × 删除'
                            : '点选筛选 · 长按标签可删除或拖动移位',
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          for (var i = 0; i < _availableTags.length; i++)
                            _buildTagChip(_availableTags[i], i, scheme),
                          if (_editingTags)
                            TweenAnimationBuilder<double>(
                              tween: Tween(begin: 0.0, end: 1.0),
                              duration: const Duration(milliseconds: 200),
                              curve: Curves.easeOutBack,
                              builder: (context, t, child) => Opacity(
                                opacity: t.clamp(0.0, 1.0),
                                child: Transform.scale(scale: t, child: child),
                              ),
                              child: ActionChip(
                                avatar: Icon(
                                  Icons.check,
                                  size: 16,
                                  color: scheme.onPrimaryContainer,
                                ),
                                label: Text(
                                  '完成',
                                  style: TextStyle(
                                    color: scheme.onPrimaryContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                backgroundColor: scheme.primaryContainer,
                                side: BorderSide.none,
                                onPressed: () =>
                                    setState(() => _editingTags = false),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _customTagController,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => _addCustomTag(),
                              decoration: InputDecoration(
                                isDense: true,
                                filled: true,
                                fillColor: scheme.surfaceContainerHighest
                                    .withValues(alpha: 0.55),
                                hintText: '自定义标签',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filledTonal(
                            tooltip: '添加标签',
                            icon: const Icon(Icons.add),
                            onPressed: _addCustomTag,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 24),
                // Date range & Season quick-pick accordion
                _buildAccordionHeader(
                  title: '放送时间',
                  subtitle: _draft.dateSummary,
                  expanded: _yearsExpanded,
                  onTap: () => setState(() => _yearsExpanded = !_yearsExpanded),
                ),
                _buildAnimatedSection(
                  expanded: _yearsExpanded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 8),
                      Text(
                        '时间范围',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in widget.rangePresets)
                            ChoiceChip(
                              label: Text(preset.label),
                              selected: _draft.dateKey == preset.key,
                              showCheckmark: false,
                              onSelected: (_) => _selectDatePreset(preset),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '季度快捷选',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in widget.seasonPresets)
                            ChoiceChip(
                              label: Text(preset.label),
                              selected: _draft.dateKey == preset.key,
                              showCheckmark: false,
                              onSelected: (_) => _selectDatePreset(preset),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 24),
                // Rating & Rank accordion
                _buildAccordionHeader(
                  title: '评分与排名',
                  subtitle: _draft.ratingSummary,
                  expanded: _ratingExpanded,
                  onTap: () =>
                      setState(() => _ratingExpanded = !_ratingExpanded),
                ),
                _buildAnimatedSection(
                  expanded: _ratingExpanded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final (val, label) in _ratingOptions)
                            ChoiceChip(
                              label: Text(label),
                              selected: _draft.minRating == val,
                              showCheckmark: false,
                              onSelected: (_) =>
                                  setState(() => _draft.minRating = val),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                        ],
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('仅看有排名条目'),
                        value: _draft.rankedOnly,
                        onChanged: (v) =>
                            setState(() => _draft.rankedOnly = v),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 24),
                // Collection status accordion
                _buildAccordionHeader(
                  title: '收藏状态',
                  subtitle: _draft.collectionSummary,
                  expanded: _collectionExpanded,
                  onTap: () => setState(
                    () => _collectionExpanded = !_collectionExpanded,
                  ),
                ),
                _buildAnimatedSection(
                  expanded: _collectionExpanded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final (val, label) in _collectionFilterOptions)
                            ChoiceChip(
                              label: Text(label),
                              selected: _draft.collectionFilter == val,
                              showCheckmark: false,
                              onSelected: (_) =>
                                  setState(() => _draft.collectionFilter = val),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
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
          // Fixed bottom bar
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Row(
              children: [
                TextButton(
                  onPressed: () => setState(() => _draft = _SearchFilterState()),
                  child: const Text('重置'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(_draft),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(24),
                      ),
                    ),
                    child: const Text('查看结果'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAnimatedSection({
    required bool expanded,
    required Widget child,
  }) {
    return ClipRect(
      child: AnimatedSize(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeInOutCubic,
        alignment: Alignment.topCenter,
        child: AnimatedOpacity(
          opacity: expanded ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: expanded ? child : const SizedBox.shrink(),
        ),
      ),
    );
  }

  Widget _buildTagChip(String tag, int index, ColorScheme scheme) {
    final baseChip = FilterChip(
      label: Text(tag),
      selected: _draft.tags.contains(tag),
      showCheckmark: !_editingTags,
      onSelected: (_) {
        if (!_editingTags) _toggleTag(tag);
      },
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
      ),
    );

    final badgedChip = Stack(
      clipBehavior: Clip.none,
      children: [
        baseChip,
        Positioned(
          top: -6,
          right: -6,
          child: IgnorePointer(
            ignoring: !_editingTags,
            child: AnimatedScale(
              scale: _editingTags ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutBack,
              child: AnimatedOpacity(
                opacity: _editingTags ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 160),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _deleteTag(tag),
                  child: Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: scheme.error,
                      shape: BoxShape.circle,
                      border: Border.all(color: scheme.surface, width: 1.5),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.close,
                      size: 11,
                      color: scheme.onError,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );

    if (!_editingTags) {
      return GestureDetector(
        onLongPress: () => setState(() => _editingTags = true),
        child: badgedChip,
      );
    }

    return DragTarget<String>(
      onWillAcceptWithDetails: (details) => details.data != tag,
      onAcceptWithDetails: (details) => _moveTag(details.data, index),
      builder: (context, candidateData, _) {
        final isHovered = candidateData.isNotEmpty;
        return Draggable<String>(
          data: tag,
          feedback: Material(
            color: Colors.transparent,
            elevation: 6,
            borderRadius: BorderRadius.circular(10),
            child: Opacity(opacity: 0.92, child: baseChip),
          ),
          childWhenDragging: Opacity(opacity: 0.3, child: baseChip),
          child: DecoratedBox(
            decoration: isHovered
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: scheme.primary, width: 1.5),
                  )
                : const BoxDecoration(),
            child: badgedChip,
          ),
        );
      },
    );
  }

  Widget _buildAccordionHeader({
    required String title,
    required String subtitle,
    required bool expanded,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            AnimatedRotation(
              turns: expanded ? 0.5 : 0.0,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeInOutCubic,
              child: Icon(
                Icons.keyboard_arrow_down,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

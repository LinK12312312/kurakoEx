import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../services/bangumi_discovery_service.dart';
import '../services/bangumi_mirror.dart';
import '../services/cover_repository.dart';
import '../state/providers.dart';
import '../widgets/discovery_poster_card.dart';
import '../widgets/nsfw_mode_icon.dart';
import 'bangumi_search_page.dart';
import 'bangumi_subject_detail_page.dart';
import 'settings_page.dart';

enum _HomeMode { recentHot, seasonal }

enum _AiringFilter { all, ongoing, finished }

enum _HotErrorKind { generic, nsfwNeedsLogin, nsfwMirrorActive }

class BangumiDiscoveryHomePage extends StatefulWidget {
  const BangumiDiscoveryHomePage({super.key, this.onBackStateChanged});

  final VoidCallback? onBackStateChanged;

  @override
  State<BangumiDiscoveryHomePage> createState() =>
      BangumiDiscoveryHomePageState();
}

class BangumiDiscoveryHomePageState extends State<BangumiDiscoveryHomePage> {
  bool get canConsumeBack => _nsfwMode || _mode == _HomeMode.seasonal;

  bool handleBack() {
    if (_nsfwMode) {
      _toggleNsfwMode();
      return true;
    }
    if (_mode == _HomeMode.seasonal) {
      _switchMode(_HomeMode.recentHot);
      return true;
    }
    return false;
  }

  final _service = BangumiDiscoveryService.instance;
  final _scrollController = ScrollController();

  bool _showBackToTop = false;
  bool _nsfwMode = false;

  _HomeMode _mode = _HomeMode.recentHot;
  String _hotSort = 'heat'; // 'heat' | 'score' | 'rank'
  int _hotWindowDays = 180; // 90 | 180 | 365 | 0 (all)
  _AiringFilter _airingFilter = _AiringFilter.all;
  bool _prefillingFilter = false;

  // Recent Hot state
  final List<DiscoveryAnimeItem> _hotItems = [];
  int _hotTotal = 0;
  int _hotServerOffset = 0;
  int _hotLoadGen = 0;
  bool _hotLoading = true;
  bool _hotLoadingMore = false;
  String? _hotError;
  _HotErrorKind _hotErrorKind = _HotErrorKind.generic;
  Timer? _slowLoadTimer;
  bool _showSlowNetworkHint = false;
  bool _enablingMirror = false;

  // Separate in-memory snapshots so switching between 表 and 里 is instant.
  ({
    List<DiscoveryAnimeItem> items,
    int total,
    int serverOffset,
    String sort,
    int windowDays,
  })?
  _sfwSnapshot;
  ({
    List<DiscoveryAnimeItem> items,
    int total,
    int serverOffset,
    String sort,
    int windowDays,
  })?
  _nsfwSnapshot;

  // Seasonal Calendar state
  Map<int, List<DiscoveryAnimeItem>>? _calendarByWeekday;
  bool _calendarLoading = false;
  String? _calendarError;
  final int _todayWeekday = DateTime.now().weekday; // 1=Mon .. 7=Sun
  late int _selectedWeekday = _todayWeekday; // 0=All this week, 1..7

  // Bangumi user collection statuses: subjectId -> 1:想看, 2:看过, 3:在看
  Map<int, int> _collections = const {};
  bool _syncingCollections = false;

  static const List<(int weekday, String label)> _weekdayTabs = [
    (0, '本周全部'),
    (7, '星期日'),
    (1, '星期一'),
    (2, '星期二'),
    (3, '星期三'),
    (4, '星期四'),
    (5, '星期五'),
    (6, '星期六'),
  ];

  static const List<(int days, String label)> _windowOptions = [
    (90, '近 3 个月'),
    (180, '近 6 个月'),
    (365, '近 1 年'),
    (0, '不限时间'),
  ];

  @override
  void initState() {
    super.initState();
    _service.airingStatusRevision.addListener(_onAiringStatusChanged);
    _scrollController.addListener(_onScrollChanged);
    unawaited(_bootstrap());
  }

  void _onAiringStatusChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _service.airingStatusRevision.removeListener(_onAiringStatusChanged);
    _slowLoadTimer?.cancel();
    _scrollController
      ..removeListener(_onScrollChanged)
      ..dispose();
    super.dispose();
  }

  void _startSlowLoadTimer() {
    _slowLoadTimer?.cancel();
    if (_showSlowNetworkHint) {
      setState(() => _showSlowNetworkHint = false);
    }
    if (_nsfwMode || BangumiMirrorService.instance.enabled) return;
    _slowLoadTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      if (_hotLoading &&
          _hotItems.isEmpty &&
          !_nsfwMode &&
          !BangumiMirrorService.instance.enabled) {
        setState(() => _showSlowNetworkHint = true);
      }
    });
  }

  void _clearSlowLoadTimer() {
    _slowLoadTimer?.cancel();
    _slowLoadTimer = null;
    if (_showSlowNetworkHint && mounted) {
      _showSlowNetworkHint = false;
    }
  }

  Future<void> _enableMirrorAndReload() async {
    if (_enablingMirror) return;
    setState(() => _enablingMirror = true);
    try {
      var verified = await BangumiMirrorService.instance.enableDirect();
      if (!verified && mounted) {
        verified = await BangumiMirrorService.instance.verifyAndEnable(context);
      }
      if (!mounted) return;
      try {
        await ProviderScope.containerOf(
          context,
          listen: false,
        ).read(bangumiMirrorProvider.notifier).set(verified);
      } catch (_) {}
      if (!mounted) return;
      if (verified) {
        setState(() {
          _enablingMirror = false;
          _showSlowNetworkHint = false;
          _hotError = null;
        });
        unawaited(_loadRecentHot(reset: true, clearFirst: true));
        if (_calendarByWeekday == null) {
          unawaited(_loadCalendar(force: true, silent: true));
        }
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              BangumiMirrorService.instance.message ??
                  bangumiMirrorFailureMessage,
            ),
          ),
        );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                BangumiMirrorService.instance.message ??
                    bangumiMirrorFailureMessage,
              ),
            ),
          );
      }
    } finally {
      if (mounted) {
        setState(() => _enablingMirror = false);
      }
    }
  }

  Future<void> _openLoginAndReload() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const SettingsPage(active: true, embedded: false),
      ),
    );
    if (!mounted) return;
    unawaited(_syncCollections(force: true));
    unawaited(_loadRecentHot(reset: true, clearFirst: _hotItems.isEmpty));
  }

  Future<void> _disableMirrorAndReload() async {
    if (_enablingMirror) return;
    setState(() => _enablingMirror = true);
    try {
      await BangumiMirrorService.instance.disable();
      if (!mounted) return;
      try {
        await ProviderScope.containerOf(
          context,
          listen: false,
        ).read(bangumiMirrorProvider.notifier).set(false);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _enablingMirror = false;
        _hotError = null;
        _hotErrorKind = _HotErrorKind.generic;
      });
      unawaited(_loadRecentHot(reset: true, clearFirst: true));
    } finally {
      if (mounted) {
        setState(() => _enablingMirror = false);
      }
    }
  }

  void _warmCoversPolitely(Iterable<String?> urls) {
    final list = urls.whereType<String>().toList(growable: false);
    if (list.isEmpty) return;
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 600)).then((_) {
        if (!mounted) return;
        CoverRepository.instance.warmLibrary(
          list,
          BangumiMirrorService.instance,
        );
      }),
    );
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

  Future<void> _bootstrap() async {
    await _service.loadVerifiedAiringCache();
    final snap = await _service.loadCache();
    if (!mounted) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    var hasCachedHot = false;
    if (snap.hotItems.isNotEmpty) {
      hasCachedHot = true;
      setState(() {
        _hotItems
          ..clear()
          ..addAll(snap.hotItems);
        _hotTotal = snap.hotTotal;
        _hotServerOffset = snap.hotItems.length;
        _hotSort = snap.hotSort;
        _hotWindowDays = snap.hotWindowDays;
        _hotLoading = false;
      });
      CoverRepository.instance.warmLibrary(
        snap.hotItems.map((e) => e.coverUrl),
        BangumiMirrorService.instance,
      );
      unawaited(_service.verifyOngoingBatch(snap.hotItems));
    }
    if (snap.calendarByWeekday != null) {
      setState(() {
        _calendarByWeekday = snap.calendarByWeekday;
      });
    }
    if (snap.collections.isNotEmpty) {
      setState(() {
        _collections = snap.collections;
      });
    }

    // Refresh only stale/missing caches to keep Bangumi API usage polite.
    // Also top up when an older cache only stored 20 items so switching to
    // 连载中 / 已完结 has a warm buffer ready immediately.
    if (!hasCachedHot || !snap.isHotFresh(nowMs) || snap.hotItems.length < 40) {
      await _loadRecentHot(reset: true, silentIfHasData: hasCachedHot);
    } else if (snap.hotItems.length < 60 &&
        (snap.hotTotal == 0 || snap.hotItems.length < snap.hotTotal)) {
      unawaited(_loadRecentHot(reset: false));
    }

    if (!mounted) return;
    if (!snap.isCalendarFresh(nowMs)) {
      // Polite staggered delay before background calendar pre-warm.
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 800)).then((_) {
          if (mounted) {
            return _loadCalendar(force: true, silent: _calendarByWeekday != null);
          }
          return null;
        }),
      );
    }

    if (!snap.isCollectionsFresh(nowMs)) {
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 400)).then((_) {
          if (mounted) {
            return _syncCollections(force: false);
          }
          return null;
        }),
      );
    }
  }

  Future<void> _syncCollections({bool force = false}) async {
    if (_syncingCollections) return;
    _syncingCollections = true;
    try {
      final fetched = await _service.fetchUserCollections();
      if (!mounted || fetched == null) return;
      setState(() => _collections = fetched);
    } catch (_) {
      // Keep cached statuses quietly when offline or unauthenticated.
    } finally {
      _syncingCollections = false;
    }
  }

  Future<void> _loadRecentHot({
    required bool reset,
    bool silentIfHasData = false,
    bool clearFirst = false,
  }) async {
    const pageSize = 20;
    const minFilteredVisible = 18;
    const maxPrefillItems = 120;
    final gen = reset ? ++_hotLoadGen : _hotLoadGen;

    if (reset) {
      if (clearFirst) {
        setState(() {
          _hotItems.clear();
          _hotTotal = 0;
          _hotServerOffset = 0;
          _hotLoading = true;
          _hotLoadingMore = false;
          _hotError = null;
          _hotErrorKind = _HotErrorKind.generic;
        });
        _startSlowLoadTimer();
      } else if (!silentIfHasData || _hotItems.isEmpty) {
        setState(() {
          _hotLoading = true;
          _hotError = null;
          _hotErrorKind = _HotErrorKind.generic;
        });
        _startSlowLoadTimer();
      }
    } else {
      if (_hotLoadingMore || _hotLoading) return;
      if (_hotServerOffset >= _hotTotal && _hotTotal > 0) return;
      setState(() => _hotLoadingMore = true);
    }

    try {
      if (reset) {
        if (_nsfwMode && !(await _service.hasNsfwAuthAvailable())) {
          final hasLogin = await _service.hasAuthToken();
          if (!mounted || gen != _hotLoadGen) return;
          _clearSlowLoadTimer();
          setState(() {
            _hotItems.clear();
            _hotTotal = 0;
            _hotServerOffset = 0;
            _hotLoading = false;
            _hotLoadingMore = false;
            if (!hasLogin) {
              _hotErrorKind = _HotErrorKind.nsfwNeedsLogin;
              _hotError = '里番模式需要登录 Bangumi 账号（支持一键登录或个人 Token）';
            } else {
              _hotErrorKind = _HotErrorKind.nsfwMirrorActive;
              _hotError = '里番模式需直连 Bangumi 官方接口，请先关闭反向代理';
            }
          });
          return;
        }

        if (clearFirst || _hotItems.isEmpty) {
          // Cold start (new device / empty cache) or explicit sort/window change:
          // render page 1 immediately so the first screen appears 3x faster,
          // then silently prefetch up to page 3 (60 items) in the background.
          final res = await _service.fetchRecentHot(
            limit: pageSize,
            offset: 0,
            sort: _hotSort,
            windowDays: _hotWindowDays,
            nsfw: _nsfwMode,
            persistCache: false,
          );
          if (!mounted || gen != _hotLoadGen) return;
          _clearSlowLoadTimer();
          final fetched = List<DiscoveryAnimeItem>.of(res.items);
          final total = res.total;
          final offset = res.consumed;
          setState(() {
            _hotItems
              ..clear()
              ..addAll(fetched);
            _hotTotal = total;
            _hotServerOffset = offset;
            _hotLoading = false;
            _hotLoadingMore = false;
            _hotError = null;
          });
          _saveHotSnapshotAndCache(fetched, total, offset);
          _warmCoversPolitely(fetched.map((e) => e.coverUrl));
          if (res.consumed >= pageSize && (total == 0 || offset < total)) {
            unawaited(_prefetchHotAhead(gen, targetLoaded: 60));
          }
          return;
        }

        // Keep enough items on refresh so filtered views (e.g. 连载中) do not
        // abruptly collapse from a full grid down to a handful of cards,
        // and buffer ahead to at least page 3 (60 items).
        final targetLoaded = _hotItems.length.clamp(60, maxPrefillItems);
        final fetched = <DiscoveryAnimeItem>[];
        final seen = <int>{};
        var total = 0;
        var offset = 0;
        final now = DateTime.now();

        for (var page = 0; page < 4; page++) {
          final res = await _service.fetchRecentHot(
            limit: pageSize,
            offset: offset,
            sort: _hotSort,
            windowDays: _hotWindowDays,
            nsfw: _nsfwMode,
            persistCache: false,
          );
          if (!mounted || gen != _hotLoadGen) return;
          total = res.total;
          for (final item in res.items) {
            if (seen.add(item.id)) fetched.add(item);
          }
          offset += res.consumed;
          final exhausted =
              res.consumed < pageSize || (total > 0 && offset >= total);
          if (exhausted) break;
          final enoughForPrevious = fetched.length >= targetLoaded;
          final enoughForFilter = _airingFilter == _AiringFilter.all ||
              _applyAiringFilter(fetched, now).length >= minFilteredVisible;
          if (enoughForPrevious && enoughForFilter) break;
        }

        if (!mounted || gen != _hotLoadGen) return;
        _clearSlowLoadTimer();
        setState(() {
          _hotItems
            ..clear()
            ..addAll(fetched);
          _hotTotal = total;
          _hotServerOffset = offset;
          _hotLoading = false;
          _hotLoadingMore = false;
          _hotError = null;
        });
        _saveHotSnapshotAndCache(fetched, total, offset);
        _warmCoversPolitely(fetched.map((e) => e.coverUrl));
      } else {
        final offset = _hotServerOffset;
        final res = await _service.fetchRecentHot(
          limit: pageSize,
          offset: offset,
          sort: _hotSort,
          windowDays: _hotWindowDays,
          nsfw: _nsfwMode,
          persistCache: false,
        );
        if (!mounted || gen != _hotLoadGen) return;
        setState(() {
          final seen = _hotItems.map((e) => e.id).toSet();
          for (final item in res.items) {
            if (seen.add(item.id)) {
              _hotItems.add(item);
            }
          }
          _hotTotal = res.total;
          _hotServerOffset = offset + res.consumed;
          _hotLoading = false;
          _hotLoadingMore = false;
          _hotError = null;
        });
        CoverRepository.instance.warmLibrary(
          res.items.map((e) => e.coverUrl),
          BangumiMirrorService.instance,
        );
        unawaited(_service.verifyOngoingBatch(res.items));
      }
    } catch (e) {
      if (!mounted || gen != _hotLoadGen) return;
      _clearSlowLoadTimer();
      setState(() {
        _hotLoading = false;
        _hotLoadingMore = false;
        if (reset && _hotItems.isEmpty) {
          _hotError = e.toString();
        }
      });
    }
  }

  void _saveHotSnapshotAndCache(
    List<DiscoveryAnimeItem> items,
    int total,
    int offset,
  ) {
    if (!_nsfwMode) {
      unawaited(
        _service.saveHotCache(
          items: items,
          total: total,
          sort: _hotSort,
          windowDays: _hotWindowDays,
        ),
      );
      _sfwSnapshot = (
        items: List.of(items),
        total: total,
        serverOffset: offset,
        sort: _hotSort,
        windowDays: _hotWindowDays,
      );
    } else {
      unawaited(
        _service.saveNsfwHotCache(
          items: items,
          total: total,
          serverOffset: offset,
          sort: _hotSort,
          windowDays: _hotWindowDays,
        ),
      );
      _nsfwSnapshot = (
        items: List.of(items),
        total: total,
        serverOffset: offset,
        sort: _hotSort,
        windowDays: _hotWindowDays,
      );
    }
  }

  Future<void> _prefetchHotAhead(int gen, {required int targetLoaded}) async {
    const pageSize = 20;
    const minFilteredVisible = 18;
    for (var i = 0; i < 3; i++) {
      if (!mounted || gen != _hotLoadGen) return;
      if (_hotTotal > 0 && _hotServerOffset >= _hotTotal) return;
      final enoughForTarget = _hotItems.length >= targetLoaded;
      final enoughForFilter = _airingFilter == _AiringFilter.all ||
          _applyAiringFilter(_hotItems, DateTime.now()).length >=
              minFilteredVisible;
      if (enoughForTarget && enoughForFilter) return;
      try {
        final reqOffset = _hotServerOffset;
        final res = await _service.fetchRecentHot(
          limit: pageSize,
          offset: reqOffset,
          sort: _hotSort,
          windowDays: _hotWindowDays,
          nsfw: _nsfwMode,
          persistCache: false,
        );
        if (!mounted || gen != _hotLoadGen) return;
        if (res.consumed == 0) return;
        setState(() {
          final seen = _hotItems.map((e) => e.id).toSet();
          for (final item in res.items) {
            if (seen.add(item.id)) _hotItems.add(item);
          }
          _hotTotal = res.total;
          _hotServerOffset = reqOffset + res.consumed;
        });
        _saveHotSnapshotAndCache(
          List.of(_hotItems),
          _hotTotal,
          _hotServerOffset,
        );
        CoverRepository.instance.warmLibrary(
          res.items.map((e) => e.coverUrl),
          BangumiMirrorService.instance,
        );
        if (res.consumed < pageSize) return;
      } catch (_) {
        return;
      }
    }
  }

  /// Automatically fetches additional pages when the user taps 连载中 / 已完结
  /// and the currently cached items don't have enough matching entries yet.
  Future<void> _ensureAiringFilterFilled() async {
    if (_prefillingFilter || _airingFilter == _AiringFilter.all) return;
    if (_hotLoading || _hotLoadingMore) return;
    const minFilteredVisible = 18;
    const maxTotal = 120;
    final now = DateTime.now();
    if (_hotItems.isNotEmpty) {
      unawaited(_service.verifyOngoingBatch(_hotItems));
    }
    if (_applyAiringFilter(_hotItems, now).length >= minFilteredVisible) return;
    if (_hotTotal > 0 && _hotItems.length >= _hotTotal) return;
    if (_hotItems.length >= maxTotal) return;

    setState(() => _prefillingFilter = true);
    try {
      for (var i = 0; i < 3; i++) {
        if (!mounted || _airingFilter == _AiringFilter.all) break;
        if (_hotTotal > 0 && _hotItems.length >= _hotTotal) break;
        if (_hotItems.length >= maxTotal) break;
        if (_applyAiringFilter(_hotItems, DateTime.now()).length >=
            minFilteredVisible) {
          break;
        }
        await _loadRecentHot(reset: false);
      }
    } finally {
      if (mounted) {
        setState(() => _prefillingFilter = false);
      }
    }
  }

  Future<void> _loadCalendar({bool force = false, bool silent = false}) async {
    if (!force && _calendarByWeekday != null) return;
    if (!silent || _calendarByWeekday == null) {
      setState(() {
        _calendarLoading = true;
        _calendarError = null;
      });
    }
    try {
      final data = await _service.fetchCalendar();
      if (!mounted) return;
      setState(() {
        _calendarByWeekday = data;
        _calendarLoading = false;
        _calendarError = null;
      });
      // Warm covers for today's seasonal list in the background.
      final todayList = data[_todayWeekday] ?? const [];
      CoverRepository.instance.warmLibrary(
        todayList.map((e) => e.coverUrl),
        BangumiMirrorService.instance,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _calendarLoading = false;
        if (_calendarByWeekday == null) {
          _calendarError = e.toString();
        }
      });
    }
  }

  void _switchMode(_HomeMode next) {
    if (_mode == next) return;
    final leavingNsfw = next == _HomeMode.seasonal && _nsfwMode;
    setState(() {
      _mode = next;
      if (leavingNsfw) _nsfwMode = false;
    });
    widget.onBackStateChanged?.call();
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (next == _HomeMode.seasonal) {
      unawaited(_loadCalendar());
    } else if (_hotItems.isEmpty && !_hotLoading) {
      unawaited(_loadRecentHot(reset: true));
    }
  }

  void _toggleNsfwMode() {
    final wasNsfw = _nsfwMode;
    // Save current mode snapshot before switching.
    if (_hotItems.isNotEmpty) {
      final snap = (
        items: List.of(_hotItems),
        total: _hotTotal,
        serverOffset: _hotServerOffset,
        sort: _hotSort,
        windowDays: _hotWindowDays,
      );
      if (wasNsfw) {
        _nsfwSnapshot = snap;
      } else {
        _sfwSnapshot = snap;
      }
    }

    final next = !wasNsfw;
    final target = next ? _nsfwSnapshot : _sfwSnapshot;
    final hasInstantData =
        target != null &&
        target.items.isNotEmpty &&
        target.sort == _hotSort &&
        target.windowDays == _hotWindowDays;

    setState(() {
      _nsfwMode = next;
      if (next && _mode == _HomeMode.seasonal) {
        _mode = _HomeMode.recentHot;
      }
      _hotError = null;
      if (hasInstantData) {
        _hotItems
          ..clear()
          ..addAll(target.items);
        _hotTotal = target.total;
        _hotServerOffset = target.serverOffset;
        _hotLoading = false;
      } else {
        _hotItems.clear();
        _hotTotal = 0;
        _hotServerOffset = 0;
        _hotLoading = true;
      }
    });
    widget.onBackStateChanged?.call();
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }

    if (hasInstantData) {
      CoverRepository.instance.warmLibrary(
        target.items.map((e) => e.coverUrl),
        BangumiMirrorService.instance,
      );
      return;
    }

    if (next) {
      unawaited(_restoreNsfwCacheThenRefresh());
    } else {
      unawaited(_loadRecentHot(reset: true));
    }
  }

  Future<void> _restoreNsfwCacheThenRefresh() async {
    final cached = await _service.loadNsfwHotCache();
    if (!mounted || !_nsfwMode) return;
    if (cached != null &&
        cached.sort == _hotSort &&
        cached.windowDays == _hotWindowDays) {
      _nsfwSnapshot = (
        items: List.of(cached.items),
        total: cached.total,
        serverOffset: cached.serverOffset,
        sort: cached.sort,
        windowDays: cached.windowDays,
      );
      setState(() {
        _hotItems
          ..clear()
          ..addAll(cached.items);
        _hotTotal = cached.total;
        _hotServerOffset = cached.serverOffset;
        _hotLoading = false;
      });
      CoverRepository.instance.warmLibrary(
        cached.items.map((e) => e.coverUrl),
        BangumiMirrorService.instance,
      );
      final ageMs = DateTime.now().millisecondsSinceEpoch - cached.updatedAtMs;
      if (ageMs < const Duration(minutes: 20).inMilliseconds) {
        return;
      }
      await _loadRecentHot(reset: true, silentIfHasData: true);
      return;
    }
    await _loadRecentHot(reset: true);
  }

  void _openSearchPage() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BangumiSearchPage(
          collections: _collections,
          nsfwOnly: _nsfwMode,
        ),
      ),
    );
  }

  void _selectAiringFilter(_AiringFilter next) {
    if (_airingFilter == next) return;
    setState(() => _airingFilter = next);
    if (next != _AiringFilter.all) {
      unawaited(_ensureAiringFilterFilled());
    }
  }

  List<DiscoveryAnimeItem> _applyAiringFilter(
    List<DiscoveryAnimeItem> source,
    DateTime now,
  ) {
    if (_airingFilter == _AiringFilter.all) return source;
    final want =
        _airingFilter == _AiringFilter.ongoing ? '连载中' : '已完结';
    return source.where((it) => it.estimateAiringStatus(now) == want).toList();
  }

  List<DiscoveryAnimeItem> _seasonalItemsForSelection() {
    final map = _calendarByWeekday;
    if (map == null) return const [];
    if (_selectedWeekday == 0) {
      final seen = <int>{};
      final all = <DiscoveryAnimeItem>[];
      for (var d = 1; d <= 7; d++) {
        for (final item in map[d] ?? const <DiscoveryAnimeItem>[]) {
          if (seen.add(item.id)) all.add(item);
        }
      }
      all.sort(DiscoveryAnimeItem.compareSeasonal);
      return all;
    }
    return map[_selectedWeekday] ?? const [];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final now = DateTime.now();

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: _showBackToTop
          ? FloatingActionButton.small(
              tooltip: '回到顶部',
              onPressed: _scrollToTop,
              child: const Icon(Icons.arrow_upward_rounded),
            )
          : null,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildTopBar(context, scheme),
            if (_mode == _HomeMode.recentHot)
              _buildHotFilterStrip(context)
            else
              _buildWeekdayStrip(context, scheme),
            if (_mode == _HomeMode.recentHot &&
                (_prefillingFilter || (_hotLoading && _hotItems.isNotEmpty)))
              const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: KeyedSubtree(
                  key: ValueKey(
                    '${_mode.name}_${_nsfwMode}_${_hotLoading && _hotItems.isEmpty}_${_calendarLoading && _calendarByWeekday == null}',
                  ),
                  child: _mode == _HomeMode.recentHot
                      ? _buildRecentHotBody(context, now)
                      : _buildSeasonalBody(context, now),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, ColorScheme scheme) {
    final title = _mode == _HomeMode.recentHot ? '最近热门' : '本季番';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
      child: Row(
        children: [
          PopupMenuButton<_HomeMode>(
            tooltip: '切换榜单视图',
            initialValue: _mode,
            onSelected: _switchMode,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            itemBuilder: (ctx) => [
              PopupMenuItem(
                value: _HomeMode.recentHot,
                child: Row(
                  children: [
                    Icon(
                      _mode == _HomeMode.recentHot
                          ? Icons.check
                          : Icons.local_fire_department_outlined,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    const Text('最近热门'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: _HomeMode.seasonal,
                child: Row(
                  children: [
                    Icon(
                      _mode == _HomeMode.seasonal
                          ? Icons.check
                          : Icons.calendar_today_outlined,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    const Text('本季番'),
                  ],
                ),
              ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.keyboard_arrow_down_rounded, size: 22),
                ],
              ),
            ),
          ),
          const Spacer(),
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              color: _nsfwMode
                  ? NsfwModeIcon.activeColor.withValues(alpha: 0.14)
                  : Colors.transparent,
              shape: BoxShape.circle,
            ),
            child: Semantics(
              toggled: _nsfwMode,
              child: IconButton(
                tooltip: _nsfwMode ? '当前：里番模式（点击切回表模式）' : '切换里番模式',
                icon: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: NsfwModeIcon(
                    key: ValueKey(_nsfwMode),
                    active: _nsfwMode,
                    size: 22,
                  ),
                ),
                onPressed: _toggleNsfwMode,
              ),
            ),
          ),
          IconButton(
            tooltip: _nsfwMode ? '搜索里番' : '搜索番剧',
            icon: const Icon(Icons.search),
            onPressed: _openSearchPage,
          ),
          if (_mode == _HomeMode.recentHot)
            PopupMenuButton<String>(
              tooltip: '排序与时间范围',
              icon: const Icon(Icons.tune),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              onSelected: (value) {
                if (value.startsWith('window:')) {
                  final days = int.tryParse(value.substring(7)) ?? 180;
                  if (_hotWindowDays != days) {
                    setState(() => _hotWindowDays = days);
                    if (_scrollController.hasClients) {
                      _scrollController.jumpTo(0);
                    }
                    unawaited(_loadRecentHot(reset: true, clearFirst: true));
                  }
                  return;
                }
                if (_hotSort != value) {
                  setState(() => _hotSort = value);
                  if (_scrollController.hasClients) {
                    _scrollController.jumpTo(0);
                  }
                  unawaited(_loadRecentHot(reset: true, clearFirst: true));
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'heat',
                  child: Row(
                    children: [
                      Icon(
                        _hotSort == 'heat'
                            ? Icons.check
                            : Icons.whatshot_outlined,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      const Text('按热度排行'),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'score',
                  child: Row(
                    children: [
                      Icon(
                        _hotSort == 'score' ? Icons.check : Icons.star_outline,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      const Text('按评分排行'),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'rank',
                  child: Row(
                    children: [
                      Icon(
                        _hotSort == 'rank'
                            ? Icons.check
                            : Icons.leaderboard_outlined,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      const Text('按 Bangumi 排名'),
                    ],
                  ),
                ),
                const PopupMenuDivider(),
                for (final (days, label) in _windowOptions)
                  PopupMenuItem(
                    value: 'window:$days',
                    child: Row(
                      children: [
                        Icon(
                          _hotWindowDays == days
                              ? Icons.check
                              : Icons.date_range_outlined,
                          size: 18,
                        ),
                        const SizedBox(width: 10),
                        Text('时间范围：$label'),
                      ],
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildHotFilterStrip(BuildContext context) {
    final windowLabel = _windowOptions
        .firstWhere(
          (w) => w.$1 == _hotWindowDays,
          orElse: () => (180, '近 6 个月'),
        )
        .$2;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            ChoiceChip(
              label: const Text('全部'),
              showCheckmark: false,
              selected: _airingFilter == _AiringFilter.all,
              onSelected: (_) => _selectAiringFilter(_AiringFilter.all),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('连载中'),
              showCheckmark: false,
              selected: _airingFilter == _AiringFilter.ongoing,
              onSelected: (_) => _selectAiringFilter(_AiringFilter.ongoing),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('已完结'),
              showCheckmark: false,
              selected: _airingFilter == _AiringFilter.finished,
              onSelected: (_) => _selectAiringFilter(_AiringFilter.finished),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              windowLabel,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWeekdayStrip(BuildContext context, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final (day, label) in _weekdayTabs) ...[
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: ChoiceChip(
                  label: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(label),
                      if (day == _todayWeekday) ...[
                        const SizedBox(width: 5),
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: _selectedWeekday == day
                                ? scheme.onSecondaryContainer
                                : scheme.primary,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                    ],
                  ),
                  showCheckmark: false,
                  selected: _selectedWeekday == day,
                  onSelected: (_) => setState(() => _selectedWeekday = day),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRecentHotBody(BuildContext context, DateTime now) {
    if (_hotLoading && _hotItems.isEmpty) {
      if (!_showSlowNetworkHint ||
          _nsfwMode ||
          BangumiMirrorService.instance.enabled) {
        return const DiscoveryPosterSkeletonGrid();
      }
      final cs = Theme.of(context).colorScheme;
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Material(
              color: cs.secondaryContainer.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(14),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.speed_rounded,
                      size: 18,
                      color: cs.onSecondaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '直连 Bangumi 较慢？可开启反向代理加速加载',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: cs.onSecondaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: _enablingMirror
                          ? null
                          : _enableMirrorAndReload,
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: _enablingMirror
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('开启反向代理'),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Expanded(child: DiscoveryPosterSkeletonGrid()),
        ],
      );
    }
    if (_hotError != null && _hotItems.isEmpty) {
      return _buildErrorState(
        context,
        message: _hotError!,
        errorKind: _hotErrorKind,
        onRetry: () => _loadRecentHot(reset: true),
      );
    }

    final visible = _applyAiringFilter(_hotItems, now);
    if (visible.isEmpty) {
      return RefreshIndicator(
        onRefresh: () async {
          unawaited(_syncCollections(force: true));
          await _loadRecentHot(reset: true);
        },
        child: ListView(
          children: [
            const SizedBox(height: 120),
            Center(
              child: Text(
                _nsfwMode
                    ? '该时间范围内暂无里番，可尝试放宽右上角时间范围'
                    : '暂无符合条件的番剧',
              ),
            ),
          ],
        ),
      );
    }

    final hasMore = _hotTotal <= 0 || _hotServerOffset < _hotTotal;
    final footerText = _hotLoadingMore
        ? null
        : hasMore
        ? '已加载 ${_hotItems.length} / $_hotTotal 部，继续下滑加载更多'
        : '已加载全部 ${_hotItems.length} 部';

    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.axis == Axis.vertical &&
            n.metrics.pixels >= n.metrics.maxScrollExtent - 1200) {
          unawaited(_loadRecentHot(reset: false));
        }
        return false;
      },
      child: RefreshIndicator(
        onRefresh: () async {
          unawaited(_syncCollections(force: true));
          await _loadRecentHot(reset: true);
        },
        child: _buildPosterGrid(
          items: visible,
          now: now,
          loadingMore: _hotLoadingMore,
          footerText: footerText,
        ),
      ),
    );
  }

  Widget _buildSeasonalBody(BuildContext context, DateTime now) {
    if (_calendarLoading && _calendarByWeekday == null) {
      return const DiscoveryPosterSkeletonGrid();
    }
    if (_calendarError != null && _calendarByWeekday == null) {
      return _buildErrorState(
        context,
        message: _calendarError!,
        onRetry: () => _loadCalendar(force: true),
      );
    }

    final items = _seasonalItemsForSelection();

    if (items.isEmpty) {
      return RefreshIndicator(
        onRefresh: () async {
          unawaited(_syncCollections(force: true));
          await _loadCalendar(force: true);
        },
        child: ListView(
          children: const [
            SizedBox(height: 120),
            Center(child: Text('当天暂无匹配的本季番剧')),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () async {
        unawaited(_syncCollections(force: true));
        await _loadCalendar(force: true);
      },
      child: _buildPosterGrid(
        items: items,
        now: now,
        loadingMore: false,
        footerText: '共 ${items.length} 部本季新番',
      ),
    );
  }

  Widget _buildPosterGrid({
    required List<DiscoveryAnimeItem> items,
    required DateTime now,
    required bool loadingMore,
    String? footerText,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return CustomScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            buildDiscoveryPosterSliver(
              context: context,
              maxWidth: constraints.maxWidth,
              items: items,
              now: now,
              collections: _collections,
              heroTagBuilder: (item) =>
                  'home-${_mode.name}-${_nsfwMode ? "nsfw" : "sfw"}-cover-${item.id}',
              onItemTap: (item) {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => BangumiSubjectDetailPage(
                      item: item,
                      nsfwMode: _nsfwMode,
                      collections: _collections,
                      coverHeroTag:
                          'home-${_mode.name}-${_nsfwMode ? "nsfw" : "sfw"}-cover-${item.id}',
                      onCollectionChanged: (id, type) {
                        setState(() {
                          final next = Map<int, int>.of(_collections);
                          if (type == 0) {
                            next.remove(id);
                          } else {
                            next[id] = type;
                          }
                          _collections = next;
                        });
                      },
                    ),
                  ),
                );
              },
            ),
            if (loadingMore)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(bottom: 28, top: 8),
                  child: Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    ),
                  ),
                ),
              )
            else if (footerText != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 28, top: 4),
                  child: Center(
                    child: Text(
                      footerText,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildErrorState(
    BuildContext context, {
    required String message,
    _HotErrorKind errorKind = _HotErrorKind.generic,
    required VoidCallback onRetry,
  }) {
    final isNsfwAuth = errorKind == _HotErrorKind.nsfwNeedsLogin;
    final isNsfwMirror = errorKind == _HotErrorKind.nsfwMirrorActive;
    final icon = isNsfwAuth
        ? Icons.lock_outline_rounded
        : isNsfwMirror
        ? Icons.route_outlined
        : Icons.cloud_off_outlined;
    final title = isNsfwAuth
        ? '需要登录 Bangumi 账号'
        : isNsfwMirror
        ? '需先关闭反向代理'
        : '加载 Bangumi 数据失败';

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 42),
            const SizedBox(height: 12),
            Text(
              title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (isNsfwAuth) ...[
                  FilledButton.icon(
                    onPressed: _openLoginAndReload,
                    icon: const Icon(Icons.login_rounded, size: 18),
                    label: const Text('去登录'),
                  ),
                  OutlinedButton(
                    onPressed: _toggleNsfwMode,
                    child: const Text('返回表模式'),
                  ),
                ] else if (isNsfwMirror) ...[
                  FilledButton.tonalIcon(
                    onPressed: _enablingMirror
                        ? null
                        : _disableMirrorAndReload,
                    icon: _enablingMirror
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.route_outlined, size: 18),
                    label: const Text('关闭反代并重试'),
                  ),
                  OutlinedButton(
                    onPressed: _toggleNsfwMode,
                    child: const Text('返回表模式'),
                  ),
                ] else ...[
                  FilledButton.tonalIcon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh),
                    label: const Text('重试'),
                  ),
                  if (!_nsfwMode && !BangumiMirrorService.instance.enabled)
                    OutlinedButton.icon(
                      onPressed: _enablingMirror
                          ? null
                          : _enableMirrorAndReload,
                      icon: _enablingMirror
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.route_outlined, size: 18),
                      label: const Text('开启反向代理并重试'),
                    ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

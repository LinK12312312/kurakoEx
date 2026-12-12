import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../rust/models.dart';
import '../services/assrt_service.dart';
import '../services/subtitle_matcher.dart';
import '../services/webdav_uploader.dart';
import '../ui/grouped_card.dart';
import '../ui/page_components.dart';
import 'subtitle_settings_page.dart';

enum _FlowStage {
  search,
  preview,
  downloading,
  mapping,
  uploading,
}

class OnlineSubtitlePage extends StatefulWidget {
  const OnlineSubtitlePage({
    super.key,
    required this.anime,
    required this.episodes,
  });

  final Anime anime;
  final List<Episode> episodes;

  @override
  State<OnlineSubtitlePage> createState() => _OnlineSubtitlePageState();
}

class _OnlineSubtitlePageState extends State<OnlineSubtitlePage> {
  final _queryController = TextEditingController();
  final _assrt = AssrtService.instance;
  final _uploader = WebDavUploader.instance;

  _FlowStage _stage = _FlowStage.search;
  String _token = '';
  bool _loadingToken = true;

  // Search state
  bool _searching = false;
  String? _searchError;
  List<AssrtSubSummary> _allResults = const [];
  bool _onlyChinese = true;
  bool _onlyCollection = false;
  String _searchMode = 'dual'; // 'dual' | 'cn' | 'jp' | 'custom'

  // Preview state
  AssrtSubSummary? _selectedSummary;
  bool _loadingDetail = false;
  String? _detailError;
  AssrtSubDetail? _detail;

  // Download & extract state
  int _receivedBytes = 0;
  int _totalBytes = -1;
  bool _extracting = false;
  bool _downloadCancelled = false;
  String? _downloadError;
  String? _workDirPath;

  // Mapping state
  List<ExtractedSubFile> _extractedAll = const [];
  String _folderFilter = '__all__';
  String _scriptFilter = 'all'; // 'all' | 'sc' | 'tc'
  List<EpisodeSubtitleAssignment> _assignments = const [];
  bool _overwriteExisting = true;
  bool _preferTraditional = false;

  // Upload state
  bool _uploading = false;
  int _uploadDone = 0;
  int _uploadTotal = 0;
  String _uploadingName = '';
  bool _lastRunLocalFallback = false;
  final List<SubtitleUploadItemResult> _uploadResults = [];

  @override
  void initState() {
    super.initState();
    _queryController.text = _buildDisplayQuery('dual');
    unawaited(_initLoad());
  }

  @override
  void dispose() {
    _downloadCancelled = true;
    _queryController.dispose();
    unawaited(_cleanupWorkDir());
    super.dispose();
  }

  Future<void> _cleanupWorkDir() async {
    final path = _workDirPath;
    if (path == null) return;
    _workDirPath = null;
    try {
      final dir = Directory(path);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }

  Future<void> _initLoad() async {
    final token = await _assrt.loadToken();
    final subCfg = await SubtitleMatchConfig.load();
    if (!mounted) return;
    setState(() {
      _token = token;
      _loadingToken = false;
      _preferTraditional = subCfg.scriptPreference == 'tc';
    });
    if (token.isNotEmpty) {
      unawaited(_runSearch());
    }
  }

  String _cnTitle() => (widget.anime.nameCn ?? '').trim();

  String _jpTitle() {
    final n = (widget.anime.name ?? '').trim();
    if (n.isNotEmpty) return n;
    return widget.anime.titleRaw.trim();
  }

  String _buildDisplayQuery(String mode) {
    final cn = AssrtService.cleanSearchTitle(_cnTitle());
    final jp = AssrtService.cleanSearchTitle(_jpTitle());
    switch (mode) {
      case 'cn':
        return cn.isNotEmpty ? cn : jp;
      case 'jp':
        return jp.isNotEmpty ? jp : cn;
      default:
        final parts = <String>[
          if (cn.isNotEmpty) cn,
          if (jp.isNotEmpty && jp.toLowerCase() != cn.toLowerCase()) jp,
        ];
        return parts.join(' / ');
    }
  }

  List<String> _queriesForCurrentSearch() {
    if (_searchMode == 'dual') {
      final cn = _cnTitle();
      final jp = _jpTitle();
      final list = <String>[
        if (cn.isNotEmpty) AssrtService.cleanSearchTitle(cn),
        if (cn.isNotEmpty) cn,
        if (jp.isNotEmpty) AssrtService.cleanSearchTitle(jp),
        if (jp.isNotEmpty) jp,
      ];
      return list;
    }
    final raw = _queryController.text.trim();
    if (raw.contains(' / ')) {
      return raw.split(' / ').map((s) => s.trim()).toList();
    }
    return [raw];
  }

  Future<void> _runSearch() async {
    if (_token.isEmpty) return;
    setState(() {
      _stage = _FlowStage.search;
      _searching = true;
      _searchError = null;
    });
    try {
      final items = await _assrt.searchDual(
        token: _token,
        queries: _queriesForCurrentSearch(),
      );
      if (!mounted) return;
      setState(() {
        _allResults = items;
        _searching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _searchError = e.toString();
      });
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SubtitleSettingsPage()),
    );
    if (!mounted) return;
    final token = await _assrt.loadToken();
    if (!mounted) return;
    setState(() => _token = token);
    if (token.isNotEmpty && _allResults.isEmpty) {
      unawaited(_runSearch());
    }
  }

  Future<void> _openDetailPreview(AssrtSubSummary item) async {
    setState(() {
      _selectedSummary = item;
      _stage = _FlowStage.preview;
      _loadingDetail = true;
      _detailError = null;
      _detail = null;
    });
    try {
      final detail = await _assrt.fetchDetail(token: _token, id: item.id);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loadingDetail = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingDetail = false;
        _detailError = e.toString();
      });
    }
  }

  Future<void> _downloadAndExtract() async {
    final detail = _detail;
    if (detail == null) return;
    await _cleanupWorkDir();
    final tmpBase = await getTemporaryDirectory();
    final workDir = p.join(
      tmpBase.path,
      'kurako_online_sub_${DateTime.now().millisecondsSinceEpoch}',
    );
    await Directory(workDir).create(recursive: true);
    _workDirPath = workDir;

    setState(() {
      _stage = _FlowStage.downloading;
      _downloadCancelled = false;
      _receivedBytes = 0;
      _totalBytes = -1;
      _extracting = false;
      _downloadError = null;
    });

    try {
      final dl = await _assrt.downloadArchive(
        url: detail.downloadUrl,
        destDir: workDir,
        fallbackFileName: detail.filename,
        onProgress: (recv, total) {
          if (!mounted) return;
          setState(() {
            _receivedBytes = recv;
            _totalBytes = total;
          });
        },
        isCancelled: () => _downloadCancelled || !mounted,
      );
      if (!mounted || _downloadCancelled) return;

      setState(() => _extracting = true);
      final extractDir = p.join(workDir, 'extracted');
      final items = await _assrt.prepareExtractedSubtitles(
        downloadedPath: dl.filePath,
        extractDir: extractDir,
      );
      if (!mounted) return;
      if (items.isEmpty) {
        setState(() {
          _extracting = false;
          _downloadError = '压缩包内未找到有效的字幕文件（.ass/.srt/.ssa 等）';
        });
        return;
      }

      final hasSc = items.any((f) => f.scriptTag == 'sc');
      final folders = items.map((e) => e.folderGroup).toSet();
      final defaultScript = hasSc ? 'sc' : 'all';
      final defaultFolder = folders.length == 1 ? folders.first : '__all__';

      setState(() {
        _extracting = false;
        _extractedAll = items;
        _folderFilter = defaultFolder;
        _scriptFilter = defaultScript;
        _stage = _FlowStage.mapping;
      });
      _recomputeAutoMapping();
    } on CancelledException {
      if (!mounted) return;
      setState(() {
        _extracting = false;
        _stage = _FlowStage.preview;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _extracting = false;
        _downloadError = e.toString();
      });
    }
  }

  List<ExtractedSubFile> get _filteredPool {
    return _extractedAll.where((f) {
      if (_folderFilter != '__all__' && f.folderGroup != _folderFilter) {
        return false;
      }
      if (_scriptFilter == 'sc' && f.scriptTag != 'sc') return false;
      if (_scriptFilter == 'tc' && f.scriptTag != 'tc') return false;
      return true;
    }).toList();
  }

  void _recomputeAutoMapping({bool userTriggered = false}) {
    var pool = _filteredPool;
    if (pool.isEmpty) {
      pool = _extractedAll;
    }
    final mapped = AssrtService.autoMapEpisodes(
      episodes: widget.episodes,
      pool: pool,
      preferTraditional: _preferTraditional,
    );
    final newMatched = mapped.where((a) => a.subtitle != null).length;
    final hadExisting = _assignments.any((a) => a.subtitle != null);
    if (userTriggered && newMatched == 0 && hadExisting) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('未能自动识别出集数编号，已保留当前选择；可使用「按顺序对应」或手动选择'),
        ),
      );
      return;
    }
    setState(() => _assignments = mapped);
  }

  void _assignSequentially() {
    var pool = _filteredPool;
    if (pool.isEmpty) {
      pool = _extractedAll;
    }
    if (pool.isEmpty) return;

    final sortedPool = List<ExtractedSubFile>.from(pool)
      ..sort(
        (a, b) => a.relativePath.toLowerCase().compareTo(
          b.relativePath.toLowerCase(),
        ),
      );
    final next = <EpisodeSubtitleAssignment>[];
    for (var i = 0; i < widget.episodes.length; i++) {
      final ep = widget.episodes[i];
      final sub = i < sortedPool.length ? sortedPool[i] : null;
      next.add(
        EpisodeSubtitleAssignment(
          episode: ep,
          subtitle: sub,
          included: sub != null,
          confidence: sub == null ? MatchConfidence.none : MatchConfidence.fuzzy,
          targetFileName: sub == null
              ? ''
              : AssrtService.buildRenamedFileName(
                  videoFileName: ep.fileName,
                  subtitle: sub,
                ),
        ),
      );
    }
    setState(() => _assignments = next);
  }

  void _swapOrMoveSubtitle(int fromIndex, int toIndex) {
    if (fromIndex == toIndex) return;
    if (fromIndex < 0 ||
        fromIndex >= _assignments.length ||
        toIndex < 0 ||
        toIndex >= _assignments.length) {
      return;
    }
    final next = List<EpisodeSubtitleAssignment>.from(_assignments);
    final a = next[fromIndex];
    final b = next[toIndex];
    final aSub = a.subtitle;
    final bSub = b.subtitle;
    if (aSub == null && bSub == null) return;

    next[fromIndex] = a.copyWith(
      subtitle: bSub,
      clearSubtitle: bSub == null,
      included: bSub != null,
      confidence: bSub == null ? MatchConfidence.none : MatchConfidence.exact,
      targetFileName: bSub == null
          ? ''
          : AssrtService.buildRenamedFileName(
              videoFileName: a.episode.fileName,
              subtitle: bSub,
            ),
    );
    next[toIndex] = b.copyWith(
      subtitle: aSub,
      clearSubtitle: aSub == null,
      included: aSub != null,
      confidence: aSub == null ? MatchConfidence.none : MatchConfidence.exact,
      targetFileName: aSub == null
          ? ''
          : AssrtService.buildRenamedFileName(
              videoFileName: b.episode.fileName,
              subtitle: aSub,
            ),
    );
    setState(() => _assignments = next);
  }

  Future<void> _pickSubtitleForEpisode(int index) async {
    final row = _assignments[index];
    final pool = _filteredPool.isNotEmpty ? _filteredPool : _extractedAll;
    String search = '';

    final chosen = await showDialog<({bool clear, ExtractedSubFile? file})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final visible = search.trim().isEmpty
              ? pool
              : pool
                    .where(
                      (f) => f.relativePath.toLowerCase().contains(
                        search.trim().toLowerCase(),
                      ),
                    )
                    .toList();
          return AlertDialog(
            title: Text(
              row.episode.episodeNo != null
                  ? '为第 ${row.episode.episodeNo!.toInt()} 集选择字幕'
                  : '选择字幕 · ${row.episode.fileName}',
            ),
            content: SizedBox(
              width: 560,
              height: 440,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      isDense: true,
                      prefixIcon: Icon(Icons.search),
                      hintText: '过滤包内字幕文件名…',
                    ),
                    onChanged: (v) => setDlgState(() => search = v),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (_, i) {
                        final item = visible[i];
                        final selected =
                            row.subtitle?.localPath == item.localPath;
                        return ListTile(
                          dense: true,
                          selected: selected,
                          leading: Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.subtitles_outlined,
                          ),
                          title: Text(item.fileName),
                          subtitle: Text(
                            item.folderGroup == '根目录'
                                ? (item.scriptTag.isEmpty
                                      ? '根目录'
                                      : '根目录 · ${item.scriptTag.toUpperCase()}')
                                : item.relativePath,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => Navigator.of(
                            ctx,
                          ).pop((clear: false, file: item)),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              if (row.subtitle != null)
                TextButton(
                  onPressed: () =>
                      Navigator.of(ctx).pop((clear: true, file: null)),
                  child: const Text('清除此集字幕'),
                ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
            ],
          );
        },
      ),
    );

    if (chosen == null || !mounted) return;
    final next = List<EpisodeSubtitleAssignment>.from(_assignments);
    if (chosen.clear) {
      next[index] = row.copyWith(
        clearSubtitle: true,
        included: false,
        confidence: MatchConfidence.none,
        targetFileName: '',
      );
    } else if (chosen.file != null) {
      final f = chosen.file!;
      next[index] = row.copyWith(
        subtitle: f,
        included: true,
        confidence: MatchConfidence.exact,
        targetFileName: AssrtService.buildRenamedFileName(
          videoFileName: row.episode.fileName,
          subtitle: f,
        ),
      );
    }
    setState(() => _assignments = next);
  }

  Future<void> _executeUpload({
    required bool useLocalFallback,
    Set<int>? onlyEpisodeIds,
  }) async {
    final targets = _assignments.where((a) {
      if (!a.included || a.subtitle == null) return false;
      if (onlyEpisodeIds != null &&
          !onlyEpisodeIds.contains(a.episode.id.toInt())) {
        return false;
      }
      return true;
    }).toList();

    if (targets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请至少为一集勾选并分配字幕')),
      );
      return;
    }

    setState(() {
      _stage = _FlowStage.uploading;
      _uploading = true;
      _uploadDone = 0;
      _uploadTotal = targets.length;
      _uploadingName = '';
      _lastRunLocalFallback = useLocalFallback;
      if (onlyEpisodeIds == null) {
        _uploadResults.clear();
      } else {
        _uploadResults.removeWhere((r) => onlyEpisodeIds.contains(r.episodeId));
      }
    });

    for (var i = 0; i < targets.length; i++) {
      final row = targets[i];
      if (!mounted) return;
      setState(() => _uploadingName = row.targetFileName);
      final localFile = File(row.subtitle!.localPath);
      final res = useLocalFallback
          ? await _uploader.saveToLocalFallback(
              ep: row.episode,
              localSubFile: localFile,
              targetFileName: row.targetFileName,
              overwrite: _overwriteExisting,
            )
          : await _uploader.uploadSubtitleForEpisode(
              ep: row.episode,
              localSubFile: localFile,
              targetFileName: row.targetFileName,
              overwrite: _overwriteExisting,
            );
      if (!mounted) return;
      setState(() {
        _uploadResults.add(res);
        _uploadDone++;
      });
      if (!useLocalFallback && i < targets.length - 1) {
        setState(() => _uploadingName = '等待 1.2 秒防网盘限流…');
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      }
    }

    if (mounted) {
      setState(() {
        _uploading = false;
        _uploadingName = '';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.anime.nameCn?.isNotEmpty == true
        ? widget.anime.nameCn!
        : (widget.anime.name?.isNotEmpty == true
              ? widget.anime.name!
              : widget.anime.titleRaw);

    return Scaffold(
      appBar: AppBar(
        title: Text('在线字幕 · $title'),
        actions: [
          IconButton(
            tooltip: '字幕与 API 设置',
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
        ],
      ),
      body: Column(
        children: [
          _StageStepperBar(stage: _stage),
          const Divider(height: 1),
          Expanded(
            child: _loadingToken
                ? const Center(child: CircularProgressIndicator())
                : _buildStageBody(context),
          ),
        ],
      ),
    );
  }

  Widget _buildStageBody(BuildContext context) {
    if (_token.isEmpty) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Card(
            margin: const EdgeInsets.all(24),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.key_off_outlined, size: 48),
                  const SizedBox(height: 12),
                  Text(
                    '尚未配置射手网（伪）API Token',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '请先在「偏好设置 → 字幕」中填写并测试你的 Assrt API Token，返回后即可自动搜字幕。',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _openSettings,
                    icon: const Icon(Icons.settings_outlined),
                    label: const Text('前往字幕设置'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    switch (_stage) {
      case _FlowStage.search:
        return _buildSearchStage(context);
      case _FlowStage.preview:
        return _buildPreviewStage(context);
      case _FlowStage.downloading:
        return _buildDownloadStage(context);
      case _FlowStage.mapping:
        return _buildMappingStage(context);
      case _FlowStage.uploading:
        return _buildUploadingStage(context);
    }
  }

  Widget _buildSearchStage(BuildContext context) {
    final visible = _allResults.where((r) {
      if (_onlyChinese && !r.isChinese) return false;
      if (_onlyCollection && !r.isLikelyCollection) return false;
      return true;
    }).toList();

    return KurakoPageList(
      maxWidth: 920,
      children: [
        SettingsGroupCard(
          title: '关键词检索（默认中+日双语查询）',
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _queryController,
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: '输入番剧名、原名或字幕组关键词…',
                            prefixIcon: Icon(Icons.search),
                          ),
                          onChanged: (_) => _searchMode = 'custom',
                          onSubmitted: (_) => _runSearch(),
                        ),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.icon(
                        onPressed: _searching ? null : _runSearch,
                        icon: const Icon(Icons.search),
                        label: const Text('搜索'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('中文 + 日文分别搜'),
                        selected: _searchMode == 'dual',
                        onSelected: (_) {
                          setState(() {
                            _searchMode = 'dual';
                            _queryController.text = _buildDisplayQuery('dual');
                          });
                          unawaited(_runSearch());
                        },
                      ),
                      if (_cnTitle().isNotEmpty)
                        ChoiceChip(
                          label: const Text('仅中文名'),
                          selected: _searchMode == 'cn',
                          onSelected: (_) {
                            setState(() {
                              _searchMode = 'cn';
                              _queryController.text = _buildDisplayQuery('cn');
                            });
                            unawaited(_runSearch());
                          },
                        ),
                      if (_jpTitle().isNotEmpty)
                        ChoiceChip(
                          label: const Text('仅日文名'),
                          selected: _searchMode == 'jp',
                          onSelected: (_) {
                            setState(() {
                              _searchMode = 'jp';
                              _queryController.text = _buildDisplayQuery('jp');
                            });
                            unawaited(_runSearch());
                          },
                        ),
                      FilterChip(
                        label: const Text('仅看中文'),
                        selected: _onlyChinese,
                        onSelected: (v) => setState(() => _onlyChinese = v),
                      ),
                      FilterChip(
                        label: const Text('仅看合集'),
                        selected: _onlyCollection,
                        onSelected: (v) => setState(() => _onlyCollection = v),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        if (_searching)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Center(
              child: Column(
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 12),
                  Text('正在通过中文与日文关键词查询射手网（伪）…'),
                ],
              ),
            ),
          )
        else if (_searchError != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '搜索失败',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(_searchError!),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: _runSearch,
                    child: const Text('重试搜索'),
                  ),
                ],
              ),
            ),
          )
        else if (visible.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(
                  _allResults.isEmpty
                      ? '未搜索到相关字幕，可尝试精简关键词或仅用日文原名重搜。'
                      : '已搜到 ${_allResults.length} 条结果，但被「仅看中文 / 仅看合集」筛选隐藏，可关闭筛选查看。',
                ),
              ),
            ),
          )
        else
          SettingsGroupCard(
            title: '搜索结果（${visible.length} 条，简体合集已优先置顶 · 点击预览包内文件）',
            children: [
              for (final item in visible)
                ListTile(
                  leading: const Icon(Icons.subtitles_outlined),
                  title: Text(item.displayTitle),
                  subtitle: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (item.isLikelyCollection)
                        const _MiniTag(label: '合集', highlight: true),
                      if (item.isSimplified)
                        const _MiniTag(label: '简体', highlight: true)
                      else if (item.isTraditional)
                        const _MiniTag(label: '繁体')
                      else if (item.isChinese)
                        const _MiniTag(label: '中文'),
                      if (item.subtype.isNotEmpty)
                        _MiniTag(label: item.subtype.toUpperCase()),
                      if (item.releaseSite.isNotEmpty)
                        Text(item.releaseSite),
                      if (item.langDesc.isNotEmpty)
                        Text('· ${item.langDesc}'),
                      if (item.voteScore > 0) Text('· 评分 ${item.voteScore}'),
                    ],
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openDetailPreview(item),
                ),
            ],
          ),
      ],
    );
  }

  Widget _buildPreviewStage(BuildContext context) {
    final summary = _selectedSummary;
    final detail = _detail;
    return KurakoPageList(
      maxWidth: 920,
      children: [
        Row(
          children: [
            TextButton.icon(
              onPressed: () => setState(() => _stage = _FlowStage.search),
              icon: const Icon(Icons.arrow_back),
              label: const Text('返回搜索结果'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_loadingDetail)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Center(
              child: Column(
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 12),
                  Text('正在获取压缩包内字幕清单（未耗费下载流量）…'),
                ],
              ),
            ),
          )
        else if (_detailError != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '拉取详情失败',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(_detailError!),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: summary == null
                        ? null
                        : () => _openDetailPreview(summary),
                    child: const Text('重试获取详情'),
                  ),
                ],
              ),
            ),
          )
        else if (detail != null) ...[
          SettingsGroupCard(
            title: '包信息核对（本地共 ${widget.episodes.length} 集）',
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      detail.nativeName.isNotEmpty
                          ? detail.nativeName
                          : (summary?.displayTitle ?? detail.filename),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '文件：${detail.filename.isNotEmpty ? detail.filename : '未知'}'
                      '${detail.subtype.isNotEmpty ? ' · 格式：${detail.subtype}' : ''}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: _downloadAndExtract,
                          icon: const Icon(Icons.download_outlined),
                          label: const Text('确认下载并进入剧集映射'),
                        ),
                        OutlinedButton(
                          onPressed: () =>
                              setState(() => _stage = _FlowStage.search),
                          child: const Text('换一个字幕包'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          SettingsGroupCard(
            title: '包内文件清单预览（${detail.filelist.length} 项）',
            children: [
              if (detail.filelist.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    '射手网接口未返回压缩包内部 filelist（可能为单字幕文件或旧条目），下载解压后会在下一步列出全部文件供你核对与调整。',
                  ),
                )
              else
                for (final f in detail.filelist)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.description_outlined),
                    title: Text(f.fileName),
                    trailing: f.sizeLabel.isNotEmpty
                        ? Text(f.sizeLabel)
                        : null,
                  ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildDownloadStage(BuildContext context) {
    final pct = (_totalBytes > 0)
        ? (_receivedBytes / _totalBytes).clamp(0.0, 1.0)
        : null;
    final progressText = _extracting
        ? '下载完成，正在解压提取字幕文件（支持 ZIP / RAR5 / 7Z）…'
        : _totalBytes > 0
        ? '正在下载：${((pct ?? 0) * 100).toStringAsFixed(1)}% '
            '(${(_receivedBytes / (1024 * 1024)).toStringAsFixed(2)} MB / '
            '${(_totalBytes / (1024 * 1024)).toStringAsFixed(2)} MB)'
        : '正在下载：已接收 ${(_receivedBytes / 1024).toStringAsFixed(0)} KB';

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Card(
          margin: const EdgeInsets.all(24),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: _downloadError != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '下载或解压失败',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(_downloadError!),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          FilledButton(
                            onPressed: _downloadAndExtract,
                            child: const Text('重试'),
                          ),
                          const SizedBox(width: 12),
                          TextButton(
                            onPressed: () =>
                                setState(() => _stage = _FlowStage.preview),
                            child: const Text('返回预览'),
                          ),
                        ],
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _extracting ? '正在解压字幕包' : '正在下载字幕包',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 12),
                      LinearProgressIndicator(value: _extracting ? null : pct),
                      const SizedBox(height: 10),
                      Text(progressText),
                      if (!_extracting) ...[
                        const SizedBox(height: 16),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () =>
                                setState(() => _downloadCancelled = true),
                            child: const Text('取消下载'),
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildMappingStage(BuildContext context) {
    final folders = _extractedAll.map((f) => f.folderGroup).toSet().toList()
      ..sort();
    final hasSc = _extractedAll.any((f) => f.scriptTag == 'sc');
    final hasTc = _extractedAll.any((f) => f.scriptTag == 'tc');
    final matchedCount =
        _assignments.where((a) => a.included && a.subtitle != null).length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '解压出 ${_extractedAll.length} 个字幕 · 长按右侧字幕卡片可上下拖拽互换集数，点击可手动指定',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _assignSequentially,
                        icon: const Icon(
                          Icons.format_list_numbered_outlined,
                          size: 18,
                        ),
                        label: const Text('按顺序对应'),
                      ),
                      TextButton.icon(
                        onPressed: () =>
                            _recomputeAutoMapping(userTriggered: true),
                        icon: const Icon(Icons.auto_fix_high_outlined, size: 18),
                        label: const Text('重新自动匹配'),
                      ),
                    ],
                  ),
                  if (hasSc || hasTc || folders.length > 1) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (hasSc || hasTc) ...[
                          ChoiceChip(
                            label: const Text('仅简体'),
                            selected: _scriptFilter == 'sc',
                            onSelected: (_) {
                              setState(() => _scriptFilter = 'sc');
                              _recomputeAutoMapping();
                            },
                          ),
                          ChoiceChip(
                            label: const Text('仅繁体'),
                            selected: _scriptFilter == 'tc',
                            onSelected: (_) {
                              setState(() => _scriptFilter = 'tc');
                              _recomputeAutoMapping();
                            },
                          ),
                          ChoiceChip(
                            label: const Text('全部语言'),
                            selected: _scriptFilter == 'all',
                            onSelected: (_) {
                              setState(() => _scriptFilter = 'all');
                              _recomputeAutoMapping();
                            },
                          ),
                        ],
                        if (folders.length > 1) ...[
                          ChoiceChip(
                            label: const Text('全部目录'),
                            selected: _folderFilter == '__all__',
                            onSelected: (_) {
                              setState(() => _folderFilter = '__all__');
                              _recomputeAutoMapping();
                            },
                          ),
                          for (final folder in folders)
                            ChoiceChip(
                              label: Text('目录：$folder'),
                              selected: _folderFilter == folder,
                              onSelected: (_) {
                                setState(() => _folderFilter = folder);
                                _recomputeAutoMapping();
                              },
                            ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            itemCount: _assignments.length,
            itemBuilder: (ctx, i) {
              final row = _assignments[i];
              return _EpisodeMappingTile(
                index: i,
                assignment: row,
                onToggleIncluded: (val) {
                  final next = List<EpisodeSubtitleAssignment>.from(_assignments);
                  next[i] = row.copyWith(included: val);
                  setState(() => _assignments = next);
                },
                onPickSubtitle: () => _pickSubtitleForEpisode(i),
                onAcceptDrag: (fromIdx) => _swapOrMoveSubtitle(fromIdx, i),
              );
            },
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: _overwriteExisting,
                    onChanged: (v) =>
                        setState(() => _overwriteExisting = v ?? true),
                  ),
                  const Text('覆盖 WebDAV 同名文件'),
                ],
              ),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: matchedCount == 0
                        ? null
                        : () => _executeUpload(useLocalFallback: true),
                    child: const Text('改存到 App 本地目录'),
                  ),
                  FilledButton.icon(
                    onPressed: matchedCount == 0
                        ? null
                        : () => _executeUpload(useLocalFallback: false),
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text('上传至 WebDAV ($matchedCount)'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildUploadingStage(BuildContext context) {
    final failedIds = _uploadResults
        .where((r) => r.status == UploadStatus.failed)
        .map((r) => r.episodeId)
        .toSet();
    final okCount = _uploadResults
        .where((r) => r.status == UploadStatus.uploaded)
        .length;
    final skippedCount = _uploadResults
        .where((r) => r.status == UploadStatus.skipped)
        .length;
    final pct = _uploadTotal > 0 ? _uploadDone / _uploadTotal : 0.0;

    return KurakoPageList(
      maxWidth: 920,
      children: [
        SettingsGroupCard(
          title: _uploading ? '正在串行写入目标目录' : '处理完成',
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(value: pct),
                  const SizedBox(height: 10),
                  Text(
                    _uploading
                        ? '正在处理 $_uploadDone/$_uploadTotal：$_uploadingName'
                        : '成功 $okCount 项 · 跳过 $skippedCount 项 · 失败 ${failedIds.length} 项'
                            '（无需刷新扫描，直接点剧集播放即可生效）',
                  ),
                  if (!_uploading) ...[
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        if (failedIds.isNotEmpty) ...[
                          FilledButton.tonalIcon(
                            onPressed: () => _executeUpload(
                              useLocalFallback: _lastRunLocalFallback,
                              onlyEpisodeIds: failedIds,
                            ),
                            icon: const Icon(Icons.refresh),
                            label: Text('重试失败项 (${failedIds.length})'),
                          ),
                          if (!_lastRunLocalFallback)
                            OutlinedButton.icon(
                              onPressed: () => _executeUpload(
                                useLocalFallback: true,
                                onlyEpisodeIds: failedIds,
                              ),
                              icon: const Icon(Icons.save_alt),
                              label: const Text('失败项改存到 App 本地目录'),
                            ),
                        ],
                        FilledButton(
                          onPressed: () => Navigator.of(context).pop(true),
                          child: const Text('完成并返回'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (_uploadResults.isNotEmpty)
          SettingsGroupCard(
            title: '逐集明细',
            children: [
              for (final r in _uploadResults)
                ListTile(
                  dense: true,
                  leading: Icon(
                    switch (r.status) {
                      UploadStatus.uploaded => Icons.check_circle_outline,
                      UploadStatus.skipped => Icons.skip_next_outlined,
                      UploadStatus.failed => Icons.error_outline,
                    },
                    color: switch (r.status) {
                      UploadStatus.uploaded =>
                        Theme.of(context).colorScheme.primary,
                      UploadStatus.skipped =>
                        Theme.of(context).colorScheme.onSurfaceVariant,
                      UploadStatus.failed =>
                        Theme.of(context).colorScheme.error,
                    },
                  ),
                  title: Text('${r.episodeLabel} → ${r.targetFileName}'),
                  subtitle: Text(r.message),
                ),
            ],
          ),
      ],
    );
  }
}

class _StageStepperBar extends StatelessWidget {
  const _StageStepperBar({required this.stage});
  final _FlowStage stage;

  @override
  Widget build(BuildContext context) {
    const labels = ['1. 搜索', '2. 预览', '3. 下载解压', '4. 核对映射', '5. 上传'];
    final current = stage.index;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < labels.length; i++) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: i == current
                      ? Theme.of(context).colorScheme.primaryContainer
                      : Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  labels[i],
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: i == current
                        ? Theme.of(context).colorScheme.onPrimaryContainer
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (i < labels.length - 1) const SizedBox(width: 8),
            ],
          ],
        ),
      ),
    );
  }
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({required this.label, this.highlight = false});
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: highlight ? scheme.primaryContainer : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: highlight
              ? scheme.onPrimaryContainer
              : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _EpisodeMappingTile extends StatelessWidget {
  const _EpisodeMappingTile({
    required this.index,
    required this.assignment,
    required this.onToggleIncluded,
    required this.onPickSubtitle,
    required this.onAcceptDrag,
  });

  final int index;
  final EpisodeSubtitleAssignment assignment;
  final ValueChanged<bool> onToggleIncluded;
  final VoidCallback onPickSubtitle;
  final ValueChanged<int> onAcceptDrag;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ep = assignment.episode;
    final sub = assignment.subtitle;
    final epTitle = ep.episodeNo != null
        ? '第 ${ep.episodeNo!.toInt()} 集'
        : '剧集 #${index + 1}';

    return DragTarget<int>(
      onWillAcceptWithDetails: (details) => details.data != index,
      onAcceptWithDetails: (details) => onAcceptDrag(details.data),
      builder: (ctx, candidates, rejected) {
        final hovered = candidates.isNotEmpty;
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          color: hovered ? scheme.secondaryContainer : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Checkbox(
                  value: assignment.included && sub != null,
                  onChanged: sub == null
                      ? null
                      : (v) => onToggleIncluded(v ?? false),
                ),
                Expanded(
                  flex: 5,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        epTitle,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      Text(
                        ep.fileName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 6,
                  child: LongPressDraggable<int>(
                    data: index,
                    feedback: Material(
                      elevation: 6,
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        width: 280,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          sub?.fileName ?? '空字幕（拖到目标集可互换）',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: onPickSubtitle,
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.drag_indicator, size: 18),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      _MiniTag(
                                        label: switch (assignment.confidence) {
                                          MatchConfidence.exact => '已匹配',
                                          MatchConfidence.fuzzy => '待核对',
                                          MatchConfidence.none => '未匹配',
                                        },
                                        highlight: assignment.confidence ==
                                            MatchConfidence.exact,
                                      ),
                                      if (sub != null &&
                                          sub.scriptTag.isNotEmpty) ...[
                                        const SizedBox(width: 4),
                                        _MiniTag(
                                          label: sub.scriptTag.toUpperCase(),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    sub?.fileName ?? '点击从包内手动选择字幕…',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        Theme.of(context).textTheme.bodyMedium,
                                  ),
                                  if (sub != null)
                                    Text(
                                      '将保存为：${assignment.targetFileName}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(color: scheme.primary),
                                    ),
                                ],
                              ),
                            ),
                            const Icon(Icons.edit_outlined, size: 18),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

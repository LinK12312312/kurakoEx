import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../services/cloud_offline_client.dart';
import '../services/magnet_offline_organizer.dart';
import '../services/magnet_offline_settings.dart';
import '../services/magnet_search_service.dart';
import '../state/providers.dart';
import '../ui/grouped_card.dart';
import '../ui/page_components.dart';
import '../ui/segmented_control.dart';
import '../widgets/settings_scaffold.dart';

/// Extracts a normalized `http(s)://host[:port]` origin from `http`, `https`,
/// `webdav`, or `webdavs` URLs. Returns `null` if invalid or host is empty.
String? extractWebDavOrigin(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return null;
  final normalizedScheme = switch (uri.scheme.toLowerCase()) {
    'http' || 'webdav' => 'http',
    'https' || 'webdavs' => 'https',
    _ => null,
  };
  if (normalizedScheme == null) return null;
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  return uri.hasPort
      ? '$normalizedScheme://$host:${uri.port}'
      : '$normalizedScheme://$host';
}

enum MagnetOfflineSettingsSection {
  connection('通道与目录'),
  organize('剥离与整理'),
  naming('命名规则'),
  sources('磁力搜索源');

  const MagnetOfflineSettingsSection(this.title);
  final String title;
}

class MagnetOfflineSettingsPage extends ConsumerStatefulWidget {
  const MagnetOfflineSettingsPage({
    super.key,
    this.embedded = false,
    this.section,
  });

  final bool embedded;

  /// When null, displays a lightweight 4-entry hub for narrow screens.
  final MagnetOfflineSettingsSection? section;

  @override
  ConsumerState<MagnetOfflineSettingsPage> createState() =>
      _MagnetOfflineSettingsPageState();
}

class _MagnetOfflineSettingsPageState
    extends ConsumerState<MagnetOfflineSettingsPage> {
  final _settings = MagnetOfflineSettingsService.instance;
  final _organizer = MagnetOfflineOrganizer.instance;

  final _cd2UrlCtrl = TextEditingController();
  final _cd2UserCtrl = TextEditingController();
  final _cd2PassCtrl = TextEditingController();
  final _cd2TokenCtrl = TextEditingController();

  final _olUrlCtrl = TextEditingController();
  final _olTokenCtrl = TextEditingController();
  final _olToolCtrl = TextEditingController();

  final _folderTemplateCtrl = TextEditingController();
  final _renameTemplateCtrl = TextEditingController();
  final _movieRenameTemplateCtrl = TextEditingController();
  final _newKeywordCtrl = TextEditingController();

  final _folderTemplateGroup = Object();
  final _renameTemplateGroup = Object();
  final _movieRenameTemplateGroup = Object();

  Timer? _saveDebounce;
  bool _dirty = false;

  bool _loading = true;
  bool _obscureSecret = true;
  bool _testingConnection = false;
  CloudConnectionTestResult? _connectionResult;

  bool _testingSources = false;
  Map<String, MagnetSourceTestResult> _sourceTestResults = const {};

  late MagnetOfflineConfig _draft = _settings.config;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
    final cfg = await _settings.load(force: true);
    await _organizer.loadQueue();
    if (!mounted) return;
    _applyToControllers(cfg);
    setState(() {
      _draft = cfg.copyWith(renameSubtitlesWithVideo: true);
      _loading = false;
    });
  }

  void _applyToControllers(MagnetOfflineConfig cfg) {
    _cd2UrlCtrl.text = cfg.cd2BaseUrl;
    _cd2UserCtrl.text = cfg.cd2Username;
    _cd2PassCtrl.text = cfg.cd2Password;
    _cd2TokenCtrl.text = cfg.cd2Token;
    _olUrlCtrl.text = cfg.openListBaseUrl;
    _olTokenCtrl.text = cfg.openListToken;
    _olToolCtrl.text = cfg.openListTool;
    _folderTemplateCtrl.text = cfg.folderNameTemplate;
    _renameTemplateCtrl.text = cfg.renameTemplate;
    _movieRenameTemplateCtrl.text = cfg.movieRenameTemplate;
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    if (_dirty && !_loading) {
      final snapshot = _collectDraft();
      unawaited(_settings.save(snapshot));
    }
    for (final c in [
      _cd2UrlCtrl,
      _cd2UserCtrl,
      _cd2PassCtrl,
      _cd2TokenCtrl,
      _olUrlCtrl,
      _olTokenCtrl,
      _olToolCtrl,
      _folderTemplateCtrl,
      _renameTemplateCtrl,
      _movieRenameTemplateCtrl,
      _newKeywordCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  MagnetOfflineConfig _collectDraft() {
    return _draft.copyWith(
      cd2BaseUrl: _cd2UrlCtrl.text.trim(),
      cd2Username: _cd2UserCtrl.text.trim(),
      cd2Password: _cd2PassCtrl.text,
      cd2Token: _cd2TokenCtrl.text.trim(),
      openListBaseUrl: _olUrlCtrl.text.trim(),
      openListToken: _olTokenCtrl.text.trim(),
      openListTool: _olToolCtrl.text.trim().isEmpty
          ? '115 Cloud'
          : _olToolCtrl.text.trim(),
      seasonSubfolder: false,
      folderNameTemplate: _folderTemplateCtrl.text.trim().isEmpty
          ? r'${title}'
          : _folderTemplateCtrl.text.trim(),
      renameTemplate: _renameTemplateCtrl.text.trim().isEmpty
          ? r'${title} S${seasonFormat}E${episodeFormat}'
          : _renameTemplateCtrl.text.trim(),
      movieRenameTemplate: _movieRenameTemplateCtrl.text.trim().isEmpty
          ? r'${title} (${year})'
          : _movieRenameTemplateCtrl.text.trim(),
      renameSubtitlesWithVideo: true,
    );
  }

  void _scheduleAutoSave() {
    _dirty = true;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      unawaited(_saveImmediate());
    });
  }

  Future<MagnetOfflineConfig> _flushPendingSave() async {
    _saveDebounce?.cancel();
    final next = _collectDraft();
    _dirty = false;
    _draft = next;
    await _settings.save(next);
    return next;
  }

  Future<void> _saveImmediate({MagnetOfflineConfig? override}) async {
    _saveDebounce?.cancel();
    _dirty = false;
    final next = (override ?? _collectDraft()).copyWith(
      renameSubtitlesWithVideo: true,
    );
    if (mounted) {
      setState(() => _draft = next);
    } else {
      _draft = next;
    }
    await _settings.save(next);
  }

  void _commitAndDismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_dirty) {
      unawaited(_saveImmediate());
    }
  }

  void _insertTemplateToken(
    TextEditingController ctrl,
    String token, {
    bool autoSpace = true,
  }) {
    final text = ctrl.text;
    final sel = ctrl.selection;
    final validRange = sel.isValid && sel.start >= 0 && sel.end <= text.length;
    final start = validRange ? sel.start : text.length;
    final end = validRange ? sel.end : text.length;
    final before = text.substring(0, start);
    final after = text.substring(end);
    final needsSpace =
        autoSpace &&
        before.isNotEmpty &&
        !' /-[（(【'.contains(before[before.length - 1]);
    final inserted = needsSpace ? ' $token' : token;
    final nextText = '$before$inserted$after';
    ctrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(
        offset: before.length + inserted.length,
      ),
    );
    _dirty = true;
    _scheduleAutoSave();
  }

  Future<void> _reuseWebDavHost() async {
    final activeCred = await WebDavCredentials.load();
    final historyCreds = await WebDavCredentials.loadHistory();
    final allCreds = <WebDavCredentials>[
      if (activeCred.isConfigured) activeCred,
      ...historyCreds,
    ];

    final credByOrigin = <String, WebDavCredentials>{};
    for (final c in allCreds) {
      final origin = extractWebDavOrigin(c.baseUrl);
      if (origin != null) {
        credByOrigin.putIfAbsent(origin, () => c);
      }
    }

    String? matchedOrigin;
    WebDavCredentials? matchedCred;

    try {
      final folders = await ref.read(foldersProvider.future);
      for (final f in folders) {
        final origin = extractWebDavOrigin(f.path);
        if (origin != null) {
          matchedOrigin = origin;
          matchedCred = credByOrigin[origin];
          break;
        }
      }
    } catch (_) {
      // Fall back to saved WebDAV credentials if folder list fails to load.
    }

    if (matchedOrigin == null && credByOrigin.isNotEmpty) {
      final firstEntry = credByOrigin.entries.first;
      matchedOrigin = firstEntry.key;
      matchedCred = firstEntry.value;
    }

    if (matchedOrigin == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('媒体来源中未找到 WebDAV 地址，请手动填写')),
        );
      }
      return;
    }

    matchedCred ??= activeCred.isConfigured ? activeCred : null;
    final hasCreds =
        matchedCred != null &&
        matchedCred.authMode != 'anonymous' &&
        (matchedCred.user.trim().isNotEmpty || matchedCred.password.isNotEmpty);

    _cd2UrlCtrl.text = matchedOrigin;
    if (hasCreds) {
      _cd2UserCtrl.text = matchedCred.user.trim();
      _cd2PassCtrl.text = matchedCred.password;
    }

    final next = _collectDraft().copyWith(
      cd2BaseUrl: matchedOrigin,
      cd2AuthMode: hasCreds ? Cd2AuthMode.password : _draft.cd2AuthMode,
      cd2Username: hasCreds ? matchedCred.user.trim() : _draft.cd2Username,
      cd2Password: hasCreds ? matchedCred.password : _draft.cd2Password,
    );
    await _saveImmediate(override: next);

    if (mounted) {
      final msg = hasCreds
          ? '已带入 WebDAV 地址与账号：$matchedOrigin'
          : '已填入 WebDAV 服务地址：$matchedOrigin';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Future<void> _testConnection() async {
    final next = await _flushPendingSave();
    if (!mounted) return;
    setState(() {
      _testingConnection = true;
      _connectionResult = null;
    });
    final client = createCloudOfflineClient(next);
    final result = await client.testConnection(
      targetRootPath: next.activeTargetRootPath,
      stagingPath: next.useStagingFolder ? next.activeStagingPath : null,
    );
    if (!mounted) return;
    setState(() {
      _testingConnection = false;
      _connectionResult = result;
    });
  }

  Future<void> _testAllSources() async {
    setState(() => _testingSources = true);
    final results = await MagnetSearchService.instance.testAllSources();
    if (!mounted) return;
    setState(() {
      _testingSources = false;
      _sourceTestResults = {for (final r in results) r.sourceId: r};
    });
  }

  Future<void> _addExcludeKeyword() async {
    final kw = _newKeywordCtrl.text.trim();
    if (kw.isEmpty) return;
    if (!_draft.excludeKeywords.any((e) => e.toLowerCase() == kw.toLowerCase())) {
      final updated = [..._draft.excludeKeywords, kw];
      await _saveImmediate(
        override: _collectDraft().copyWith(excludeKeywords: updated),
      );
    }
    _newKeywordCtrl.clear();
  }

  Future<void> _pickCloudDirectory({
    required String title,
    required String currentPath,
    required ValueChanged<String> onSelected,
  }) async {
    final cfg = await _flushPendingSave();
    if (!mounted) return;
    if (!cfg.isActiveChannelConfigured) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('请先填写 ${cfg.channel.label} 地址与账号，或点右侧铅笔手动输入'),
          ),
        );
      return;
    }
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => _CloudDirectoryPickerDialog(
        title: title,
        initialPath: currentPath,
        client: createCloudOfflineClient(cfg),
      ),
    );
    if (picked != null && mounted) {
      onSelected(picked);
    }
  }

  Future<void> _editPathManually({
    required String title,
    required String currentPath,
    required String hint,
    required ValueChanged<String> onSelected,
  }) async {
    final ctrl = TextEditingController(text: currentPath);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: '路径',
            hintText: hint,
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result != null && result.isNotEmpty && mounted) {
      onSelected(MagnetOfflineConfig.normalizeCloudPath(result));
    }
  }

  Future<int?> _promptCustomInt({
    required String title,
    required int currentValue,
    required String suffix,
    required int min,
    required int max,
  }) async {
    final ctrl = TextEditingController(text: '$currentValue');
    final result = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            suffixText: suffix,
            helperText: '范围：$min ~ $max',
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) {
            final n = int.tryParse(v.trim());
            if (n != null) Navigator.of(ctx).pop(n.clamp(min, max));
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final n = int.tryParse(ctrl.text.trim());
              Navigator.of(ctx).pop(n?.clamp(min, max));
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return result;
  }

  Widget _pathPickerTile({
    required String label,
    required String path,
    required String hint,
    required bool enabled,
    required ValueChanged<String> onChanged,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final displayPath = path.trim().isEmpty ? '未设置（点击选择）' : path.trim();
    return ListTile(
      enabled: enabled,
      leading: Icon(
        Icons.folder_outlined,
        color: enabled ? cs.primary : cs.onSurfaceVariant.withValues(alpha: 0.45),
      ),
      title: Text(label),
      subtitle: Text(
        displayPath,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: enabled
              ? cs.onSurfaceVariant
              : cs.onSurfaceVariant.withValues(alpha: 0.45),
        ),
      ),
      onTap: enabled
          ? () => _pickCloudDirectory(
              title: '选择$label',
              currentPath: path.trim().isEmpty ? '/' : path.trim(),
              onSelected: onChanged,
            )
          : null,
      trailing: IconButton(
        tooltip: '手动输入路径',
        onPressed: enabled
            ? () => _editPathManually(
                title: '手动输入$label',
                currentPath: path,
                hint: hint,
                onSelected: onChanged,
              )
            : null,
        icon: const Icon(Icons.edit_outlined, size: 18),
      ),
    );
  }

  String _previewFolderPath() {
    final tpl = _folderTemplateCtrl.text.trim().isEmpty
        ? r'${title}'
        : _folderTemplateCtrl.text.trim();
    final rel = renderFolderNameTemplate(
      template: tpl,
      title: '更衣人偶坠入爱河',
      originalTitle: 'その着せ替え人形は恋をする',
      season: 2,
      year: '2025',
      quarter: '2025-07',
      subgroup: 'LoliHouse',
      resolution: '1080p',
    );
    return MagnetOfflineConfig.normalizeCloudPath(
      '${_draft.activeTargetRootPath}/$rel',
    );
  }

  String _previewRename() {
    final tpl = _renameTemplateCtrl.text.trim().isEmpty
        ? r'${title} S${seasonFormat}E${episodeFormat}'
        : _renameTemplateCtrl.text.trim();
    final stem = renderRenameTemplate(
      template: tpl,
      title: '更衣人偶坠入爱河',
      originalTitle: 'その着せ替え人形は恋をする',
      year: '2025',
      quarter: '2025-07',
      season: 1,
      episode: 1,
      subgroup: 'LoliHouse',
      resolution: '1080p',
      maxLength: _draft.maxFileNameLength,
    );
    return '$stem.mkv';
  }

  String _previewMovieRename() {
    final tpl = _movieRenameTemplateCtrl.text.trim().isEmpty
        ? r'${title} (${year})'
        : _movieRenameTemplateCtrl.text.trim();
    final stem = renderRenameTemplate(
      template: tpl,
      title: '超辉夜姬！',
      originalTitle: '超かぐや姫！',
      year: '2026',
      quarter: '2026-01',
      season: 1,
      episode: null,
      subgroup: 'LoliHouse',
      resolution: '1080p',
      maxLength: _draft.maxFileNameLength,
    );
    return '$stem.mkv';
  }

  Future<void> _openSection(MagnetOfflineSettingsSection section) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MagnetOfflineSettingsPage(section: section),
      ),
    );
    if (!mounted) return;
    final refreshed = await _settings.load(force: true);
    if (!mounted) return;
    _applyToControllers(refreshed);
    setState(() => _draft = refreshed);
  }

  Widget _buildHubPage(BuildContext context) {
    final channelName = _draft.channel == OfflineChannel.cd2
        ? 'CloudDrive2'
        : 'OpenList';
    final enabledSourcesCount = MagnetSearchService.allSources
        .where((s) => _draft.isSourceEnabled(s.id))
        .length;
    final totalSourcesCount = MagnetSearchService.allSources.length;
    final connSubtitle = _draft.isActiveChannelConfigured
        ? '$channelName · ${_draft.activeTargetRootPath}'
        : '未配置连接 · 点击设置通道与目录';

    return SettingsScaffold(
      title: '磁力与离线入库',
      embedded: widget.embedded,
      body: KurakoPageList(
        maxWidth: 840,
        children: [
          SettingsGroupCard(
            title: '磁力与离线入库',
            children: [
              ListTile(
                leading: const Icon(Icons.cloud_sync_outlined),
                title: const Text('通道与目录'),
                subtitle: Text(
                  connSubtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () =>
                    _openSection(MagnetOfflineSettingsSection.connection),
              ),
              ListTile(
                leading: const Icon(Icons.auto_fix_high_outlined),
                title: const Text('剥离与整理'),
                subtitle: Text(
                  '最小 ${_draft.minVideoSizeMb} MB · ${_draft.flattenCollection ? '已开启扁平化' : '保留子目录'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () =>
                    _openSection(MagnetOfflineSettingsSection.organize),
              ),
              ListTile(
                leading: const Icon(Icons.drive_file_rename_outline),
                title: const Text('命名规则'),
                subtitle: Text(
                  _draft.enableAutoRename ? '文件夹、TV 剧集与剧场版模板' : '已关闭自动重命名',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openSection(MagnetOfflineSettingsSection.naming),
              ),
              ListTile(
                leading: const Icon(Icons.travel_explore_outlined),
                title: const Text('磁力搜索源'),
                subtitle: Text('已启用 $enabledSourcesCount / $totalSourcesCount 个搜索源'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () =>
                    _openSection(MagnetOfflineSettingsSection.sources),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _buildConnectionWidgets(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isCd2 = _draft.channel == OfflineChannel.cd2;
    return [
      SettingsGroupCard(
        title: '离线通道',
        segmented: false,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                KurakoSegmentedControl<OfflineChannel>(
                  value: _draft.channel,
                  segments: const [
                    KurakoSegment(
                      value: OfflineChannel.cd2,
                      icon: Icons.cloud_done_outlined,
                      label: 'CloudDrive2',
                    ),
                    KurakoSegment(
                      value: OfflineChannel.openList,
                      icon: Icons.dns_outlined,
                      label: 'OpenList',
                    ),
                  ],
                  onChanged: (ch) {
                    setState(() => _connectionResult = null);
                    unawaited(
                      _saveImmediate(
                        override: _collectDraft().copyWith(channel: ch),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 14),
                if (isCd2) ...[
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _cd2UrlCtrl,
                          textInputAction: TextInputAction.done,
                          decoration: const InputDecoration(
                            labelText: 'CloudDrive2 地址',
                            hintText: 'http://192.168.31.2:19798',
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (_) => _scheduleAutoSave(),
                          onSubmitted: (_) => _commitAndDismissKeyboard(),
                          onTapOutside: (_) => _commitAndDismissKeyboard(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _reuseWebDavHost,
                        icon: const Icon(Icons.link_rounded, size: 18),
                        label: const Text('带入 WebDAV'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text('鉴权方式', style: theme.textTheme.bodyMedium),
                      const SizedBox(width: 12),
                      ChoiceChip(
                        label: const Text('账号密码'),
                        selected: _draft.cd2AuthMode == Cd2AuthMode.password,
                        onSelected: (_) => _saveImmediate(
                          override: _collectDraft().copyWith(
                            cd2AuthMode: Cd2AuthMode.password,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ChoiceChip(
                        label: const Text('API Token'),
                        selected: _draft.cd2AuthMode == Cd2AuthMode.token,
                        onSelected: (_) => _saveImmediate(
                          override: _collectDraft().copyWith(
                            cd2AuthMode: Cd2AuthMode.token,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_draft.cd2AuthMode == Cd2AuthMode.password) ...[
                    TextField(
                      controller: _cd2UserCtrl,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(
                        labelText: '账号（邮箱或用户名）',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => _scheduleAutoSave(),
                      onSubmitted: (_) => _commitAndDismissKeyboard(),
                      onTapOutside: (_) => _commitAndDismissKeyboard(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _cd2PassCtrl,
                      obscureText: _obscureSecret,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: '密码',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureSecret
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                          onPressed: () =>
                              setState(() => _obscureSecret = !_obscureSecret),
                        ),
                      ),
                      onChanged: (_) => _scheduleAutoSave(),
                      onSubmitted: (_) => _commitAndDismissKeyboard(),
                      onTapOutside: (_) => _commitAndDismissKeyboard(),
                    ),
                  ] else
                    TextField(
                      controller: _cd2TokenCtrl,
                      obscureText: _obscureSecret,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: 'API Token',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureSecret
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                          onPressed: () =>
                              setState(() => _obscureSecret = !_obscureSecret),
                        ),
                      ),
                      onChanged: (_) => _scheduleAutoSave(),
                      onSubmitted: (_) => _commitAndDismissKeyboard(),
                      onTapOutside: (_) => _commitAndDismissKeyboard(),
                    ),
                ] else ...[
                  TextField(
                    controller: _olUrlCtrl,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: 'OpenList 地址',
                      hintText: 'http://192.168.31.2:5244',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => _scheduleAutoSave(),
                    onSubmitted: (_) => _commitAndDismissKeyboard(),
                    onTapOutside: (_) => _commitAndDismissKeyboard(),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _olTokenCtrl,
                    obscureText: _obscureSecret,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      labelText: 'API Token',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureSecret
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                        onPressed: () =>
                            setState(() => _obscureSecret = !_obscureSecret),
                      ),
                    ),
                    onChanged: (_) => _scheduleAutoSave(),
                    onSubmitted: (_) => _commitAndDismissKeyboard(),
                    onTapOutside: (_) => _commitAndDismissKeyboard(),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _olToolCtrl,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: '离线下载工具名',
                      hintText: '115 Cloud',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => _scheduleAutoSave(),
                    onSubmitted: (_) => _commitAndDismissKeyboard(),
                    onTapOutside: (_) => _commitAndDismissKeyboard(),
                  ),
                ],
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonalIcon(
                    onPressed: _testingConnection ? null : _testConnection,
                    icon: _testingConnection
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.verified_user_outlined, size: 18),
                    label: const Text('测试连接与配额'),
                  ),
                ),
                if (_connectionResult != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _connectionResult!.ok
                          ? cs.primaryContainer.withValues(alpha: 0.45)
                          : cs.errorContainer.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _connectionResult!.ok
                          ? _connectionResult!.summary
                          : '连接失败：${_connectionResult!.error ?? ''}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: _connectionResult!.ok
                            ? cs.onSurface
                            : cs.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      SettingsGroupCard(
        title: '目录与暂存区',
        children: [
          SwitchListTile(
            title: const Text('启用暂存区两段式整理'),
            subtitle: const Text('先离线至暂存目录，整理完成后再移入追番库'),
            value: _draft.useStagingFolder,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(useStagingFolder: v),
            ),
          ),
          _pathPickerTile(
            label: '暂存区目录',
            path: isCd2 ? _draft.cd2StagingPath : _draft.openListStagingPath,
            hint: isCd2 ? '/115open/动画区/暂存区' : '/115/动画区/暂存区',
            enabled: _draft.useStagingFolder,
            onChanged: (picked) => _saveImmediate(
              override: isCd2
                  ? _collectDraft().copyWith(cd2StagingPath: picked)
                  : _collectDraft().copyWith(openListStagingPath: picked),
            ),
          ),
          _pathPickerTile(
            label: '追番库根目录',
            path: isCd2
                ? _draft.cd2TargetRootPath
                : _draft.openListTargetRootPath,
            hint: isCd2 ? '/115open/动画区/追番库' : '/115/动画区/追番库',
            enabled: true,
            onChanged: (picked) => _saveImmediate(
              override: isCd2
                  ? _collectDraft().copyWith(cd2TargetRootPath: picked)
                  : _collectDraft().copyWith(openListTargetRootPath: picked),
            ),
          ),
          SwitchListTile(
            title: const Text('剧场版 / OVA 独立目录'),
            subtitle: const Text('自动归入单独目录，不创建 Season 子层'),
            value: _draft.separateOvaDir,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(separateOvaDir: v),
            ),
          ),
          if (_draft.separateOvaDir)
            _pathPickerTile(
              label: '剧场版 / OVA 根目录',
              path: _draft.ovaRootPath,
              hint: '/115open/动画区/追番库/剧场版',
              enabled: true,
              onChanged: (picked) => _saveImmediate(
                override: _collectDraft().copyWith(ovaRootPath: picked),
              ),
            ),
        ],
      ),
    ];
  }

  List<Widget> _buildOrganizeWidgets(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    const minSizePresets = [10, 30, 50, 100];
    final isCustomMinSize = !minSizePresets.contains(_draft.minVideoSizeMb);
    const pollPresets = [3, 4, 6, 10];
    final isCustomPoll = !pollPresets.contains(_draft.pollIntervalSeconds);

    return [
      SettingsGroupCard(
        title: '文件筛选',
        children: [
          SwitchListTile(
            title: const Text('仅保留视频与字幕'),
            subtitle: const Text('自动剥离图片、文本、音轨与 NFO 等杂项'),
            value: _draft.keepOnlyVideoAndSubtitle,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(keepOnlyVideoAndSubtitle: v),
            ),
          ),
          SwitchListTile(
            title: const Text('保留字体包与字体'),
            subtitle: const Text('保留 Fonts 压缩包及 ttf / otf / ttc'),
            value: _draft.keepFontArchives,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(keepFontArchives: v),
            ),
          ),
          SwitchListTile(
            title: const Text('过滤非正片与广告'),
            subtitle: const Text('跳过 NCOP、NCED、PV、CM、Scans 与 Menu'),
            value: _draft.stripExtrasAndAds,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(stripExtrasAndAds: v),
            ),
          ),
          if (_draft.stripExtrasAndAds) ...[
            SwitchListTile(
              title: const Text('保留 SP / OVA / 特典'),
              value: _draft.keepSpAndOva,
              onChanged: (v) => _saveImmediate(
                override: _collectDraft().copyWith(keepSpAndOva: v),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('排除关键词', style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final kw in _draft.excludeKeywords)
                        InputChip(
                          label: Text(kw),
                          onDeleted: () {
                            final next = [..._draft.excludeKeywords]
                              ..remove(kw);
                            unawaited(
                              _saveImmediate(
                                override: _collectDraft().copyWith(
                                  excludeKeywords: next,
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _newKeywordCtrl,
                          textInputAction: TextInputAction.done,
                          decoration: const InputDecoration(
                            labelText: '添加排除词',
                            hintText: '例如：IV、Preview、Commentary',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          onSubmitted: (_) async {
                            await _addExcludeKeyword();
                            _commitAndDismissKeyboard();
                          },
                          onTapOutside: (_) => _commitAndDismissKeyboard(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: _addExcludeKeyword,
                        child: const Text('添加'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('最小视频体积', style: theme.textTheme.bodyMedium),
                const SizedBox(height: 2),
                Text(
                  '仅过滤小体积视频，外挂字幕不受影响',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final mb in minSizePresets)
                      ChoiceChip(
                        label: Text('$mb MB'),
                        selected: _draft.minVideoSizeMb == mb,
                        showCheckmark: false,
                        onSelected: (_) => _saveImmediate(
                          override: _collectDraft().copyWith(
                            minVideoSizeMb: mb,
                          ),
                        ),
                      ),
                    ChoiceChip(
                      label: Text(
                        isCustomMinSize
                            ? '自定义 (${_draft.minVideoSizeMb} MB)'
                            : '自定义',
                      ),
                      selected: isCustomMinSize,
                      showCheckmark: false,
                      onSelected: (_) async {
                        final v = await _promptCustomInt(
                          title: '最小视频体积',
                          currentValue: _draft.minVideoSizeMb,
                          suffix: 'MB',
                          min: 0,
                          max: 2000,
                        );
                        if (v != null && mounted) {
                          await _saveImmediate(
                            override: _collectDraft().copyWith(
                              minVideoSizeMb: v,
                            ),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      SettingsGroupCard(
        title: '入库与清理',
        children: [
          SwitchListTile(
            title: const Text('合集目录扁平化'),
            subtitle: const Text('正片与外挂字幕放到同一层级，便于自动匹配'),
            value: _draft.flattenCollection,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(flattenCollection: v),
            ),
          ),
          SwitchListTile(
            title: const Text('多季 / 上下部合集入库前确认'),
            subtitle: const Text('关闭后高置信度合集将自动按季或篇拆分入库'),
            value: _draft.confirmMultiSeasonOrganize,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(
                confirmMultiSeasonOrganize: v,
              ),
            ),
          ),
          SwitchListTile(
            title: const Text('整理完成后清理暂存目录'),
            value: _draft.cleanStagingAfterOrganize,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(cleanStagingAfterOrganize: v),
            ),
          ),
          SwitchListTile(
            title: const Text('整理完成后清除云端离线记录'),
            subtitle: const Text('仅清理任务记录，不删除网盘文件'),
            value: _draft.removeCompletedOfflineTask,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(
                removeCompletedOfflineTask: v,
              ),
            ),
          ),
        ],
      ),
      SettingsGroupCard(
        title: '轮询与扫描',
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('离线状态轮询间隔', style: theme.textTheme.bodyMedium),
                const SizedBox(height: 2),
                Text(
                  '建议不低于 4 秒，避免触发 115 频率限制',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final sec in pollPresets)
                      ChoiceChip(
                        label: Text('$sec 秒'),
                        selected: _draft.pollIntervalSeconds == sec,
                        showCheckmark: false,
                        onSelected: (_) => _saveImmediate(
                          override: _collectDraft().copyWith(
                            pollIntervalSeconds: sec,
                          ),
                        ),
                      ),
                    ChoiceChip(
                      label: Text(
                        isCustomPoll
                            ? '自定义 (${_draft.pollIntervalSeconds} 秒)'
                            : '自定义',
                      ),
                      selected: isCustomPoll,
                      showCheckmark: false,
                      onSelected: (_) async {
                        final v = await _promptCustomInt(
                          title: '离线状态轮询间隔',
                          currentValue: _draft.pollIntervalSeconds,
                          suffix: '秒',
                          min: 3,
                          max: 30,
                        );
                        if (v != null && mounted) {
                          await _saveImmediate(
                            override: _collectDraft().copyWith(
                              pollIntervalSeconds: v,
                            ),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
          SwitchListTile(
            title: const Text('入库后自动增量扫描番剧库'),
            value: _draft.autoScanLibraryAfterOrganize,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(
                autoScanLibraryAfterOrganize: v,
              ),
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildNamingWidgets(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    const maxLenPresets = [80, 120, 160];
    final isCustomLen = !maxLenPresets.contains(_draft.maxFileNameLength);
    const folderTokens = <({String label, String token, bool autoSpace})>[
      (label: '番名', token: r'${title}', autoSpace: true),
      (label: '原名', token: r'${originalTitle}', autoSpace: true),
      (label: '年份', token: r'(${year})', autoSpace: true),
      (label: '季度', token: r'${quarter}', autoSpace: true),
      (label: '季目录', token: r'/Season ${seasonFormat}', autoSpace: false),
      (label: '季数', token: r'S${seasonFormat}', autoSpace: true),
      (label: '字幕组', token: r'[${subgroup}]', autoSpace: true),
      (label: '画质', token: r'[${resolution}]', autoSpace: true),
      (label: '分层 /', token: '/', autoSpace: false),
    ];
    const fileTokens = <({String label, String token, bool autoSpace})>[
      (label: '番名', token: r'${title}', autoSpace: true),
      (label: '原名', token: r'${originalTitle}', autoSpace: true),
      (
        label: 'S01E01',
        token: r'S${seasonFormat}E${episodeFormat}',
        autoSpace: true,
      ),
      (label: '集数', token: r'${episodeFormat}', autoSpace: true),
      (label: '季数', token: r'${seasonFormat}', autoSpace: true),
      (label: '年份', token: r'(${year})', autoSpace: true),
      (label: '字幕组', token: r'[${subgroup}]', autoSpace: true),
      (label: '画质', token: r'[${resolution}]', autoSpace: true),
    ];
    const movieTokens = <({String label, String token, bool autoSpace})>[
      (label: '番名', token: r'${title}', autoSpace: true),
      (label: '原名', token: r'${originalTitle}', autoSpace: true),
      (label: '年份', token: r'(${year})', autoSpace: true),
      (label: '季度', token: r'${quarter}', autoSpace: true),
      (label: '字幕组', token: r'[${subgroup}]', autoSpace: true),
      (label: '画质', token: r'[${resolution}]', autoSpace: true),
    ];

    Widget previewBox(Listenable listenable, String Function() buildText) =>
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(10),
          ),
          child: ListenableBuilder(
            listenable: listenable,
            builder: (_, _) => Text(
              buildText(),
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        );

    return [
      SettingsGroupCard(
        title: '文件夹命名',
        segmented: false,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '点击下方按钮插入变量，使用 / 可分出子目录',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final preset in kFolderNameTemplatePresets)
                      ChoiceChip(
                        label: Text(preset.label),
                        selected:
                            _folderTemplateCtrl.text.trim() == preset.template,
                        onSelected: (_) {
                          _folderTemplateCtrl.text = preset.template;
                          unawaited(_saveImmediate());
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _folderTemplateCtrl,
                  groupId: _folderTemplateGroup,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(
                    labelText: '文件夹模板',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => _scheduleAutoSave(),
                  onSubmitted: (_) => _commitAndDismissKeyboard(),
                  onTapOutside: (_) => _commitAndDismissKeyboard(),
                ),
                const SizedBox(height: 8),
                TapRegion(
                  groupId: _folderTemplateGroup,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final item in folderTokens)
                        _TemplateTokenPill(
                          label: item.label,
                          onTap: () => _insertTemplateToken(
                            _folderTemplateCtrl,
                            item.token,
                            autoSpace: item.autoSpace,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                previewBox(_folderTemplateCtrl, () => '预览：${_previewFolderPath()}'),
              ],
            ),
          ),
        ],
      ),
      SettingsGroupCard(
        title: 'TV 剧集命名',
        segmented: false,
        children: [
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            title: const Text('启用自动重命名'),
            subtitle: const Text('外挂字幕自动跟随视频命名并保留语言后缀'),
            value: _draft.enableAutoRename,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(enableAutoRename: v),
            ),
          ),
          if (_draft.enableAutoRename)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final preset in kRenameTemplatePresets)
                        ChoiceChip(
                          label: Text(preset.label),
                          selected:
                              _renameTemplateCtrl.text.trim() == preset.template,
                          onSelected: (_) {
                            _renameTemplateCtrl.text = preset.template;
                            unawaited(_saveImmediate());
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _renameTemplateCtrl,
                    groupId: _renameTemplateGroup,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: '剧集模板',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => _scheduleAutoSave(),
                    onSubmitted: (_) => _commitAndDismissKeyboard(),
                    onTapOutside: (_) => _commitAndDismissKeyboard(),
                  ),
                  const SizedBox(height: 8),
                  TapRegion(
                    groupId: _renameTemplateGroup,
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final item in fileTokens)
                          _TemplateTokenPill(
                            label: item.label,
                            onTap: () => _insertTemplateToken(
                              _renameTemplateCtrl,
                              item.token,
                              autoSpace: item.autoSpace,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  previewBox(_renameTemplateCtrl, () => '预览：${_previewRename()}'),
                ],
              ),
            ),
        ],
      ),
      if (_draft.enableAutoRename)
        SettingsGroupCard(
          title: '剧场版命名',
          segmented: false,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '用于剧场版与单集 OVA，多集 OVA 自动保留集数',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final preset in kMovieRenameTemplatePresets)
                        ChoiceChip(
                          label: Text(preset.label),
                          selected:
                              _movieRenameTemplateCtrl.text.trim() ==
                              preset.template,
                          onSelected: (_) {
                            _movieRenameTemplateCtrl.text = preset.template;
                            unawaited(_saveImmediate());
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _movieRenameTemplateCtrl,
                    groupId: _movieRenameTemplateGroup,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: '剧场版模板',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => _scheduleAutoSave(),
                    onSubmitted: (_) => _commitAndDismissKeyboard(),
                    onTapOutside: (_) => _commitAndDismissKeyboard(),
                  ),
                  const SizedBox(height: 8),
                  TapRegion(
                    groupId: _movieRenameTemplateGroup,
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final item in movieTokens)
                          _TemplateTokenPill(
                            label: item.label,
                            onTap: () => _insertTemplateToken(
                              _movieRenameTemplateCtrl,
                              item.token,
                              autoSpace: item.autoSpace,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  previewBox(
                    _movieRenameTemplateCtrl,
                    () => '预览：${_previewMovieRename()}',
                  ),
                ],
              ),
            ),
          ],
        ),
      SettingsGroupCard(
        title: '通用选项',
        children: [
          SwitchListTile(
            title: const Text('剔除标题年份与 TMDB 标签'),
            value: _draft.stripYearAndIdsFromTitle,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(stripYearAndIdsFromTitle: v),
            ),
          ),
          SwitchListTile(
            title: const Text('跳过总集篇（.5 集）'),
            value: _draft.skipHalfEpisodes,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(skipHalfEpisodes: v),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('最大文件名长度', style: theme.textTheme.bodyMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final len in maxLenPresets)
                      ChoiceChip(
                        label: Text('$len'),
                        selected: _draft.maxFileNameLength == len,
                        showCheckmark: false,
                        onSelected: (_) => _saveImmediate(
                          override: _collectDraft().copyWith(
                            maxFileNameLength: len,
                          ),
                        ),
                      ),
                    ChoiceChip(
                      label: Text(
                        isCustomLen
                            ? '自定义 (${_draft.maxFileNameLength})'
                            : '自定义',
                      ),
                      selected: isCustomLen,
                      showCheckmark: false,
                      onSelected: (_) async {
                        final v = await _promptCustomInt(
                          title: '最大文件名长度',
                          currentValue: _draft.maxFileNameLength,
                          suffix: '字符',
                          min: 40,
                          max: 240,
                        );
                        if (v != null && mounted) {
                          await _saveImmediate(
                            override: _collectDraft().copyWith(
                              maxFileNameLength: v,
                            ),
                          );
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<OfflineConflictPolicy>(
                  initialValue: _draft.conflictPolicy,
                  decoration: const InputDecoration(
                    labelText: '同名冲突策略',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final p in OfflineConflictPolicy.values)
                      DropdownMenuItem(value: p, child: Text(p.label)),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    unawaited(
                      _saveImmediate(
                        override: _collectDraft().copyWith(conflictPolicy: v),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          ListTile(
            leading: const Icon(Icons.restore_rounded),
            title: const Text('恢复默认整理与命名规则'),
            subtitle: const Text('不会清除已配置的通道账号'),
            onTap: () async {
              await _settings.resetOrganizeDefaults();
              final next = _settings.config.copyWith(
                renameSubtitlesWithVideo: true,
              );
              _applyToControllers(next);
              setState(() => _draft = next);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已恢复默认整理与命名规则')),
                );
              }
            },
          ),
        ],
      ),
    ];
  }

  List<Widget> _buildSourcesWidgets(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final normalSources = MagnetSearchService.allSources
        .where((s) => !s.isNsfw)
        .toList();
    final nsfwSources = MagnetSearchService.allSources
        .where((s) => s.isNsfw)
        .toList();

    Widget buildSourceTile(MagnetSourceInfo src) {
      final res = _sourceTestResults[src.id];
      String? statusText;
      Color? statusColor;
      if (res != null) {
        if (res.ok) {
          statusText = '${res.latencyMs}ms · ${res.sampleCount} 条';
          statusColor = cs.primary;
        } else {
          statusText = '失败：${res.error ?? ''}';
          statusColor = cs.error;
        }
      }
      return SwitchListTile(
        title: Row(
          children: [
            Text(src.label),
            if (src.isNsfw) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: cs.errorContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '里模式',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: cs.onErrorContainer,
                  ),
                ),
              ),
            ],
            if (statusText != null) ...[
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  statusText,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ],
        ),
        subtitle: Text(src.description),
        value: _draft.isSourceEnabled(src.id),
        onChanged: (v) {
          final nextSources = Map<String, bool>.from(_draft.enabledSources)
            ..[src.id] = v;
          unawaited(
            _saveImmediate(
              override: _collectDraft().copyWith(enabledSources: nextSources),
            ),
          );
        },
      );
    }

    return [
      SettingsGroupCard(
        title: '连通性检测',
        children: [
          ListTile(
            title: const Text('并行查询与去重'),
            subtitle: const Text('搜索时自动按 InfoHash 合并重复结果'),
            trailing: FilledButton.tonalIcon(
              onPressed: _testingSources ? null : _testAllSources,
              icon: _testingSources
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.network_check_rounded, size: 18),
              label: const Text('测速'),
            ),
          ),
        ],
      ),
      SettingsGroupCard(
        title: '常规搜索源',
        children: [for (final src in normalSources) buildSourceTile(src)],
      ),
      if (nsfwSources.isNotEmpty)
        SettingsGroupCard(
          title: '里模式搜索源',
          children: [for (final src in nsfwSources) buildSourceTile(src)],
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final section = widget.section;
    final pageTitle = section?.title ?? '磁力与离线入库';
    if (_loading) {
      return SettingsScaffold(
        title: pageTitle,
        embedded: widget.embedded,
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (section == null) {
      return _buildHubPage(context);
    }

    final children = switch (section) {
      MagnetOfflineSettingsSection.connection => _buildConnectionWidgets(
        context,
      ),
      MagnetOfflineSettingsSection.organize => _buildOrganizeWidgets(context),
      MagnetOfflineSettingsSection.naming => _buildNamingWidgets(context),
      MagnetOfflineSettingsSection.sources => _buildSourcesWidgets(context),
    };

    return SettingsScaffold(
      title: section.title,
      embedded: widget.embedded,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _commitAndDismissKeyboard,
        child: NotificationListener<ScrollStartNotification>(
          onNotification: (notification) {
            if (notification.dragDetails != null && _dirty) {
              unawaited(_saveImmediate());
            }
            return false;
          },
          child: KurakoPageList(maxWidth: 840, children: children),
        ),
      ),
    );
  }
}

class _TemplateTokenPill extends StatelessWidget {
  const _TemplateTokenPill({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(8);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: radius,
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.65)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: cs.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CloudDirectoryPickerDialog extends StatefulWidget {
  const _CloudDirectoryPickerDialog({
    required this.title,
    required this.initialPath,
    required this.client,
  });

  final String title;
  final String initialPath;
  final CloudOfflineClient client;

  @override
  State<_CloudDirectoryPickerDialog> createState() =>
      _CloudDirectoryPickerDialogState();
}

class _CloudDirectoryPickerDialogState
    extends State<_CloudDirectoryPickerDialog> {
  late String _currentPath;
  List<CloudFileEntry> _dirs = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _currentPath = MagnetOfflineConfig.normalizeCloudPath(widget.initialPath);
    unawaited(_loadPath(_currentPath, allowFallback: true));
  }

  static String _parentOf(String path) {
    final norm = MagnetOfflineConfig.normalizeCloudPath(path);
    if (norm == '/') return '/';
    final idx = norm.lastIndexOf('/');
    return idx <= 0 ? '/' : norm.substring(0, idx);
  }

  Future<void> _loadPath(String path, {bool allowFallback = false}) async {
    final norm = MagnetOfflineConfig.normalizeCloudPath(path);
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await widget.client.listFiles(norm, forceRefresh: true);
      final dirs = entries.where((e) => e.isDirectory).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (!mounted) return;
      setState(() {
        _currentPath = norm;
        _dirs = dirs;
        _loading = false;
      });
    } catch (e) {
      if (allowFallback && norm != '/') {
        final parent = _parentOf(norm);
        if (parent != norm) {
          await _loadPath(parent, allowFallback: true);
          return;
        }
      }
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _createSubfolder() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建文件夹'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '文件夹名称',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    final cleanName = name.replaceAll('/', '').trim();
    if (cleanName.isEmpty) return;
    final target =
        _currentPath == '/' ? '/$cleanName' : '$_currentPath/$cleanName';
    setState(() => _loading = true);
    try {
      await widget.client.ensureDirectory(target);
      if (!mounted) return;
      await _loadPath(_currentPath);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '新建失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final canGoUp = _currentPath != '/';

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            tooltip: '返回上级目录',
            onPressed: (!_loading && canGoUp)
                ? () => _loadPath(_parentOf(_currentPath))
                : null,
            icon: const Icon(Icons.arrow_upward_rounded, size: 20),
          ),
          IconButton(
            tooltip: '新建文件夹',
            onPressed: _loading ? null : _createSubfolder,
            icon: const Icon(Icons.create_new_folder_outlined, size: 20),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : () => _loadPath(_currentPath),
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        height: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _currentPath,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.error,
                              ),
                            ),
                            const SizedBox(height: 8),
                            FilledButton.tonal(
                              onPressed: () => _loadPath('/'),
                              child: const Text('回到根目录'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : _dirs.isEmpty
                  ? Center(
                      child: Text(
                        '此目录下无子文件夹',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: _dirs.length,
                      itemBuilder: (context, i) {
                        final dir = _dirs[i];
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            Icons.folder_rounded,
                            color: cs.primary,
                          ),
                          title: Text(
                            dir.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                          ),
                          onTap: () => _loadPath(dir.fullPath),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _loading
              ? null
              : () => Navigator.of(context).pop(_currentPath),
          icon: const Icon(Icons.check, size: 18),
          label: const Text('选择此目录'),
        ),
      ],
    );
  }
}

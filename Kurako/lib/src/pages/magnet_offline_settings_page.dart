import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../rust/api.dart' as rust;
import '../services/cloud_offline_client.dart';
import '../services/magnet_offline_organizer.dart';
import '../services/magnet_offline_settings.dart';
import '../services/magnet_search_service.dart';
import '../services/native_115_client.dart';
import '../services/scan_coordinator.dart';
import '../state/providers.dart';
import '../ui/grouped_card.dart';
import '../ui/page_components.dart';
import '../widgets/settings_scaffold.dart';

enum MagnetOfflineSettingsSection {
  connection('115 与目录'),
  organizeAndNaming('整理与命名'),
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

  final _folderTemplateCtrl = TextEditingController();
  final _renameTemplateCtrl = TextEditingController();
  final _movieRenameTemplateCtrl = TextEditingController();
  final _mikanMirrorCtrl = TextEditingController();
  final _newKeywordCtrl = TextEditingController();

  final _folderTemplateGroup = Object();
  final _renameTemplateGroup = Object();
  final _movieRenameTemplateGroup = Object();

  Timer? _saveDebounce;
  bool _dirty = false;

  bool _loading = true;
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
    _folderTemplateCtrl.text = cfg.folderNameTemplate;
    _renameTemplateCtrl.text = cfg.renameTemplate;
    _movieRenameTemplateCtrl.text = cfg.movieRenameTemplate;
    _mikanMirrorCtrl.text = cfg.mikanMirrorHost;
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    if (_dirty && !_loading) {
      final snapshot = _collectDraft();
      unawaited(_settings.save(snapshot));
    }
    for (final c in [
      _folderTemplateCtrl,
      _renameTemplateCtrl,
      _movieRenameTemplateCtrl,
      _mikanMirrorCtrl,
      _newKeywordCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  MagnetOfflineConfig _collectDraft() {
    return _draft.copyWith(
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
      mikanMirrorHost: MagnetOfflineConfig.normalizeMikanHost(
        _mikanMirrorCtrl.text,
      ),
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
      mikanMirrorHost: MagnetOfflineConfig.normalizeMikanHost(
        _mikanMirrorCtrl.text,
      ),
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
          const SnackBar(
            content: Text('请先扫码登录 115 网盘，或点右侧铅笔手动输入路径'),
          ),
        );
      return;
    }
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => CloudDirectoryPickerDialog(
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
      '${_draft.effectiveTvRootPath}/$rel',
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

  Future<void> _open115QrLogin() async {
    final result = await showDialog<Native115LoginResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Native115QrLoginDialog(
        initialAppType: Native115AppType.fromId(_draft.native115AppType),
      ),
    );
    if (result == null || !mounted) return;
    Native115Client.clearAllCaches();
    await _saveImmediate(
      override: _collectDraft().copyWith(
        native115Cookie: result.cookie,
        native115AppType: result.appType.id,
        native115UserName: result.userName.isNotEmpty
            ? result.userName
            : result.userId,
      ),
    );
    if (!mounted) return;
    setState(() => _connectionResult = null);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '115 已登录：${result.userName.isNotEmpty ? result.userName : result.userId}'
            '（${result.appType.label}）',
          ),
        ),
      );
  }

  Future<void> _showPaste115CookieDialog() async {
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴 115 Cookie'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '需包含 UID、CID、SEID 字段。凭据仅保存在本机系统安全存储中，不会明文写入配置文件。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Cookie',
                hintText: 'UID=...; CID=...; SEID=...; KID=...',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('验证并保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (raw == null || raw.isEmpty || !mounted) return;
    final norm = normalize115Cookie(raw);
    if (!hasRequired115CookieKeys(norm)) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Cookie 缺少 UID / CID / SEID 必要字段')),
        );
      return;
    }
    setState(() => _testingConnection = true);
    String userName = extract115UidFromCookie(norm);
    try {
      final info = await Native115Client(cookie: norm).fetchAccountInfo();
      if (info.userName.isNotEmpty) {
        userName = info.userName;
      } else if (info.userId.isNotEmpty) {
        userName = info.userId;
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _testingConnection = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Cookie 验证失败：$e')));
      return;
    }
    Native115Client.clearAllCaches();
    final detectedAppType = detect115AppTypeFromCookie(norm);
    await _saveImmediate(
      override: _collectDraft().copyWith(
        native115Cookie: norm,
        native115UserName: userName,
        native115AppType: detectedAppType?.id ?? _draft.native115AppType,
      ),
    );
    if (!mounted) return;
    setState(() {
      _testingConnection = false;
      _connectionResult = null;
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('115 Cookie 已验证并保存（$userName）')));
  }

  Future<void> _logout115() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出 115 登录'),
        content: const Text('将清除本机安全存储中的 115 登录凭据与目录缓存，不会影响网盘里的文件。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    Native115Client.clearAllCaches();
    await _saveImmediate(
      override: _collectDraft().copyWith(
        native115Cookie: '',
        native115UserName: '',
      ),
    );
    if (!mounted) return;
    setState(() => _connectionResult = null);
  }

  Widget _buildHubPage(BuildContext context) {
    final enabledSourcesCount = MagnetSearchService.allSources
        .where((s) => _draft.isSourceEnabled(s.id))
        .length;
    final totalSourcesCount = MagnetSearchService.allSources.length;
    final connSubtitle = _draft.isActiveChannelConfigured
        ? _draft.activeTargetRootPath
        : '未登录，点击扫码登录 115';

    return SettingsScaffold(
      title: '磁力与离线入库',
      embedded: widget.embedded,
      body: KurakoPageList(
        maxWidth: 840,
        children: [
          SettingsGroupCard(
            title: '网盘与追番',
            children: [
              ListTile(
                leading: const Icon(Icons.cloud_sync_outlined),
                title: const Text('115 与目录'),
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
                title: const Text('整理与命名'),
                subtitle: Text(
                  _draft.enableAutoRename ? '自动过滤杂项并按模板重命名' : '仅过滤杂项，保留原文件名',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openSection(
                  MagnetOfflineSettingsSection.organizeAndNaming,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.travel_explore_outlined),
                title: const Text('磁力搜索源'),
                subtitle: Text('已启用 $enabledSourcesCount / $totalSourcesCount 个'),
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
    final has115Cookie = hasRequired115CookieKeys(_draft.native115Cookie);
    final appType = Native115AppType.fromId(_draft.native115AppType);
    final terminalLabel =
        extract115TerminalLabel(_draft.native115Cookie) ?? appType.label;
    final display115Name = _draft.native115UserName.trim().isNotEmpty
        ? _draft.native115UserName.trim()
        : extract115UidFromCookie(_draft.native115Cookie);
    return [
      SettingsGroupCard(
        title: '115 网盘直连',
        segmented: false,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (has115Cookie)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.verified_rounded,
                          color: cs.primary,
                          size: 22,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '已登录：${display115Name.isEmpty ? '115 用户' : display115Name}',
                                style: theme.textTheme.titleSmall,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                terminalLabel,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Text(
                    '扫码登录后即可离线入库、自动追番并直接播放。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _open115QrLogin,
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                      label: Text(has115Cookie ? '重新扫码' : '扫码登录'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _showPaste115CookieDialog,
                      icon: const Icon(Icons.content_paste_rounded, size: 18),
                      label: const Text('粘贴 Cookie'),
                    ),
                    if (has115Cookie) ...[
                      FilledButton.tonalIcon(
                        onPressed: _testingConnection ? null : _testConnection,
                        icon: _testingConnection
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(
                                Icons.verified_user_outlined,
                                size: 18,
                              ),
                        label: const Text('测试连接'),
                      ),
                      TextButton.icon(
                        onPressed: _logout115,
                        icon: const Icon(Icons.logout_rounded, size: 18),
                        label: const Text('退出'),
                      ),
                    ],
                  ],
                ),
                ListenableBuilder(
                  listenable: Native115RateLimiter.instance,
                  builder: (context, _) {
                    final limiter = Native115RateLimiter.instance;
                    if (!limiter.isCoolingDown) {
                      return const SizedBox.shrink();
                    }
                    final remMins = (limiter.remainingCooldown.inSeconds / 60)
                        .ceil()
                        .clamp(1, 60);
                    return Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: cs.errorContainer.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              size: 16,
                              color: cs.onErrorContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '风控冷却中（剩余约 $remMins 分钟）：${limiter.cooldownReason ?? '频率限制'}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onErrorContainer,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: limiter.clearCooldown,
                              child: const Text('解除'),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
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
        title: '目录设置',
        children: [
          _buildMainLibraryRootTile(
            context,
            has115Cookie: has115Cookie,
          ),
          SwitchListTile(
            title: const Text('按类型分目录存放（TV / 剧场版）'),
            subtitle: const Text('在番剧总目录下区分 TV 番剧与剧场版 / OVA'),
            value: _draft.separateOvaDir,
            onChanged: (v) {
              final base = _collectDraft();
              unawaited(
                _saveImmediate(
                  override: base.copyWith(
                    separateOvaDir: v,
                    tvSubPath: v && base.tvSubPath.trim().isEmpty
                        ? 'TV版'
                        : base.tvSubPath,
                    ovaRootPath: v && base.ovaRootPath.trim().isEmpty
                        ? '剧场版'
                        : base.ovaRootPath,
                  ),
                ),
              );
            },
          ),
          if (_draft.separateOvaDir) ...[
            _categorySubDirTile(
              label: 'TV 番剧子目录',
              rawValue: _draft.tvSubPath,
              resolvedFullPath: _draft.effectiveTvRootPath,
              hint: 'TV版（留空则直接使用总目录）',
              onChanged: (next) => _saveImmediate(
                override: _collectDraft().copyWith(tvSubPath: next),
              ),
            ),
            _categorySubDirTile(
              label: '剧场版 / OVA 子目录',
              rawValue: _draft.ovaRootPath,
              resolvedFullPath: _draft.effectiveMovieRootPath,
              hint: '剧场版（留空则直接使用总目录）',
              onChanged: (next) => _saveImmediate(
                override: _collectDraft().copyWith(ovaRootPath: next),
              ),
            ),
          ],
          SwitchListTile(
            title: const Text('离线暂存区'),
            subtitle: const Text('先离线整理，再移入番剧总目录'),
            value: _draft.useStagingFolder,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(useStagingFolder: v),
            ),
          ),
          if (_draft.useStagingFolder)
            _pathPickerTile(
              label: '暂存区目录',
              path: _draft.native115StagingPath,
              hint: '/动画区/暂存区',
              enabled: true,
              onChanged: (picked) => _saveImmediate(
                override: _collectDraft().copyWith(
                  native115StagingPath: picked,
                ),
              ),
            ),
        ],
      ),
    ];
  }

  Widget _buildMainLibraryRootTile(
    BuildContext context, {
    required bool has115Cookie,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final normTarget = MagnetOfflineConfig.normalizeCloudPath(
      _draft.native115TargetRootPath,
    );
    final foldersAsync = ref.watch(foldersProvider);
    final folders = foldersAsync.asData?.value ?? const [];
    String? matchedFolderPath;
    if (has115Cookie) {
      for (final f in folders) {
        if (f.sourceType != 'cloud115') continue;
        final fp = parseCloud115Uri(f.path).cloudPath;
        if (fp.toLowerCase() == normTarget.toLowerCase() ||
            normTarget.toLowerCase().startsWith('${fp.toLowerCase()}/')) {
          matchedFolderPath = fp;
          break;
        }
      }
    }

    final coveredByParent =
        matchedFolderPath != null &&
        matchedFolderPath.toLowerCase() != normTarget.toLowerCase();

    void onTargetChanged(String picked) => _saveImmediate(
      override: _collectDraft().copyWith(native115TargetRootPath: picked),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: Icon(Icons.folder_outlined, color: cs.primary),
          title: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('番剧总目录'),
              if (has115Cookie && matchedFolderPath != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.check_circle_rounded,
                        size: 12,
                        color: cs.onPrimaryContainer,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '已接入番剧库',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: cs.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          subtitle: Text(
            coveredByParent
                ? '$normTarget（由 $matchedFolderPath 覆盖扫描）'
                : normTarget,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          onTap: () => _pickCloudDirectory(
            title: '选择番剧总目录',
            currentPath: normTarget.isEmpty ? '/' : normTarget,
            onSelected: onTargetChanged,
          ),
          trailing: IconButton(
            tooltip: '手动输入路径',
            onPressed: () => _editPathManually(
              title: '手动输入番剧总目录',
              currentPath: _draft.native115TargetRootPath,
              hint: '/动画区/追番库',
              onSelected: onTargetChanged,
            ),
            icon: const Icon(Icons.edit_outlined, size: 18),
          ),
        ),
        if (has115Cookie && matchedFolderPath == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(56, 0, 16, 10),
            child: Row(
              children: [
                Icon(Icons.link_off_rounded, color: cs.tertiary, size: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '尚未添加到番剧库',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: normTarget == '/'
                      ? null
                      : () async {
                          try {
                            await rust.addLibraryFolder(
                              path: buildCloud115FolderUri(normTarget),
                              sourceType: 'cloud115',
                            );
                            ref.invalidate(foldersProvider);
                            unawaited(
                              ref
                                  .read(scanCoordinatorProvider.notifier)
                                  .start(
                                    incremental: true,
                                    preferredCloudPath: normTarget,
                                  ),
                            );
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('已将 $normTarget 添加到番剧库并开始扫描'),
                              ),
                            );
                          } catch (e) {
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('添加失败：$e')),
                            );
                          }
                        },
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('一键添加并扫描'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _categorySubDirTile({
    required String label,
    required String rawValue,
    required String resolvedFullPath,
    required String hint,
    required ValueChanged<String> onChanged,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final cleanRaw = rawValue.trim();
    final isUsingRoot = cleanRaw.isEmpty;
    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(40, 0, 16, 0),
      leading: Icon(
        Icons.subdirectory_arrow_right_rounded,
        size: 18,
        color: cs.onSurfaceVariant,
      ),
      title: Text(label),
      subtitle: Text(
        isUsingRoot ? '$resolvedFullPath（直接使用总目录）' : resolvedFullPath,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
      ),
      onTap: () => _editCategorySubDir(
        title: '设置$label',
        currentValue: cleanRaw,
        hint: hint,
        onSelected: onChanged,
      ),
      trailing: IconButton(
        tooltip: '编辑$label',
        onPressed: () => _editCategorySubDir(
          title: '设置$label',
          currentValue: cleanRaw,
          hint: hint,
          onSelected: onChanged,
        ),
        icon: const Icon(Icons.edit_outlined, size: 18),
      ),
    );
  }

  Future<void> _editCategorySubDir({
    required String title,
    required String currentValue,
    required String hint,
    required ValueChanged<String> onSelected,
  }) async {
    final ctrl = TextEditingController(text: currentValue);
    final normRoot = _draft.activeTargetRootPath;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '可填写相对子目录名（如 TV版、剧场版），会自动拼在总目录 $normRoot 下；以 / 开头则视为独立绝对路径。',
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '子目录或绝对路径',
                hintText: hint,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              Navigator.of(ctx).pop();
              await _pickCloudDirectory(
                title: '从 115 选择目录',
                currentPath: normRoot,
                onSelected: (picked) {
                  final normPicked = MagnetOfflineConfig.normalizeCloudPath(
                    picked,
                  );
                  final rootPrefix = '${normRoot.toLowerCase()}/';
                  if (normPicked.toLowerCase() == normRoot.toLowerCase()) {
                    onSelected('');
                  } else if (normPicked.toLowerCase().startsWith(rootPrefix)) {
                    onSelected(normPicked.substring(rootPrefix.length));
                  } else {
                    onSelected(normPicked);
                  }
                },
              );
            },
            icon: const Icon(Icons.folder_open_outlined, size: 16),
            label: const Text('从 115 选择'),
          ),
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
    if (result == null || !mounted) return;
    final trimmed = result.trim();
    if (trimmed.isEmpty) {
      onSelected('');
    } else if (trimmed.startsWith('/')) {
      onSelected(MagnetOfflineConfig.normalizeCloudPath(trimmed));
    } else {
      onSelected(
        trimmed
            .replaceAll('\\', '/')
            .replaceAll(RegExp(r'^/+|/+$'), '')
            .replaceAll(RegExp(r'/+'), '/'),
      );
    }
  }

  List<Widget> _buildOrganizeAndNamingWidgets(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    const minSizePresets = [10, 30, 50, 100];
    final isCustomMinSize = !minSizePresets.contains(_draft.minVideoSizeMb);
    const pollPresets = [3, 4, 6, 10];
    final isCustomPoll = !pollPresets.contains(_draft.pollIntervalSeconds);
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
        title: '基础整理',
        children: [
          SwitchListTile(
            title: const Text('仅保留视频与字幕'),
            subtitle: const Text('自动跳过图片、文本与 NFO 等杂项'),
            value: _draft.keepOnlyVideoAndSubtitle,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(keepOnlyVideoAndSubtitle: v),
            ),
          ),
          SwitchListTile(
            title: const Text('过滤非正片与广告'),
            subtitle: const Text('跳过 NCOP、NCED、PV、CM 与 Menu'),
            value: _draft.stripExtrasAndAds,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(stripExtrasAndAds: v),
            ),
          ),
          SwitchListTile(
            title: const Text('入库后自动扫描番剧库'),
            value: _draft.autoScanLibraryAfterOrganize,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(
                autoScanLibraryAfterOrganize: v,
              ),
            ),
          ),
        ],
      ),
      SettingsGroupCard(
        title: '文件夹命名',
        segmented: false,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
        title: '剧集与剧场版命名',
        segmented: false,
        children: [
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            title: const Text('启用自动重命名'),
            subtitle: const Text('外挂字幕自动跟随视频命名'),
            value: _draft.enableAutoRename,
            onChanged: (v) => _saveImmediate(
              override: _collectDraft().copyWith(enableAutoRename: v),
            ),
          ),
          if (_draft.enableAutoRename) ...[
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              title: const Text('未知字幕组显示为「未知字幕组」'),
              subtitle: Text(
                _draft.showUnknownSubgroup
                    ? '种子无字幕组标签时填入 [未知字幕组]'
                    : '种子无字幕组标签时不显示字幕组占位',
              ),
              value: _draft.showUnknownSubgroup,
              onChanged: (v) => _saveImmediate(
                override: _collectDraft().copyWith(showUnknownSubgroup: v),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'TV 剧集',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final preset in kRenameTemplatePresets)
                        ChoiceChip(
                          label: Text(preset.label),
                          selected:
                              _renameTemplateCtrl.text.trim() ==
                              preset.template,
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
                  const SizedBox(height: 16),
                  Text(
                    '剧场版 / 单集 OVA',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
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
        ],
      ),
      SettingsGroupCard(
        title: '高级选项',
        children: [
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              initiallyExpanded: false,
              leading: const Icon(Icons.tune_rounded),
              title: const Text('高级过滤、清理与命名'),
              subtitle: const Text('默认配置已够用，按需微调'),
              children: [
                SwitchListTile(
                  title: const Text('保留字体包与字体'),
                  value: _draft.keepFontArchives,
                  onChanged: (v) => _saveImmediate(
                    override: _collectDraft().copyWith(keepFontArchives: v),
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
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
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
                                  hintText: '例如：IV、Preview',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                                onSubmitted: (_) async {
                                  await _addExcludeKeyword();
                                  _commitAndDismissKeyboard();
                                },
                                onTapOutside: (_) =>
                                    _commitAndDismissKeyboard(),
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
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('最小视频体积', style: theme.textTheme.bodyMedium),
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
                SwitchListTile(
                  title: const Text('合集目录扁平化'),
                  subtitle: const Text('视频与外挂字幕放到同一层级'),
                  value: _draft.flattenCollection,
                  onChanged: (v) => _saveImmediate(
                    override: _collectDraft().copyWith(flattenCollection: v),
                  ),
                ),
                SwitchListTile(
                  title: const Text('多季 / 上下部合集入库前确认'),
                  value: _draft.confirmMultiSeasonOrganize,
                  onChanged: (v) => _saveImmediate(
                    override: _collectDraft().copyWith(
                      confirmMultiSeasonOrganize: v,
                    ),
                  ),
                ),
                SwitchListTile(
                  title: const Text('整理后清理暂存目录'),
                  value: _draft.cleanStagingAfterOrganize,
                  onChanged: (v) => _saveImmediate(
                    override: _collectDraft().copyWith(
                      cleanStagingAfterOrganize: v,
                    ),
                  ),
                ),
                SwitchListTile(
                  title: const Text('整理后清除云端离线记录'),
                  subtitle: const Text('仅清理任务记录，不删除网盘文件'),
                  value: _draft.removeCompletedOfflineTask,
                  onChanged: (v) => _saveImmediate(
                    override: _collectDraft().copyWith(
                      removeCompletedOfflineTask: v,
                    ),
                  ),
                ),
                SwitchListTile(
                  title: const Text('剔除标题年份与 TMDB 标签'),
                  value: _draft.stripYearAndIdsFromTitle,
                  onChanged: (v) => _saveImmediate(
                    override: _collectDraft().copyWith(
                      stripYearAndIdsFromTitle: v,
                    ),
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
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('离线轮询间隔', style: theme.textTheme.bodyMedium),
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
                                title: '离线轮询间隔',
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
                      const SizedBox(height: 14),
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
                              override: _collectDraft().copyWith(
                                conflictPolicy: v,
                              ),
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
        title: '蜜柑计划订阅源',
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: TextField(
              controller: _mikanMirrorCtrl,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              onChanged: (_) => _scheduleAutoSave(),
              onSubmitted: (_) => _commitAndDismissKeyboard(),
              decoration: const InputDecoration(
                labelText: '镜像地址（可选）',
                hintText: '留空自动在官方域名间切换',
                floatingLabelBehavior: FloatingLabelBehavior.always,
                border: OutlineInputBorder(),
              ),
            ),
          ),
        ],
      ),
      SettingsGroupCard(
        title: '常规搜索源',
        trailing: FilledButton.tonalIcon(
          onPressed: _testingSources ? null : _testAllSources,
          icon: _testingSources
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.network_check_rounded, size: 16),
          label: const Text('测速'),
        ),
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
      MagnetOfflineSettingsSection.organizeAndNaming =>
        _buildOrganizeAndNamingWidgets(context),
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

class CloudDirectoryPickerDialog extends StatefulWidget {
  const CloudDirectoryPickerDialog({
    super.key,
    required this.title,
    required this.initialPath,
    required this.client,
    this.forbidRoot = false,
  });

  final String title;
  final String initialPath;
  final CloudOfflineClient client;
  final bool forbidRoot;

  @override
  State<CloudDirectoryPickerDialog> createState() =>
      _CloudDirectoryPickerDialogState();
}

class _CloudDirectoryPickerDialogState
    extends State<CloudDirectoryPickerDialog> {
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
          onPressed: (_loading || (widget.forbidRoot && _currentPath == '/'))
              ? null
              : () => Navigator.of(context).pop(_currentPath),
          icon: const Icon(Icons.check, size: 18),
          label: Text(
            widget.forbidRoot && _currentPath == '/'
                ? '请选择具体子目录'
                : '选择此目录',
          ),
        ),
      ],
    );
  }
}

class Native115QrLoginDialog extends StatefulWidget {
  const Native115QrLoginDialog({super.key, required this.initialAppType});

  final Native115AppType initialAppType;

  @override
  State<Native115QrLoginDialog> createState() => _Native115QrLoginDialogState();
}

class _Native115QrLoginDialogState extends State<Native115QrLoginDialog> {
  late Native115AppType _appType = widget.initialAppType;
  Native115QrSession? _session;
  List<int>? _qrBytes;
  bool _loading = true;
  String _statusText = '正在获取二维码…';
  String? _error;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_startQr());
  }

  @override
  void dispose() {
    _gen++;
    super.dispose();
  }

  Future<void> _startQr() async {
    final myGen = ++_gen;
    setState(() {
      _loading = true;
      _error = null;
      _qrBytes = null;
      _session = null;
      _statusText = '正在获取二维码…';
    });
    try {
      final session = await Native115QrAuth.start(_appType);
      final bytes = await Native115QrAuth.fetchQrImageBytes(session);
      if (!mounted || myGen != _gen) return;
      setState(() {
        _session = session;
        _qrBytes = bytes;
        _loading = false;
        _statusText = '请使用手机 115 App 扫描二维码';
      });
      unawaited(_pollLoop(myGen, session));
    } catch (e) {
      if (!mounted || myGen != _gen) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _pollLoop(int myGen, Native115QrSession session) async {
    while (mounted && myGen == _gen) {
      try {
        final res = await Native115QrAuth.poll(session);
        if (!mounted || myGen != _gen) return;
        if (res.state == Native115QrPollState.confirmed) {
          setState(() => _statusText = '已确认登录，正在换取凭据…');
          final login = await Native115QrAuth.exchangeCookie(session);
          if (!mounted || myGen != _gen) return;
          Navigator.of(context).pop(login);
          return;
        }
        if (res.state == Native115QrPollState.expired ||
            res.state == Native115QrPollState.cancelled) {
          setState(() {
            _error = res.message.isNotEmpty ? res.message : '二维码已失效，请刷新';
          });
          return;
        }
        setState(() {
          _statusText = res.state == Native115QrPollState.scanned
              ? (res.message.isNotEmpty ? res.message : '已扫码，请在手机上点击确认登录')
              : '请使用手机 115 App 扫描二维码';
        });
      } catch (e) {
        if (!mounted || myGen != _gen) return;
        // Brief pause before retrying long-poll on transient glitch.
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final bytes = _qrBytes;
    return AlertDialog(
      title: const Text('扫码登录 115 网盘'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in Native115AppType.values)
                  ChoiceChip(
                    label: Text(t.label, style: const TextStyle(fontSize: 12)),
                    selected: _appType == t,
                    onSelected: (sel) {
                      if (!sel || _appType == t) return;
                      setState(() => _appType = t);
                      unawaited(_startQr());
                    },
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _appType.hint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: Container(
                width: 216,
                height: 216,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: cs.outlineVariant),
                ),
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.qr_code_2_rounded,
                              size: 40,
                              color: cs.error,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.error,
                              ),
                            ),
                          ],
                        ),
                      )
                    : bytes != null
                    ? Image.memory(
                        Uint8List.fromList(bytes),
                        width: 200,
                        height: 200,
                        fit: BoxFit.contain,
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _error ?? _statusText,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: _error != null ? cs.error : cs.onSurfaceVariant,
              ),
            ),
            if (_session != null && _error == null) ...[
              const SizedBox(height: 6),
              Text(
                '提示：如开启了代理，建议将 *.115.com 设为直连以免 IP 变动掉线。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontSize: 11,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _startQr,
          child: const Text('刷新二维码'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

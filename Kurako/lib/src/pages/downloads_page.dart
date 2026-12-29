import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../rust/api.dart' as rust;
import '../rust/models.dart';
import '../services/download_storage.dart';
import '../services/external_player.dart';
import '../services/magnet_offline_organizer.dart';
import '../services/magnet_offline_settings.dart';
import '../services/mpvex_player_bridge.dart';
import '../services/scan_coordinator.dart';
import '../state/providers.dart';
import '../widgets/cover_image.dart';
import '../widgets/window_caption.dart';
import 'magnet_offline_settings_page.dart';
import 'player_page.dart';
import '../ui/shapes.dart';
import '../ui/page_components.dart';

/// Management page for both 115 cloud offline organize queue and local cached
/// downloads.
class DownloadsPage extends ConsumerStatefulWidget {
  const DownloadsPage({super.key, this.initialTab = 0});

  /// 0 = 云端离线队列, 1 = 本地缓存
  final int initialTab;

  @override
  ConsumerState<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends ConsumerState<DownloadsPage> {
  final _organizer = MagnetOfflineOrganizer.instance;
  final _offlineSettings = MagnetOfflineSettingsService.instance;
  late Future<List<DownloadDetail>> _future = rust.listDownloadsDetailed();
  final Set<String> _deletingIds = {};
  final Set<String> _resumingIds = {};
  bool _clearingCloudRecords = false;

  @override
  void initState() {
    super.initState();
    unawaited(_organizer.loadQueue());
    unawaited(_offlineSettings.load());
  }

  Future<void> _resumeOfflineTask(OfflineQueueTask task) async {
    if (_resumingIds.contains(task.id)) return;
    setState(() => _resumingIds.add(task.id));
    try {
      final cfg = await _offlineSettings.load();
      await _organizer.resumeTask(
        task.id,
        config: cfg,
        onOrganizeCompleted: () async {
          if (!mounted) return;
          await ref
              .read(scanCoordinatorProvider.notifier)
              .start(
                incremental: true,
                preferredCloudPath: cfg.activeTargetRootPath,
              );
        },
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('继续整理失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _resumingIds.remove(task.id));
    }
  }

  Future<void> _clearCloudRecords() async {
    if (_clearingCloudRecords) return;
    setState(() => _clearingCloudRecords = true);
    try {
      final cfg = await _offlineSettings.load();
      await _organizer.clearCloudOfflineRecords(cfg);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已清理云端已完成/失败离线记录')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('清理失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _clearingCloudRecords = false);
    }
  }

  void _reload() {
    if (!mounted) return;
    final future = rust.listDownloadsDetailed();
    setState(() {
      _future = future;
    });
  }

  String _fmtSize(int bytes) {
    final mb = bytes / (1024 * 1024);
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
    return '${mb.toStringAsFixed(1)} MB';
  }

  String _fileName(String path) => path.replaceAll('\\', '/').split('/').last;

  Future<void> _delete(DownloadDetail e) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除本地副本'),
        content: Text('删除「${e.fileName}」的本地文件？\n之后播放该视频将恢复使用原网络来源。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final deletingId = e.id.toString();
    if (_deletingIds.contains(deletingId)) return;
    setState(() {
      _deletingIds.add(deletingId);
    });
    try {
      if (e.localPath.startsWith('content://')) {
        await AndroidMediaStoreStorage().deleteMedia(
          e.localPath,
          videoName: e.fileName,
        );
        await rust.removeDownloadRecord(id: e.id);
      } else {
        await rust.removeDownload(id: e.id);
      }
      ref.invalidate(episodesProvider);
      if (!mounted) return;
      _reload();
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已删除本地副本')));
    } catch (err, stackTrace) {
      debugPrint('Failed to delete download ${e.id}: $err\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('删除失败: $err')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _deletingIds.remove(deletingId);
        });
      }
    }
  }

  Future<void> _playDownloaded(
    List<DownloadDetail> groupItems,
    DownloadDetail selected,
  ) async {
    final availability = await Future.wait(groupItems.map(_isAvailable));
    final available = <DownloadDetail>[
      for (var i = 0; i < groupItems.length; i++)
        if (availability[i]) groupItems[i],
    ];
    final initialIndex = available.indexWhere((item) => item.id == selected.id);
    if (!mounted) return;
    if (initialIndex < 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('本地文件已不存在，可以删除这条下载记录后重新下载')));
      return;
    }

    final playlist = [
      for (final item in available)
        Episode(
          // Keep temporary download rows distinct from real library episodes.
          // PlayerPage progress writes are best-effort for these negative ids.
          id: -item.id.toInt(),
          animeId: item.animeId ?? 0,
          filePath: item.localPath,
          fileName: item.fileName,
          episodeNo: item.episodeNo,
          title: null,
          resolution: null,
          releaseGroup: null,
          watched: false,
          lastPositionMs: 0,
          durationMs: 0,
          sourceType: item.localPath.startsWith('content://') ? 'saf' : 'local',
          isNewFile: false,
          isDownloaded: false,
        ),
    ];
    final settings = ref.read(settingsProvider);
    if (settings.useExternalPlayer) {
      try {
        await launchExternalPlayer(
          settings.externalPlayerPath,
          selected.localPath,
        );
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('无法启动外部播放器: $e')));
        }
      }
      return;
    }
    if (Platform.isAndroid) {
      try {
        await MpvexPlayerBridge.instance.play(
          episodes: playlist,
          initialIndex: initialIndex,
          animeId: selected.animeId?.toInt() ?? 0,
          animeTitle: selected.animeTitle ?? '未匹配下载',
          autoResume: settings.autoResumePlayback,
          autoPlayNext: settings.autoPlayNext,
        );
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('无法启动 mpvex 播放器: $e')));
        }
      }
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          episodes: playlist,
          initialIndex: initialIndex,
          animeTitle: selected.animeTitle ?? '未匹配下载',
          coverUrl: selected.coverUrl,
        ),
      ),
    );
  }

  Future<bool> _isAvailable(DownloadDetail item) async {
    if (!item.localPath.startsWith('content://')) {
      return File(item.localPath).exists();
    }
    try {
      return (await AndroidMediaStoreStorage().stat(item.localPath)).size > 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tasks = ref.watch(downloadManagerProvider);
    return DefaultTabController(
      length: 2,
      initialIndex: widget.initialTab.clamp(0, 1),
      child: Scaffold(
        appBar: const SysAppBar(
          title: Text('下载管理'),
          bottom: TabBar(
            tabs: [
              Tab(text: '云端离线队列'),
              Tab(text: '本地缓存'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildOfflineQueueTab(context),
            FutureBuilder<List<DownloadDetail>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(child: Text('加载失败: ${snapshot.error}'));
                }
                final done = snapshot.data ?? const [];
                final savedUris = done.map((entry) => entry.smbUri).toSet();
                final active = tasks.where(
                  (task) => task.active && !savedUris.contains(task.sourceUri),
                );

                if (done.isEmpty && active.isEmpty) {
                  return const KurakoEmptyState(
                    icon: Icons.download_for_offline_outlined,
                    title: '还没有离线视频',
                    description: '在番剧详情中下载网络视频，之后可以在这里离线观看。',
                  );
                }

                final groups = _groupByAnime(done);
                return KurakoPageList(
                  children: [
                    Text('${done.length} 个已下载视频 · ${active.length} 个进行中任务'),
                    const SizedBox(height: 12),
                    for (final t in active) _ActiveTile(task: t),
                    for (final g in groups)
                      _AnimeGroup(
                        group: g,
                        fmtSize: _fmtSize,
                        fileName: _fileName,
                        deletingIds: _deletingIds,
                        onPlay: _playDownloaded,
                        onDelete: _delete,
                      ),
                    const SizedBox(height: 16),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOfflineQueueTab(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([_organizer, _offlineSettings]),
      builder: (context, _) {
        final queue = _organizer.tasks;
        final cfg = _offlineSettings.config;
        final pending = _organizer.pendingCount;
        if (queue.isEmpty) {
          return KurakoEmptyState(
            icon: Icons.cloud_sync_outlined,
            title: '暂无云端离线任务',
            description: cfg.isActiveChannelConfigured
                ? '通过「搜索磁力」或「自动追番」推送的任务会在此显示，随时可点击继续整理。'
                : '请先登录 115 网盘或配置离线通道。',
            action: cfg.isActiveChannelConfigured
                ? null
                : FilledButton.tonalIcon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            const MagnetOfflineSettingsPage(embedded: false),
                      ),
                    ),
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: const Text('前往配置'),
                  ),
          );
        }
        return KurakoPageList(
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '共 ${queue.length} 项 · 待整理 $pending 项',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                TextButton.icon(
                  onPressed: () => unawaited(_organizer.clearFinishedTasks()),
                  icon: const Icon(Icons.cleaning_services_outlined, size: 16),
                  label: const Text('清理已完成/失败'),
                ),
                if (cfg.isActiveChannelConfigured)
                  TextButton.icon(
                    onPressed: _clearingCloudRecords ? null : _clearCloudRecords,
                    icon: _clearingCloudRecords
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cloud_off_outlined, size: 16),
                    label: const Text('清理云端记录'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            for (final task in queue) ...[
              Card(
                margin: const EdgeInsets.only(bottom: 10),
                shape: KurakoShapes.card,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              task.animeTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: task.status == OfflineQueueStatus.completed
                                  ? cs.primaryContainer
                                  : task.status == OfflineQueueStatus.failed
                                  ? cs.errorContainer
                                  : cs.secondaryContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              task.status.label,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color:
                                    task.status == OfflineQueueStatus.completed
                                    ? cs.onPrimaryContainer
                                    : task.status == OfflineQueueStatus.failed
                                    ? cs.onErrorContainer
                                    : cs.onSecondaryContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        task.magnetTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      if (task.status == OfflineQueueStatus.failed) ...[
                        const SizedBox(height: 6),
                        Builder(
                          builder: (ctx) {
                            final reason = task.statusMessage.trim().isNotEmpty
                                ? task.statusMessage.trim()
                                : '离线或整理失败（可点击「继续整理」重试）';
                            return Material(
                              color: cs.errorContainer.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(10),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => showDialog<void>(
                                  context: ctx,
                                  builder: (dCtx) => AlertDialog(
                                    title: const Text('离线/整理失败原因'),
                                    content: SingleChildScrollView(
                                      child: SelectableText(reason),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () {
                                          unawaited(
                                            Clipboard.setData(
                                              ClipboardData(text: reason),
                                            ),
                                          );
                                          Navigator.of(dCtx).pop();
                                          ScaffoldMessenger.of(ctx)
                                              .showSnackBar(
                                                const SnackBar(
                                                  content: Text('已复制失败原因'),
                                                ),
                                              );
                                        },
                                        child: const Text('复制原因'),
                                      ),
                                      FilledButton(
                                        onPressed: () =>
                                            Navigator.of(dCtx).pop(),
                                        child: const Text('关闭'),
                                      ),
                                    ],
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(top: 1),
                                        child: Icon(
                                          Icons.error_outline_rounded,
                                          size: 16,
                                          color: cs.error,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          reason,
                                          maxLines: 3,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: cs.onErrorContainer,
                                                height: 1.35,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ] else if (task.statusMessage.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          task.statusMessage,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.primary,
                          ),
                        ),
                      ],
                      if (task.targetDir.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          '目标：${task.targetDir}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (task.status == OfflineQueueStatus.downloading ||
                              task.status == OfflineQueueStatus.failed)
                            FilledButton.tonalIcon(
                              onPressed: _resumingIds.contains(task.id)
                                  ? null
                                  : () => _resumeOfflineTask(task),
                              icon: _resumingIds.contains(task.id)
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.sync_rounded, size: 16),
                              label: const Text('继续整理'),
                            ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: '移除记录',
                            icon: Icon(
                              Icons.delete_outline,
                              size: 20,
                              color: cs.error,
                            ),
                            onPressed: () =>
                                unawaited(_organizer.removeQueueTask(task.id)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
          ],
        );
      },
    );
  }

  List<_Group> _groupByAnime(List<DownloadDetail> items) {
    final byAnime = <String, _Group>{};
    for (final e in items) {
      final key = e.animeId?.toString() ?? 'misc:${e.fileName}';
      final g = byAnime.putIfAbsent(
        key,
        () => _Group(
          title: e.animeTitle ?? '未匹配下载',
          coverUrl: e.coverUrl,
          items: [],
        ),
      );
      g.items.add(e);
    }
    final groups = byAnime.values.toList();
    for (final g in groups) {
      g.items.sort((a, b) {
        final an = a.episodeNo?.toInt() ?? 1 << 30;
        final bn = b.episodeNo?.toInt() ?? 1 << 30;
        return an.compareTo(bn);
      });
    }
    return groups;
  }
}

class _Group {
  final String title;
  final String? coverUrl;
  final List<DownloadDetail> items;
  _Group({required this.title, this.coverUrl, required this.items});
}

/// A still-downloading item not yet on disk: filename + live progress bar.
class _ActiveTile extends ConsumerWidget {
  final DownloadTask task;
  const _ActiveTile({required this.task});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    return ListTile(
      leading: Icon(Icons.downloading, color: cs.primary),
      title: Text(task.fileName, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: task.error != null
          ? Text('下载失败: ${task.error}', style: TextStyle(color: cs.error))
          : Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(value: task.progress),
            ),
      trailing: IconButton(
        tooltip: '取消',
        icon: const Icon(Icons.close),
        onPressed: () =>
            ref.read(downloadManagerProvider.notifier).cancel(task.sourceUri),
      ),
    );
  }
}

/// One anime's downloaded episodes, with cover header and per-episode delete.
class _AnimeGroup extends StatelessWidget {
  final _Group group;
  final String Function(int) fmtSize;
  final String Function(String) fileName;
  final Set<String> deletingIds;
  final Future<void> Function(List<DownloadDetail>, DownloadDetail) onPlay;
  final Future<void> Function(DownloadDetail) onDelete;

  const _AnimeGroup({
    required this.group,
    required this.fmtSize,
    required this.fileName,
    required this.deletingIds,
    required this.onPlay,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final totalBytes = group.items.fold<int>(
      0,
      (s, e) => s + e.bytesTotal.toInt(),
    );
    return Card(
      shape: KurakoShapes.card,
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 46,
                    height: 64,
                    child: group.coverUrl != null
                        ? CoverImage(url: group.coverUrl!)
                        : Container(
                            color: Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                            child: const Icon(Icons.movie_outlined),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        group.title,
                        style: Theme.of(context).textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${group.items.length} 集 · ${fmtSize(totalBytes)}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          for (final e in group.items)
            ListTile(
              dense: true,
              leading: e.episodeNo != null
                  ? CircleAvatar(
                      radius: 14,
                      child: Text(
                        '${e.episodeNo!.toInt()}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    )
                  : const Icon(Icons.subscriptions_outlined),
              title: Text(
                e.fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(fmtSize(e.bytesTotal.toInt())),
              onTap: () => onPlay(group.items, e),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: '播放本地副本',
                    icon: const Icon(Icons.play_arrow),
                    onPressed: () => onPlay(group.items, e),
                  ),
                  IconButton(
                    tooltip: '删除本地副本',
                    icon: deletingIds.contains(e.id.toString())
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.delete_outline),
                    onPressed: deletingIds.contains(e.id.toString())
                        ? null
                        : () => onDelete(e),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:open_file/open_file.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../core/utils/responsive.dart';
import '../../../data/local/download_manager.dart';
import '../../widgets/category_header.dart';
import '../../widgets/empty_results_view.dart';
import '../../providers/search_provider.dart';
import '../../../core/utils/toast_utils.dart';
import '../../providers/downloads_selection_provider.dart';
import '../../providers/confirmation_modal_provider.dart';
import '../../providers/scroll_provider.dart';
import '../../widgets/morphing_search.dart';
import '../../widgets/liquid_tap_effect.dart';
import '../video_player/video_player_screen.dart';


class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key});

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  StreamSubscription? _updateSub;
  Timer? _uiRebuildThrottle;
  int _lastRebuildMs = 0;
  late final ScrollControllerManager _scrollManager;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollManager = ref.read(scrollProvider);
    _updateSub =
        DownloadManager.instance.updateStream.listen(_onDownloadUpdate);
    _searchFocus.addListener(_onFocusChange);
    _scrollController.addListener(_onScroll);

    // Register the controller for Downloads tab (index 3)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _scrollManager.register(3, _scrollController);
      }
    });
  }

  void _onFocusChange() {
    if (mounted) {
      setState(() {});
      ref.read(searchFocusProvider.notifier).state = _searchFocus.hasFocus;
    }
  }

  void _onScroll() {
    if (_searchFocus.hasFocus) {
      _searchFocus.unfocus();
    }
  }

  @override
  void dispose() {
    _uiRebuildThrottle?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollManager.unregister(3);
    _scrollController.dispose();
    _updateSub?.cancel();
    _searchController.dispose();
    _searchFocus.removeListener(_onFocusChange);
    _searchFocus.dispose();
    super.dispose();
  }

  void _onDownloadUpdate(DownloadItem item) {
    if (!mounted) return;
    // Apply terminal / discrete state transitions immediately
    if (item.status != DownloadStatus.downloading) {
      _uiRebuildThrottle?.cancel();
      _lastRebuildMs = DateTime.now().millisecondsSinceEpoch;
      setState(() {});
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final elapsed = now - _lastRebuildMs;
    if (elapsed >= 250) {
      _lastRebuildMs = now;
      setState(() {});
    } else if (_uiRebuildThrottle == null || !_uiRebuildThrottle!.isActive) {
      _uiRebuildThrottle = Timer(Duration(milliseconds: 250 - elapsed), () {
        if (mounted) {
          _lastRebuildMs = DateTime.now().millisecondsSinceEpoch;
          setState(() {});
        }
      });
    }
  }

  void _onSearchChanged(String query) {
    ref.read(searchProvider('downloads').notifier).search(query);
  }

  List<DownloadItem> _getFilteredDownloads(List<DownloadItem> allDownloads, SearchState searchState) {
    var filtered = List<DownloadItem>.from(allDownloads);

    // Search query
    if (searchState.query.isNotEmpty) {
      final q = searchState.query.toLowerCase();
      filtered = filtered.where((d) => d.displayName.toLowerCase().contains(q)).toList();
    }

    // Category filter
    if (searchState.filters.categories.isNotEmpty) {
      final cat = searchState.filters.categories.first.toLowerCase();
      if (cat == 'movie') {
        filtered = filtered.where((d) => d.season == 0).toList();
      } else if (cat == 'season' || cat == 'series') {
        filtered = filtered.where((d) => d.season > 0).toList();
      }
    }

    // Sorting (Latest first by default)
    filtered.sort((a, b) => b.createdAt.compareTo(a.createdAt));

    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    final searchState = ref.watch(searchProvider('downloads'));
    final allDownloads = DownloadManager.instance.downloads;
    final downloads = _getFilteredDownloads(allDownloads, searchState);

    final downloading = downloads
        .where(
          (d) =>
              d.status == DownloadStatus.downloading ||
              d.status == DownloadStatus.pending ||
              d.status == DownloadStatus.paused ||
              d.status == DownloadStatus.failed ||
              d.status == DownloadStatus.converting,
        )
        .toList();
    final completed =
        downloads.where((d) => d.status == DownloadStatus.completed).toList();

    final selectionState = ref.watch(downloadsSelectionProvider);
    final isSelectionMode = selectionState.isSelectionMode;

    return PopScope(
      canPop: !isSelectionMode,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        ref.read(downloadsSelectionProvider.notifier).clear();
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          child: GestureDetector(
            onTap: () => _searchFocus.unfocus(),
            child: Column(
              children: [
                // Fixed header — outside CustomScrollView to avoid
                // semantics.parentDataDirty assertion crash
                MorphingSearchHeaderRow(
                  title: 'Downloads',
                  searchController: _searchController,
                  searchFocus: _searchFocus,
                  onSearchChanged: _onSearchChanged,
                  contextId: 'downloads',
                  showFilterButton: true,
                ),
                // Scrollable content
                Expanded(
                  child: CustomScrollView(
                    controller: _scrollController,
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                // Filter chips
                const SliverToBoxAdapter(
                  child: CategoryFilterChips(contextId: 'downloads'),
                ),
                // Content
                if (allDownloads.isEmpty)
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyResultsView(
                      title: 'No Downloads Yet',
                      message: 'Movies and episodes you download will appear here',
                      icon: Icons.download_rounded,
                    ),
                  )
                else if (downloads.isEmpty && (searchState.query.isNotEmpty || searchState.filters.hasActiveFilters))
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyResultsView(),
                  )
                else ...[
                  if (downloading.isNotEmpty) ...[
                    _buildSectionHeader(
                      'DOWNLOADING (${downloading.length})',
                      trailing: isSelectionMode && selectionState.section == SelectionSection.downloading
                          ? _buildBulkDeleteButton(selectionState.selectedIds)
                          : null,
                    ),
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => _buildDownloadingItem(downloading[index]),
                        childCount: downloading.length,
                      ),
                    ),
                  ],
                  if (completed.isNotEmpty) ...[
                    _buildSectionHeader(
                      'DOWNLOADED (${completed.length})',
                      trailing: isSelectionMode && selectionState.section == SelectionSection.downloaded
                          ? _buildBulkDeleteButton(selectionState.selectedIds)
                          : !isSelectionMode
                              ? GestureDetector(
                                  onTap: _showClearDialog,
                                  child: Text(
                                    'Clear All',
                                    style: GoogleFonts.inter(
                                      color: AppColors.primary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                )
                              : null,
                    ),
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => _buildCompletedItem(completed[index]),
                        childCount: completed.length,
                      ),
                    ),
                  ],
                  const SliverToBoxAdapter(child: SizedBox(height: 100)),
                ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }


  // ─── Section Header ─────────────────────────────────────────────────────
  Widget _buildSectionHeader(String title, {Widget? trailing}) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          Responsive(context).w(16), Responsive(context).h(20),
          Responsive(context).w(16), Responsive(context).h(12)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              title,
              style: const TextStyle(
                color: AppColors.textMuted,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                letterSpacing: 1,
              ),
            ),
            if (trailing != null) trailing,
          ],
        ),
      ),
    );
  }

  Widget _buildBulkDeleteButton(Set<String> ids) {
    if (ids.isEmpty) return const SizedBox.shrink();
    return GestureDetector(
      onTap: () => _showBulkDeleteConfirmation(ids),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.delete_outline_rounded, color: Colors.redAccent, size: 16),
          const SizedBox(width: 4),
          Text(
            'Delete (${ids.length})',
            style: GoogleFonts.inter(
              color: Colors.redAccent,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  // ─── Downloading Item ───────────────────────────────────────────────────
  Widget _buildDownloadingItem(DownloadItem item) {
    final pct = (item.progress * 100).clamp(0.0, 100.0);
    final selectionState = ref.watch(downloadsSelectionProvider);
    final isSelected = selectionState.selectedIds.contains(item.id);
    final isSelectionMode = selectionState.isSelectionMode;
    final isThisSection = selectionState.section == SelectionSection.downloading;

    return GestureDetector(
      onTap: isSelectionMode && isThisSection
          ? () => ref.read(downloadsSelectionProvider.notifier).toggleItem(item.id)
          : null,
      onLongPress: () {
        HapticFeedback.mediumImpact();
        ref.read(downloadsSelectionProvider.notifier).activate(item.id, section: SelectionSection.downloading);
      },
      child: Container(
        margin: EdgeInsets.symmetric(
          horizontal: Responsive(context).w(16),
          vertical: Responsive(context).h(6),
        ),
        padding: EdgeInsets.all(Responsive(context).w(12)),
        decoration: BoxDecoration(
          color: isSelected
              ? Colors.red.withValues(alpha: 0.08)
              : Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected
                ? Colors.red.withValues(alpha: 0.8)
                : Colors.white.withValues(alpha: 0.06),
            width: 1.0,
          ),
        ),
        child: Row(
          children: [
            // Selection Indicator (Reserved Space to prevent glitch/shift)
            SizedBox(
              width: isSelectionMode && isThisSection ? 32 : 0,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: isSelectionMode && isThisSection
                    ? Icon(
                        isSelected
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_off_rounded,
                        color: isSelected ? Colors.red : Colors.white24,
                        size: 20,
                        key: const ValueKey('selected'),
                      )
                    : const SizedBox.shrink(key: ValueKey('empty')),
              ),
            ),
            if (isSelectionMode && isThisSection) const SizedBox(width: 4),
            // Thumbnail
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: item.posterUrl != null
                  ? CachedNetworkImage(
                      imageUrl: item.posterUrl!,
                      width: 60,
                      height: 80,
                      memCacheWidth: 180,
                      memCacheHeight: 240,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => _buildPlaceholder(),
                      errorWidget: (_, __, ___) => _buildPlaceholder(),
                    )
                  : _buildPlaceholder(),
            ),
            const SizedBox(width: 12),

            // Info
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.displayName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    item.qualityTag.isNotEmpty
                        ? '${item.formattedSize} · ${item.qualityTag}'
                        : item.formattedSize,
                    style: GoogleFonts.inter(
                      color: AppColors.primary,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: (item.status == DownloadStatus.pending) ? null : item.progress,
                      backgroundColor: AppColors.surface,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        item.status == DownloadStatus.converting
                            ? const Color(0xFFFF7043) // Warm coral-orange for saving
                            : item.status == DownloadStatus.paused
                                ? Colors.orange
                                : item.status == DownloadStatus.failed
                                    ? Colors.red
                                    : AppColors.primary,
                      ),
                      minHeight: 6,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _getProgressText(item, pct),
                    style: TextStyle(
                      color: item.status == DownloadStatus.converting
                          ? const Color(0xFFFF7043) // Warm coral-orange for saving
                          : item.status == DownloadStatus.paused
                              ? Colors.orange
                              : item.status == DownloadStatus.failed
                                  ? Colors.red
                                  : AppColors.primary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),

            // Controls Column
            if (!(isSelectionMode && isThisSection)) ...[
              const SizedBox(width: 12),
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (!item.is10Gbps &&
                      item.status != DownloadStatus.converting) ...[
                    LiquidTapEffect(
                      onTap: () {
                        if (item.status == DownloadStatus.paused ||
                            item.status == DownloadStatus.failed) {
                          DownloadManager.instance.resumeDownload(item.id);
                        } else {
                          DownloadManager.instance.pauseDownload(item.id);
                        }
                        setState(() {});
                      },
                      child: Icon(
                        item.status == DownloadStatus.paused ||
                                item.status == DownloadStatus.failed
                            ? Icons.play_circle_outline_rounded
                            : Icons.pause_circle_outline_rounded,
                        color: item.status == DownloadStatus.failed
                            ? Colors.red
                            : item.status == DownloadStatus.paused
                                ? Colors.orange
                                : AppColors.primary,
                        size: 28,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  LiquidTapEffect(
                    onTap: () => _showDeleteConfirmation(item),
                    child: const Icon(
                      Icons.delete_outline_rounded,
                      color: Colors.redAccent,
                      size: 24,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _getProgressText(DownloadItem item, double pct) {
    final mb = item.formattedDownloadedBytes;
    final pctText = pct.toStringAsFixed(1);
    if (item.status == DownloadStatus.pending) {
      return 'Queued · Waiting for slot';
    }
    if (item.status == DownloadStatus.paused) {
      if (item.error != null && item.error!.isNotEmpty) {
        return item.error!;
      }
      return 'Paused · $pctText% · $mb';
    }
    if (item.status == DownloadStatus.failed) {
      if (item.error != null && item.error!.isNotEmpty) {
        return '${item.error!} · Tap ▶ to retry';
      }
      return 'Failed · Tap ▶ to retry';
    }
    if (item.status == DownloadStatus.converting) {
      return item.statusLabel;
    }
    final speedStr = item.formattedSpeed;
    if (speedStr.isNotEmpty) {
      return '$pctText% · $mb · $speedStr';
    }
    return '$pctText% · $mb';
  }

  // ─── Completed Item ─────────────────────────────────────────────────────
  Widget _buildCompletedItem(DownloadItem item) {
    final selectionState = ref.watch(downloadsSelectionProvider);
    final isSelected = selectionState.selectedIds.contains(item.id);
    final isSelectionMode = selectionState.isSelectionMode;
    final isThisSection = selectionState.section == SelectionSection.downloaded;

    return GestureDetector(
      onTap: isSelectionMode && isThisSection
          ? () => ref.read(downloadsSelectionProvider.notifier).toggleItem(item.id)
          : () => _playDownload(item),
      onLongPress: () {
        HapticFeedback.mediumImpact();
        ref.read(downloadsSelectionProvider.notifier).activate(item.id, section: SelectionSection.downloaded);
      },
      child: Container(
        margin: EdgeInsets.symmetric(
          horizontal: Responsive(context).w(16),
          vertical: Responsive(context).h(6),
        ),
        padding: EdgeInsets.all(Responsive(context).w(12)),
        decoration: BoxDecoration(
          color: isSelected
              ? Colors.red.withValues(alpha: 0.08)
              : Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected
                ? Colors.red.withValues(alpha: 0.8)
                : Colors.white.withValues(alpha: 0.06),
            width: 1.0,
          ),
        ),
        child: Row(
          children: [
            if (isSelectionMode && isThisSection) ...[
              Icon(
                isSelected ? Icons.check_circle_rounded : Icons.radio_button_off_rounded,
                color: isSelected ? Colors.red : Colors.white24,
                size: 20,
              ),
              const SizedBox(width: 12),
            ],
            // Thumbnail
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: item.posterUrl != null
                  ? CachedNetworkImage(
                      imageUrl: item.posterUrl!,
                      width: 60,
                      height: 80,
                      memCacheWidth: 180,
                      memCacheHeight: 240,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => _buildPlaceholder(),
                      errorWidget: (_, __, ___) => _buildPlaceholder(),
                    )
                  : _buildPlaceholder(),
            ),
            const SizedBox(width: 12),

            // Info
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.displayName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (item.totalBytes > 0 || item.qualityTag.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (item.totalBytes > 0) item.formattedSize,
                        if (item.qualityTag.isNotEmpty) item.qualityTag,
                      ].join(' · '),
                      style: const TextStyle(
                        color: AppColors.primary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),

            // Controls Column
            if (!(isSelectionMode && isThisSection)) ...[
              const SizedBox(width: 12),
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  LiquidTapEffect(
                    onTap: () => _showDeleteConfirmation(item),
                    child: const Icon(
                      Icons.delete_outline_rounded,
                      color: Colors.redAccent,
                      size: 24,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPlaceholder() {
    return Container(
      width: 60,
      height: 80,
      color: AppColors.surface,
      child: const Icon(Icons.movie, color: AppColors.textMuted, size: 30),
    );
  }

  static const _playableVideoExts = {
    '.mp4',
    '.mkv',
    '.webm',
    '.m4v',
    '.mov',
    '.ts',
    '.avi',
  };

  void _playDownload(DownloadItem item) async {
    if (item.localPath != null) {
      final file = File(item.localPath!);
      if (await file.exists()) {
        if (!mounted) return;
        final lowerPath = item.localPath!.toLowerCase();
        final isPlayableVideo =
            _playableVideoExts.any((ext) => lowerPath.endsWith(ext));
        if (isPlayableVideo) {
          Navigator.of(context, rootNavigator: true).push(
            MaterialPageRoute(
              builder: (_) => VideoPlayerScreen(
                url: item.localPath!,
                title: item.title,
                tmdbId: item.tmdbId ?? 0,
                mediaType: item.mediaType ?? (item.season > 0 ? 'tv' : 'movie'),
                season: item.season > 0 ? item.season : null,
                episode: item.episode > 0 ? item.episode : null,
                posterUrl: item.posterUrl,
                isOffline: true,
                isDirectLink: true,
              ),
            ),
          );
          return;
        }

        final result = await OpenFile.open(item.localPath);
        if (result.type != ResultType.done && mounted) {
          CustomToast.show(
            context,
            'Could not open file: ${result.message}',
            type: ToastType.error,
          );
        }
      } else {
        if (mounted) {
          CustomToast.show(
            context,
            'File not found on storage',
            type: ToastType.error,
          );
        }
      }
    } else {
      if (mounted) {
        CustomToast.show(
          context,
          'Local path missing',
          type: ToastType.error,
        );
      }
    }
  }



  // ─── Delete Confirmation Modal (with smooth animation + storage toggle) ─
  void _showDeleteConfirmation(DownloadItem item) {
    ref.read(confirmationModalProvider.notifier).state =
        ConfirmationModalState(
      isOpen: true,
      title: 'Delete Download?',
      message: 'Are you sure you want to delete "${item.displayName}"?',
      showDeviceDeleteToggle: item.status == DownloadStatus.completed,
      onConfirm: (alsoDeleteFile) async {
        await DownloadManager.instance
            .deleteDownload(item.id, deleteFile: alsoDeleteFile);
        if (!mounted) return;
        CustomToast.show(
          context,
          'Deleted "${item.displayName}"',
          type: ToastType.info,
          icon: Icons.delete_sweep_rounded,
        );
        setState(() {});
      },
    );
  }

  void _showBulkDeleteConfirmation(Set<String> ids) {
    final snapshotIds = Set<String>.from(ids);
    ref.read(confirmationModalProvider.notifier).state =
        ConfirmationModalState(
      isOpen: true,
      title: 'Delete ${snapshotIds.length} Downloads?',
      message:
          'Are you sure you want to delete these ${snapshotIds.length} items?',
      showDeviceDeleteToggle: true,
      onConfirm: (alsoDeleteFile) async {
        await DownloadManager.instance
            .deleteDownloads(snapshotIds, deleteFile: alsoDeleteFile);
        if (!mounted) return;
        ref.read(downloadsSelectionProvider.notifier).clear();
        CustomToast.show(
          context,
          'Deleted ${snapshotIds.length} items',
          type: ToastType.info,
          icon: Icons.delete_sweep_rounded,
        );
        setState(() {});
      },
    );
  }

  void _showClearDialog() {
    ref.read(confirmationModalProvider.notifier).state =
        ConfirmationModalState(
      isOpen: true,
      title: 'Clear All Downloads?',
      message: 'This will remove all completed downloads from your list.',
      showDeviceDeleteToggle: true,
      onConfirm: (alsoDeleteFile) async {
        await DownloadManager.instance
            .clearCompleted(deleteFile: alsoDeleteFile);
        if (!mounted) return;
        CustomToast.show(
          context,
          'Cleared all downloads',
          type: ToastType.info,
          icon: Icons.delete_sweep_rounded,
        );
        setState(() {});
      },
    );
  }
}

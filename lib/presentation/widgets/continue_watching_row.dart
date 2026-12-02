import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../providers/watch_history_provider.dart';
import '../providers/playback_settings_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/responsive.dart';
import '../../core/utils/toast_utils.dart';
import '../../data/local/download_manager.dart';
import '../../services/vcloud_extractor.dart';
import '../screens/video_player/video_player_screen.dart';
import '../providers/detail_provider.dart';
import '../providers/delete_mode_provider.dart';

class ContinueWatchingRow extends ConsumerStatefulWidget {
  const ContinueWatchingRow({super.key});

  @override
  ConsumerState<ContinueWatchingRow> createState() =>
      _ContinueWatchingRowState();
}

class _ContinueWatchingRowState extends ConsumerState<ContinueWatchingRow> {
  void _resumePlayback(BuildContext context, WatchHistoryItem rawItem) {
    final notifier = ref.read(watchHistoryProvider.notifier);
    final bool isOffline = rawItem.isOfflineItem;

    if (isOffline) {
      final rawUrl = rawItem.playUrl ?? '';
      final localPath = rawUrl.startsWith('file://')
          ? Uri.parse(rawUrl).toFilePath()
          : rawUrl;
      if (localPath.isEmpty || !File(localPath).existsSync()) {
        CustomToast.show(
          context,
          'Offline video file is no longer on this device',
          type: ToastType.warning,
        );
        notifier.removeItem(
          rawItem.tmdbId,
          mediaType: rawItem.mediaType,
          season: rawItem.season,
          episode: rawItem.episode,
        );
        return;
      }
    }

    // Enforce strict 1-hour (3,600,000 ms) direct link TTL on tap:
    // if `playUrl` is >= 1 hour old, actively clear `play_url` in SQLite and
    // in-memory state while keeping permanent `vcloudUrl` intact!
    final item = notifier.purgeItemIfExpiredSync(rawItem);

    final matchedDownload = isOffline
        ? DownloadManager.instance.findByLocalPathOrMedia(
            localPath: item.playUrl,
            tmdbId: item.tmdbId,
            mediaType: item.mediaType,
            season: item.season,
            episode: item.episode,
          )
        : null;

    List<int>? seasons;
    String? backdrop = matchedDownload?.backdropUrl ??
        item.backdropUrl ??
        matchedDownload?.existingLocalPosterPath ??
        item.posterUrl;
    String? logo =
        matchedDownload?.existingLocalLogoPath ?? matchedDownload?.logoUrl;
    String? desc = matchedDownload?.description;
    List<String>? genres = matchedDownload?.genres;
    int? year = matchedDownload?.year;
    String? episodeTitle = matchedDownload?.episodeTitle ?? item.episodeTitle;
    String? imdbId;
    try {
      final normType = item.normalizedMediaType;
      final detail = ref
          .read(
            detailProvider(
              DetailParams(tmdbId: item.tmdbId, mediaType: normType),
            ),
          )
          .valueOrNull;
      seasons = detail?.seasonNumbers;
      if ((backdrop == null || backdrop.isEmpty) &&
          detail?.backdropUrl != null &&
          detail!.backdropUrl!.isNotEmpty) {
        backdrop = detail.backdropUrl!.startsWith('/')
            ? 'https://image.tmdb.org/t/p/w1280${detail.backdropUrl}'
            : detail.backdropUrl!;
      }
      logo ??= detail?.displayLogoUrl;
      desc ??= detail?.overview ?? detail?.description;
      if (genres == null || genres.isEmpty) {
        genres = detail?.genres;
      }
      year ??= detail?.releaseYear;
      imdbId = detail?.imdbId;
    } catch (_) {}

    final settingsState = ref.read(playbackSettingsProvider);
    final preferredWatchQuality =
        settingsState.isLoaded ? settingsState.watchQuality : null;

    final hasFreshDirectLink = !isOffline && item.hasValidDirectPlayUrl();
    final savedVcloudUrl = item.vcloudUrl;
    final hasVcloudUrl =
        savedVcloudUrl != null && savedVcloudUrl.trim().isNotEmpty;

    final Map<String, String>? initialResMap = (!isOffline && hasVcloudUrl)
        ? {
            (item.preferredQuality != null &&
                    item.preferredQuality!.trim().isNotEmpty)
                ? item.preferredQuality!
                : '720p': savedVcloudUrl,
          }
        : null;

    final effectiveTitle = matchedDownload?.cleanTitle ?? item.cleanTitle;
    final effectivePoster =
        matchedDownload?.existingLocalPosterPath ?? item.posterUrl;
    final effectiveQuality =
        matchedDownload?.qualityLabel ?? item.preferredQuality;

    // Note: VideoPlayerScreen applies WatchHistoryItem.computeResumePosition()
    // (-3.0 seconds rewind, clamped >= 0.0) once on launch so all resume entry
    // points (Continue Watching + Detail Page) start 3s behind without double-subtracting.
    Navigator.of(context, rootNavigator: true).push(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 200),
        reverseTransitionDuration: const Duration(milliseconds: 160),
        pageBuilder: (_, __, ___) => VideoPlayerScreen(
          title: effectiveTitle,
          url: isOffline
              ? (item.playUrl ?? '')
              : (hasFreshDirectLink ? item.playUrl! : ''),
          originalUrl: isOffline ? item.playUrl : savedVcloudUrl,
          tmdbId: item.tmdbId,
          mediaType: item.mediaType,
          season: item.season,
          episode: item.episode,
          seasons: seasons,
          year: year,
          imdbId: imdbId,
          startPosition: item.currentTime,
          posterUrl: effectivePoster,
          backdropUrl: backdrop,
          logoUrl: logo,
          description: desc,
          genres: genres,
          episodeTitle: episodeTitle,
          qualityLabel: effectiveQuality,
          isOffline: isOffline,
          isDirectLink: isOffline || hasFreshDirectLink,
          initialResolutionMap: initialResMap,
          streamResolver: isOffline
              ? null
              : () => notifier.resolveOrExtractPlayUrl(
                    item,
                    preferredQuality: preferredWatchQuality,
                    // When < 1h direct link was passed as `url`, streamResolver is
                    // only invoked if that CDN link died early — force fresh extraction!
                    forceReExtract: hasFreshDirectLink,
                  ),
          resolutionMapResolver: isOffline
              ? null
              : () async {
                  try {
                    final dbMap = await VcloudExtractorService()
                        .fetchResolutionLinksMap(
                      tmdbId: item.tmdbId,
                      mediaType: item.normalizedMediaType,
                      title: item.cleanTitle,
                      season: item.season,
                      episode: item.episode,
                    );
                    if (dbMap.isNotEmpty) return dbMap;
                  } catch (_) {}
                  return initialResMap ?? const <String, String>{};
                },
        ),
        transitionsBuilder: (context, animation, _, child) {
          if (MediaQuery.disableAnimationsOf(context)) return child;
          return FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
            ),
            child: child,
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final history = ref.watch(watchHistoryProvider);
    if (history.isEmpty) return const SizedBox.shrink();

    // Limit to 10 posts
    final items = history.take(10).toList();
    final isDeleteMode = ref.watch(continueWatchingDeleteModeProvider);
    final r = Responsive(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: r.w(20)),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Continue Watching',
                style: GoogleFonts.plusJakartaSans(
                  color: Colors.white,
                  fontSize: r.f(20).clamp(18.0, 24.0),
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.7,
                ),
              ),
              if (isDeleteMode)
                TextButton(
                  onPressed: () => ref
                      .read(continueWatchingDeleteModeProvider.notifier)
                      .state = false,
                  child: Text(
                    'Done',
                    style: GoogleFonts.inter(
                      color: AppColors.primary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: r.h(160).clamp(140.0, 200.0),
          child: ListView.separated(
            padding: EdgeInsets.symmetric(horizontal: r.w(20)),
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 16),
            itemBuilder: (context, index) {
              final item = items[index];
              return RepaintBoundary(
                child: _ContinueWatchingCard(
                  key: ValueKey(item.uniqueKey),
                  item: item,
                  isDeleteMode: isDeleteMode,
                  onDelete: () {
                    ref.read(watchHistoryProvider.notifier).removeItem(
                          item.tmdbId,
                          mediaType: item.mediaType,
                          season: item.season,
                          episode: item.episode,
                        );
                  },
                  onLongPress: () {
                    ref
                        .read(continueWatchingDeleteModeProvider.notifier)
                        .state = true;
                  },
                  onTap: () {
                    if (isDeleteMode) {
                      ref
                          .read(continueWatchingDeleteModeProvider.notifier)
                          .state = false;
                    } else {
                      _resumePlayback(context, item);
                    }
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ContinueWatchingCard extends StatefulWidget {
  final WatchHistoryItem item;
  final bool isDeleteMode;
  final VoidCallback onDelete;
  final VoidCallback onLongPress;
  final VoidCallback onTap;

  const _ContinueWatchingCard({
    super.key,
    required this.item,
    required this.isDeleteMode,
    required this.onDelete,
    required this.onLongPress,
    required this.onTap,
  });

  @override
  State<_ContinueWatchingCard> createState() => _ContinueWatchingCardState();
}

class _ContinueWatchingCardState extends State<_ContinueWatchingCard>
    with SingleTickerProviderStateMixin {
  late AnimationController _wiggleController;
  late Animation<double> _wiggleAnimation;
  File? _verifiedLocalThumbFile;

  @override
  void initState() {
    super.initState();
    _wiggleController = AnimationController(
      duration: const Duration(milliseconds: 150),
      vsync: this,
    );

    _wiggleAnimation = Tween<double>(
      begin: -0.012,
      end: 0.012,
    ).animate(CurvedAnimation(
      parent: _wiggleController,
      curve: Curves.easeInOut,
    ));

    if (widget.isDeleteMode) {
      _wiggleController.repeat(reverse: true);
    }

    _syncLocalThumbnailFile(evictIfChanged: false);
  }

  @override
  void didUpdateWidget(_ContinueWatchingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isDeleteMode && !oldWidget.isDeleteMode) {
      _wiggleController.repeat(reverse: true);
    } else if (!widget.isDeleteMode && oldWidget.isDeleteMode) {
      _wiggleController.stop();
      _wiggleController.reset();
    }

    if (widget.item.thumbnailPath != oldWidget.item.thumbnailPath ||
        widget.item.thumbnailUpdatedAt != oldWidget.item.thumbnailUpdatedAt) {
      _syncLocalThumbnailFile(evictIfChanged: true);
    }
  }

  void _syncLocalThumbnailFile({required bool evictIfChanged}) {
    final path = widget.item.thumbnailPath;
    if (path == null || path.isEmpty) {
      _verifiedLocalThumbFile = null;
      return;
    }
    try {
      final f = File(path);
      if (f.existsSync() && f.lengthSync() > 64) {
        if (evictIfChanged) {
          PaintingBinding.instance.imageCache.evict(FileImage(f));
        }
        _verifiedLocalThumbFile = f;
      } else {
        _verifiedLocalThumbFile = null;
      }
    } catch (_) {
      _verifiedLocalThumbFile = null;
    }
  }

  @override
  void dispose() {
    _wiggleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final isDeleteMode = widget.isDeleteMode;
    final onDelete = widget.onDelete;
    final onLongPress = widget.onLongPress;
    final onTap = widget.onTap;

    final r = Responsive(context);
    final width = r.w(244).clamp(205.0, 300.0);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return AnimatedBuilder(
      animation: _wiggleAnimation,
      builder: (context, child) {
        return Transform.rotate(
          angle: (isDeleteMode && !reduceMotion) ? _wiggleAnimation.value : 0,
          child: child,
        );
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          width: width,
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.32),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isDeleteMode
                  ? AppColors.error.withValues(alpha: 0.55)
                  : AppColors.rimSubtle,
              width: 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. Live Captured Video Frame Thumbnail (fallback to TMDB backdrop/poster)
              _buildThumbnail(),

              // 2. Subtle Bottom Scrim ONLY (keeps captured frame 100% clear in center)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.04),
                        Colors.black.withValues(alpha: 0.52),
                        Colors.black.withValues(alpha: 0.88),
                      ],
                      stops: const [0.0, 0.45, 0.72, 1.0],
                    ),
                  ),
                ),
              ),

              // 3. Info Content + Progress Bar
              Positioned(
                left: 12,
                right: 12,
                bottom: 11,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.cleanTitle,
                      style: GoogleFonts.plusJakartaSans(
                        color: AppColors.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.25,
                        height: 1.15,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        if (item.mediaType != 'movie' &&
                            item.season != null &&
                            item.episode != null) ...[
                          Text(
                            'S${item.season!.toString().padLeft(2, '0')} · E${item.episode!.toString().padLeft(2, '0')}',
                            style: GoogleFonts.inter(
                              color: AppColors.primaryOnGlass,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              fontFeatures: AppTheme.tabularNums,
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 5),
                            child: Text(
                              '·',
                              style: TextStyle(color: Colors.white38),
                            ),
                          ),
                        ],
                        Flexible(
                          child: Text(
                            item.timeRemainingOrWatchedText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.inter(
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                              fontFeatures: AppTheme.tabularNums,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: SizedBox(
                        height: 3.5,
                        child: LinearProgressIndicator(
                          value: item.progress.clamp(0.0, 1.0),
                          backgroundColor: Colors.white.withValues(alpha: 0.16),
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            AppColors.primary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // 4. Delete Action
              if (isDeleteMode)
                Positioned(
                  top: 8,
                  right: 8,
                  child: GestureDetector(
                    onTap: onDelete,
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: AppColors.error,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.35),
                        ),
                      ),
                      child: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                        size: 16,
                      ),
                    ),
                  ),
                ),

              // 6. Media Type Pill
              Positioned(
                top: 8,
                left: 8,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: const Color(0xBD0D0E14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    item.normalizedMediaType == 'tv'
                        ? 'SERIES'
                        : item.mediaType.toUpperCase(),
                    style: GoogleFonts.inter(
                      color: Colors.white.withValues(alpha: 0.90),
                      fontSize: 8.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnail() {
    final localFile = _verifiedLocalThumbFile;
    if (localFile != null) {
      return Image.file(
        localFile,
        key: ValueKey(
          '${localFile.path}:${widget.item.thumbnailUpdatedAt ?? widget.item.timestamp}',
        ),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        filterQuality: FilterQuality.low,
        errorBuilder: (_, __, ___) => _buildNetworkThumbnail(),
      );
    }
    return _buildNetworkThumbnail();
  }

  Widget _buildNetworkThumbnail() {
    final item = widget.item;
    String? imageUrl;

    if (item.mediaType == 'movie') {
      imageUrl = item.backdropUrl ?? item.posterUrl;
    } else {
      imageUrl = item.thumbnailUrl ?? item.backdropUrl ?? item.posterUrl;
    }

    if ((imageUrl == null || imageUrl.isEmpty) && item.isOfflineItem) {
      imageUrl = DownloadManager.instance
          .findByLocalPathOrMedia(
            localPath: item.playUrl,
            tmdbId: item.tmdbId,
            mediaType: item.mediaType,
            season: item.season,
            episode: item.episode,
          )
          ?.existingLocalPosterPath;
    }

    if (imageUrl == null || imageUrl.isEmpty) {
      return Container(
        color: const Color(0xFF1A1A1A),
        child: const Center(
          child: Icon(
            Icons.movie_filter_rounded,
            color: Colors.white12,
            size: 40,
          ),
        ),
      );
    }

    if (!imageUrl.startsWith('http://') && !imageUrl.startsWith('https://')) {
      final f = File(imageUrl);
      if (f.existsSync()) {
        return Image.file(
          f,
          fit: BoxFit.cover,
          cacheWidth: 360,
          errorBuilder: (_, __, ___) => Container(
            color: const Color(0xFF1A1A1A),
            child: const Icon(
              Icons.broken_image_rounded,
              color: Colors.white12,
            ),
          ),
        );
      }
      return Container(
        color: const Color(0xFF1A1A1A),
        child: const Center(
          child: Icon(
            Icons.movie_filter_rounded,
            color: Colors.white12,
            size: 40,
          ),
        ),
      );
    }

    return CachedNetworkImage(
      imageUrl: imageUrl,
      fit: BoxFit.cover,
      memCacheWidth: 360,
      memCacheHeight: 202,
      fadeOutDuration: Duration.zero,
      fadeInDuration: const Duration(milliseconds: 120),
      placeholder: (_, __) => Container(color: const Color(0xFF1A1A1A)),
      errorWidget: (_, __, ___) => Container(
        color: const Color(0xFF1A1A1A),
        child: const Icon(Icons.broken_image_rounded, color: Colors.white12),
      ),
    );
  }
}

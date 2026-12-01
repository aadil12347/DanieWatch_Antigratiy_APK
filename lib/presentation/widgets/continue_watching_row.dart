import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../providers/watch_history_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/responsive.dart';
import '../../core/utils/toast_utils.dart';
import '../screens/video_player/video_player_screen.dart';
import '../providers/detail_provider.dart';
import '../providers/delete_mode_provider.dart';

class ContinueWatchingRow extends ConsumerStatefulWidget {
  const ContinueWatchingRow({super.key});

  @override
  ConsumerState<ContinueWatchingRow> createState() => _ContinueWatchingRowState();
}

class _ContinueWatchingRowState extends ConsumerState<ContinueWatchingRow> {
  void _resumePlayback(BuildContext context, WatchHistoryItem item) {
    if (item.mediaType == 'offline') {
      final rawUrl = item.playUrl ?? '';
      final localPath = rawUrl.startsWith('file://')
          ? Uri.parse(rawUrl).toFilePath()
          : rawUrl;
      if (localPath.isEmpty || !File(localPath).existsSync()) {
        CustomToast.show(
          context,
          'Offline video file is no longer on this device',
          type: ToastType.warning,
        );
        ref.read(watchHistoryProvider.notifier).removeItem(
              item.tmdbId,
              mediaType: item.mediaType,
              season: item.season,
              episode: item.episode,
            );
        return;
      }
    }

    List<int>? seasons;
    String? backdrop = item.posterUrl;
    String? logo;
    String? desc;
    try {
      final detail = ref
          .read(
            detailProvider(
              DetailParams(tmdbId: item.tmdbId, mediaType: item.mediaType),
            ),
          )
          .valueOrNull;
      seasons = detail?.seasonNumbers;
      if (detail?.backdropUrl != null && detail!.backdropUrl!.isNotEmpty) {
        backdrop = detail.backdropUrl!.startsWith('/')
            ? 'https://image.tmdb.org/t/p/w1280${detail.backdropUrl}'
            : detail.backdropUrl!;
      }
      logo = detail?.logoUrl ?? detail?.tmdbLogoUrl;
      desc = detail?.overview;
    } catch (_) {}

    final isOffline = item.mediaType == 'offline';
    Navigator.of(context, rootNavigator: true).push(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 200),
        reverseTransitionDuration: const Duration(milliseconds: 160),
        pageBuilder: (_, __, ___) => VideoPlayerScreen(
          title: item.title,
          url: isOffline ? (item.playUrl ?? '') : '',
          originalUrl: isOffline ? item.playUrl : null,
          tmdbId: item.tmdbId,
          mediaType: item.mediaType,
          season: item.season,
          episode: item.episode,
          seasons: seasons,
          startPosition: item.currentTime,
          posterUrl: item.posterUrl,
          backdropUrl: backdrop,
          logoUrl: logo,
          description: desc,
          isOffline: isOffline,
          isDirectLink: isOffline,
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

    // Limit to 10 posts as requested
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
                  onPressed: () => ref.read(continueWatchingDeleteModeProvider.notifier).state = false,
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
              return _ContinueWatchingCard(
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
                  ref.read(continueWatchingDeleteModeProvider.notifier).state = true;
                },
                onTap: () {
                  if (isDeleteMode) {
                    ref.read(continueWatchingDeleteModeProvider.notifier).state = false;
                  } else {
                    _resumePlayback(context, item);
                  }
                },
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

  @override
  void initState() {
    super.initState();
    _wiggleController = AnimationController(
      duration: const Duration(milliseconds: 150),
      vsync: this,
    );

    _wiggleAnimation = Tween<double>(
      begin: -0.012, // ~ -0.7 degrees
      end: 0.012,   // ~ +0.7 degrees
    ).animate(CurvedAnimation(
      parent: _wiggleController,
      curve: Curves.easeInOut,
    ));

    if (widget.isDeleteMode) {
      _wiggleController.repeat(reverse: true);
    }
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
              // 1. Thumbnail
              _buildThumbnail(),

              // 2. Cinema Gradient Overlay
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.12),
                        Colors.black.withValues(alpha: 0.18),
                        Colors.black.withValues(alpha: 0.55),
                        Colors.black.withValues(alpha: 0.90),
                      ],
                      stops: const [0.0, 0.35, 0.65, 1.0],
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
                            item.timeWatchedText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.inter(
                              color: Colors.white.withValues(alpha: 0.68),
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
                          backgroundColor: Colors.white.withValues(alpha: 0.14),
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            AppColors.primary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // 4. Center Cinema Play Disc
              if (!isDeleteMode)
                Center(
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xCC12141E),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.26),
                        width: 1.1,
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black54,
                          blurRadius: 10,
                          offset: Offset(0, 3),
                        ),
                      ],
                    ),
                    child: const Padding(
                      padding: EdgeInsets.only(left: 2),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 23,
                      ),
                    ),
                  ),
                ),

              // 5. Delete Action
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
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: const Color(0xBD0D0E14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    item.mediaType == 'tv'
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
    final item = widget.item;
    String? imageUrl;

    if (item.mediaType == 'movie') {
      // Movie: Backdrop -> Poster
      imageUrl = item.backdropUrl ?? item.posterUrl;
    } else {
      // Series: Episode Thumbnail -> Backdrop -> Season Poster (stored in posterUrl)
      imageUrl = item.thumbnailUrl ?? item.backdropUrl ?? item.posterUrl;
    }
    
    if (imageUrl == null || imageUrl.isEmpty) {
      return Container(
        color: const Color(0xFF1A1A1A),
        child: const Center(
          child: Icon(Icons.movie_filter_rounded, color: Colors.white12, size: 40),
        ),
      );
    }

    return CachedNetworkImage(
      imageUrl: imageUrl,
      fit: BoxFit.cover,
      // PERF: Decode at thumbnail size, not full resolution
      memCacheWidth: 300,
      memCacheHeight: 170,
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

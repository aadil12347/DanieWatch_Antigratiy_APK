import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../data/local/download_manager.dart';
import '../../../domain/models/content_detail.dart';
import '../../providers/watch_history_provider.dart';
import '../../providers/watchlist_provider.dart';
import '../../widgets/liquid_tap_effect.dart';
import 'details_styles.dart';

/// Isolated circular icon-only Watchlist button placed at the bottom-right of
/// the playing hero/trailer area directly above the Play button, aligned with
/// the top-right trailer mute button.
class DetailsHeroWatchlistButton extends ConsumerWidget {
  final int routeTmdbId;
  final String routeMediaType;
  final ContentDetail content;

  const DetailsHeroWatchlistButton({
    super.key,
    required this.routeTmdbId,
    required this.routeMediaType,
    required this.content,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isInWatchlist = ref.watch(
      watchlistProvider.select(
        (asyncVal) =>
            asyncVal.valueOrNull?.any(
              (i) =>
                  (i.tmdbId == routeTmdbId || i.tmdbId == content.id) &&
                  i.mediaType == routeMediaType,
            ) ??
            false,
      ),
    );

    return RepaintBoundary(
      child: Semantics(
        button: true,
        label: isInWatchlist ? 'Remove from watchlist' : 'Add to watchlist',
        child: LiquidTapEffect(
          onTap: () {
            final effectiveDate = content.releaseDate ??
                (content.releaseYear != null ? '${content.releaseYear}' : null);
            ref.read(watchlistProvider.notifier).toggle(
                  tmdbId: routeTmdbId,
                  mediaType: routeMediaType,
                  title: content.title,
                  posterPath: content.posterUrl,
                  releaseDate: effectiveDate,
                  voteAverage: content.voteAverage,
                );

            CustomToast.show(
              context,
              isInWatchlist ? 'Removed from watchlist' : 'Added to watchlist',
              type: isInWatchlist ? ToastType.info : ToastType.success,
              icon: isInWatchlist
                  ? Icons.bookmark_remove_rounded
                  : Icons.bookmark_added_rounded,
            );
          },
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: const Color(0x990B0B0E),
              shape: BoxShape.circle,
              border: Border.all(
                color: isInWatchlist
                    ? AppColors.primaryOnGlass.withValues(alpha: 0.7)
                    : AppColors.rimMedium,
              ),
            ),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 160),
              transitionBuilder: (child, anim) =>
                  ScaleTransition(scale: anim, child: child),
              child: Icon(
                isInWatchlist
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_border_rounded,
                key: ValueKey(isInWatchlist),
                color: isInWatchlist ? AppColors.primaryOnGlass : Colors.white,
                size: 20,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Isolated Action Hierarchy Section:
/// 1. Primary Play / Resume CTA (with saved progress bar + remaining/resume timestamp)
/// 2. Secondary Download CTA (full-width Movie download or full-width "Download Complete Season" ZIP)
///
/// Wrapped in [RepaintBoundary] and scoped Riverpod `.select(...)` / filtered streams
/// so state changes ONLY rebuild the affected button, never the whole detail page.
class DetailsActionSection extends ConsumerWidget {
  final int routeTmdbId;
  final String routeMediaType;
  final ContentDetail content;
  final int selectedSeason;
  final String? qualityHint;
  final void Function({int? season, int? episode}) onPlay;
  final void Function({int? episodeNumber}) onDownloadSingle;
  final VoidCallback onOpenBatchZip;
  final VoidCallback? onShare;
  final VoidCallback? onWatchTrailer;

  const DetailsActionSection({
    super.key,
    required this.routeTmdbId,
    required this.routeMediaType,
    required this.content,
    required this.selectedSeason,
    this.qualityHint,
    required this.onPlay,
    required this.onDownloadSingle,
    required this.onOpenBatchZip,
    this.onShare,
    this.onWatchTrailer,
  });

  WatchHistoryItem? _findBestResumeItem(List<WatchHistoryItem> history) {
    final targetType = content.isTv ? 'tv' : 'movie';
    for (final item in history) {
      if (item.normalizedMediaType != targetType) continue;
      if (item.tmdbId == routeTmdbId || item.tmdbId == content.id) {
        if (!item.isFinished && item.currentTime >= 5) {
          return item;
        }
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyEnabled = ref.watch(continueWatchingSettingsProvider);
    final resumeItem = historyEnabled
        ? ref.watch(watchHistoryProvider.select(_findBestResumeItem))
        : null;

    final int targetPlaySeason = content.isTv
        ? (resumeItem?.season ?? selectedSeason)
        : 0;
    final int targetPlayEpisode = content.isTv
        ? (resumeItem?.episode ?? 1)
        : 0;

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Primary Play / Resume CTA
          _buildPrimaryPlayCta(
            resumeItem: resumeItem,
            targetSeason: targetPlaySeason,
            targetEpisode: targetPlayEpisode,
          ),
          const SizedBox(height: 10),

          // 2. Secondary Download CTA (Full width, sleek lower height, dark surface)
          if (content.isMovie)
            _ScopedDownloadCtaButton(
              label: 'Download Movie',
              icon: Icons.download_rounded,
              completedToast: 'Movie already downloaded',
              matcher: (d) =>
                  d.season == 0 &&
                  d.episode == 0 &&
                  ((d.tmdbId != null &&
                          (d.tmdbId == routeTmdbId || d.tmdbId == content.id) &&
                          (d.mediaType == null ||
                              d.mediaType == routeMediaType)) ||
                      d.title == content.title ||
                      d.title.startsWith('${content.title} ')),
              onStartTap: () => onDownloadSingle(episodeNumber: 0),
            )
          else
            _ScopedDownloadCtaButton(
              label: 'Download Complete Season',
              icon: Icons.folder_zip_outlined,
              completedToast: 'Season $selectedSeason Complete Download Finished',
              matcher: (d) =>
                  (d.tmdbId == routeTmdbId || d.tmdbId == content.id) &&
                  d.season == selectedSeason &&
                  (d.fileExtension == '.zip' || d.fileExtension == 'zip'),
              onStartTap: onOpenBatchZip,
            ),
        ],
      ),
    );
  }

  Widget _buildPrimaryPlayCta({
    required WatchHistoryItem? resumeItem,
    required int targetSeason,
    required int targetEpisode,
  }) {
    final bool hasResume = resumeItem != null;
    final double progress = resumeItem?.progress.clamp(0.02, 0.96) ?? 0.0;

    String mainLabel;
    if (hasResume) {
      if (content.isTv) {
        final sStr = targetSeason.toString().padLeft(2, '0');
        final eStr = targetEpisode.toString().padLeft(2, '0');
        mainLabel = 'Resume S$sStr:E$eStr';
      } else {
        mainLabel = 'Resume Movie';
      }
    } else {
      if (content.isTv) {
        final sStr = selectedSeason.toString().padLeft(2, '0');
        mainLabel = 'Play S$sStr:E01';
      } else {
        mainLabel = 'Watch Now';
      }
    }

    final String? timeBadge = hasResume
        ? DetailsStyles.formatRemainingTime(
            resumeItem.currentTime,
            resumeItem.duration,
          )
        : null;

    return DetailPressable(
      scaleDown: 0.975,
      onTap: () => onPlay(
        season: content.isTv ? targetSeason : null,
        episode: content.isTv ? targetEpisode : null,
      ),
      child: Container(
        height: 54,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFFFF3342),
              AppColors.primary,
              Color(0xFFC41422),
            ],
          ),
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.24),
            width: 1,
          ),
          boxShadow: const [
            BoxShadow(
              color: AppColors.primaryGlow,
              blurRadius: 20,
              offset: Offset(0, 6),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 25,
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      mainLabel,
                      style: DetailsStyles.primaryCtaTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (timeBadge != null) ...[
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.26),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.18),
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        timeBadge,
                        style: DetailsStyles.primaryCtaSub,
                      ),
                    ),
                  ],
                ],
              ),
            ),

            // Saved watch progress bar embedded cleanly along the bottom edge
            if (hasResume && progress > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 3.5,
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: 0.35),
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: progress,
                    child: const ColoredBox(color: Colors.white),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Secondary Download CTA button with scoped [DownloadManager] progress listener.
class _ScopedDownloadCtaButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final String completedToast;
  final bool Function(DownloadItem) matcher;
  final VoidCallback onStartTap;

  const _ScopedDownloadCtaButton({
    required this.label,
    required this.icon,
    required this.completedToast,
    required this.matcher,
    required this.onStartTap,
  });

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: StreamBuilder<DownloadItem>(
        stream: DownloadManager.instance.updateStream.where(matcher),
        builder: (context, _) {
          final match =
              DownloadManager.instance.downloads.where(matcher).firstOrNull;
          final isPaused =
              match != null && match.status == DownloadStatus.paused;
          final isCompleted =
              match != null && match.status == DownloadStatus.completed;
          final isActive = match != null &&
              (match.status == DownloadStatus.downloading ||
                  match.status == DownloadStatus.pending ||
                  match.status == DownloadStatus.converting ||
                  match.status == DownloadStatus.paused);
          final progress = (match?.progress ?? 0.0).clamp(0.0, 1.0);

          if (isCompleted) {
            return DetailPressable(
              onTap: () => CustomToast.show(
                context,
                completedToast,
                type: ToastType.success,
              ),
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.success.withValues(alpha: 0.38),
                    width: 1,
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      Icons.download_done_rounded,
                      color: AppColors.success,
                      size: 18,
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        'Downloaded',
                        style: DetailsStyles.secondaryCtaTitle.copyWith(
                          color: AppColors.success,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          if (isActive) {
            final isConverting = match.status == DownloadStatus.converting;
            final pct = (progress * 100).toStringAsFixed(0);
            final accent = isPaused ? AppColors.warning : AppColors.primary;

            return DetailPressable(
              onTap: () {
                if (isConverting) return;
                if (match.is10Gbps) {
                  CustomToast.show(
                    context,
                    'Pause/resume not supported for this link',
                    type: ToastType.warning,
                  );
                  return;
                }
                if (isPaused) {
                  DownloadManager.instance.resumeDownload(match.id);
                } else if (match.status == DownloadStatus.downloading) {
                  DownloadManager.instance.pauseDownload(match.id);
                }
              },
              child: Container(
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: accent.withValues(alpha: 0.45),
                    width: 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (match.status != DownloadStatus.pending)
                      FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: progress,
                        child: ColoredBox(
                          color: accent.withValues(alpha: 0.18),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              value: match.status == DownloadStatus.pending
                                  ? null
                                  : progress,
                              strokeWidth: 2.1,
                              color: accent,
                              backgroundColor:
                                  Colors.white.withValues(alpha: 0.1),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              isConverting
                                  ? 'Finalizing...'
                                  : (isPaused
                                      ? 'Paused · $pct%'
                                      : 'Downloading · $pct%'),
                              style: DetailsStyles.secondaryCtaTitle.copyWith(
                                fontSize: 13,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return DetailPressable(
            onTap: onStartTap,
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.rimMedium, width: 1),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, color: AppColors.textPrimary, size: 18),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      label,
                      style: DetailsStyles.secondaryCtaTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../core/utils/responsive.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../data/local/download_manager.dart';
import '../../../domain/models/content_detail.dart';
import '../../../services/extraction/series_vcloud_repository.dart';
import '../../../services/extraction/site_post_extractor.dart';
import '../../providers/detail_provider.dart';
import '../../providers/watch_history_provider.dart';
import '../../widgets/sticky_dropdown_modal.dart';
import 'details_styles.dart';

/// Redesigned Season Selector Pills + Dropdown + Search Filter Header.
class DetailsSeasonHeaderControls extends StatelessWidget {
  final ContentDetail content;
  final int selectedSeason;
  final ValueChanged<int> onSeasonSelected;
  final TextEditingController searchController;
  final String searchQuery;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onClearSearch;
  final int? episodeCount;

  const DetailsSeasonHeaderControls({
    super.key,
    required this.content,
    required this.selectedSeason,
    required this.onSeasonSelected,
    required this.searchController,
    required this.searchQuery,
    required this.onSearchChanged,
    required this.onClearSearch,
    this.episodeCount,
  });

  @override
  Widget build(BuildContext context) {
    final seasonNums = content.seasonNumbers;
    final currentSeason = seasonNums.contains(selectedSeason)
        ? selectedSeason
        : seasonNums.first;

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Horizontal Season Selector Pills (+ Quick Dropdown when > 3 seasons)
          if (seasonNums.length > 1) ...[
            SizedBox(
              height: 38,
              child: Row(
                children: [
                  Expanded(
                    child: ListView.separated(
                      physics: const ClampingScrollPhysics(),
                      scrollDirection: Axis.horizontal,
                      itemCount: seasonNums.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final sNum = seasonNums[index];
                        final isSelected = sNum == currentSeason;
                        return DetailPressable(
                          scaleDown: 0.94,
                          onTap: () {
                            if (sNum != currentSeason) {
                              HapticFeedback.selectionClick();
                              onSeasonSelected(sNum);
                            }
                          },
                          child: AnimatedContainer(
                            duration: AppMotion.fast,
                            curve: AppMotion.easeOut,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? AppColors.primary.withValues(alpha: 0.18)
                                  : AppColors.surfaceElevated,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: isSelected
                                    ? AppColors.primaryOnGlass
                                        .withValues(alpha: 0.6)
                                    : AppColors.rimSubtle,
                                width: 1,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              'Season $sNum',
                              style: DetailsStyles.techBadgePrimary.copyWith(
                                fontSize: 12.5,
                                color: isSelected
                                    ? Colors.white
                                    : AppColors.textSecondary,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  if (seasonNums.length > 3) ...[
                    const SizedBox(width: 8),
                    Container(
                      height: 38,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(color: AppColors.rimMedium),
                      ),
                      clipBehavior: Clip.hardEdge,
                      child: StickyDropdownModal<int>(
                        items: seasonNums,
                        value: currentSeason,
                        onChanged: (res) {
                          if (res != currentSeason) {
                            onSeasonSelected(res);
                          }
                        },
                        itemLabelBuilder: (s) => 'Season $s',
                        child: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: Icon(
                            Icons.unfold_more_rounded,
                            color: AppColors.textSecondary,
                            size: 18,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          // 2. Compact Search + Episode Count Row
          Row(
            children: [
              if (seasonNums.length <= 1) ...[
                Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: AppColors.rimSubtle),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    'Season $currentSeason',
                    style: DetailsStyles.secondaryCtaTitle.copyWith(
                      fontSize: 13,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Container(
                  height: 40,
                  decoration: BoxDecoration(
                    color: AppColors.input,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: AppColors.border, width: 0.8),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: TextField(
                      controller: searchController,
                      onChanged: onSearchChanged,
                      style: DetailsStyles.metaText.copyWith(
                        color: AppColors.textPrimary,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Filter episodes...',
                        hintStyle: DetailsStyles.metaText.copyWith(
                          color: AppColors.textHint,
                        ),
                        prefixIcon: const Icon(
                          Icons.search_rounded,
                          color: AppColors.textMuted,
                          size: 17,
                        ),
                        suffixIcon: searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(
                                  Icons.close_rounded,
                                  color: AppColors.textMuted,
                                  size: 16,
                                ),
                                onPressed: onClearSearch,
                              )
                            : null,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 10,
                        ),
                        isDense: true,
                      ),
                    ),
                  ),
                ),
              ),
              if (episodeCount != null && episodeCount! > 0) ...[
                const SizedBox(width: 10),
                Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: AppColors.rimSubtle),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '$episodeCount Ep${episodeCount! > 1 ? 's' : ''}',
                    style: DetailsStyles.sectionCount,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Sleek 16:9 Episode Card with `memCacheWidth`, episode badge, runtime/size badge,
/// watched progress bar, discovered quality pills, and isolated Play & Download buttons.
class DetailsEpisodeCard extends ConsumerWidget {
  final int routeTmdbId;
  final ContentDetail content;
  final int seasonNumber;
  final String postUrl;
  final NextdriveEpisode episode;
  final TmdbEpisode? tmdbMeta;
  final VoidCallback onPlay;
  final VoidCallback onDownload;

  const DetailsEpisodeCard({
    super.key,
    required this.routeTmdbId,
    required this.content,
    required this.seasonNumber,
    required this.postUrl,
    required this.episode,
    this.tmdbMeta,
    required this.onPlay,
    required this.onDownload,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final epNum = episode.canonicalEpisodeKey;
    final repoEpKey = episode.isComplete ? 9999 : epNum;

    // Watch ONLY this single episode's saved progress so playback progress updates
    // never rebuild sibling episode cards.
    final historyEnabled = ref.watch(continueWatchingSettingsProvider);
    final epHistory = historyEnabled
        ? ref.watch(
            watchHistoryProvider.select((list) {
              for (final item in list) {
                if (item.normalizedMediaType == 'tv' &&
                    (item.tmdbId == routeTmdbId || item.tmdbId == content.id) &&
                    item.season == seasonNumber &&
                    item.episode == epNum) {
                  return item;
                }
              }
              return null;
            }),
          )
        : null;

    // Subscribe gently to VCloud crawl ticks for this postUrl so newly crawled
    // 1080p/480p pills surface automatically without rebuilding DetailsScreen.
    if (postUrl.isNotEmpty) {
      ref.watch(vcloudPostUpdateTickProvider(postUrl));
    }

    final vEp = postUrl.isNotEmpty
        ? SeriesVcloudRepository.instance
            .getEpisode(postUrl, seasonNumber, repoEpKey)
        : null;

    // Episode Number Badge
    String badgeText;
    if (episode.rangeStart != null) {
      badgeText =
          'E${episode.rangeStart!.toString().padLeft(2, '0')}-${episode.rangeEnd}';
    } else if (episode.isComplete) {
      badgeText = 'FULL';
    } else {
      badgeText = 'E${epNum.toString().padLeft(2, '0')}';
    }

    // Runtime (from TMDB season details or series default runtime)
    final int? runtimeMins = tmdbMeta?.runtime ?? content.runtime;
    final String? runtimeLabel = (runtimeMins != null && runtimeMins > 0)
        ? DetailsStyles.formatRuntime(runtimeMins)
        : null;

    // Exact file size if resolved
    final String? sizeLabel = episode.exactSize ??
        episode.preResolvedStream?.fileSize ??
        vEp?.exactSizes['720p'] ??
        vEp?.exactSizes.values.firstOrNull;

    // Available quality badges (sorted descending: 2160p, 1080p, 720p, 480p)
    final qualitySet = <String>{
      if (episode.otherResolutions != null) ...episode.otherResolutions!.keys,
      if (vEp != null) ...vEp.vcloudUrls.keys,
    };
    final sortedQualities = qualitySet.toList()
      ..sort((a, b) {
        final aNum = int.tryParse(a.replaceAll(RegExp(r'\D'), '')) ?? 0;
        final bNum = int.tryParse(b.replaceAll(RegExp(r'\D'), '')) ?? 0;
        return bNum.compareTo(aNum);
      });

    final String? rawThumb = episode.thumbnailUrl ??
        vEp?.thumbnailUrl ??
        (tmdbMeta?.stillPath != null && tmdbMeta!.stillPath!.isNotEmpty
            ? 'https://image.tmdb.org/t/p/w500${tmdbMeta!.stillPath}'
            : content.posterUrl);
    final String? resolvedThumb = (rawThumb != null && rawThumb.isNotEmpty)
        ? (rawThumb.startsWith('/')
            ? 'https://image.tmdb.org/t/p/w500$rawThumb'
            : rawThumb)
        : null;

    final double watchProgress = epHistory?.progress.clamp(0.0, 1.0) ?? 0.0;
    final double thumbWidth = Responsive(context).w(130).clamp(112.0, 144.0);
    final double thumbHeight = (thumbWidth * 9.0 / 16.0).roundToDouble();

    return RepaintBoundary(
      child: Container(
        margin: const EdgeInsets.only(bottom: 11),
        padding: const EdgeInsets.all(8.5),
        decoration: BoxDecoration(
          color: AppColors.surface,
          // Concentric radius: 10px inner 16:9 thumbnail + 8.5px padding = ~18px outer card
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: watchProgress > 0.02
                ? AppColors.primary.withValues(alpha: 0.32)
                : AppColors.rimSubtle,
            width: 1,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // 1. Tappable Play Area (16:9 Thumbnail + Episode Title & Meta)
            Expanded(
              child: DetailPressable(
                scaleDown: 0.985,
                onTap: onPlay,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // True 16:9 Responsive Thumbnail
                    Container(
                      width: thumbWidth,
                      height: thumbHeight,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      foregroundDecoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppColors.rimSubtle, width: 1),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (resolvedThumb != null)
                            CachedNetworkImage(
                              imageUrl: resolvedThumb,
                              fit: BoxFit.cover,
                              memCacheWidth: 320,
                              fadeInDuration: const Duration(milliseconds: 150),
                              placeholder: (_, __) => const ColoredBox(
                                color: AppColors.surfaceElevated,
                              ),
                              errorWidget: (_, __, ___) =>
                                  _buildThumbFallback(),
                            )
                          else
                            _buildThumbFallback(),

                          // Subtle bottom vignette for runtime & progress bar clarity
                          const Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Color(0x14000000),
                                    Color(0x00000000),
                                    Color(0x8C08080C),
                                  ],
                                  stops: [0.0, 0.52, 1.0],
                                ),
                              ),
                            ),
                          ),

                          // Center Play Disc
                          Center(
                            child: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                color: const Color(0xBF0B0B0E),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.28),
                                  width: 1,
                                ),
                              ),
                              child: const Padding(
                                padding: EdgeInsets.only(left: 1.5),
                                child: Icon(
                                  Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 18,
                                ),
                              ),
                            ),
                          ),

                          // Top-Left Episode Number Badge
                          Positioned(
                            left: 6,
                            top: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xD90B0B0E),
                                borderRadius: BorderRadius.circular(5.5),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.16),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                badgeText,
                                style: DetailsStyles.episodeBadge,
                              ),
                            ),
                          ),

                          // Bottom-Right Runtime Badge
                          if (runtimeLabel != null)
                            Positioned(
                              right: 6,
                              bottom: watchProgress > 0.02 ? 6.5 : 5,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5.5,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xCC0B0B0E),
                                  borderRadius: BorderRadius.circular(4.5),
                                ),
                                child: Text(
                                  runtimeLabel,
                                  style: DetailsStyles.episodeRuntime,
                                ),
                              ),
                            ),

                          // Bottom Watched Progress Bar
                          if (watchProgress > 0.02)
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              height: 3.2,
                              child: ColoredBox(
                                color: Colors.white.withValues(alpha: 0.22),
                                child: FractionallySizedBox(
                                  alignment: Alignment.centerLeft,
                                  widthFactor: watchProgress,
                                  child: const ColoredBox(
                                    color: AppColors.primary,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),

                    // Strictly Preserved Nextdrive Episode Title + Clean Sub-metadata
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            episode.title,
                            style: DetailsStyles.episodeTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 5),
                          _buildEpisodeSubMetaRow(
                            epHistory: epHistory,
                            sizeLabel: sizeLabel,
                            qualities: sortedQualities,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Subtle Vertical Hairline Divider
            Container(
              height: 36,
              width: 1,
              color: AppColors.divider,
              margin: const EdgeInsets.symmetric(horizontal: 9),
            ),

            // 2. Scoped Quick Download Button
            _ScopedEpisodeDownloadIcon(
              matcher: (d) =>
                  d.season == seasonNumber &&
                  d.episode == epNum &&
                  d.fileExtension != '.zip' &&
                  d.fileExtension != 'zip' &&
                  ((d.tmdbId != null &&
                          (d.tmdbId == routeTmdbId ||
                              d.tmdbId == content.id)) ||
                      d.title.contains(content.title)),
              onStartTap: onDownload,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildThumbFallback() {
    return const ColoredBox(
      color: AppColors.surfaceElevated,
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          color: AppColors.textMuted,
          size: 22,
        ),
      ),
    );
  }

  Widget _buildEpisodeSubMetaRow({
    required WatchHistoryItem? epHistory,
    required String? sizeLabel,
    required List<String> qualities,
  }) {
    final items = <Widget>[];

    if (epHistory != null && epHistory.progress > 0.02) {
      items.add(
        Text(
          DetailsStyles.formatRemainingTime(
            epHistory.currentTime,
            epHistory.duration,
          ),
          style: DetailsStyles.episodeSubMeta.copyWith(
            color: AppColors.primaryOnGlass,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }

    if (sizeLabel != null && sizeLabel.isNotEmpty) {
      items.add(
        Text(
          sizeLabel,
          style: DetailsStyles.episodeSubMeta,
        ),
      );
    }

    for (final q in qualities.take(2)) {
      items.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: AppColors.rimSubtle),
          ),
          child: Text(
            q.toUpperCase(),
            style: DetailsStyles.episodeQualityPill,
          ),
        ),
      );
    }

    if (items.isEmpty) {
      return Text(
        'Tap to stream',
        style: DetailsStyles.episodeSubMeta,
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: items,
    );
  }
}

class _ScopedEpisodeDownloadIcon extends StatelessWidget {
  final bool Function(DownloadItem) matcher;
  final VoidCallback onStartTap;

  const _ScopedEpisodeDownloadIcon({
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
            return Semantics(
              button: true,
              label: 'Episode downloaded',
              child: DetailPressable(
                scaleDown: 0.92,
                onTap: () => CustomToast.show(
                  context,
                  'Already Downloaded',
                  type: ToastType.success,
                ),
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: AppColors.success.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppColors.success.withValues(alpha: 0.4),
                      width: 1.1,
                    ),
                  ),
                  child: const Icon(
                    Icons.check_circle_rounded,
                    color: AppColors.success,
                    size: 20,
                  ),
                ),
              ),
            );
          }

          if (isActive) {
            final isConverting = match.status == DownloadStatus.converting;
            final pctText = (progress * 100).toStringAsFixed(0);
            final accent = isPaused ? AppColors.warning : AppColors.primary;

            return Semantics(
              button: true,
              label: isPaused ? 'Resume download' : 'Pause download',
              child: DetailPressable(
                scaleDown: 0.92,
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
                child: SizedBox(
                  width: 42,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 34,
                        height: 34,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            SizedBox(
                              width: 32,
                              height: 32,
                              child: CircularProgressIndicator(
                                value: match.status == DownloadStatus.pending
                                    ? null
                                    : progress,
                                strokeWidth: 2.3,
                                color: accent,
                                backgroundColor:
                                    Colors.white.withValues(alpha: 0.08),
                              ),
                            ),
                            Icon(
                              (match.is10Gbps || isConverting)
                                  ? Icons.arrow_downward_rounded
                                  : (isPaused
                                      ? Icons.play_arrow_rounded
                                      : Icons.pause_rounded),
                              color: accent,
                              size: 15,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isConverting ? 'Mux' : '$pctText%',
                        style: DetailsStyles.episodeQualityPill.copyWith(
                          color: accent,
                          fontSize: 9,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          return Semantics(
            button: true,
            label: 'Download episode',
            child: DetailPressable(
              scaleDown: 0.92,
              onTap: onStartTap,
              child: Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.rimMedium,
                    width: 1,
                  ),
                ),
                child: const Icon(
                  Icons.download_rounded,
                  color: AppColors.textPrimary,
                  size: 20,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

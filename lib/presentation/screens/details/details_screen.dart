import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shimmer/shimmer.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../core/services/deep_link_service.dart';
import '../../../core/utils/responsive.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../data/local/download_manager.dart';
import '../../../domain/models/content_detail.dart';
import '../../../services/extraction/movie_site_scraper_service.dart';
import '../../../services/extraction/series_vcloud_repository.dart';
import '../../../services/extraction/site_post_extractor.dart';
import '../../../services/vcloud_extractor.dart';
import '../../providers/batch_zip_modal_provider.dart';
import '../../providers/detail_provider.dart';
import '../../providers/download_modal_provider.dart';
import '../../providers/manifest_provider.dart';
import '../../providers/watch_history_provider.dart';
import '../../widgets/custom_app_bar.dart';
import '../../widgets/quality_selector_sheet.dart';
import '../video_player/video_player_screen.dart';
import 'details_action_section.dart';
import 'details_episodes_sliver.dart';
import 'details_hero_header.dart';
import 'details_more_like_this.dart';
import 'details_reviews_share.dart';
import 'details_styles.dart';
import 'details_synopsis_cast.dart';

class DetailsScreen extends ConsumerStatefulWidget {
  final int tmdbId;
  final String mediaType;

  const DetailsScreen({
    super.key,
    required this.tmdbId,
    required this.mediaType,
  });

  @override
  ConsumerState<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends ConsumerState<DetailsScreen> {
  final GlobalKey<DetailsHeroBackdropState> _heroKey =
      GlobalKey<DetailsHeroBackdropState>();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _episodeSearchController =
      TextEditingController();
  final ValueNotifier<String> _episodeSearchNotifier = ValueNotifier<String>('');
  final ValueNotifier<bool> _isHeroOffscreen = ValueNotifier<bool>(false);

  int _selectedSeason = 1;
  int _tabIndex = 0;
  bool _didInitSeasonFromHistory = false;
  String? _crawledKey;
  Timer? _deferredCrawlTimer;

  DetailParams get _detailParams =>
      DetailParams(tmdbId: widget.tmdbId, mediaType: widget.mediaType);

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final offscreen = _scrollController.offset > 380.0;
    if (_isHeroOffscreen.value != offscreen) {
      _isHeroOffscreen.value = offscreen;
    }
  }

  /// Lazily schedules multi-season V-Cloud link crawling AFTER route entrance
  /// transition settles (~450ms) so page opening stays locked at 60/120 FPS.
  void _scheduleSeriesCrawlIfNeeded(ContentDetail content) {
    final key = '${content.id}_${content.mediaType}';
    if (_crawledKey == key || !content.isTv) return;
    _crawledKey = key;

    // Seed initial season from watch history once if available
    if (!_didInitSeasonFromHistory) {
      _didInitSeasonFromHistory = true;
      final history = ref.read(watchHistoryProvider);
      for (final h in history) {
        if (h.normalizedMediaType == 'tv' &&
            (h.tmdbId == widget.tmdbId || h.tmdbId == content.id) &&
            !h.isFinished &&
            h.season != null &&
            content.seasonNumbers.contains(h.season)) {
          _selectedSeason = h.season!;
          break;
        }
      }
    }

    _deferredCrawlTimer?.cancel();
    _deferredCrawlTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final postUrl = content.postUrl ??
          MovieSiteScraperService.instance.getPostUrl(content.id) ??
          MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
          '';
      if (postUrl.isNotEmpty) {
        SeriesVcloudRepository.instance
            .crawlAllSeasonsVcloud(
          postUrl: postUrl,
          prioritySeason: _selectedSeason,
          posterUrl: content.posterUrl,
        )
            .catchError((Object _) {});
      } else {
        SitePostExtractor.instance
            .findPostUrl(
          title: content.title,
          tmdbId: widget.tmdbId,
          year: content.releaseYear,
          imdbId: content.imdbId,
        )
            .then((pUrl) {
          if (!mounted || pUrl == null || pUrl.isEmpty) return;
          MovieSiteScraperService.instance.setPostUrl(content.id, pUrl);
          MovieSiteScraperService.instance.setPostUrl(widget.tmdbId, pUrl);
          SeriesVcloudRepository.instance
              .crawlAllSeasonsVcloud(
            postUrl: pUrl,
            prioritySeason: _selectedSeason,
            posterUrl: content.posterUrl,
          )
              .catchError((Object _) {});
        });
      }
    });
  }

  @override
  void dispose() {
    _deferredCrawlTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _episodeSearchController.dispose();
    _episodeSearchNotifier.dispose();
    _isHeroOffscreen.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final detailAsync = ref.watch(detailProvider(_detailParams));

    return detailAsync.when(
      loading: _buildLoadingScreen,
      error: (e, _) => _buildErrorScreen(e.toString()),
      data: (content) {
        if (content == null) return _buildErrorScreen('Content not found');
        _scheduleSeriesCrawlIfNeeded(content);
        return _buildDetailPage(content);
      },
    );
  }

  Widget _buildDetailPage(ContentDetail content) {
    final r = Responsive(context);
    final hPad = r.w(16).clamp(14.0, 24.0);
    final heroHeight = r.h(440).clamp(340.0, 520.0);
    final manifestMatch = ref.watch(
      localManifestMapProvider.select(
        (m) => m[widget.tmdbId.toString()] ?? m[content.id.toString()],
      ),
    );
    final techSpecs = resolveContentTechSpecs(
      routeTmdbId: widget.tmdbId,
      content: content,
      manifestItem: manifestMatch,
    );

    return Scaffold(
      backgroundColor: AppColors.background,
      body: CustomAppBar(
        extendBehindAppBar: true,
        showBackButton: true,
        child: CustomScrollView(
          controller: _scrollController,
          physics: const ClampingScrollPhysics(),
          cacheExtent: 550,
          slivers: [
            // ─── Edge-to-Edge Cinema Hero + Header Metadata ───
            SliverToBoxAdapter(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  RepaintBoundary(
                    child: DetailsHeroBackdrop(
                      key: _heroKey,
                      content: content,
                      isOffscreenListenable: _isHeroOffscreen,
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.only(
                      top: heroHeight - 108.0,
                      left: hPad,
                      right: hPad,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        RepaintBoundary(
                          child: DetailsHeaderMetadata(
                            content: content,
                            techSpecs: techSpecs,
                          ),
                        ),
                        const SizedBox(height: 18),

                        // High-Clarity Action Hierarchy (Play/Resume, Download, Quick Actions)
                        DetailsActionSection(
                          routeTmdbId: widget.tmdbId,
                          routeMediaType: widget.mediaType,
                          content: content,
                          selectedSeason: _selectedSeason,
                          qualityHint: techSpecs.qualityBadge,
                          onPlay: ({season, episode}) =>
                              _handlePrimaryPlayTap(
                            content,
                            season: season,
                            episode: episode,
                          ),
                          onDownloadSingle: ({episodeNumber}) =>
                              _handleSingleDownloadFromHeader(
                            content,
                            episodeNumber: episodeNumber ?? 0,
                          ),
                          onOpenBatchZip: () => _openBatchZipModal(content),
                          onShare: () => _handleQuickShare(content),
                          onWatchTrailer: () => _handleTrailerAction(content),
                        ),

                        // Expandable Synopsis & Tagline
                        if ((content.overview != null &&
                                content.overview!.trim().isNotEmpty) ||
                            (content.tagline != null &&
                                content.tagline!.trim().isNotEmpty)) ...[
                          const SizedBox(height: 20),
                          DetailsSynopsisSection(
                            tagline: content.tagline,
                            overview: content.overview,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // ─── Cast Horizontal Rail ───
            if (content.castMembers.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: 24),
                  child: DetailsCastSection(
                    cast: content.castMembers,
                    horizontalPadding: hPad,
                  ),
                ),
              ),

            // ─── Unified Tab Bar (Episodes / More Like This / Reviews / Share) ───
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(hPad, 26, hPad, 16),
                child: _buildTabHeaderRow(content),
              ),
            ),

            // ─── Virtualized Active Tab Slivers ───
            ..._buildActiveTabSlivers(content, hPad),

            // ─── Series Bottom "More Like This" Rail (when viewing Episodes tab) ───
            if (content.isTv && _tabIndex == 0)
              SliverToBoxAdapter(
                child: DetailsMoreLikeThisRail(
                  params: _detailParams,
                  horizontalPadding: hPad,
                ),
              ),

            const SliverToBoxAdapter(
              child: SizedBox(height: 112),
            ),
          ],
        ),
      ),
    );
  }

  // ─── Tab Navigation Bar ────────────────────────────────────────────────────

  Widget _buildTabHeaderRow(ContentDetail content) {
    final tabs = content.isTv
        ? const ['Episodes', 'More Like This', 'Reviews', 'Share']
        : const ['More Like This', 'Reviews', 'Share'];

    final safeIndex = _tabIndex.clamp(0, tabs.length - 1);

    return RepaintBoundary(
      child: Container(
        decoration: const BoxDecoration(
          border: Border(
            bottom: BorderSide(color: AppColors.divider, width: 1),
          ),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const ClampingScrollPhysics(),
          child: Row(
            children: [
              for (int i = 0; i < tabs.length; i++) ...[
                if (i > 0) const SizedBox(width: 22),
                _buildTabChip(tabs[i], i, isSelected: safeIndex == i),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTabChip(String label, int index, {required bool isSelected}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (_tabIndex != index) {
          HapticFeedback.selectionClick();
          setState(() => _tabIndex = index);
        }
      },
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: DetailsStyles.sectionTitle.copyWith(
                fontSize: 15.5,
                fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                color:
                    isSelected ? AppColors.textPrimary : AppColors.textMuted,
              ),
            ),
            const SizedBox(height: 9),
            AnimatedContainer(
              duration: AppMotion.fast,
              curve: AppMotion.easeOut,
              height: 2.8,
              width: isSelected ? (label.length * 6.8).clamp(28.0, 96.0) : 0.0,
              decoration: BoxDecoration(
                color: isSelected ? AppColors.primary : Colors.transparent,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(999),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildActiveTabSlivers(ContentDetail content, double hPad) {
    if (content.isTv) {
      switch (_tabIndex) {
        case 0:
          return _buildEpisodesSlivers(content, hPad);
        case 1:
          return buildMoreLikeThisSlivers(
            context: context,
            ref: ref,
            params: _detailParams,
            horizontalPadding: hPad,
            emptyBuilder: _buildEmptyTab,
          );
        case 2:
          return buildReviewsSlivers(
            ref: ref,
            params: _detailParams,
            horizontalPadding: hPad,
            emptyBuilder: _buildEmptyTab,
          );
        default:
          return [
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              sliver: SliverToBoxAdapter(
                child: DetailsShareTabCard(
                  content: content,
                  shareYear: _getShareYear(content),
                ),
              ),
            ),
          ];
      }
    } else {
      switch (_tabIndex) {
        case 0:
          return buildMoreLikeThisSlivers(
            context: context,
            ref: ref,
            params: _detailParams,
            horizontalPadding: hPad,
            emptyBuilder: _buildEmptyTab,
          );
        case 1:
          return buildReviewsSlivers(
            ref: ref,
            params: _detailParams,
            horizontalPadding: hPad,
            emptyBuilder: _buildEmptyTab,
          );
        default:
          return [
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              sliver: SliverToBoxAdapter(
                child: DetailsShareTabCard(
                  content: content,
                  shareYear: _getShareYear(content),
                ),
              ),
            ),
          ];
      }
    }
  }

  // ─── Virtualized Episodes Slivers ──────────────────────────────────────────

  List<Widget> _buildEpisodesSlivers(ContentDetail content, double hPad) {
    final postUrl = content.postUrl ??
        MovieSiteScraperService.instance.getPostUrl(content.id) ??
        MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
        '';
    final epParams = NextdriveEpisodeParams(
      tmdbId: content.id,
      title: content.title,
      seasonNumber: _selectedSeason,
      postUrl: postUrl,
      posterUrl: content.posterUrl,
    );
    final nextdriveAsync = ref.watch(nextdriveEpisodesProvider(epParams));
    final tmdbMetaMap = ref
            .watch(
              seasonEpisodeMetaProvider(
                (tmdbId: content.id, seasonNumber: _selectedSeason),
              ),
            )
            .valueOrNull ??
        const <int, TmdbEpisode>{};

    final totalCount = nextdriveAsync.valueOrNull?.length;

    final slivers = <Widget>[
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: hPad),
        sliver: SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: ValueListenableBuilder<String>(
              valueListenable: _episodeSearchNotifier,
              builder: (context, query, _) {
                return DetailsSeasonHeaderControls(
                  content: content,
                  selectedSeason: _selectedSeason,
                  onSeasonSelected: (season) {
                    setState(() => _selectedSeason = season);
                  },
                  searchController: _episodeSearchController,
                  searchQuery: query,
                  onSearchChanged: (v) => _episodeSearchNotifier.value = v,
                  onClearSearch: () {
                    _episodeSearchController.clear();
                    _episodeSearchNotifier.value = '';
                  },
                  episodeCount: totalCount,
                );
              },
            ),
          ),
        ),
      ),
    ];

    nextdriveAsync.when(
      data: (nextdriveEps) {
        if (nextdriveEps.isEmpty) {
          slivers.add(
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              sliver: SliverToBoxAdapter(
                child: _buildEmptyTab(
                  Icons.tv_off_rounded,
                  'No episodes available for Season $_selectedSeason',
                  onRetry: () =>
                      ref.invalidate(nextdriveEpisodesProvider(epParams)),
                ),
              ),
            ),
          );
          return;
        }

        slivers.add(
          ValueListenableBuilder<String>(
            valueListenable: _episodeSearchNotifier,
            builder: (context, query, _) {
              final q = query.trim().toLowerCase();
              final filtered = q.isEmpty
                  ? nextdriveEps
                  : nextdriveEps
                      .where((ep) => ep.title.toLowerCase().contains(q))
                      .toList();

              if (filtered.isEmpty) {
                return SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: hPad),
                  sliver: SliverToBoxAdapter(
                    child: _buildEmptyTab(
                      Icons.search_off_rounded,
                      'No episodes match "$query"',
                    ),
                  ),
                );
              }

              return SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                sliver: SliverList.builder(
                  itemCount: filtered.length,
                  addAutomaticKeepAlives: false,
                  itemBuilder: (context, index) {
                    final ep = filtered[index];
                    final epNum = ep.episodeNumber ?? ep.index;
                    return DetailsEpisodeCard(
                      routeTmdbId: widget.tmdbId,
                      content: content,
                      seasonNumber: _selectedSeason,
                      postUrl: postUrl,
                      episode: ep,
                      tmdbMeta: tmdbMetaMap[epNum],
                      onPlay: () => _handleNextdrivePlay(ep, content),
                      onDownload: () => _startDownload(
                        epNum,
                        content,
                        episodeRuntime:
                            tmdbMetaMap[epNum]?.runtime ?? content.runtime,
                        nextdriveVcloudUrl: ep.vcloudUrl,
                        nextdriveAltUrls: ep.alternativeUrls,
                        episode: ep,
                      ),
                    );
                  },
                ),
              );
            },
          ),
        );
      },
      loading: () {
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            sliver: SliverToBoxAdapter(
              child: _buildEpisodesLoadingPlaceholder(),
            ),
          ),
        );
      },
      error: (_, __) {
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            sliver: SliverToBoxAdapter(
              child: _buildEmptyTab(
                Icons.error_outline_rounded,
                'Could not load episodes for Season $_selectedSeason',
                onRetry: () =>
                    ref.invalidate(nextdriveEpisodesProvider(epParams)),
              ),
            ),
          ),
        );
      },
    );

    return slivers;
  }

  Widget _buildEpisodesLoadingPlaceholder() {
    return RepaintBoundary(
      child: Column(
        children: List.generate(
          3,
          (i) => Container(
            height: 96,
            margin: const EdgeInsets.only(bottom: 11),
            padding: const EdgeInsets.all(8.5),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppColors.rimSubtle),
            ),
            child: Row(
              children: [
                Container(
                  width: 140,
                  height: 79,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        height: 14,
                        width: 130,
                        decoration: BoxDecoration(
                          color: AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        height: 11,
                        width: 80,
                        decoration: BoxDecoration(
                          color: AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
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

  // ─── Action Handlers (Play, Resume, Download, Share, Trailer) ──────────────

  void _handlePrimaryPlayTap(
    ContentDetail content, {
    int? season,
    int? episode,
  }) {
    if (content.isTv) {
      final targetSeason = season ?? _selectedSeason;
      final targetEp = episode ?? 1;
      // Fast-path: if episodes for targetSeason are already loaded, dispatch via
      // _handleNextdrivePlay so pre-resolved streams & resolution maps pass in 0ms!
      final postUrl = content.postUrl ??
          MovieSiteScraperService.instance.getPostUrl(content.id) ??
          MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
          '';
      final epParams = NextdriveEpisodeParams(
        tmdbId: content.id,
        title: content.title,
        seasonNumber: targetSeason,
        postUrl: postUrl,
        posterUrl: content.posterUrl,
      );
      final loadedEps = ref.read(nextdriveEpisodesProvider(epParams)).valueOrNull;
      if (loadedEps != null && loadedEps.isNotEmpty) {
        final matched = loadedEps
            .where((e) => (e.episodeNumber ?? e.index) == targetEp)
            .firstOrNull;
        if (matched != null) {
          if (_selectedSeason != targetSeason) {
            setState(() => _selectedSeason = targetSeason);
          }
          _handleNextdrivePlay(matched, content, overrideSeason: targetSeason);
          return;
        }
      }
      _handlePlay(season: targetSeason, episode: targetEp);
      return;
    }

    _handlePlay();
  }

  void _handleSingleDownloadFromHeader(
    ContentDetail content, {
    required int episodeNumber,
  }) {
    if (content.isMovie) {
      _startDownload(0, content);
      return;
    }

    final postUrl = content.postUrl ??
        MovieSiteScraperService.instance.getPostUrl(content.id) ??
        MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
        '';
    final epParams = NextdriveEpisodeParams(
      tmdbId: content.id,
      title: content.title,
      seasonNumber: _selectedSeason,
      postUrl: postUrl,
      posterUrl: content.posterUrl,
    );
    final loadedEps = ref.read(nextdriveEpisodesProvider(epParams)).valueOrNull;
    final matched = loadedEps
        ?.where((e) => (e.episodeNumber ?? e.index) == episodeNumber)
        .firstOrNull;

    _startDownload(
      episodeNumber > 0 ? episodeNumber : 1,
      content,
      episodeRuntime: content.runtime,
      nextdriveVcloudUrl: matched?.vcloudUrl,
      nextdriveAltUrls: matched?.alternativeUrls,
      episode: matched,
    );
  }

  void _openBatchZipModal(ContentDetail content) {
    final postUrl = content.postUrl ??
        MovieSiteScraperService.instance.getPostUrl(content.id) ??
        MovieSiteScraperService.instance.getPostUrl(widget.tmdbId);
    ref.read(batchZipModalProvider.notifier).state = BatchZipModalState(
      isOpen: true,
      content: content,
      seasonNumber: _selectedSeason,
      postUrl: postUrl,
    );
  }

  Future<void> _handleTrailerAction(ContentDetail content) async {
    if (_scrollController.hasClients && _scrollController.offset > 60) {
      await _scrollController.animateTo(
        0,
        duration: AppMotion.medium,
        curve: AppMotion.easeOut,
      );
    }
    final handledInline =
        _heroKey.currentState?.unmuteOrActivateTrailer() ?? false;
    if (!handledInline &&
        content.trailerUrl != null &&
        content.trailerUrl!.isNotEmpty) {
      final uri = Uri.tryParse(content.trailerUrl!);
      if (uri != null && await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    }
  }

  void _handleQuickShare(ContentDetail content) {
    HapticFeedback.lightImpact();
    final mediaType = content.isTv ? 'tv' : 'movie';
    final shareLink = DeepLinkService.buildShareLink(mediaType, content.id);
    final year = _getShareYear(content);
    final typeLabel = content.isTv ? 'Season' : 'Movie';
    final yearSuffix = year != null ? ' ($year)' : '';
    SharePlus.instance.share(
      ShareParams(text: '${content.title}$yearSuffix\n$typeLabel\n$shareLink'),
    );
  }

  String? _getShareYear(ContentDetail content) {
    if (content.isMovie) {
      return content.releaseYear?.toString();
    }
    if (content.tmdbSeasons != null && content.tmdbSeasons!.isNotEmpty) {
      final sortedSeasons = content.tmdbSeasons!
          .where(
            (s) =>
                s.seasonNumber > 0 &&
                s.airDate != null &&
                s.airDate!.length >= 4,
          )
          .toList()
        ..sort((a, b) => b.seasonNumber.compareTo(a.seasonNumber));
      if (sortedSeasons.isNotEmpty) {
        return sortedSeasons.first.airDate!.substring(0, 4);
      }
    }
    return content.releaseYear?.toString();
  }

  /// Handles online streaming for Nextdrive episode with strict policy:
  /// Prioritize FSLv2 > FSL (STRICTLY NO 10Gbps link).
  Future<void> _handleNextdrivePlay(
    NextdriveEpisode episode,
    ContentDetail content, {
    int? overrideSeason,
  }) async {
    HapticFeedback.lightImpact();
    _heroKey.currentState?.pauseTrailer();

    final activeSeason = overrideSeason ?? _selectedSeason;
    final displayTitle = '${content.title} — ${episode.title}';
    final backdropImageUrl =
        content.backdropUrl != null && content.backdropUrl!.isNotEmpty
            ? (content.backdropUrl!.startsWith('/')
                ? 'https://image.tmdb.org/t/p/w1280${content.backdropUrl}'
                : content.backdropUrl!)
            : content.posterUrl;

    await Navigator.of(context, rootNavigator: true).push(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 180),
        reverseTransitionDuration: const Duration(milliseconds: 150),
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
        pageBuilder: (_, __, ___) => VideoPlayerScreen(
          url: '',
          title: displayTitle,
          tmdbId: widget.tmdbId,
          mediaType: widget.mediaType,
          year: content.releaseYear,
          imdbId: content.imdbId,
          seasons: content.seasonNumbers,
          season: activeSeason,
          episode: episode.episodeNumber ?? episode.index,
          posterUrl: episode.thumbnailUrl ?? content.posterUrl,
          backdropUrl: backdropImageUrl,
          logoUrl: content.logoUrl ?? content.tmdbLogoUrl,
          description: content.overview,
          streamResolver: () async {
            if (episode.preResolvedStream?.canStreamOnline == true &&
                episode.preResolvedStream?.onlineStreamUrl != null) {
              debugPrint(
                '[Play] Using pre-resolved 720p direct link for Ep ${episode.episodeNumber ?? episode.index}',
              );
              return episode.preResolvedStream!.onlineStreamUrl!;
            }

            var postUrl = content.postUrl ??
                MovieSiteScraperService.instance.getPostUrl(content.id) ??
                MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
                '';
            if (postUrl.isEmpty) {
              postUrl = await SitePostExtractor.instance.findPostUrl(
                    title: content.title,
                    tmdbId: widget.tmdbId,
                    year: content.releaseYear,
                    imdbId: content.imdbId,
                  ) ??
                  '';
            }
            final epNum = episode.episodeNumber ?? episode.index;

            if (postUrl.isNotEmpty) {
              final vStream =
                  await SeriesVcloudRepository.instance.resolvePlaybackStream(
                postKey: postUrl,
                seasonNumber: activeSeason,
                episodeNumber: epNum,
                preferredQuality: '720p',
              );
              if (vStream != null && vStream.isNotEmpty) {
                return vStream;
              }
            }

            final res = await SitePostExtractor.instance.resolveVcloudStream(
              episode.vcloudUrl,
              alternativeUrls: episode.alternativeUrls,
            );
            episode.preResolvedStream = res;
            if (res.fileSize != null && res.fileSize!.isNotEmpty) {
              episode.exactSize = res.fileSize;
            }
            if (res.canStreamOnline && res.onlineStreamUrl != null) {
              return res.onlineStreamUrl!;
            }

            // Fallback: check companion buttons (G-Direct, etc.)
            try {
              if (postUrl.isEmpty) {
                postUrl = await SitePostExtractor.instance.findPostUrl(
                      title: content.title,
                      tmdbId: widget.tmdbId,
                      year: content.releaseYear,
                      imdbId: content.imdbId,
                    ) ??
                    '';
              }
              if (postUrl.isNotEmpty) {
                final buttons = await SitePostExtractor.instance
                    .extractPostButtons(postUrl);
                final altButtons = buttons
                    .where(
                      (b) =>
                          b.seasonNumber == activeSeason &&
                          !b.isBatchZip &&
                          b.href != episode.vcloudUrl,
                    )
                    .toList();
                for (final btn in altButtons) {
                  final altEps = await SitePostExtractor.instance
                      .extractNextdriveEpisodes(btn.href);
                  final matched = altEps
                      .where((e) => (e.episodeNumber ?? e.index) == epNum)
                      .firstOrNull;
                  if (matched != null) {
                    final altRes =
                        await SitePostExtractor.instance.resolveVcloudStream(
                      matched.vcloudUrl,
                      alternativeUrls: matched.alternativeUrls,
                    );
                    if (altRes.canStreamOnline &&
                        altRes.onlineStreamUrl != null) {
                      return altRes.onlineStreamUrl!;
                    }
                  }
                }
              }
            } catch (_) {}

            return null;
          },
          initialResolutionMap: {
            '720p': episode.vcloudUrl,
            if (episode.otherResolutions != null) ...episode.otherResolutions!,
          },
          resolutionMapResolver: () async {
            final epNum = episode.episodeNumber ?? episode.index;
            var postUrl = content.postUrl ??
                MovieSiteScraperService.instance.getPostUrl(content.id) ??
                MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
                '';
            if (postUrl.isNotEmpty) {
              final vEp = SeriesVcloudRepository.instance
                  .getEpisode(postUrl, activeSeason, epNum);
              if (vEp != null && vEp.vcloudUrls.isNotEmpty) {
                return Map<String, String>.from(vEp.vcloudUrls);
              }
            }
            if (episode.otherResolutions != null &&
                episode.otherResolutions!.isNotEmpty) {
              return {'720p': episode.vcloudUrl, ...episode.otherResolutions!};
            }
            try {
              final dbMap =
                  await VcloudExtractorService().fetchResolutionLinksMap(
                tmdbId: widget.tmdbId,
                mediaType: 'tv',
                title: content.title,
                season: activeSeason,
                episode: epNum,
              );
              if (dbMap.isNotEmpty) return dbMap;
            } catch (_) {}

            try {
              if (postUrl.isEmpty) {
                postUrl = await SitePostExtractor.instance.findPostUrl(
                      title: content.title,
                      tmdbId: widget.tmdbId,
                      year: content.releaseYear,
                      imdbId: content.imdbId,
                    ) ??
                    '';
              }
              if (postUrl.isNotEmpty) {
                final res = await SitePostExtractor.instance
                    .getAvailableResolutionsForContent(
                  postUrl: postUrl,
                  isMovie: false,
                  seasonNumber: activeSeason,
                  episodeNumber: epNum,
                );
                if (res.isNotEmpty) return res;
              }
            } catch (_) {}
            return {'720p': episode.vcloudUrl};
          },
        ),
      ),
    );
  }

  // ─── Download Resolution & Extraction Logic ────────────────────────────────

  void _startDownload(
    int episodeNumber,
    ContentDetail content, {
    int? episodeRuntime,
    String? nextdriveVcloudUrl,
    List<String>? nextdriveAltUrls,
    NextdriveEpisode? episode,
  }) async {
    HapticFeedback.mediumImpact();
    if (!mounted) return;

    final actualRuntime = episodeRuntime ?? content.runtime;
    final postUrl = content.postUrl ??
        MovieSiteScraperService.instance.getPostUrl(content.id) ??
        MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
        '';
    final targetSeason = content.isMovie ? 1 : _selectedSeason;
    final targetEpNum = (episodeNumber > 0)
        ? episodeNumber
        : (episode?.episodeNumber ?? episode?.index ?? 1);

    SeriesVcloudEpisode? vcloudEp;
    if (content.isTv && postUrl.isNotEmpty) {
      vcloudEp = SeriesVcloudRepository.instance
          .getEpisode(postUrl, targetSeason, targetEpNum);
    }

    final Map<String, String> resMap = {};
    final Map<String, String> initialSizes = {};

    if (vcloudEp != null && vcloudEp.hasAnyVcloudUrl) {
      resMap.addAll(vcloudEp.vcloudUrls);
      initialSizes.addAll(vcloudEp.exactSizes);
    } else if (episode != null) {
      if (episode.vcloudUrl.isNotEmpty) {
        resMap['720p'] = episode.vcloudUrl;
      }
      if (episode.exactSize != null && episode.exactSize!.isNotEmpty) {
        initialSizes['720p'] = episode.exactSize!;
      }
      if (episode.otherResolutions != null) {
        resMap.addAll(episode.otherResolutions!);
      }
      if (episode.otherResolutionSizes != null) {
        initialSizes.addAll(episode.otherResolutionSizes!);
      }
    } else if (nextdriveVcloudUrl != null && nextdriveVcloudUrl.isNotEmpty) {
      resMap['720p'] = nextdriveVcloudUrl;
    }

    final hasDirectSeed = resMap.isNotEmpty;

    showQualitySelectorSheet(
      context: context,
      ref: ref,
      m3u8Url: '',
      title: content.title,
      isLoading: !hasDirectSeed,
      season: content.isMovie ? null : _selectedSeason,
      episode: content.isMovie ? null : targetEpNum,
      isMovie: content.isMovie,
      fallbackQuality: content.result,
      fallbackLanguage: content.language,
      runtime: actualRuntime,
    );

    if (hasDirectSeed) {
      final sortedRes = resMap.keys.toList()
        ..sort((a, b) {
          final aNum = int.tryParse(a.replaceAll(RegExp(r'\D'), '')) ?? 0;
          final bNum = int.tryParse(b.replaceAll(RegExp(r'\D'), '')) ?? 0;
          return bNum.compareTo(aNum);
        });

      ref.read(downloadModalProvider.notifier).update(
            (state) => state.copyWith(
              isLoading: false,
              availableResolutions: sortedRes,
              resolutionUrls: resMap,
              resolutionSizes: initialSizes,
              onSelectResolution: (chosenRes) => _executeDownloadResolution(
                chosenRes: chosenRes,
                content: content,
                episodeNumber: targetEpNum,
                actualRuntime: actualRuntime,
                nextdriveVcloudUrl: nextdriveVcloudUrl,
                nextdriveAltUrls: nextdriveAltUrls,
                episode: episode,
              ),
            ),
          );

      for (final entry in resMap.entries) {
        if (!initialSizes.containsKey(entry.key)) {
          SitePostExtractor.instance
              .extractExactFileSizeFromVcloud(entry.value)
              .then((sz) {
            if (sz != null && sz.isNotEmpty && mounted) {
              final cur = Map<String, String>.from(
                ref.read(downloadModalProvider).resolutionSizes ?? {},
              );
              cur[entry.key] = sz;
              if (episode != null) {
                if (entry.key == '720p') episode.exactSize = sz;
                episode.otherResolutionSizes ??= {};
                episode.otherResolutionSizes![entry.key] = sz;
              }
              if (vcloudEp != null) {
                vcloudEp.exactSizes[entry.key] = sz;
              }
              ref.read(downloadModalProvider.notifier).update(
                    (s) => s.copyWith(resolutionSizes: cur),
                  );
            }
          });
        }
      }

      if (content.isTv &&
          (!resMap.containsKey('1080p') || !resMap.containsKey('480p'))) {
        _asyncFetchOtherResolutions(
          content: content,
          seasonNumber: _selectedSeason,
          episodeNumber: targetEpNum,
          actualRuntime: actualRuntime,
          nextdriveVcloudUrl: nextdriveVcloudUrl,
          nextdriveAltUrls: nextdriveAltUrls,
          targetEpisode: episode,
        );
      }
      return;
    }

    try {
      final dbMap = await VcloudExtractorService()
          .fetchResolutionLinksMap(
            tmdbId: widget.tmdbId,
            mediaType: widget.mediaType,
            title: content.title,
            season: content.isMovie ? null : _selectedSeason,
            episode: content.isMovie ? null : episodeNumber,
          )
          .timeout(const Duration(seconds: 2), onTimeout: () => {});
      if (dbMap.isNotEmpty) {
        resMap.addAll(dbMap);
      }
    } catch (e) {
      debugPrint('[Download] Error fetching VCloud resolution map: $e');
    }

    if (resMap.isEmpty) {
      try {
        var resolvedPostUrl = content.postUrl ??
            MovieSiteScraperService.instance.getPostUrl(content.id) ??
            MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
            '';
        if (resolvedPostUrl.isEmpty) {
          resolvedPostUrl = await SitePostExtractor.instance.findPostUrl(
                title: content.title,
                tmdbId: widget.tmdbId,
                year: content.releaseYear,
                imdbId: content.imdbId,
              ) ??
              '';
        }
        if (resolvedPostUrl.isNotEmpty) {
          final fetched = await SitePostExtractor.instance
              .getAvailableResolutionsForContent(
            postUrl: resolvedPostUrl,
            isMovie: content.isMovie,
            seasonNumber: content.isMovie ? null : _selectedSeason,
            episodeNumber: content.isMovie ? null : episodeNumber,
          );
          if (fetched.isNotEmpty) {
            resMap.addAll(fetched);
          }
        }
      } catch (e) {
        debugPrint('[Download] Error getting resolutions: $e');
      }
    }

    if (!mounted) return;

    if (resMap.isEmpty) {
      debugPrint('[Download] No download sources found.');
      ref.read(downloadModalProvider.notifier).state =
          const DownloadModalState();
      _showToastError('No download sources found.');
      return;
    }

    final sortedRes = resMap.keys.toList()
      ..sort((a, b) {
        final aNum = int.tryParse(a.replaceAll(RegExp(r'\D'), '')) ?? 0;
        final bNum = int.tryParse(b.replaceAll(RegExp(r'\D'), '')) ?? 0;
        return bNum.compareTo(aNum);
      });

    ref.read(downloadModalProvider.notifier).update(
          (state) => state.copyWith(
            isLoading: false,
            availableResolutions: sortedRes,
            resolutionUrls: resMap,
            resolutionSizes: const {},
            onSelectResolution: (chosenRes) => _executeDownloadResolution(
              chosenRes: chosenRes,
              content: content,
              episodeNumber: targetEpNum,
              actualRuntime: actualRuntime,
              nextdriveVcloudUrl: nextdriveVcloudUrl,
              nextdriveAltUrls: nextdriveAltUrls,
              episode: episode,
            ),
          ),
        );

    for (final entry in resMap.entries) {
      SitePostExtractor.instance
          .extractExactFileSizeFromVcloud(entry.value)
          .then((exactSize) {
        if (exactSize != null && exactSize.isNotEmpty && mounted) {
          final cur = Map<String, String>.from(
            ref.read(downloadModalProvider).resolutionSizes ?? {},
          );
          cur[entry.key] = exactSize;
          ref.read(downloadModalProvider.notifier).update(
                (s) => s.copyWith(resolutionSizes: cur),
              );
        }
      });
    }
  }

  void _asyncFetchOtherResolutions({
    required ContentDetail content,
    required int seasonNumber,
    required int episodeNumber,
    int? actualRuntime,
    String? nextdriveVcloudUrl,
    List<String>? nextdriveAltUrls,
    NextdriveEpisode? targetEpisode,
  }) async {
    try {
      var postUrl = content.postUrl ??
          MovieSiteScraperService.instance.getPostUrl(content.id) ??
          MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
          '';
      if (postUrl.isEmpty) {
        postUrl = await SitePostExtractor.instance.findPostUrl(
              title: content.title,
              tmdbId: widget.tmdbId,
              year: content.releaseYear,
              imdbId: content.imdbId,
            ) ??
            '';
      }
      if (postUrl.isEmpty) return;

      final otherMap =
          await SitePostExtractor.instance.fetchOtherResolutionsForEpisode(
        postUrl: postUrl,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        currentQuality: '720p',
        targetEpisode: targetEpisode,
      );

      if (otherMap.isNotEmpty && mounted) {
        final curResMap = Map<String, String>.from(
          ref.read(downloadModalProvider).resolutionUrls ?? {},
        )..addAll(otherMap);

        final sortedRes = curResMap.keys.toList()
          ..sort((a, b) {
            final aNum = int.tryParse(a.replaceAll(RegExp(r'\D'), '')) ?? 0;
            final bNum = int.tryParse(b.replaceAll(RegExp(r'\D'), '')) ?? 0;
            return bNum.compareTo(aNum);
          });

        final curSizes = Map<String, String>.from(
          ref.read(downloadModalProvider).resolutionSizes ?? {},
        );
        if (targetEpisode?.otherResolutionSizes != null) {
          curSizes.addAll(targetEpisode!.otherResolutionSizes!);
        }

        ref.read(downloadModalProvider.notifier).update(
              (s) => s.copyWith(
                availableResolutions: sortedRes,
                resolutionUrls: curResMap,
                resolutionSizes: curSizes,
              ),
            );

        for (final entry in otherMap.entries) {
          if (!curSizes.containsKey(entry.key)) {
            SitePostExtractor.instance
                .extractExactFileSizeFromVcloud(entry.value)
                .then((sz) {
              if (sz != null && sz.isNotEmpty && mounted) {
                final updated = Map<String, String>.from(
                  ref.read(downloadModalProvider).resolutionSizes ?? {},
                );
                updated[entry.key] = sz;
                if (targetEpisode != null) {
                  targetEpisode.otherResolutionSizes ??= {};
                  targetEpisode.otherResolutionSizes![entry.key] = sz;
                }
                ref.read(downloadModalProvider.notifier).update(
                      (s) => s.copyWith(resolutionSizes: updated),
                    );
              }
            });
          }
        }
      }
    } catch (e) {
      debugPrint('[Download] Error async fetching other resolutions: $e');
    }
  }

  bool _isDirectMediaUrl(String url) {
    if (url.isEmpty || !url.startsWith('http')) return false;
    final l = url.toLowerCase();
    if (l.contains('vcloud.') ||
        l.contains('v-cloud.') ||
        (l.contains('hubcloud') && l.contains('/drive/')) ||
        (l.contains('download.php') && !l.contains('token=')) ||
        l.contains('nexdrive') ||
        l.contains('nextdrive') ||
        l.contains('vgmlink') ||
        l.contains('gdflix') ||
        l.contains('gdlink') ||
        l.contains('driveleech') ||
        l.contains('driveseed') ||
        l.contains('vegadrive') ||
        l.contains('filebee') ||
        (l.endsWith('.php') && !l.contains('token=')) ||
        l.endsWith('.html')) {
      return false;
    }
    return l.contains('r2.cloudflarestorage.com') ||
        l.contains('r2.dev') ||
        l.contains('fsl') ||
        l.contains('fslv2') ||
        l.contains('fastdl') ||
        l.contains('gpdl') ||
        l.contains('workers.dev') ||
        l.contains('googleusercontent.com') ||
        l.contains('pixeldrain.com/api/file/') ||
        l.contains('pixeldrain.dev/api/file/') ||
        l.contains('token=') ||
        l.contains('.mp4') ||
        l.contains('.mkv') ||
        l.contains('.zip') ||
        l.contains('.m3u8') ||
        l.contains('.webm');
  }

  Future<void> _executeDownloadResolution({
    required String chosenRes,
    required ContentDetail content,
    required int episodeNumber,
    int? actualRuntime,
    String? nextdriveVcloudUrl,
    List<String>? nextdriveAltUrls,
    NextdriveEpisode? episode,
  }) async {
    ref.read(downloadModalProvider.notifier).update(
          (s) => s.copyWith(extractingResolution: chosenRes),
        );

    final modalState = ref.read(downloadModalProvider);
    final targetUrl = modalState.resolutionUrls?[chosenRes] ??
        (chosenRes == '720p'
            ? (episode?.vcloudUrl ?? nextdriveVcloudUrl)
            : null);

    if (targetUrl == null || targetUrl.isEmpty) {
      if (mounted) {
        ref.read(downloadModalProvider.notifier).update(
              (s) => s.copyWith(clearExtractingResolution: true),
            );
        _showToastError('No link available for $chosenRes');
      }
      return;
    }

    String? downloadUrl;
    String providerName = 'V-Cloud';
    String? extractedSize;

    if (chosenRes == '720p' && episode?.preResolvedStream != null) {
      final pre = episode!.preResolvedStream!;
      if (pre.bestDownloadUrl != null &&
          pre.bestDownloadUrl!.isNotEmpty &&
          _isDirectMediaUrl(pre.bestDownloadUrl!)) {
        downloadUrl = pre.bestDownloadUrl;
        extractedSize = pre.fileSize ?? episode.exactSize;
        if (pre.fslv2Url != null && pre.fslv2Url!.isNotEmpty) {
          providerName = 'FSLv2 Server';
        } else if (pre.fslUrl != null && pre.fslUrl!.isNotEmpty) {
          providerName = 'FSL Server';
        } else if (pre.fastDlUrl != null && pre.fastDlUrl!.isNotEmpty) {
          providerName = 'FastDL Server';
        } else if (pre.tenGbpsUrl != null && pre.tenGbpsUrl!.isNotEmpty) {
          providerName = '10Gbps Server';
        } else if (pre.pixeldrainUrl != null && pre.pixeldrainUrl!.isNotEmpty) {
          providerName = 'PixelDrain Server';
        }
      }
    }

    if (downloadUrl == null) {
      try {
        final altUrls =
            (targetUrl == (episode?.vcloudUrl ?? nextdriveVcloudUrl))
                ? (episode?.alternativeUrls ?? nextdriveAltUrls)
                : null;
        final streamRes = await SitePostExtractor.instance.resolveVcloudStream(
          targetUrl,
          alternativeUrls: altUrls,
        );
        extractedSize = streamRes.fileSize;

        if (streamRes.fslv2Url != null &&
            _isDirectMediaUrl(streamRes.fslv2Url!)) {
          downloadUrl = streamRes.fslv2Url;
          providerName = 'FSLv2 Server';
        } else if (streamRes.fslUrl != null &&
            _isDirectMediaUrl(streamRes.fslUrl!)) {
          downloadUrl = streamRes.fslUrl;
          providerName = 'FSL Server';
        } else if (streamRes.fastDlUrl != null &&
            _isDirectMediaUrl(streamRes.fastDlUrl!)) {
          downloadUrl = streamRes.fastDlUrl;
          providerName = 'FastDL Server';
        } else if (streamRes.pixeldrainUrl != null &&
            _isDirectMediaUrl(streamRes.pixeldrainUrl!)) {
          downloadUrl = streamRes.pixeldrainUrl;
          providerName = 'PixelDrain Server';
        } else if (streamRes.tenGbpsUrl != null &&
            _isDirectMediaUrl(streamRes.tenGbpsUrl!)) {
          downloadUrl = streamRes.tenGbpsUrl;
          providerName = '10Gbps Server';
        }
      } catch (e) {
        debugPrint(
          '[Download] Error extracting direct link for $chosenRes: $e',
        );
      }
    }

    if (!mounted) return;

    if (downloadUrl == null || !_isDirectMediaUrl(downloadUrl)) {
      try {
        final servers = await VcloudExtractorService().extractVcloud(targetUrl);
        if (servers.containsKey('Server 2') &&
            _isDirectMediaUrl(servers['Server 2']!)) {
          downloadUrl = servers['Server 2'];
          providerName = 'FSLv2 Server';
        } else if (servers.containsKey('Server 1') &&
            _isDirectMediaUrl(servers['Server 1']!)) {
          downloadUrl = servers['Server 1'];
          providerName = 'FSL Server';
        } else if (servers.containsKey('PixelServer') &&
            _isDirectMediaUrl(servers['PixelServer']!)) {
          downloadUrl = servers['PixelServer'];
          providerName = 'PixelDrain Server';
        } else if (servers.containsKey('Server 3') &&
            servers['Server 3']!.isNotEmpty) {
          final resolved10g = await VcloudExtractorService()
              .resolveHubCloudRedirect(servers['Server 3']!);
          if (resolved10g != null && _isDirectMediaUrl(resolved10g)) {
            downloadUrl = resolved10g;
            providerName = '10Gbps Server';
          }
        }
      } catch (e) {
        debugPrint('[Download] Fallback extractVcloud error: $e');
      }
    }

    if (downloadUrl == null || !_isDirectMediaUrl(downloadUrl)) {
      ref.read(downloadModalProvider.notifier).update(
            (s) => s.copyWith(clearExtractingResolution: true),
          );
      _showToastError('Could not extract download link for $chosenRes.');
      return;
    }

    final exactSize =
        ref.read(downloadModalProvider).resolutionSizes?[chosenRes] ??
            extractedSize;
    final fileSizeBytes = SitePostExtractor.parseBytesFromSizeString(exactSize);

    ref.read(downloadModalProvider.notifier).state = const DownloadModalState();

    if (!mounted) return;
    final downloadTitle = '${content.title} $chosenRes DanieWatch';

    try {
      await DownloadManager.instance.startDownload(
        url: downloadUrl,
        title: downloadTitle,
        season: content.isMovie ? 0 : _selectedSeason,
        episode: content.isMovie ? 0 : episodeNumber,
        posterUrl: content.posterUrl,
        context: context,
        fileExtension: downloadUrl.contains('.zip') ? 'zip' : 'mkv',
        runtime: actualRuntime,
        qualityLabel: chosenRes,
        tmdbId: widget.tmdbId,
        mediaType: widget.mediaType,
        providerName: providerName,
        originalEmbedUrl: targetUrl,
        fileSizeBytes: fileSizeBytes,
      );
      if (mounted) {
        CustomToast.show(
          context,
          'Download started',
          type: ToastType.info,
          icon: Icons.download_done_rounded,
        );
      }
    } catch (e) {
      if (mounted) {
        _showToastError('Failed to start download: $e');
      }
    }
  }

  // ─── Playback (Movies & TV Fallback) ───────────────────────────────────────

  Future<void> _handlePlay({int? season, int? episode}) async {
    HapticFeedback.lightImpact();
    _heroKey.currentState?.pauseTrailer();

    final content = ref.read(detailProvider(_detailParams)).valueOrNull;
    if (content == null) return;

    final manifestItems =
        ref.read(localManifestItemsProvider).valueOrNull ?? [];
    final manifestItem =
        manifestItems.where((m) => m.id == widget.tmdbId).firstOrNull;
    final bool is3rdParty = manifestItem?.is3rdPartyHosted ?? false;

    if (content.isMovie) {
      final backdropImageUrl =
          content.backdropUrl != null && content.backdropUrl!.isNotEmpty
              ? (content.backdropUrl!.startsWith('/')
                  ? 'https://image.tmdb.org/t/p/w1280${content.backdropUrl}'
                  : content.backdropUrl!)
              : content.posterUrl;

      await Navigator.of(context, rootNavigator: true).push(
        PageRouteBuilder(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, __, ___) => VideoPlayerScreen(
            url: '',
            title: content.title,
            tmdbId: widget.tmdbId,
            mediaType: widget.mediaType,
            year: content.releaseYear,
            imdbId: content.imdbId,
            posterUrl: content.posterUrl,
            backdropUrl: backdropImageUrl,
            logoUrl: content.logoUrl ?? content.tmdbLogoUrl,
            description: content.overview,
            isDirectLink: false,
            is3rdPartyHosted: is3rdParty,
            streamResolver: () async {
              var postUrl = content.postUrl ??
                  MovieSiteScraperService.instance.getPostUrl(content.id) ??
                  MovieSiteScraperService.instance.getPostUrl(widget.tmdbId);
              if (postUrl == null || postUrl.isEmpty) {
                postUrl = await SitePostExtractor.instance.findPostUrl(
                  title: content.title,
                  tmdbId: widget.tmdbId,
                  year: content.releaseYear,
                );
              }

              if (postUrl != null && postUrl.isNotEmpty) {
                final buttons =
                    await SitePostExtractor.instance.extractPostButtons(postUrl);
                final nonBatch = buttons.where((b) => !b.isBatchZip).toList();
                if (nonBatch.isNotEmpty) {
                  SitePostButton? pickMovieQuality(String q) {
                    final matches = nonBatch
                        .where(
                          (b) => b.quality.toLowerCase() == q.toLowerCase(),
                        )
                        .toList();
                    if (matches.isEmpty) return null;
                    return matches.firstWhere(
                      (b) {
                        final t = b.text.toLowerCase();
                        final h = b.href.toLowerCase();
                        return t.contains('v-cloud') ||
                            t.contains('vcloud') ||
                            t.contains('resumable') ||
                            h.contains('vcloud');
                      },
                      orElse: () => matches.first,
                    );
                  }

                  final bestBtn = pickMovieQuality('720p') ??
                      pickMovieQuality('480p') ??
                      pickMovieQuality('1080p') ??
                      pickMovieQuality('2160p') ??
                      nonBatch.first;

                  String targetVcloudUrl = bestBtn.href;
                  List<String> altUrls = [];

                  final lowerHref = bestBtn.href.toLowerCase();
                  if (lowerHref.contains('nexdrive') ||
                      lowerHref.contains('vgmlink') ||
                      lowerHref.contains('fastdl') ||
                      lowerHref.contains('gdflix') ||
                      lowerHref.contains('filebee')) {
                    try {
                      final landingVcloud = await SitePostExtractor.instance
                          .extractVcloudFromLandingPublic(bestBtn.href);
                      if (landingVcloud != null && landingVcloud.isNotEmpty) {
                        targetVcloudUrl = landingVcloud;
                      } else {
                        final episodes = await SitePostExtractor.instance
                            .extractNextdriveEpisodes(bestBtn.href);
                        if (episodes.isNotEmpty) {
                          targetVcloudUrl = episodes.first.vcloudUrl;
                          altUrls = episodes.first.alternativeUrls;
                        }
                      }
                    } catch (e) {
                      debugPrint(
                        '[DetailsScreen] Movie Nextdrive extract error: $e',
                      );
                    }
                  }

                  try {
                    final res =
                        await SitePostExtractor.instance.resolveVcloudStream(
                      targetVcloudUrl,
                      alternativeUrls: altUrls,
                    );
                    if (res.canStreamOnline && res.onlineStreamUrl != null) {
                      return res.onlineStreamUrl!;
                    }
                  } catch (e) {
                    debugPrint(
                      '[DetailsScreen] Movie resolveVcloudStream error: $e',
                    );
                  }
                }
              }

              try {
                final vcloudLinks =
                    await VcloudExtractorService().fetchResolutionLinksMap(
                  tmdbId: widget.tmdbId,
                  mediaType: 'movie',
                  title: content.title,
                );
                if (vcloudLinks.isNotEmpty) {
                  final vUrl = vcloudLinks['720p'] ??
                      vcloudLinks['480p'] ??
                      vcloudLinks['1080p'] ??
                      vcloudLinks.values.first;
                  final servers =
                      await VcloudExtractorService().extractVcloud(vUrl);
                  if (servers.containsKey('Server 2') &&
                      _isDirectMediaUrl(servers['Server 2']!)) {
                    return servers['Server 2']!;
                  }
                  if (servers.containsKey('Server 1') &&
                      _isDirectMediaUrl(servers['Server 1']!)) {
                    return servers['Server 1']!;
                  }
                  for (final entry in servers.entries) {
                    final key = entry.key.toLowerCase();
                    if ((key.contains('fslv2') ||
                            key.contains('fsl') ||
                            key.contains('direct')) &&
                        !key.contains('10gbps') &&
                        _isDirectMediaUrl(entry.value)) {
                      return entry.value;
                    }
                  }
                }
              } catch (e) {
                debugPrint('[DetailsScreen] Movie VCloud DB fallback error: $e');
              }
              return null;
            },
            resolutionMapResolver: () async {
              try {
                final dbMap =
                    await VcloudExtractorService().fetchResolutionLinksMap(
                  tmdbId: widget.tmdbId,
                  mediaType: content.isMovie ? 'movie' : 'tv',
                  title: content.title,
                  season: content.isMovie ? null : _selectedSeason,
                  episode: content.isMovie ? null : 1,
                );
                if (dbMap.isNotEmpty) return dbMap;
              } catch (_) {}

              try {
                var postUrl = content.postUrl ??
                    MovieSiteScraperService.instance.getPostUrl(content.id) ??
                    MovieSiteScraperService.instance.getPostUrl(widget.tmdbId);
                if (postUrl == null || postUrl.isEmpty) {
                  postUrl = await SitePostExtractor.instance.findPostUrl(
                    title: content.title,
                    tmdbId: widget.tmdbId,
                    year: content.releaseYear,
                  );
                }
                if (postUrl != null && postUrl.isNotEmpty) {
                  return await SitePostExtractor.instance
                      .getAvailableResolutionsForContent(
                    postUrl: postUrl,
                    isMovie: content.isMovie,
                    seasonNumber: _selectedSeason,
                    episodeNumber: 1,
                  );
                }
              } catch (_) {}
              return {};
            },
          ),
        ),
      );
      return;
    }

    if (!mounted) return;

    if (content.isTv) {
      final postUrl = content.postUrl ??
          MovieSiteScraperService.instance.getPostUrl(content.id) ??
          MovieSiteScraperService.instance.getPostUrl(widget.tmdbId) ??
          '';
      final targetSeason = season ?? _selectedSeason;
      final targetEpNum = episode ?? 1;
      final epParams = NextdriveEpisodeParams(
        tmdbId: content.id,
        title: content.title,
        seasonNumber: targetSeason,
        postUrl: postUrl,
        posterUrl: content.posterUrl,
      );

      final backdropImageUrl =
          content.backdropUrl != null && content.backdropUrl!.isNotEmpty
              ? (content.backdropUrl!.startsWith('/')
                  ? 'https://image.tmdb.org/t/p/w1280${content.backdropUrl}'
                  : content.backdropUrl!)
              : content.posterUrl;

      await Navigator.of(context, rootNavigator: true).push(
        PageRouteBuilder(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, __, ___) => VideoPlayerScreen(
            url: '',
            title:
                '${content.title} — S${targetSeason.toString().padLeft(2, '0')}E${targetEpNum.toString().padLeft(2, '0')}',
            tmdbId: widget.tmdbId,
            mediaType: widget.mediaType,
            year: content.releaseYear,
            imdbId: content.imdbId,
            seasons: content.seasonNumbers,
            season: targetSeason,
            episode: targetEpNum,
            posterUrl: content.posterUrl,
            backdropUrl: backdropImageUrl,
            logoUrl: content.logoUrl ?? content.tmdbLogoUrl,
            description: content.overview,
            isDirectLink: false,
            is3rdPartyHosted: is3rdParty,
            streamResolver: () async {
              List<NextdriveEpisode> episodes =
                  ref.read(nextdriveEpisodesProvider(epParams)).valueOrNull ??
                      [];
              if (episodes.isEmpty) {
                episodes = await ref
                    .refresh(nextdriveEpisodesProvider(epParams).future);
              }

              if (episodes.isNotEmpty) {
                final targetEp = (episode != null && episode > 0)
                    ? episodes.firstWhere(
                        (e) => (e.episodeNumber ?? e.index) == episode,
                        orElse: () => episodes.first,
                      )
                    : episodes.first;

                if (targetEp.preResolvedStream?.canStreamOnline == true &&
                    targetEp.preResolvedStream?.onlineStreamUrl != null) {
                  return targetEp.preResolvedStream!.onlineStreamUrl!;
                }

                final res =
                    await SitePostExtractor.instance.resolveVcloudStream(
                  targetEp.vcloudUrl,
                  alternativeUrls: targetEp.alternativeUrls,
                );
                targetEp.preResolvedStream = res;
                if (res.fileSize != null && res.fileSize!.isNotEmpty) {
                  targetEp.exactSize = res.fileSize;
                }
                if (res.canStreamOnline && res.onlineStreamUrl != null) {
                  return res.onlineStreamUrl!;
                }
              }

              try {
                final vcloudLinks =
                    await VcloudExtractorService().fetchResolutionLinksMap(
                  tmdbId: widget.tmdbId,
                  mediaType: 'tv',
                  title: content.title,
                  season: targetSeason,
                  episode: targetEpNum,
                );
                if (vcloudLinks.isNotEmpty) {
                  final vUrl = vcloudLinks['720p'] ??
                      vcloudLinks['480p'] ??
                      vcloudLinks['1080p'] ??
                      vcloudLinks.values.first;
                  final servers =
                      await VcloudExtractorService().extractVcloud(vUrl);
                  if (servers.containsKey('Server 2') &&
                      _isDirectMediaUrl(servers['Server 2']!)) {
                    return servers['Server 2']!;
                  }
                  if (servers.containsKey('Server 1') &&
                      _isDirectMediaUrl(servers['Server 1']!)) {
                    return servers['Server 1']!;
                  }
                  for (final entry in servers.entries) {
                    final key = entry.key.toLowerCase();
                    if ((key.contains('fslv2') ||
                            key.contains('fsl') ||
                            key.contains('direct')) &&
                        !key.contains('10gbps') &&
                        _isDirectMediaUrl(entry.value)) {
                      return entry.value;
                    }
                  }
                }
              } catch (e) {
                debugPrint('[DetailsScreen] TV VCloud DB fallback error: $e');
              }
              return null;
            },
            resolutionMapResolver: () async {
              try {
                final dbMap =
                    await VcloudExtractorService().fetchResolutionLinksMap(
                  tmdbId: widget.tmdbId,
                  mediaType: 'tv',
                  title: content.title,
                  season: targetSeason,
                  episode: targetEpNum,
                );
                if (dbMap.isNotEmpty) return dbMap;
              } catch (_) {}

              try {
                var resolvedPost = content.postUrl ??
                    MovieSiteScraperService.instance.getPostUrl(content.id) ??
                    MovieSiteScraperService.instance
                        .getPostUrl(widget.tmdbId) ??
                    '';
                if (resolvedPost.isEmpty) {
                  resolvedPost = await SitePostExtractor.instance.findPostUrl(
                        title: content.title,
                        tmdbId: widget.tmdbId,
                        year: content.releaseYear,
                        imdbId: content.imdbId,
                      ) ??
                      '';
                }
                if (resolvedPost.isNotEmpty) {
                  return await SitePostExtractor.instance
                      .getAvailableResolutionsForContent(
                    postUrl: resolvedPost,
                    isMovie: false,
                    seasonNumber: targetSeason,
                    episodeNumber: targetEpNum,
                  );
                }
              } catch (_) {}
              return {};
            },
          ),
        ),
      );
      return;
    }
  }

  void _showToastError(String message) {
    if (mounted) {
      CustomToast.show(context, message, type: ToastType.error);
    }
  }

  // ─── Empty, Error & Loading Screens ────────────────────────────────────────

  Widget _buildEmptyTab(
    IconData icon,
    String message, {
    VoidCallback? onRetry,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
        child: Column(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.rimSubtle),
              ),
              child: Icon(icon, size: 24, color: AppColors.textMuted),
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: DetailsStyles.metaText.copyWith(
                color: AppColors.textMuted,
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: onRetry,
                icon: const Icon(
                  Icons.refresh_rounded,
                  color: AppColors.primary,
                  size: 18,
                ),
                label: Text(
                  'Retry',
                  style: DetailsStyles.secondaryCtaTitle.copyWith(
                    color: AppColors.primary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildErrorScreen(String message) {
    final cleanMessage = message == 'Content not found'
        ? 'No Data Available'
        : 'Something went wrong';
    final description = message == 'Content not found'
        ? 'We couldn\'t find details for this title right now. It may still be indexing.'
        : 'An error occurred while loading details. Check your connection and try again.';

    return Scaffold(
      backgroundColor: AppColors.background,
      body: CustomAppBar(
        extendBehindAppBar: true,
        showBackButton: true,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.24),
                    ),
                  ),
                  child: const Icon(
                    Icons.movie_creation_outlined,
                    color: AppColors.primary,
                    size: 44,
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  cleanMessage,
                  style: DetailsStyles.displayTitle.copyWith(fontSize: 24),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 10),
                Text(
                  description,
                  textAlign: TextAlign.center,
                  style: DetailsStyles.synopsis,
                ),
                const SizedBox(height: 28),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: SizedBox(
                        height: 48,
                        width: 150,
                        child: ElevatedButton(
                          onPressed: () =>
                              ref.invalidate(detailProvider(_detailParams)),
                          child: const Text('Retry'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                      child: SizedBox(
                        height: 48,
                        width: 150,
                        child: OutlinedButton(
                          onPressed: () {
                            if (context.canPop()) {
                              context.pop();
                            } else {
                              context.go('/home');
                            }
                          },
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: AppColors.rimMedium),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            foregroundColor: AppColors.textPrimary,
                          ),
                          child: const Text('Go Back'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoadingScreen() {
    final r = Responsive(context);
    final hPad = r.w(16).clamp(14.0, 24.0);
    final heroHeight = r.h(400).clamp(320.0, 480.0);

    return Scaffold(
      backgroundColor: AppColors.background,
      body: CustomAppBar(
        extendBehindAppBar: true,
        showBackButton: true,
        child: RepaintBoundary(
          child: Shimmer.fromColors(
            baseColor: AppColors.surface,
            highlightColor: AppColors.surfaceElevated,
            period: const Duration(milliseconds: 1400),
            child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: heroHeight - 40,
                    width: double.infinity,
                    color: Colors.white,
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: hPad),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 16),
                        Container(
                          height: 30,
                          width: 210,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Container(
                              height: 24,
                              width: 56,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(7),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              height: 24,
                              width: 68,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(7),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              height: 24,
                              width: 82,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(7),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Container(
                          height: 54,
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(15),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Container(
                          height: 46,
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(13),
                          ),
                        ),
                        const SizedBox(height: 22),
                        Container(
                          height: 13,
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          height: 13,
                          width: 260,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

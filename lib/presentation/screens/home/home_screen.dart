import 'dart:io';

import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/services/poster_color_service.dart';
import '../../../core/utils/responsive.dart';
import '../../../domain/models/manifest_item.dart';
import '../../../services/extraction/movie_site_scraper_service.dart';
import '../../providers/auth_provider.dart';
import '../../providers/delete_mode_provider.dart';
import '../../providers/manifest_provider.dart';
import '../../providers/notification_inbox_provider.dart';
import '../../providers/poster_color_provider.dart';
import '../../providers/scroll_provider.dart';
import '../../providers/search_provider.dart';
import '../../providers/watch_history_provider.dart';
import '../../widgets/content_row.dart';
import '../../widgets/continue_watching_row.dart';
import '../../widgets/custom_app_bar.dart';
import '../../widgets/custom_drawer.dart';
import '../../widgets/section_header.dart';
import '../../widgets/shimmer_loading.dart';
import '../../widgets/stacked_carousel.dart';
import '../../widgets/user_avatar.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final ScrollController _scrollController = ScrollController();
  late final ScrollControllerManager _scrollManager;

  @override
  void initState() {
    super.initState();
    _scrollManager = ref.read(scrollProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollManager.register(0, _scrollController);
      Future.delayed(const Duration(seconds: 6), () {
        if (mounted) _requestPermissionsIfNeeded();
      });
    });
  }

  Future<void> _requestPermissionsIfNeeded() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final deviceInfo = DeviceInfoPlugin();
        final androidInfo = await deviceInfo.androidInfo;
        final sdkInt = androidInfo.version.sdkInt;
        if (sdkInt >= 33) {
          await Permission.notification.request();
        } else {
          await [Permission.notification, Permission.storage].request();
        }
      } catch (e) {
        debugPrint('[Home] Permission request error: $e');
      }
    }
  }

  @override
  void dispose() {
    _scrollManager.unregister(0, _scrollController);
    _scrollController.dispose();
    super.dispose();
  }

  static const _expectedSectionTitles = [
    'Top 10 Indian Today',
    'Top 10 Hindi Dub Today',
    'Korean',
    'Chinese',
    'Anime',
    'Action',
    'Sci-Fi',
    'Comedy',
    'Thriller',
    'Horror',
    'Romance',
  ];

  List<Widget> _buildProgressiveSections(
    Map<String, ContentSection> sectionByTitle,
  ) {
    final slivers = <Widget>[];
    int shimmerCount = 0;
    const maxShimmers = 2;

    for (final title in _expectedSectionTitles) {
      final loadedSection = sectionByTitle[title];
      final isTop10Indian = title == 'Top 10 Indian Today';
      final isTop10HindiDub = title == 'Top 10 Hindi Dub Today';
      final isRankedSection = isTop10Indian || isTop10HindiDub;

      if (loadedSection != null && loadedSection.items.isNotEmpty) {
        Widget? headerTitleWidget;
        if (isTop10Indian) {
          headerTitleWidget =
              const TopTenTitle(topText: 'INDIAN', bottomText: 'TODAY');
        } else if (isTop10HindiDub) {
          headerTitleWidget =
              const TopTenTitle(topText: 'HINDI DUB', bottomText: 'TODAY');
        }

        slivers.add(SliverToBoxAdapter(
          child: RepaintBoundary(
            key: ValueKey('home_sec_$title'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SectionHeader(
                  title: loadedSection.title,
                  titleWidget: headerTitleWidget,
                  showSeeAll: !isRankedSection,
                  onSeeAll: () => _handleSeeAll(loadedSection.title),
                ),
                ContentRow(
                  items: loadedSection.items,
                  isRanked: loadedSection.isRanked,
                ),
              ],
            ),
          ),
        ));
      } else if (shimmerCount < maxShimmers) {
        shimmerCount++;
        slivers.add(SliverToBoxAdapter(
          child: RepaintBoundary(
            key: ValueKey('home_shimmer_$title'),
            child: _ShimmerSection(
              title: isRankedSection ? null : title,
              isRanked: isRankedSection,
              rankedTopText: isTop10Indian
                  ? 'INDIAN'
                  : (isTop10HindiDub ? 'HINDI DUB' : null),
            ),
          ),
        ));
      }
    }

    return slivers;
  }

  Future<void> _handleRefresh() async {
    final localMap = ref.read(localManifestMapProvider);
    await MovieSiteScraperService.instance.refreshHomeForPullToRefresh(
      localMap: localMap,
    );
    if (!mounted) return;
    ref.invalidate(mergedCarouselProvider);
    ref.invalidate(top10IndianProvider);
    ref.invalidate(top10HindiDubProvider);
    ref.read(categoryRefreshTriggerProvider.notifier).state++;
  }

  @override
  Widget build(BuildContext context) {
    final homeSectionsAsync = ref.watch(homeSectionsProvider);
    final sections = homeSectionsAsync.valueOrNull ?? const <ContentSection>[];
    final hasCarousel = ref.watch(
      mergedCarouselProvider.select(
        (asyncVal) => asyncVal.valueOrNull?.isNotEmpty ?? false,
      ),
    );
    final hasErrorAndEmpty =
        homeSectionsAsync.hasError && sections.isEmpty && !hasCarousel;

    return _buildHomeContent(
      sections,
      hasErrorAndEmpty: hasErrorAndEmpty,
    );
  }

  Widget _buildHomeContent(
    List<ContentSection> sections, {
    bool hasErrorAndEmpty = false,
  }) {
    final sectionByTitle = <String, ContentSection>{
      for (final s in sections) s.title: s,
    };

    return Scaffold(
      backgroundColor: Colors.transparent,
      drawer: const CustomDrawer(),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          final isDeleteMode = ref.read(continueWatchingDeleteModeProvider);
          if (isDeleteMode) {
            ref.read(continueWatchingDeleteModeProvider.notifier).state = false;
          }
        },
        child: CustomAppBar(
          extendBehindAppBar: true,
          child: RefreshIndicator(
            color: AppColors.primary,
            backgroundColor: AppColors.surfaceElevated,
            edgeOffset: MediaQuery.paddingOf(context).top,
            displacement: 36,
            onRefresh: _handleRefresh,
            child: CustomScrollView(
              controller: _scrollController,
              physics: const ClampingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              cacheExtent: 200,
              slivers: [
                // Hero section isolated so carousel/gradient updates never rebuild rows below
                const SliverToBoxAdapter(
                  child: RepaintBoundary(
                    child: _HeroGradientSection(),
                  ),
                ),

                // Continue Watching row isolated in its own Consumer
                const _ContinueWatchingSliver(),

                if (hasErrorAndEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 32,
                      ),
                      child: Column(
                        children: [
                          const Icon(
                            Icons.wifi_off_rounded,
                            color: AppColors.textMuted,
                            size: 42,
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Unable to load catalog right now',
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Check your internet connection and tap Retry.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: AppColors.textMuted,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextButton.icon(
                            onPressed: _handleRefresh,
                            icon: const Icon(
                              Icons.refresh_rounded,
                              color: AppColors.primary,
                            ),
                            label: const Text(
                              'Retry',
                              style: TextStyle(
                                color: AppColors.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  ..._buildProgressiveSections(sectionByTitle),

                SliverToBoxAdapter(
                  child: SizedBox(
                    height: MediaQuery.paddingOf(context).bottom + 96,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _handleSeeAll(String title) {
    String tabLabel = 'Explore';
    if (title == 'Korean' || title == 'K-Drama') {
      tabLabel = 'Korean';
    } else if (title == 'Chinese') {
      tabLabel = 'Chinese';
    } else if (title == 'Anime') {
      tabLabel = 'Anime';
    } else if (title == 'Action') {
      tabLabel = 'Action';
    } else if (title == 'Comedy') {
      tabLabel = 'Comedy';
    } else if (title == 'Thriller') {
      tabLabel = 'Thriller';
    } else if (title == 'Horror') {
      tabLabel = 'Horror';
    } else if (title == 'Sci-Fi') {
      tabLabel = 'Sci-Fi';
    } else if (title == 'Romance') {
      tabLabel = 'Romance';
    } else if (title == 'Indian' || title == 'Bollywood') {
      tabLabel = 'Indian';
    } else if (title == 'Hollywood') {
      tabLabel = 'Hollywood';
    } else if (title == 'Punjabi') {
      tabLabel = 'Punjabi';
    } else if (title == 'Pakistani') {
      tabLabel = 'Pakistani';
    }

    ref.read(searchProvider('explore').notifier).setNavCategory(tabLabel);
    context.go('/search');
  }
}

class _ContinueWatchingSliver extends ConsumerWidget {
  const _ContinueWatchingSliver();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(continueWatchingSettingsProvider);
    if (!enabled) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return const SliverToBoxAdapter(
      child: RepaintBoundary(
        child: ContinueWatchingRow(),
      ),
    );
  }
}

class _ShimmerSection extends StatelessWidget {
  final String? title;
  final bool isRanked;
  final String? rankedTopText;

  const _ShimmerSection({
    this.title,
    this.isRanked = false,
    this.rankedTopText,
  });

  @override
  Widget build(BuildContext context) {
    return ShimmerGroup(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
              child: title != null
                  ? ShimmerBox(width: title!.length * 9.0 + 20, height: 18)
                  : Row(
                      children: [
                        const ShimmerBox(width: 30, height: 28),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ShimmerBox(
                              width: (rankedTopText?.length ?? 6) * 10.0,
                              height: 11,
                            ),
                            const SizedBox(height: 3),
                            const ShimmerBox(width: 44, height: 11),
                          ],
                        ),
                      ],
                    ),
            ),
            SizedBox(
              height: isRanked ? 180 : 170,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: 5,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (_, __) => ShimmerBox(
                  width: isRanked ? 130 : 115,
                  height: isRanked ? 180 : 170,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CarouselShimmer extends StatelessWidget {
  const _CarouselShimmer();

  @override
  Widget build(BuildContext context) {
    return const RepaintBoundary(
      child: ShimmerGroup(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          child: AspectRatio(
            aspectRatio: 2 / 2.6,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned(
                  left: 30,
                  right: 30,
                  top: 20,
                  bottom: 10,
                  child: ShimmerBox(
                    width: double.infinity,
                    height: double.infinity,
                    borderRadius: 16,
                  ),
                ),
                Positioned(
                  left: 15,
                  right: 15,
                  top: 10,
                  bottom: 5,
                  child: ShimmerBox(
                    width: double.infinity,
                    height: double.infinity,
                    borderRadius: 18,
                  ),
                ),
                ShimmerBox(
                  width: double.infinity,
                  height: double.infinity,
                  borderRadius: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Hero section: header + carousel.
/// Gradient updates are isolated inside [_CarouselGradientBg] so swiping the
/// carousel never rebuilds the header, avatar, or carousel items.
class _HeroGradientSection extends ConsumerWidget {
  const _HeroGradientSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final carouselItems = ref.watch(
      mergedCarouselProvider.select(
        (asyncVal) => asyncVal.valueOrNull ?? const <ManifestItem>[],
      ),
    );
    final r = Responsive(context);

    return Stack(
      children: [
        const Positioned.fill(
          child: _CarouselGradientBg(),
        ),
        const Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 120,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black],
              ),
            ),
          ),
        ),
        Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                r.w(16),
                MediaQuery.paddingOf(context).top + r.h(12),
                r.w(16),
                r.h(8),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Semantics(
                      button: true,
                      label: 'Open profile',
                      child: GestureDetector(
                        onTap: () => context.push('/profile'),
                        behavior: HitTestBehavior.opaque,
                        child: Row(
                          children: [
                            Hero(
                              tag: 'profile-avatar',
                              child: UserAvatar(
                                size: r.d(48).clamp(40.0, 60.0),
                                canEdit: false,
                              ),
                            ),
                            SizedBox(width: r.w(16)),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Hello,',
                                    style: GoogleFonts.inter(
                                      color: AppColors.textMuted,
                                      fontSize: r.f(13).clamp(11.0, 16.0),
                                      fontWeight: FontWeight.w500,
                                      height: 1.1,
                                    ),
                                  ),
                                  const _ProfileUsernameText(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: 'Notifications',
                    child: GestureDetector(
                      onTap: () => context.push('/notifications'),
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Center(
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Icon(
                                Icons.notifications_none_rounded,
                                size: r.d(28).clamp(22.0, 34.0),
                                color: Colors.white,
                              ),
                              Consumer(
                                builder: (context, ref, _) {
                                  final unread = ref.watch(unreadCountProvider);
                                  if (unread == 0) {
                                    return const SizedBox.shrink();
                                  }
                                  return Positioned(
                                    right: -4,
                                    top: -4,
                                    child: Container(
                                      padding: const EdgeInsets.all(4),
                                      decoration: const BoxDecoration(
                                        color: Color(0xFFE91E63),
                                        shape: BoxShape.circle,
                                      ),
                                      constraints: const BoxConstraints(
                                        minWidth: 18,
                                        minHeight: 18,
                                      ),
                                      child: Text(
                                        unread > 9 ? '9+' : '$unread',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                        ),
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (carouselItems.isNotEmpty)
              StackedCarousel(items: carouselItems)
            else
              const _CarouselShimmer(),
            const SizedBox(height: 12),
          ],
        ),
      ],
    );
  }
}

class _ProfileUsernameText extends ConsumerWidget {
  const _ProfileUsernameText();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = Responsive(context);
    final usernameAsync = ref.watch(
      profileProvider.select((asyncVal) => asyncVal.whenData((p) => p?.username)),
    );

    return usernameAsync.when(
      data: (username) => Text(
        username ?? 'User',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: GoogleFonts.lora(
          color: AppColors.textPrimary,
          fontSize: r.f(18).clamp(14.0, 24.0),
          fontWeight: FontWeight.w500,
          height: 1.2,
        ),
      ),
      loading: () => const SizedBox(
        height: 20,
        width: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      error: (_, __) => Text(
        'User',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: GoogleFonts.lora(
          color: AppColors.textPrimary,
          fontSize: r.f(18).clamp(14.0, 24.0),
          fontWeight: FontWeight.w500,
          height: 1.2,
        ),
      ),
    );
  }
}

/// Self-contained gradient background watching [activeGradientProvider] locally
/// so color transitions only repaint this single [DecoratedBox].
class _CarouselGradientBg extends ConsumerStatefulWidget {
  const _CarouselGradientBg();

  @override
  ConsumerState<_CarouselGradientBg> createState() =>
      _CarouselGradientBgState();
}

class _CarouselGradientBgState extends ConsumerState<_CarouselGradientBg>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _curve;
  late ColorTween _colorTween;

  @override
  void initState() {
    super.initState();
    final initialColor = ref.read(activeGradientProvider).primary;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _curve = CurvedAnimation(parent: _controller, curve: Curves.easeInOut);
    _colorTween = ColorTween(begin: initialColor, end: initialColor);
    _controller.value = 1.0;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<PosterColorPalette>(activeGradientProvider, (prev, next) {
      if (prev?.primary != next.primary) {
        _colorTween = ColorTween(
          begin: _colorTween.evaluate(_curve) ?? prev?.primary ?? next.primary,
          end: next.primary,
        );
        if (TickerMode.valuesOf(context).enabled &&
            !MediaQuery.disableAnimationsOf(context)) {
          _controller.forward(from: 0.0);
        } else {
          _controller.value = 1.0;
        }
      }
    });

    final fallbackPrimary = ref.read(activeGradientProvider).primary;

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _curve,
        builder: (context, _) {
          final color = _colorTween.evaluate(_curve) ?? fallbackPrimary;
          return DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  color.withValues(alpha: 0.65),
                  color.withValues(alpha: 0.25),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.45, 1.0],
              ),
            ),
          );
        },
      ),
    );
  }
}

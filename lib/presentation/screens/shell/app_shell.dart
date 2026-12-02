
import '../../../core/utils/responsive.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter/services.dart';

import 'package:go_router/go_router.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../providers/search_provider.dart';
import '../../providers/download_modal_provider.dart';
import '../../providers/batch_zip_modal_provider.dart';
import '../../providers/filter_modal_provider.dart';
import '../../providers/actor_modal_provider.dart';
import '../../widgets/quality_selector_sheet.dart';
import '../../../core/utils/toast_utils.dart';
import '../../widgets/main_filter_panel_sheet.dart';
import '../../widgets/actor_modal_content.dart';
import '../../widgets/batch_zip_selector_content.dart';
import '../../../data/local/download_manager.dart';
import '../../widgets/filter_selector_sheet.dart';
import 'dart:async';
import '../../providers/confirmation_modal_provider.dart';
import '../../widgets/confirmation_modal_content.dart';
import '../../providers/scroll_provider.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/liquid_nav_bar.dart';
import '../../providers/support_modal_provider.dart';
import '../../providers/admin_provider.dart';
import '../../providers/support_provider.dart';
import '../../../domain/models/support_ticket.dart';
import '../../widgets/support_fab.dart';
import '../../providers/app_update_provider.dart';
import '../../../core/services/deep_link_service.dart';
import '../../../core/services/notification_service.dart';

import '../../widgets/force_update_modal.dart';


/// App shell with custom glassmorphism bottom navigation bar
class AppShell extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;
  const AppShell({super.key, required this.navigationShell});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  DateTime? _lastBackPressed;
  late AnimationController _supportModalController;

  // Swipe navigation tracking
  double _swipeDx = 0;
  double _swipeDy = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _supportModalController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _downloadSub =
        DownloadManager.instance.updateStream.listen(_handleDownloadUpdate);

    // Initialize the app update check and drain any cold-start deep links or
    // notification taps (returning users skip SplashScreen directly to /home).
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      ref.read(appUpdateStateProvider.notifier).initialize();
      DeepLinkService.instance.setAppReady();

      final pendingNotif = NotificationService.instance.consumePendingPayload();
      final navigateTo = pendingNotif?['navigate_to']?.toString();
      if (navigateTo == 'support_chat') {
        final ticketId = pendingNotif?['ticket_id']?.toString();
        if (ticketId != null && ticketId.isNotEmpty && mounted) {
          context.push('/requests/chat/$ticketId');
          return;
        }
      } else if (navigateTo == 'notifications') {
        final hlId = pendingNotif?['highlight_tmdb_id']?.toString();
        if (hlId != null && hlId.isNotEmpty) {
          NotificationService.instance.highlightTmdbId = hlId;
        }
        if (mounted) {
          context.go('/notifications');
          return;
        }
      }

      final pendingDeepLink = await DeepLinkService.consumePendingLink();
      if (pendingDeepLink != null && mounted) {
        context.push(pendingDeepLink);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.immersiveSticky,
        overlays: [],
      );
      // If we return from the Android installer, check if install was cancelled
      ref.read(appUpdateStateProvider.notifier).onAppResumed();
    }
  }

  void _onTap(int index) {
    final isCurrent = index == widget.navigationShell.currentIndex;
    if (isCurrent) {
      // Check if we are at the root of the branch
      final location = GoRouterState.of(context).uri.toString();
      final rootLocations = ['/home', '/search', '/watchlist', '/downloads'];
      
      // If the current location is not one of the roots, it means we are in a detail page
      // or a sub-page. In this case, we navigate to the initial location (pop to root).
      if (!rootLocations.contains(location)) {
        widget.navigationShell.goBranch(
          index,
          initialLocation: true,
        );
      } else {
        // We are already at the root, so we trigger scroll to top
        ref.read(scrollProvider).scrollToTop(index);
      }
    } else {
      // Different tab, just switch
      widget.navigationShell.goBranch(index);
    }
  }

  StreamSubscription? _downloadSub;

  void _handleDownloadUpdate(DownloadItem item) {
    if (!mounted) return;

    // We only show toasts for major status transitions, not progress updates
    switch (item.status) {
      case DownloadStatus.completed:
        CustomToast.show(
          context,
          '${item.displayName} completed',
          type: ToastType.success,
          icon: Icons.download_done_rounded,
        );
        break;
      case DownloadStatus.failed:
        CustomToast.show(
          context,
          'Download failed: ${item.displayName}',
          type: ToastType.error,
          icon: Icons.error_outline_rounded,
        );
        break;
      case DownloadStatus.paused:
        // Only show if user manually paused? Usually status changes are user-driven
        break;
      default:
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _downloadSub?.cancel();
    _supportModalController.dispose();
    super.dispose();
  }

  void _closeAllModals() {
    ref.read(downloadModalProvider.notifier).state = const DownloadModalState();
    ref.read(filterModalProvider.notifier).state =
        const FilterModalState(view: FilterView.none);
    ref.read(confirmationModalProvider.notifier).state =
        const ConfirmationModalState();
    ref.read(actorModalProvider.notifier).state = const ActorModalState();
    ref.read(batchZipModalProvider.notifier).state = const BatchZipModalState();
    _closeSupportModal();
  }

  void _closeSupportModal() {
    if (ref.read(supportModalProvider)) {
      _supportModalController.reverse().then((_) {
        if (mounted) ref.read(supportModalProvider.notifier).state = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).uri.toString();
    final isSearchExpanded = ref.watch(searchExpandedProvider);
    final hideNavBar = location.startsWith('/notifications');

    final downloadState = ref.watch(downloadModalProvider);
    final filterState = ref.watch(filterModalProvider);
    final confirmState = ref.watch(confirmationModalProvider);
    final actorState = ref.watch(actorModalProvider);
    final batchZipState = ref.watch(batchZipModalProvider);
    final isSupportOpen = ref.watch(supportModalProvider);
    final isOtherModalOpen = downloadState.isOpen ||
        filterState.isOpen ||
        confirmState.isOpen ||
        actorState.isOpen ||
        (batchZipState.isOpen && batchZipState.content != null);
    final isModalOpen = isOtherModalOpen || isSupportOpen;
    final isAdmin = ref.watch(
      isAdminProvider.select((asyncVal) => asyncVal.valueOrNull ?? false),
    );

    // Listen for support modal provider to trigger animation
    ref.listen<bool>(supportModalProvider, (prev, next) {
      if (next && !(prev ?? false)) {
        _supportModalController.forward(from: 0);
      }
    });

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;


        // 2. If support modal is open, close it
        if (isSupportOpen) {
          _closeSupportModal();
          return;
        }

        // 3. If global modals are open, close them
        if (isOtherModalOpen) {
          // Special case for filter step-back
          if (filterState.view == FilterView.optionsList &&
              filterState.isSubMenu) {
            ref.read(filterModalProvider.notifier).state =
                const FilterModalState(view: FilterView.mainPanel);
          } else {
            _closeAllModals();
          }
          return;
        }

        // 3. If any search field is focused, unfocus it first (Universal check)
        final isSearchFocused = ref.read(searchFocusProvider);
        if (isSearchFocused) {
          FocusManager.instance.primaryFocus?.unfocus();
          return;
        }

        // 4. Navigation-level back logic (Go to Home if not there)
        if (widget.navigationShell.currentIndex != 0) {
          _onTap(0);
          return;
        }

        // 4b. If on Home branch but at a sub-page (e.g. /notifications),
        //     navigate back to /home instead of showing exit prompt.
        final currentLocation = GoRouterState.of(context).uri.toString();
        if (currentLocation != '/home') {
          context.go('/home');
          return;
        }

        // 5. Double back to exit (only on Home tab at /home root)
        final now = DateTime.now();
        if (_lastBackPressed == null ||
            now.difference(_lastBackPressed!) > const Duration(seconds: 3)) {
          _lastBackPressed = now;
          CustomToast.show(
            context,
            'Press back again to close the app',
            type: ToastType.warning,
            icon: Icons.exit_to_app_rounded,
          );
        } else {
          await SystemNavigator.pop();
        }
      },
      child: Scaffold(
        extendBody: true,
        body: Stack(
          children: [
            // Static black background — gradient is now local to carousel in HomeScreen
            Container(color: Colors.black),
            // Main content ON TOP of gradient
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: (_) {
                _swipeDx = 0;
                _swipeDy = 0;
              },
              onHorizontalDragUpdate: (details) {
                _swipeDx += details.delta.dx;
                _swipeDy += details.delta.dy;
              },
              onHorizontalDragEnd: (_) {
                final absDx = _swipeDx.abs();
                final absDy = _swipeDy.abs();
                // Intentional swipe: >80px horizontal, ratio > 2x vertical
                if (absDx > 80 && (absDy < 1 || absDx / absDy > 2.0)) {
                  final current = widget.navigationShell.currentIndex;
                  if (_swipeDx < 0 && current < 3) {
                    // Swipe left → next tab
                    HapticFeedback.lightImpact();
                    _onTap(current + 1);
                  } else if (_swipeDx > 0 && current > 0) {
                    // Swipe right → previous tab
                    HapticFeedback.lightImpact();
                    _onTap(current - 1);
                  }
                }
                _swipeDx = 0;
                _swipeDy = 0;
              },
              child: widget.navigationShell,
            ),
            // Barrier to dismiss modal when tapping outside (smooth fade in/out)
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !isModalOpen,
                child: AnimatedOpacity(
                  opacity: isModalOpen ? 1.0 : 0.0,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 240),
                  curve: AppMotion.easeOut,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (isSupportOpen) {
                        _closeSupportModal();
                      } else {
                        _closeAllModals();
                      }
                    },
                    // PERF: ColoredBox is lighter than Container (no layout overhead)
                    child: const ColoredBox(color: Color(0x73000000)),
                  ),
                ),
              ),
            ),
            // Floating support FAB
            if (!isSupportOpen && !isOtherModalOpen)
              const SupportFAB(),
            // Floating Bottom Nav Bar or Download/Filter Modal
            if (!isSearchExpanded && !hideNavBar)
              Builder(builder: (context) {
                final r = Responsive(context);
                final reduceMotion = MediaQuery.disableAnimationsOf(context);
                final morphDuration = reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 270);
                final navBottom = MediaQuery.paddingOf(context).bottom + r.h(24);
                final anyModalOpen = isOtherModalOpen || isSupportOpen;
                final navMaxWidth = anyModalOpen ? r.wClamped(600, minVal: 320) : r.wClamped(400, minVal: 280);
                final navHPad = anyModalOpen ? r.w(16) : r.w(24);
                final navRadius = anyModalOpen ? r.w(24) : r.w(32);
                final iconSize = r.d(24).clamp(18.0, 30.0);
                final labelSize = r.f(11).clamp(9.0, 14.0);
                final tabWidth = r.w(64).clamp(48.0, 80.0);
                final navHeight = r.h(64).clamp(52.0, 76.0);

                return Positioned(
                  bottom: navBottom,
                  left: 0,
                  right: 0,
                  child: RepaintBoundary(
                    child: Center(
                      child: AnimatedContainer(
                        duration: morphDuration,
                        curve: AppMotion.springOut,
                        constraints: BoxConstraints(maxWidth: navMaxWidth),
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: navHPad),
                          child: LiquidGlass(
                            borderRadius: navRadius,
                            intensity: anyModalOpen ? GlassIntensity.heavy : GlassIntensity.medium,
                            // PERF: Bypass BackdropFilter while browsing/scrolling;
                            // enable frosted blur only when a stationary modal is open.
                            enableBlur: anyModalOpen,
                            enableAnimatedBorder: false,
                            enableTouchRipple: false,
                            edgeGlow: anyModalOpen ? 0.10 : 0.18,
                          child: AnimatedSize(
                            duration: morphDuration,
                            curve: AppMotion.springOut,
                            alignment: Alignment.bottomCenter,
                            clipBehavior: Clip.none,
                            child: AnimatedSwitcher(
                              duration: morphDuration,
                              // Outgoing: fade out FAST in first 50% so buttons
                              // vanish before container size changes squish them
                              switchOutCurve: const Interval(0.5, 1.0),
                              // Incoming: glide in smoothly from 22% onward
                              switchInCurve: const Interval(0.22, 1.0, curve: AppMotion.springOut),
                              // CRITICAL: Use bottomCenter alignment so old navbar
                              // stays pinned to bottom instead of drifting to center
                              layoutBuilder: (Widget? currentChild, List<Widget> previousChildren) {
                                return Stack(
                                  alignment: Alignment.bottomCenter,
                                  // PERF: Clip.none — avoids expensive GPU clip layer
                                  clipBehavior: Clip.none,
                                  children: <Widget>[
                                    ...previousChildren,
                                    if (currentChild != null) currentChild,
                                  ],
                                );
                              },
                              transitionBuilder: (child, animation) {
                                if (reduceMotion) {
                                  return FadeTransition(
                                    opacity: animation,
                                    child: child,
                                  );
                                }
                                final slideAnim = Tween<Offset>(
                                  begin: const Offset(0, 0.04),
                                  end: Offset.zero,
                                ).animate(animation);
                                final scaleAnim = Tween<double>(
                                  begin: 0.975,
                                  end: 1.0,
                                ).animate(animation);
                                return FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: slideAnim,
                                    child: ScaleTransition(
                                      scale: scaleAnim,
                                      alignment: Alignment.bottomCenter,
                                      child: child,
                                    ),
                                  ),
                                );
                              },
                              child: isSupportOpen
                                ? _SupportModalContent(
                                    key: const ValueKey('support_modal'),
                                    isAdmin: isAdmin,
                                    animation: _supportModalController,
                                    onClose: _closeSupportModal,
                                  )
                                : isOtherModalOpen
                                ? Material(
                                    key: ValueKey(
                                      downloadState.isOpen
                                          ? 'download_modal'
                                          : confirmState.isOpen
                                              ? 'confirm_modal'
                                              : actorState.isOpen
                                                  ? 'actor_modal_wrap'
                                                  : batchZipState.isOpen
                                                      ? 'batch_zip_wrap'
                                                      : 'filter_modal_${filterState.view.name}',
                                    ),
                                    color: Colors.transparent,
                                    child: downloadState.isOpen
                                            ? QualitySelectorContent(
                                                key: const ValueKey('quality_selector'),
                                                m3u8Url:
                                                    downloadState.m3u8Url ??
                                                        '',
                                                title: downloadState.title ??
                                                    'Download',
                                                onSelected: downloadState
                                                        .onSelected ??
                                                    (_) {},
                                                onCancel: () {
                                                  downloadState.onCancel?.call();
                                                  _closeAllModals();
                                                },
                                              )
                                            : confirmState.isOpen
                                                ? ConfirmationModalContent(
                                                    key: const ValueKey('confirm_content'),
                                                    title: confirmState.title,
                                                    message:
                                                        confirmState.message,
                                                    confirmLabel: confirmState
                                                        .confirmLabel,
                                                    showDeviceDeleteToggle:
                                                        confirmState
                                                            .showDeviceDeleteToggle,
                                                    onConfirm: (also) {
                                                      confirmState.onConfirm
                                                          ?.call(also);
                                                      ref
                                                          .read(
                                                              confirmationModalProvider
                                                                  .notifier)
                                                          .state = const ConfirmationModalState();
                                                    },
                                                    onCancel: () {
                                                      confirmState.onCancel?.call();
                                                      _closeAllModals();
                                                    },
                                                  )
                                                : actorState.isOpen
                                                    ? const ActorModalContent(
                                                        key: ValueKey('actor_modal'),
                                                      )
                                                    : (batchZipState.isOpen &&
                                                            batchZipState.content != null)
                                                        ? BatchZipSelectorContent(
                                                            key: const ValueKey('batch_zip_modal'),
                                                            content: batchZipState.content!,
                                                            seasonNumber: batchZipState.seasonNumber,
                                                            postUrl: batchZipState.postUrl,
                                                          )
                                                        : (filterState.view == FilterView.optionsList
                                                            ? FilterSelectorContent(
                                                                key: ValueKey('filter_opts_${filterState.title}'),
                                                                title: filterState.title,
                                                                currentValue: filterState.currentValue,
                                                                options: filterState.options,
                                                                onChanged: filterState.onChanged ?? (_) {},
                                                                onCancel: _closeAllModals,
                                                              )
                                                            : const MainFilterPanelContent(
                                                                key: ValueKey('filter_main'),
                                                              )),
                                  )
                                : LiquidNavBarContent(
                                    key: const ValueKey('liquid_navbar'),
                                    currentIndex: widget.navigationShell.currentIndex,
                                    navHeight: navHeight,
                                    tabWidth: tabWidth,
                                    iconSize: iconSize,
                                    labelSize: labelSize,
                                    horizontalPad: r.w(12),
                                    onTap: _onTap,
                                  ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),

            // ── Force Update Modal (blocks all interaction when update needed) ──
            Consumer(
              builder: (context, ref, _) {
                final updateState = ref.watch(appUpdateStateProvider);
                // Only show modal when an update is needed
                if (updateState is AppUpdateUpToDate ||
                    updateState is AppUpdateChecking) {
                  return const SizedBox.shrink();
                }
                return const ForceUpdateModal();
              },
            ),
            // NOTE: Init overlay removed — homepage shows shimmer sections
            // that progressively fill in as data loads, avoiding any blocking.
          ],
        ),
      ),
    );
  }
}




/// Support modal content — mirrors the full request list page.
/// Same size as the filter modal, showing all tickets with proper cards.
class _SupportModalContent extends ConsumerWidget {
  final bool isAdmin;
  final AnimationController animation;
  final VoidCallback onClose;

  const _SupportModalContent({
    super.key,
    required this.isAdmin,
    required this.animation,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final maxModalHeight = screenHeight * 0.75;

    return FadeTransition(
      opacity: CurvedAnimation(
        parent: animation,
        curve: const Interval(0.3, 1.0, curve: Curves.easeOut),
      ),
      child: Material(
        color: Colors.transparent,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxModalHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Header bar
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 12, 12),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [AppColors.primary, AppColors.primaryHover],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.glassHighlightRed),
                      ),
                      child: const Icon(
                        Icons.support_agent_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isAdmin ? 'Support Inbox' : 'Support Chat',
                            style: GoogleFonts.plusJakartaSans(
                              color: AppColors.textPrimary,
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.3,
                            ),
                          ),
                          Text(
                            isAdmin
                                ? 'Chats & moderation'
                                : 'Help & content requests',
                            style: GoogleFonts.inter(
                              color: AppColors.textMuted,
                              fontSize: 11.5,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (isAdmin) ...[
                      GestureDetector(
                        onTap: () {
                          final router = GoRouter.of(context);
                          onClose();
                          router.push('/support-inbox');
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.glassBorderRed),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.open_in_full_rounded,
                                size: 13,
                                color: AppColors.primaryOnGlass,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                'Inbox',
                                style: GoogleFonts.inter(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.primaryOnGlass,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    GestureDetector(
                      onTap: onClose,
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppColors.rimSubtle),
                        ),
                        child: const Icon(
                          Icons.close_rounded,
                          color: AppColors.textSecondary,
                          size: 18,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(color: AppColors.divider, height: 1),
              // Ticket list content
              Flexible(
                child: isAdmin
                    ? _FullAdminTicketList(onClose: onClose)
                    : _FullUserTicketList(onClose: onClose),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full user ticket list — mirrors RequestListScreen content
class _FullUserTicketList extends ConsumerWidget {
  final VoidCallback onClose;
  const _FullUserTicketList({required this.onClose});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ticketsAsync = ref.watch(userTicketsProvider);
    final currentBan = ref.watch(currentUserBanProvider).valueOrNull;

    return ticketsAsync.when(
      loading: () => const Center(
        child: Padding(
          padding: EdgeInsets.all(40),
          child: CircularProgressIndicator(
            color: AppColors.primary,
            strokeWidth: 2.2,
          ),
        ),
      ),
      error: (e, _) => Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'Could not load requests: $e',
          style: GoogleFonts.inter(color: AppColors.textMuted, fontSize: 13),
        ),
      ),
      data: (tickets) {
        if (tickets.isEmpty) {
          return _buildEmptyState(context, currentBan != null, currentBan?.reason);
        }
        return Column(
          children: [
            if (currentBan != null) _ModalBlockedBanner(reason: currentBan.reason),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                itemCount: tickets.length,
                itemBuilder: (context, index) {
                  final ticket = tickets[index];
                  return _ModalTicketCard(
                    ticket: ticket,
                    isAdmin: false,
                    onTap: () {
                      final router = GoRouter.of(context);
                      onClose();
                      router.push('/requests/chat/${ticket.id}');
                    },
                  );
                },
              ),
            ),
            if (currentBan == null) _ModalNewRequestButton(onClose: onClose),
          ],
        );
      },
    );
  }

  Widget _buildEmptyState(BuildContext context, bool isBlocked, String? reason) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isBlocked) ...[
            _ModalBlockedBanner(reason: reason ?? ''),
            const SizedBox(height: 16),
          ],
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.12),
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.glassBorderRed),
            ),
            child: Icon(
              isBlocked ? Icons.block_rounded : Icons.support_agent_rounded,
              size: 34,
              color: AppColors.primaryOnGlass,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            isBlocked ? 'Messaging Restricted' : 'No Conversations Yet',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            isBlocked
                ? (reason != null && reason.isNotEmpty
                    ? 'Blocked by admin: $reason'
                    : 'You are currently blocked from opening new support requests.')
                : 'Request a movie or series, report a bug,\nor chat directly with DanieWatch Support.',
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(
              fontSize: 12.5,
              color: AppColors.textSecondary,
              height: 1.45,
            ),
          ),
          if (!isBlocked) ...[
            const SizedBox(height: 20),
            _ModalNewRequestButton(onClose: onClose),
          ],
        ],
      ),
    );
  }
}

class _ModalBlockedBanner extends StatelessWidget {
  final String reason;
  const _ModalBlockedBanner({required this.reason});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(14, 10, 14, 2),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.errorBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.glassBorderRed),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.block_rounded,
            size: 16,
            color: AppColors.primaryOnGlass,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              reason.isNotEmpty
                  ? 'Blocked by admin · $reason'
                  : 'You are blocked from sending support messages',
              style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Full admin ticket list — mirrors AdminSupportInboxScreen content
class _FullAdminTicketList extends ConsumerWidget {
  final VoidCallback onClose;
  const _FullAdminTicketList({required this.onClose});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ticketsAsync = ref.watch(allTicketsProvider);
    final bannedIds = ref.watch(bannedUserIdsProvider);

    return ticketsAsync.when(
      loading: () => const Center(
        child: Padding(
          padding: EdgeInsets.all(40),
          child: CircularProgressIndicator(
            color: AppColors.primary,
            strokeWidth: 2.2,
          ),
        ),
      ),
      error: (e, _) => Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'Error: $e',
          style: GoogleFonts.inter(color: AppColors.textMuted, fontSize: 13),
        ),
      ),
      data: (tickets) {
        if (tickets.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.inbox_rounded,
                  color: AppColors.textMuted.withValues(alpha: 0.45),
                  size: 38,
                ),
                const SizedBox(height: 10),
                Text(
                  'No support conversations yet',
                  style: GoogleFonts.inter(
                    color: AppColors.textMuted,
                    fontSize: 13.5,
                  ),
                ),
              ],
            ),
          );
        }
        return Column(
          children: [
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                itemCount: tickets.length,
                itemBuilder: (context, index) {
                  final ticket = tickets[index];
                  return _ModalTicketCard(
                    ticket: ticket,
                    isAdmin: true,
                    isUserBlocked: bannedIds.contains(ticket.userId),
                    onTap: () {
                      final router = GoRouter.of(context);
                      onClose();
                      router.push('/requests/chat/${ticket.id}');
                    },
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Full-featured ticket card for the support modal
class _ModalTicketCard extends StatelessWidget {
  final SupportTicket ticket;
  final bool isAdmin;
  final bool isUserBlocked;
  final VoidCallback onTap;

  const _ModalTicketCard({
    required this.ticket,
    required this.isAdmin,
    this.isUserBlocked = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isUnread = isAdmin ? ticket.unreadByAdmin : ticket.unreadByUser;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: AppColors.surfaceElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isUserBlocked
                ? AppColors.glassBorderRed
                : isUnread
                    ? AppColors.primary.withValues(alpha: 0.4)
                    : AppColors.rimSubtle,
            width: 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: ticket.categoryColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: ticket.categoryColor.withValues(alpha: 0.22),
                ),
              ),
              child: Icon(
                ticket.categoryIcon,
                color: ticket.categoryColor,
                size: 18,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          ticket.subject,
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 13.5,
                            fontWeight:
                                isUnread ? FontWeight.w700 : FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        ticket.timeAgo,
                        style: GoogleFonts.inter(
                          fontSize: 10.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                  if (ticket.lastMessagePreview != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      ticket.lastMessagePreview!,
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                        height: 1.3,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  const SizedBox(height: 7),
                  Row(
                    children: [
                      if (isAdmin && ticket.username != null) ...[
                        Text(
                          '@${ticket.username}',
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textMuted,
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (ticket.showStatusBadge) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: ticket.statusColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            ticket.statusLabel,
                            style: GoogleFonts.inter(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: ticket.statusColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (isAdmin && isUserBlocked) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.errorBg,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: AppColors.glassBorderRed),
                          ),
                          child: Text(
                            'Blocked',
                            style: GoogleFonts.inter(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.primaryOnGlass,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          ticket.categoryLabel,
                          style: GoogleFonts.inter(
                            fontSize: 10,
                            color: AppColors.textHint,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isUnread)
                        Container(
                          width: 7.5,
                          height: 7.5,
                          decoration: const BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: AppColors.primaryGlow,
                                blurRadius: 6,
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// New request button for the modal bottom
class _ModalNewRequestButton extends ConsumerWidget {
  final VoidCallback onClose;
  const _ModalNewRequestButton({required this.onClose});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
      child: GestureDetector(
        onTap: () {
          final router = GoRouter.of(context);
          onClose();
          router.push('/requests/new');
        },
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 13),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [AppColors.primary, AppColors.primaryHover],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: AppColors.glassHighlightRed),
            boxShadow: const [
              BoxShadow(
                color: AppColors.primaryGlow,
                blurRadius: 14,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.add_rounded, color: Colors.white, size: 19),
              const SizedBox(width: 7),
              Text(
                'New Support Request',
                style: GoogleFonts.plusJakartaSans(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


/// A nested PopScope that intercepts system back button to close global modals
/// when we are deeper in the navigation stack (e.g. Details page).
/// Without this, the inner Navigator would pop the page instead of closing the modal.
class ShellPopScope extends ConsumerWidget {
  final Widget child;
  const ShellPopScope({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final downloadState = ref.watch(downloadModalProvider);
    final filterState = ref.watch(filterModalProvider);
    final confirmState = ref.watch(confirmationModalProvider);
    final actorState = ref.watch(actorModalProvider);
    final batchZipState = ref.watch(batchZipModalProvider);
    final isSupportOpen = ref.watch(supportModalProvider);

    // When the support modal is open but user is on a support sub-route
    // (e.g. /requests/chat/... or /requests/new), allow normal back navigation
    // instead of closing the modal. The modal should persist while navigating
    // within the support flow.
    final location = GoRouterState.of(context).uri.toString();
    final isOnSupportSubRoute = location.startsWith('/requests/chat/') ||
        location.startsWith('/requests/new');
    final shouldInterceptSupport = isSupportOpen && !isOnSupportSubRoute;

    final isOtherModalOpen = downloadState.isOpen ||
        filterState.isOpen ||
        confirmState.isOpen ||
        actorState.isOpen ||
        batchZipState.isOpen;
    final isModalOpen = isOtherModalOpen || shouldInterceptSupport;

    return PopScope(
      canPop: !isModalOpen,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && isModalOpen) {
          if (shouldInterceptSupport) {
            ref.read(supportModalProvider.notifier).state = false;
          } else if (downloadState.isOpen) {
            ref.read(downloadModalProvider.notifier).state =
                const DownloadModalState();
          } else if (batchZipState.isOpen) {
            ref.read(batchZipModalProvider.notifier).state =
                const BatchZipModalState();
          } else if (confirmState.isOpen) {
            ref.read(confirmationModalProvider.notifier).state =
                const ConfirmationModalState();
          } else if (actorState.isOpen) {
            ref.read(actorModalProvider.notifier).state =
                const ActorModalState();
          } else if (filterState.isOpen) {
            if (filterState.view == FilterView.optionsList &&
                filterState.isSubMenu) {
              ref.read(filterModalProvider.notifier).state =
                  const FilterModalState(view: FilterView.mainPanel);
            } else {
              ref.read(filterModalProvider.notifier).state =
                  const FilterModalState(view: FilterView.none);
            }
          }
        }
      },
      child: child,
    );
  }
}

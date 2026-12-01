import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../presentation/screens/shell/app_shell.dart';
import '../../presentation/screens/home/home_screen.dart';
import '../../presentation/screens/search/search_screen.dart';
import '../../presentation/screens/details/details_screen.dart';
import '../../presentation/screens/watchlist/watchlist_screen.dart';
import '../../presentation/screens/downloads/downloads_screen.dart';
import '../../presentation/screens/splash/splash_screen.dart';
import '../../presentation/screens/profile/profile_screen.dart';
import '../../presentation/screens/profile/account_settings_screen.dart';
import '../../presentation/screens/profile/placeholder_screen.dart';
import '../../presentation/screens/profile/earn_money_screen.dart';
import '../../presentation/screens/admin/admin_console_screen.dart';
import '../../presentation/screens/admin/manage_entries_screen.dart';
import '../../presentation/screens/admin/admin_message_screen.dart';
import '../../presentation/screens/admin/manage_admins_screen.dart';
import '../../presentation/screens/admin/admin_support_inbox_screen.dart';
import '../../presentation/screens/profile/notification_settings_screen.dart';
import '../../presentation/screens/notifications/notifications_screen.dart';
import '../../presentation/screens/requests/request_list_screen.dart';
import '../../presentation/screens/requests/create_request_screen.dart';
import '../../presentation/screens/requests/request_chat_screen.dart';
import '../../presentation/providers/auth_provider.dart';
import '../../presentation/providers/admin_provider.dart';
import '../theme/app_theme.dart';

import '../../main.dart' show hasPersistedSession;

class AppRouter {
  static GlobalKey<NavigatorState> rootNavKey = GlobalKey<NavigatorState>();
}

/// Unified GPU-cheap page transition — subtle vertical arrival + fade.
/// Respects system reduced-motion settings and exits faster than it enters.
CustomTransitionPage<void> _quickPage(Widget child, GoRouterState state) {
  return CustomTransitionPage<void>(
    key: state.pageKey,
    child: ShellPopScope(child: child),
    transitionDuration: AppMotion.normal,
    reverseTransitionDuration: const Duration(milliseconds: 160),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (MediaQuery.disableAnimationsOf(context)) {
        return child;
      }
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppMotion.easeOut,
        reverseCurve: AppMotion.easeIn,
      );
      final slide = Tween<Offset>(
        begin: const Offset(0, 0.022),
        end: Offset.zero,
      ).animate(curved);

      return FadeTransition(
        opacity: curved,
        child: SlideTransition(position: slide, child: child),
      );
    },
  );
}

class RouterNotifier extends ChangeNotifier {
  final Ref _ref;

  RouterNotifier(this._ref) {
    // Notify GoRouter when user identity changes OR when authStateProvider
    // finishes loading with `null` (expired/revoked session), so an optimistic
    // `hasPersistedSession` boot doesn't stay trapped inside `/home`.
    _ref.listen(authStateProvider, (previous, next) {
      final prevId = previous?.valueOrNull?.id;
      final nextId = next.valueOrNull?.id;
      final settledNull = (previous == null || previous.isLoading) &&
          !next.isLoading &&
          nextId == null;
      if (prevId != nextId || settledNull) {
        if (!next.isLoading && nextId == null) {
          hasPersistedSession = false;
        }
        notifyListeners();
      }
    });

    // Re-evaluate admin route guards when admin status resolves/changes.
    _ref.listen(isAdminProvider, (previous, next) {
      if (previous?.valueOrNull != next.valueOrNull) {
        notifyListeners();
      }
    });
  }
}

final routerNotifierProvider = Provider<RouterNotifier>((ref) => RouterNotifier(ref));

final routerProvider = Provider<GoRouter>((ref) {
  final notifier = ref.watch(routerNotifierProvider);

  return GoRouter(
    navigatorKey: AppRouter.rootNavKey,
    // Skip splash entirely for returning logged-in users — instant home!
    initialLocation: hasPersistedSession ? '/home' : '/splash',
    refreshListenable: notifier,
    redirect: (context, state) {
      final location = state.uri.toString();

      // ── Intercept HTTPS deep links from Android App Links ──────────
      // Handles both new Vercel URLs (daniewatchapp.vercel.app/movie/123)
      // and legacy GitHub Pages URLs for backward compatibility.
      if (location.startsWith('https://') || location.startsWith('http://')) {
        final uri = Uri.tryParse(location);
        if (uri != null) {
          final segments = uri.pathSegments.toList();
          // Strip legacy GitHub Pages repo subpath prefix if present
          if (segments.isNotEmpty && segments.first == 'daniewatch-app.github.io') {
            segments.removeAt(0);
          }
          if (segments.length >= 2) {
            final mediaType = segments[0].toLowerCase();
            final id = segments[1];
            if ((mediaType == 'movie' || mediaType == 'tv') && int.tryParse(id) != null) {
              return '/details/$mediaType/$id';
            }
          }
        }
        // Unrecognised HTTPS link — go home instead of showing error
        return '/home';
      }

      // ── Intercept custom scheme deep links (daniewatch://movie/123) ──
      if (location.startsWith('daniewatch://')) {
        final uri = Uri.tryParse(location);
        if (uri != null) {
          String? mediaType;
          String? id;
          if (uri.host.isNotEmpty && uri.pathSegments.isNotEmpty) {
            mediaType = uri.host;
            id = uri.pathSegments.first;
          } else if (uri.pathSegments.length >= 2) {
            mediaType = uri.pathSegments[0];
            id = uri.pathSegments[1];
          }
          if (mediaType != null && id != null) {
            final normalized = mediaType.toLowerCase();
            if ((normalized == 'movie' || normalized == 'tv') && int.tryParse(id) != null) {
              return '/details/$normalized/$id';
            }
          }
        }
        return '/home';
      }

      final authState = ref.read(authStateProvider);
      // Use synchronous Supabase session check as fallback when the
      // StreamProvider hasn't emitted yet (still AsyncLoading).
      // Guard with try-catch: Supabase may not be initialized yet if
      // we skipped splash for a returning user.
      User? supabaseUser;
      try {
        supabaseUser = Supabase.instance.client.auth.currentUser;
      } catch (_) {
        // Supabase not ready yet — trust the persisted session flag
      }
      final user = authState.valueOrNull ?? supabaseUser;
      
      final bool isLoggedIn = user != null || hasPersistedSession;
      final bool onSplash = state.matchedLocation == '/splash';
      final bool onCallback = state.matchedLocation == '/login-callback';

      // Protection: if not logged in and trying to access an internal route
      if (!isLoggedIn && !onSplash && !onCallback) {
        return '/splash';
      }

      // Admin route guard: redirect non-admins away from admin/inbox screens
      final matched = state.matchedLocation;
      final isAdminRoute = matched.startsWith('/admin-console') ||
          matched == '/support-inbox';
      if (isAdminRoute) {
        final adminAsync = ref.read(isAdminProvider);
        if (!adminAsync.isLoading && adminAsync.valueOrNull != true) {
          return '/home';
        }
      }

      return null;
    },
    routes: [
      GoRoute(
        path: '/splash',
        builder: (context, state) => const SplashScreen(),
      ),
      // Silent callback route for Supabase OAuth redirects
      GoRoute(
        path: '/login-callback',
        builder: (context, state) {
          return const SizedBox.shrink(); 
        },
      ),
    // Stateful Shell Route for multi-branch navigation state preservation
    StatefulShellRoute.indexedStack(
      builder: (context, state, navigationShell) => 
          AppShell(navigationShell: navigationShell),
      branches: [
        // Home Branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/home',
              pageBuilder: (context, state) => _quickPage(const HomeScreen(), state),
            ),
            _detailsRoute(),
            GoRoute(
              path: '/notifications',
              pageBuilder: (context, state) => _quickPage(const NotificationsScreen(), state),
            ),
            GoRoute(
              path: '/notification-details/:mediaType/:id',
              pageBuilder: (context, state) {
                final mediaType = _normalizeMediaType(state.pathParameters['mediaType']);
                final id = int.tryParse(state.pathParameters['id'] ?? '');
                if (mediaType == null || id == null) {
                  return _quickPage(const HomeScreen(), state);
                }
                return _quickPage(
                  PopScope(
                    canPop: false,
                    onPopInvokedWithResult: (didPop, _) {
                      if (didPop) return;
                      context.go('/notifications');
                    },
                    child: DetailsScreen(tmdbId: id, mediaType: mediaType),
                  ),
                  state,
                );
              },
            ),
          ],
        ),
        // Search Branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/search',
              pageBuilder: (context, state) => _quickPage(const SearchScreen(), state),
            ),
            _detailsRoute(),
          ],
        ),
        // Watchlist Branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/watchlist',
              pageBuilder: (context, state) => _quickPage(const WatchlistScreen(), state),
            ),
            _detailsRoute(),
          ],
        ),
        // Downloads Branch
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/downloads',
              pageBuilder: (context, state) => _quickPage(const DownloadsScreen(), state),
            ),
            _detailsRoute(),
          ],
        ),
      ],
    ),
    GoRoute(
      path: '/profile',
      pageBuilder: (context, state) => _quickPage(const ProfileScreen(), state),
    ),
    GoRoute(
      path: '/earn-money',
      pageBuilder: (context, state) => _quickPage(const EarnMoneyScreen(), state),
    ),
    GoRoute(
      path: '/gip-course',
      pageBuilder: (context, state) => _quickPage(const EarnMoneyScreen(), state),
    ),
    GoRoute(
      path: '/account-settings',
      pageBuilder: (context, state) => _quickPage(const AccountSettingsScreen(), state),
    ),
    GoRoute(
      path: '/admin-console',
      pageBuilder: (context, state) => _quickPage(const AdminConsoleScreen(), state),
    ),
    GoRoute(
      path: '/admin-console/manage-entries/:category',
      pageBuilder: (context, state) {
        final category = state.pathParameters['category'] ?? 'newly_added';
        return _quickPage(ManageEntriesScreen(category: category), state);
      },
    ),
    GoRoute(
      path: '/admin-console/admin-message',
      pageBuilder: (context, state) => _quickPage(const AdminMessageScreen(), state),
    ),
    GoRoute(
      path: '/admin-console/manage-admins',
      pageBuilder: (context, state) => _quickPage(const ManageAdminsScreen(), state),
    ),
    GoRoute(
      path: '/notification-settings',
      pageBuilder: (context, state) => _quickPage(const NotificationSettingsScreen(), state),
    ),
    // ── Support Request Routes ──────────────────────────────────
    GoRoute(
      path: '/requests',
      pageBuilder: (context, state) => _quickPage(const RequestListScreen(), state),
    ),
    GoRoute(
      path: '/requests/new',
      pageBuilder: (context, state) => _quickPage(const CreateRequestScreen(), state),
    ),
    GoRoute(
      path: '/requests/chat/:ticketId',
      pageBuilder: (context, state) {
        final ticketId = state.pathParameters['ticketId']!;
        return _quickPage(RequestChatScreen(ticketId: ticketId), state);
      },
    ),
    GoRoute(
      path: '/support-inbox',
      pageBuilder: (context, state) => _quickPage(const AdminSupportInboxScreen(), state),
    ),

    // Top-level details route for deep links and notification card taps
    GoRoute(
      path: '/details/:mediaType/:id',
      pageBuilder: (context, state) {
        final mediaType = _normalizeMediaType(state.pathParameters['mediaType']);
        final id = int.tryParse(state.pathParameters['id'] ?? '');
        if (mediaType == null || id == null) {
          return _quickPage(const HomeScreen(), state);
        }
        return _quickPage(
          PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) return;
              context.go('/home');
            },
            child: DetailsScreen(tmdbId: id, mediaType: mediaType),
          ),
          state,
        );
      },
    ),
    GoRoute(
      path: '/security-settings',
      pageBuilder: (context, state) => _quickPage(const PlaceholderScreen(title: 'Security Settings'), state),
    ),
    GoRoute(
      path: '/placeholder/:title',
      pageBuilder: (context, state) {
        final title = state.pathParameters['title'] ?? 'Coming Soon';
        return _quickPage(PlaceholderScreen(title: title), state);
      },
    ),
  ],
    errorBuilder: (context, state) => PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        context.go('/home');
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppColors.error.withValues(alpha: 0.25),
                    ),
                  ),
                  child: const Icon(
                    Icons.error_outline_rounded,
                    color: AppColors.error,
                    size: 32,
                  ),
                ),
                const SizedBox(height: 18),
                const Text(
                  'Page Not Found',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  kDebugMode
                      ? state.error.toString()
                      : 'The page you requested could not be opened.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 28),
                ElevatedButton(
                  onPressed: () => context.go('/home'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 28,
                      vertical: 14,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: const Text('Back to Home'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
});

String? _normalizeMediaType(String? raw) {
  final lower = raw?.toLowerCase().trim();
  if (lower == 'movie' || lower == 'tv') return lower;
  if (lower == 'series' || lower == 'tv series') return 'tv';
  return null;
}

// Helper to keep details route definition DRY across branches
GoRoute _detailsRoute() {
  return GoRoute(
    path: '/details/:mediaType/:id',
    pageBuilder: (context, state) {
      final mediaType = _normalizeMediaType(state.pathParameters['mediaType']);
      final id = int.tryParse(state.pathParameters['id'] ?? '');
      if (mediaType == null || id == null) {
        return _quickPage(const HomeScreen(), state);
      }
      return _quickPage(DetailsScreen(tmdbId: id, mediaType: mediaType), state);
    },
  );
}

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import '../../providers/auth_provider.dart';
import '../../providers/admin_provider.dart';
import '../../providers/playback_settings_provider.dart';
import '../../providers/support_provider.dart';
import '../../widgets/user_avatar.dart';
import '../../widgets/settings_tile.dart';
import '../../../domain/models/user_profile.dart';
import '../../providers/watch_history_provider.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../core/utils/responsive.dart';
import '../../../core/utils/toast_utils.dart';
import '../../../core/utils/restart_widget.dart';
import '../../widgets/liquid_glass.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  bool _isEditing = false;
  late TextEditingController _usernameController;
  final FocusNode _usernameFocusNode = FocusNode();
  bool? _isUnique;
  bool _isValidating = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    final profile = ref.read(profileProvider).valueOrNull;
    _usernameController = TextEditingController(text: profile?.username);
    _usernameFocusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (!_usernameFocusNode.hasFocus && _isEditing) {
      _saveUsername();
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _usernameFocusNode.removeListener(_onFocusChange);
    _usernameFocusNode.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  void _onUsernameChanged(String value) {
    if (_debounce?.isActive ?? false) _debounce?.cancel();
    
    if (value.trim().isEmpty || value == ref.read(profileProvider).valueOrNull?.username) {
      setState(() {
        _isUnique = null;
        _isValidating = false;
      });
      return;
    }

    setState(() => _isValidating = true);
    
    _debounce = Timer(const Duration(milliseconds: 500), () async {
      final isUnique = await ref.read(profileProvider.notifier).isUsernameUnique(value.trim());
      if (mounted) {
        setState(() {
          _isUnique = isUnique;
          _isValidating = false;
        });
      }
    });
  }

  Future<void> _saveUsername() async {
    final profile = ref.read(profileProvider).valueOrNull;
    final oldName = profile?.username ?? '';
    final newName = _usernameController.text.trim();

    if (newName.isEmpty || newName == oldName) {
      setState(() => _isEditing = false);
      return;
    }

    if (_isUnique == true) {
      try {
        await ref.read(profileProvider.notifier).updateUsername(newName);
        if (mounted) setState(() => _isEditing = false);
      } catch (e) {
        _usernameController.text = oldName;
        if (mounted) {
          setState(() {
            _isEditing = false;
            _isUnique = null;
          });
          CustomToast.show(context, 'Failed to update username', type: ToastType.error);
        }
      }
    } else {
      _usernameController.text = oldName;
      setState(() {
        _isEditing = false;
        _isUnique = null;
      });
      if (newName.isNotEmpty) {
        CustomToast.show(context, 'Username is taken or already in use', type: ToastType.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider).valueOrNull;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/home');
            }
          },
        ),
        title: Text(
          'Profile',
          style: GoogleFonts.inter(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        child: Column(
          children: [
            const SizedBox(height: 16),
            _buildHeader(profile),
            const SizedBox(height: 32),
            _buildAllSettings(context, profile),
            const SizedBox(height: 24),
            _buildLogoutButton(context),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(UserProfile? profile) {
    return Column(
      children: [
        // Avatar with premium red glow (no hard border ring)
        Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              // Soft inner glow ring — pushed slightly down
              BoxShadow(
                color: const Color(0xFFFF3B30).withValues(alpha: 0.35),
                blurRadius: 14,
                spreadRadius: 1,
                offset: const Offset(0, 6),
              ),
              // Outer glow halo — pushed well below avatar
              BoxShadow(
                color: const Color(0xFFFF3B30).withValues(alpha: 0.20),
                blurRadius: 30,
                spreadRadius: 2,
                offset: const Offset(0, 12),
              ),
              // Deep shadow for depth
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 18,
                spreadRadius: 1,
                offset: const Offset(0, 14),
              ),
            ],
          ),
          child: const Hero(
            tag: 'profile-avatar',
            child: UserAvatar(size: 96, canEdit: true),
          ),
        ),
        SizedBox(height: Responsive(context).h(20)),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: Responsive(context).w(24)),
          child: TapRegion(
            onTapOutside: (_) {
              if (_isEditing) _saveUsername();
            },
            child: Column(
              children: [
                _isEditing ? _buildUsernameEditor() : _buildUsernameDisplay(profile),
                const SizedBox(height: 6),
                Text(
                  profile?.email ?? '',
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    color: AppColors.textMuted,
                    letterSpacing: 0.1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildUsernameDisplay(UserProfile? profile) {
    return GestureDetector(
      onTap: () => setState(() {
        _usernameController.text = profile?.username ?? '';
        _isEditing = true;
        _isUnique = null;
        _usernameFocusNode.requestFocus();
      }),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            profile?.username ?? 'User',
            style: GoogleFonts.plusJakartaSans(
              fontSize: 28,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: -0.8,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Icon(Icons.edit_outlined, color: Colors.white38, size: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildUsernameEditor() {
    return Stack(
      alignment: Alignment.centerRight,
      children: [
        TextField(
          controller: _usernameController,
          focusNode: _usernameFocusNode,
          autofocus: true,
          onChanged: _onUsernameChanged,
          onSubmitted: (_) => _saveUsername(),
          style: GoogleFonts.plusJakartaSans(
              fontSize: 26, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: -0.8),
          textAlign: TextAlign.center,
          decoration: InputDecoration(
            hintText: 'Username',
            hintStyle: const TextStyle(color: Colors.white24),
            border: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(horizontal: 40),
            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1))),
            focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: AppColors.primary)),
          ),
        ),
        if (_isValidating)
          const Padding(
            padding: EdgeInsets.only(right: 8.0),
            child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (_isUnique != null)
          _buildValidationIcon(),
      ],
    );
  }

  Widget _buildValidationIcon() {
    return Padding(
      padding: const EdgeInsets.only(right: 8.0),
      child: GestureDetector(
        onTap: _isUnique! ? null : () => CustomToast.show(context, 'Username is already taken', type: ToastType.error),
        child: Icon(
          _isUnique! ? Icons.check_circle_outline : Icons.cancel_outlined,
          color: _isUnique! ? Colors.green : Colors.red,
          size: 20,
        ),
      ),
    );
  }

  Widget _buildAllSettings(BuildContext context, UserProfile? profile) {
    final isAdminAsync = ref.watch(isAdminProvider);
    final isAdmin = isAdminAsync.valueOrNull ?? false;
    final historyEnabled = ref.watch(continueWatchingSettingsProvider);
    final playbackSettings = ref.watch(playbackSettingsProvider);

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: Responsive(context).w(20)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Admin section
          if (isAdmin) ...[
            _buildSectionHeader('ADMIN', const Color(0xFFFF6B6B)),
            const SizedBox(height: 8),
            SettingsTile(
              icon: Icons.admin_panel_settings_rounded,
              title: 'Admin Controls',
              infoText: 'Manage content, push notifications & users',
              accentColor: const Color(0xFFFF6B6B),
              onTap: () => context.push('/admin-console'),
            ),
            const SizedBox(height: 20),
          ],

          // General section
          _buildSectionHeader('GENERAL', AppColors.textMuted),
          const SizedBox(height: 8),
          SettingsTile(
            icon: Icons.person_outline_rounded,
            title: 'Account Settings',
            infoText: 'Email, password & login credentials',
            onTap: () => context.push('/account-settings'),
          ),
          SettingsTile(
            icon: Icons.notifications_none_rounded,
            title: 'Notifications',
            infoText: 'Manage push notification preferences',
            accentColor: const Color(0xFF7C3AED),
            onTap: () => context.push('/notification-settings'),
          ),
          SettingsTile(
            icon: Icons.monetization_on_outlined,
            title: 'Earn Money',
            infoText: 'TikTok Gaming Incentive Program Guide',
            accentColor: const Color(0xFF10B981),
            onTap: () => context.push('/earn-money'),
          ),

          const SizedBox(height: 20),

          // Playback & Downloads section
          _buildSectionHeader('PLAYBACK & DOWNLOADS', AppColors.textMuted),
          const SizedBox(height: 8),
          SettingsTile(
            icon: Icons.hd_rounded,
            title: 'Default Watch Quality',
            subtitle:
                '${playbackSettings.watchQuality.label} · Auto-fallback if unavailable',
            accentColor: AppColors.primary,
            trailing: _buildQualityValueBadge(
              playbackSettings.watchQuality.shortLabel,
              AppColors.primary,
            ),
            onTap: () => showWatchQualityPickerSheet(context, ref),
          ),
          SettingsTile(
            icon: Icons.download_for_offline_rounded,
            title: 'Default Download Quality',
            subtitle: playbackSettings.downloadQuality.isAlwaysAsk
                ? 'Always Ask · Choose quality before downloading'
                : '${playbackSettings.downloadQuality.label} · Auto-selects on download',
            accentColor: const Color(0xFF0EA5E9),
            trailing: _buildQualityValueBadge(
              playbackSettings.downloadQuality.shortLabel,
              const Color(0xFF0EA5E9),
            ),
            onTap: () => showDownloadQualityPickerSheet(context, ref),
          ),

          const SizedBox(height: 20),

          // Content section
          _buildSectionHeader('CONTENT', AppColors.textMuted),
          const SizedBox(height: 8),
          Consumer(
            builder: (context, ref, _) {
              final isAdminVal = isAdmin;
              if (isAdminVal) {
                final adminUnread = ref.watch(adminUnreadCountProvider);
                final blockedCount = ref.watch(bannedUserIdsProvider).length;
                return SettingsTile(
                  icon: Icons.support_agent_rounded,
                  title: 'Support Inbox',
                  infoText: blockedCount > 0
                      ? 'Manage user chats · $blockedCount blocked'
                      : 'View & manage user support requests',
                  accentColor: AppColors.primary,
                  trailing: adminUnread > 0
                      ? Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.glassBorderRed),
                          ),
                          child: Text(
                            '$adminUnread',
                            style: GoogleFonts.inter(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppColors.primaryOnGlass,
                            ),
                          ),
                        )
                      : null,
                  onTap: () => context.push('/support-inbox'),
                );
              }
              final unreadCount = ref.watch(userUnreadCountProvider);
              return SettingsTile(
                icon: Icons.support_agent_rounded,
                title: 'Support Chat',
                infoText: 'Submit content requests or report issues',
                accentColor: AppColors.primary,
                trailing: unreadCount > 0
                    ? Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppColors.glassBorderRed),
                        ),
                        child: Text(
                          '$unreadCount',
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primaryOnGlass,
                          ),
                        ),
                      )
                    : null,
                onTap: () => context.push('/requests'),
              );
            },
          ),
          SettingsTile(
            icon: Icons.history_rounded,
            title: 'Watch History',
            infoText: 'Show recently watched on homepage',
            accentColor: const Color(0xFFD97706),
            trailing: Switch.adaptive(
              value: historyEnabled,
              activeTrackColor: const Color(0xFFD97706),
              onChanged: (v) => ref.read(continueWatchingSettingsProvider.notifier).toggle(v),
            ),
            onTap: () => ref.read(continueWatchingSettingsProvider.notifier).toggle(!historyEnabled),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String label, Color color) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        label,
        style: GoogleFonts.inter(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color.withValues(alpha: 0.6),
          letterSpacing: 1.5,
        ),
      ),
    );
  }

  Widget _buildLogoutButton(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: Responsive(context).w(24)),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: LinearGradient(
            colors: [
              AppColors.primary.withValues(alpha: 0.9),
              AppColors.primary,
            ],
          ),
          boxShadow: [
            BoxShadow(
              color: AppColors.primary.withValues(alpha: 0.25),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            onTap: () => _handleLogout(context, ref),
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.logout_rounded, size: 18, color: Colors.white),
                  const SizedBox(width: 10),
                  Text(
                    'Sign Out',
                    style: GoogleFonts.inter(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.3,
                      color: Colors.white,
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

  Future<void> _handleLogout(BuildContext context, WidgetRef ref) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        child: LiquidGlass(
          borderRadius: 20,
          intensity: GlassIntensity.heavy,
          tintColor: AppColors.primary,
          tintOpacity: 0.05,
          enableAnimatedBorder: true,
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Sign Out', style: GoogleFonts.plusJakartaSans(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 20, letterSpacing: -0.5)),
              const SizedBox(height: 12),
              const Text('Are you sure you want to sign out?', style: TextStyle(color: Colors.white70, fontSize: 15)),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context, false),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: BorderSide(color: Colors.white.withValues(alpha: 0.15)),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(context, true),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 0,
                      ),
                      child: const Text('Sign Out', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    if (confirm == true) {
      if (!context.mounted) return;

      // Show lightweight sign-out overlay while session cleanup completes
      showGeneralDialog(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black,
        transitionDuration: const Duration(milliseconds: 250),
        pageBuilder: (context, anim1, anim2) {
          return PopScope(
            canPop: false,
            child: Scaffold(
              backgroundColor: Colors.black,
              body: FadeTransition(
                opacity: anim1,
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const CircularProgressIndicator(
                        valueColor: AlwaysStoppedAnimation<Color>(AppColors.primary),
                        strokeWidth: 2,
                      ),
                      const SizedBox(height: 24),
                      Text(
                        'SIGNING OUT...',
                        style: GoogleFonts.inter(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );

      await ref.read(profileProvider.notifier).signOut();

      // Restart the app from scratch using RestartWidget (will show the splash screen)
      if (context.mounted) {
        RestartWidget.restartApp(context);
      }
    }
  }

  Widget _buildQualityValueBadge(String label, Color accent) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: accent.withValues(alpha: 0.30)),
          ),
          child: Text(
            label,
            style: GoogleFonts.inter(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              fontFeatures: AppTheme.tabularNums,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Icon(
          Icons.chevron_right_rounded,
          color: AppColors.textMuted.withValues(alpha: 0.5),
          size: 20,
        ),
      ],
    );
  }
}

/// Opens the dark-themed bottom sheet picker for [DefaultWatchQuality].
Future<void> showWatchQualityPickerSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  HapticFeedback.lightImpact();
  final current = ref.read(playbackSettingsProvider).watchQuality;

  final chosen = await showModalBottomSheet<DefaultWatchQuality>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) {
      return _QualityPickerBottomSheet<DefaultWatchQuality>(
        title: 'Default Watch Quality',
        subtitle:
            'Preferred starting resolution for movies & episodes. Automatically falls back if a stream tier is unavailable.',
        headerIcon: Icons.hd_rounded,
        accentColor: AppColors.primary,
        options: DefaultWatchQuality.values,
        selected: current,
        labelOf: (o) => o.label,
        descriptionOf: (o) => o.description,
        badgeOf: (o) {
          switch (o) {
            case DefaultWatchQuality.auto:
              return 'AUTO';
            case DefaultWatchQuality.p1080:
              return 'FHD';
            case DefaultWatchQuality.p720:
              return 'HD';
            case DefaultWatchQuality.p480:
              return 'SD';
            case DefaultWatchQuality.p360:
              return 'SAVER';
          }
        },
        isRecommended: (o) => o == DefaultWatchQuality.p720,
      );
    },
  );

  if (chosen != null && chosen != current) {
    await ref.read(playbackSettingsProvider.notifier).setWatchQuality(chosen);
    if (context.mounted) {
      CustomToast.show(
        context,
        'Default watch quality: ${chosen.label}',
        type: ToastType.success,
        icon: Icons.hd_rounded,
      );
    }
  }
}

/// Opens the dark-themed bottom sheet picker for [DefaultDownloadQuality].
Future<void> showDownloadQualityPickerSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  HapticFeedback.lightImpact();
  final current = ref.read(playbackSettingsProvider).downloadQuality;

  final chosen = await showModalBottomSheet<DefaultDownloadQuality>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) {
      return _QualityPickerBottomSheet<DefaultDownloadQuality>(
        title: 'Default Download Quality',
        subtitle:
            'Pick "Always Ask" to choose each time, or select a fixed resolution to start downloads automatically.',
        headerIcon: Icons.download_for_offline_rounded,
        accentColor: const Color(0xFF0EA5E9),
        options: DefaultDownloadQuality.values,
        selected: current,
        labelOf: (o) => o.label,
        descriptionOf: (o) => o.description,
        badgeOf: (o) {
          switch (o) {
            case DefaultDownloadQuality.ask:
              return 'ASK';
            case DefaultDownloadQuality.p1080:
              return 'FHD';
            case DefaultDownloadQuality.p720:
              return 'HD';
            case DefaultDownloadQuality.p480:
              return 'SD';
            case DefaultDownloadQuality.p360:
              return 'SAVER';
          }
        },
        isRecommended: (o) => o == DefaultDownloadQuality.p720,
      );
    },
  );

  if (chosen != null && chosen != current) {
    await ref
        .read(playbackSettingsProvider.notifier)
        .setDownloadQuality(chosen);
    if (context.mounted) {
      CustomToast.show(
        context,
        chosen.isAlwaysAsk
            ? 'Download quality set to Always Ask'
            : 'Default download quality: ${chosen.label}',
        type: ToastType.success,
        icon: Icons.download_done_rounded,
      );
    }
  }
}

class _QualityPickerBottomSheet<T> extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData headerIcon;
  final Color accentColor;
  final List<T> options;
  final T selected;
  final String Function(T option) labelOf;
  final String Function(T option) descriptionOf;
  final String Function(T option) badgeOf;
  final bool Function(T option)? isRecommended;

  const _QualityPickerBottomSheet({
    required this.title,
    required this.subtitle,
    required this.headerIcon,
    required this.accentColor,
    required this.options,
    required this.selected,
    required this.labelOf,
    required this.descriptionOf,
    required this.badgeOf,
    this.isRecommended,
  });

  @override
  Widget build(BuildContext context) {
    final maxSheetHeight = MediaQuery.sizeOf(context).height * 0.85;

    return Container(
      constraints: BoxConstraints(maxHeight: maxSheetHeight),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        border: Border(
          top: BorderSide(color: AppColors.rimMedium, width: 1),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              // Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(
                        color: accentColor.withValues(alpha: 0.30),
                      ),
                    ),
                    child: Icon(headerIcon, color: accentColor, size: 21),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      title,
                      style: GoogleFonts.plusJakartaSans(
                        color: AppColors.textPrimary,
                        fontSize: 18.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.textMuted,
                      size: 20,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                style: GoogleFonts.inter(
                  color: AppColors.textSecondary,
                  fontSize: 12.5,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 18),
              // Option tiles
              ...options.map((option) {
                final isSelected = option == selected;
                final recommended = isRecommended?.call(option) ?? false;

                return Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        Navigator.of(context).pop(option);
                      },
                      child: AnimatedContainer(
                        duration: AppMotion.fast,
                        curve: AppMotion.easeOut,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 13,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? accentColor.withValues(alpha: 0.13)
                              : AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: isSelected
                                ? accentColor.withValues(alpha: 0.85)
                                : AppColors.rimSubtle,
                            width: isSelected ? 1.4 : 1.0,
                          ),
                        ),
                        child: Row(
                          children: [
                            // Tier badge pill
                            Container(
                              width: 54,
                              padding: const EdgeInsets.symmetric(vertical: 7),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? accentColor.withValues(alpha: 0.22)
                                    : Colors.white.withValues(alpha: 0.05),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isSelected
                                      ? accentColor.withValues(alpha: 0.45)
                                      : Colors.white.withValues(alpha: 0.08),
                                ),
                              ),
                              child: Text(
                                badgeOf(option),
                                style: GoogleFonts.inter(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.6,
                                  color: isSelected
                                      ? Colors.white
                                      : AppColors.textSecondary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 13),
                            // Label + description
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          labelOf(option),
                                          style: GoogleFonts.plusJakartaSans(
                                            color: AppColors.textPrimary,
                                            fontSize: 15,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: -0.2,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      if (recommended) ...[
                                        const SizedBox(width: 7),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6.5,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: AppColors.success
                                                .withValues(alpha: 0.14),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            border: Border.all(
                                              color: AppColors.success
                                                  .withValues(alpha: 0.35),
                                            ),
                                          ),
                                          child: Text(
                                            'BEST',
                                            style: GoogleFonts.inter(
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w800,
                                              letterSpacing: 0.4,
                                              color: AppColors.success,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    descriptionOf(option),
                                    style: GoogleFonts.inter(
                                      color: AppColors.textMuted,
                                      fontSize: 12,
                                      height: 1.3,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            Icon(
                              isSelected
                                  ? Icons.check_circle_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              color: isSelected
                                  ? accentColor
                                  : Colors.white.withValues(alpha: 0.22),
                              size: 22,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../providers/auth_provider.dart';
import '../../providers/playback_settings_provider.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../../core/utils/toast_utils.dart';
import '../../widgets/settings_tile.dart';
import 'profile_screen.dart';

class AccountSettingsScreen extends ConsumerWidget {
  const AccountSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(profileProvider).valueOrNull;
    final playbackSettings = ref.watch(playbackSettingsProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Account Settings'),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _buildSectionHeader('Playback & Downloads'),
          const SizedBox(height: 12),
          SettingsTile(
            icon: Icons.hd_rounded,
            title: 'Default Watch Quality',
            subtitle:
                '${playbackSettings.watchQuality.label} · Auto-fallback if unavailable',
            accentColor: AppColors.primary,
            onTap: () => showWatchQualityPickerSheet(context, ref),
          ),
          SettingsTile(
            icon: Icons.download_for_offline_rounded,
            title: 'Default Download Quality',
            subtitle: playbackSettings.downloadQuality.isAlwaysAsk
                ? 'Always Ask · Choose quality before downloading'
                : '${playbackSettings.downloadQuality.label} · Auto-selects on download',
            accentColor: const Color(0xFF0EA5E9),
            onTap: () => showDownloadQualityPickerSheet(context, ref),
          ),
          const SizedBox(height: 28),
          _buildSectionHeader('Profile Information'),
          const SizedBox(height: 12),
          Opacity(
            opacity: 0.4,
            child: SettingsTile(
              icon: Icons.email_rounded,
              title: 'Email Address',
              subtitle: profile?.email ?? 'Not set',
              onTap: () => CustomToast.show(
                context,
                'Account management is handled via Google',
                type: ToastType.info,
              ),
            ),
          ),
          const SizedBox(height: 28),
          _buildSectionHeader('Security & Credentials'),
          const SizedBox(height: 12),
          Opacity(
            opacity: 0.4,
            child: SettingsTile(
              icon: Icons.lock_reset_rounded,
              title: 'Change Password',
              subtitle: 'Update your login credentials',
              onTap: () => CustomToast.show(
                context,
                'Feature not available right now',
                type: ToastType.info,
              ),
            ),
          ),
          Opacity(
            opacity: 0.4,
            child: SettingsTile(
              icon: Icons.send_to_mobile_rounded,
              title: 'Password Reset Link',
              subtitle: 'Send a secure link to your email',
              onTap: () => CustomToast.show(
                context,
                'Feature not available right now',
                type: ToastType.info,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title.toUpperCase(),
        style: GoogleFonts.inter(
          fontSize: 12,
          fontWeight: FontWeight.bold,
          color: AppColors.textMuted,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

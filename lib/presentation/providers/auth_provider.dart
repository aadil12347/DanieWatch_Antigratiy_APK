import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/config/env.dart';
import '../../domain/models/user_profile.dart';
import '../../data/local/database.dart';
import '../../main.dart' show supabaseReady, hasPersistedSession;

/// Safe lazy getter for SupabaseClient.
SupabaseClient? get safeSupabaseClient {
  try {
    return Supabase.instance.client;
  } catch (_) {
    return null;
  }
}

/// Fallback lazy getter (for call sites that require non-null).
SupabaseClient get supabaseClient => Supabase.instance.client;

/// Provides the current Supabase User.
/// Waits for Supabase to be ready before subscribing to the auth stream.
final authStateProvider = StreamProvider<User?>((ref) async* {
  try {
    // Wait until Supabase is initialized (runs in background in main.dart)
    await supabaseReady.future;
    final client = safeSupabaseClient;
    if (client != null) {
      yield* client.auth.onAuthStateChange.map((event) => event.session?.user);
    } else {
      yield null;
    }
  } catch (_) {
    yield null;
  }
});

/// Provides the current session
final sessionProvider = Provider<Session?>((ref) {
  try {
    if (!supabaseReady.isCompleted) return null;
    return safeSupabaseClient?.auth.currentSession;
  } catch (_) {
    return null;
  }
});

/// Synchronous fallback: checks Supabase's in-memory current user.
/// Used by splash screen when the auth stream hasn't emitted yet.
final currentUserProvider = Provider<User?>((ref) {
  ref.watch(authStateProvider);
  try {
    if (!supabaseReady.isCompleted) return null;
    return safeSupabaseClient?.auth.currentUser;
  } catch (_) {
    return null;
  }
});

/// Notifier for the User Profile
class ProfileNotifier extends AsyncNotifier<UserProfile?> {
  @override
  Future<UserProfile?> build() async {
    final user = ref.watch(authStateProvider).valueOrNull;
    if (user == null) return null;

    return _fetchProfile(user.id);
  }

  Future<UserProfile?> _fetchProfile(String userId) async {
    try {
      await supabaseReady.future;
      final data = await supabaseClient
          .from('profiles')
          .select()
          .eq('id', userId)
          .single();
      return UserProfile.fromJson(data);
    } catch (e) {
      debugPrint('Fetch profile error: $e');
      return null;
    }
  }

  /// Check if a username is unique (case-insensitive)
  Future<bool> isUsernameUnique(String username) async {
    await supabaseReady.future;
    final res = await supabaseClient
        .from('profiles')
        .select('username')
        .ilike('username', username.trim())
        .limit(1);
    return res.isEmpty;
  }

  /// Signup with Email and Password
  Future<void> signUp({
    required String email,
    required String password,
    required String username,
  }) async {
    final unique = await isUsernameUnique(username);
    if (!unique) {
      throw Exception('Username already taken.');
    }

    // 1. Sign up the user
    final response = await supabaseClient.auth.signUp(
      email: email,
      password: password,
      data: {'username': username},
    );

    // 2. If signup is successful and we have a session, it means email confirmation is OFF.
    // If we have a user but NO session, it means "Confirm Email" is ON.
    if (response.user != null) {
      if (response.session != null) {
        // Confirmation OFF: User is already logged in. 
        // Set flag for security setup (requested by user for post-signup flow)
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('needs_security_setup', true);
      } else {
        // Confirmation ON: User needs to check email. 
        // We do NOT attempt auto-login here because it would fail.
        print('Signup successful, but session is null - email confirmation required.');
      }
    }

    ref.invalidateSelf();
  }

  /// Sign In with Email and Password
  Future<void> signIn({
    required String email,
    required String password,
  }) async {
    try {
      await supabaseClient.auth.signInWithPassword(
        email: email,
        password: password,
      );
      // Persist session flag for instant startup next launch
      hasPersistedSession = true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('has_session', true);
      ref.invalidateSelf();
    } catch (e) {
      debugPrint('Sign In Error: $e');
      rethrow;
    }
  }

  /// sign In with Google (Native Modal)
  Future<void> signInWithGoogle() async {
    try {
      final googleSignIn = GoogleSignIn(
        serverClientId: Env.googleWebClientId,
      );
      
      // Always sign out of Google first to force account picker
      await googleSignIn.signOut();
      
      final googleUser = await googleSignIn.signIn();
      if (googleUser == null) return; // User canceled

      final googleAuth = await googleUser.authentication;
      final accessToken = googleAuth.accessToken;
      final idToken = googleAuth.idToken;

      if (idToken == null) {
        throw Exception('No ID Token found.');
      }

      await supabaseClient.auth.signInWithIdToken(
        provider: OAuthProvider.google,
        idToken: idToken,
        accessToken: accessToken,
      );
      // Persist session flag for instant startup next launch
      hasPersistedSession = true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('has_session', true);
      ref.invalidateSelf();
    } catch (e) {
      rethrow;
    }
  }

  /// Verify OTP for signup or login
  Future<void> verifyOtp({
    required String email,
    required String token,
    OtpType type = OtpType.signup,
  }) async {
    try {
      await supabaseClient.auth.verifyOTP(
        email: email,
        token: token,
        type: type,
      );
      ref.invalidateSelf();
    } catch (e) {
      print('OTP Verification Error: $e');
      rethrow;
    }
  }

  /// Sign Out and clear user-scoped data while preserving device downloads,
  /// watch history, update APK pointers, and scraper/domain caches.
  Future<void> signOut() async {
    try {
      await clearAllAppData();
    } catch (e) {
      debugPrint('Sign out error: $e');
      hasPersistedSession = false;
      ref.invalidateSelf();
      rethrow;
    }
  }

  /// Clears user auth/session data without wiping device-wide downloads,
  /// watch history, FAB coordinates, or pending APK update files.
  Future<void> clearAllAppData() async {
    hasPersistedSession = false;

    // 1. Supabase Sign Out
    try {
      await safeSupabaseClient?.auth.signOut();
    } catch (e) {
      debugPrint('Supabase signOut error: $e');
    }

    // 2. Google Sign Out
    try {
      final googleSignIn = GoogleSignIn();
      if (await googleSignIn.isSignedIn()) {
        await googleSignIn.signOut();
      }
    } catch (e) {
      debugPrint('Google signOut error: $e');
    }

    // 3. Clear user-scoped SQLite tables (watchlist/continue_watching; keeps tmdb_cache)
    try {
      final db = await AppDatabase.instance.database;
      await db.delete('watchlist');
      await db.delete('continue_watching');
    } catch (e) {
      debugPrint('SQLite user data clear error: $e');
    }

    // 4. Remove only auth/user-specific SharedPreferences keys
    // (preserves download_items, daniewatch_watch_history, update_apk_path, etc.)
    try {
      final prefs = await SharedPreferences.getInstance();
      const authKeys = <String>[
        'has_session',
        'needs_security_setup',
        'hidden_tickets_user',
        'hidden_tickets_admin',
        'local_notifications',
        'recent_searches_list',
      ];
      for (final key in authKeys) {
        await prefs.remove(key);
      }
    } catch (e) {
      debugPrint('Prefs user data clear error: $e');
    }

    ref.invalidateSelf();
  }

  /// Reset Password
  Future<void> resetPassword(String email) async {
    await supabaseClient.auth.resetPasswordForEmail(email, redirectTo: kIsWeb ? null : 'io.supabase.daniewatch://login-callback/');
  }

  /// Update Password (specifically for recovery or manual change)
  Future<void> updatePassword(String newPassword) async {
    await supabaseClient.auth.updateUser(
      UserAttributes(password: newPassword),
    );
    ref.invalidateSelf();
  }

  /// Update Email
  Future<void> updateEmail(String newEmail) async {
    await supabaseClient.auth.updateUser(
      UserAttributes(email: newEmail),
    );
    ref.invalidateSelf();
  }

  /// Update Username
  Future<void> updateUsername(String newUsername) async {
    final user = supabaseClient.auth.currentUser;
    if (user == null) return;

    final unique = await isUsernameUnique(newUsername);
    if (!unique) {
      throw Exception('Username already taken.');
    }

    await supabaseClient
        .from('profiles')
        .update({'username': newUsername})
        .eq('id', user.id);
    
    ref.invalidateSelf();
  }

  /// Upload Avatar
  Future<void> uploadAvatar(String filePath) async {
    final user = supabaseClient.auth.currentUser;
    if (user == null) return;

    final file = File(filePath);
    final fileExt = filePath.split('.').last;
    final fileName = '${user.id}/${DateTime.now().millisecondsSinceEpoch}.$fileExt';

    // 1. Upload to Storage
    await supabaseClient.storage.from('avatars').upload(
          fileName,
          file,
          fileOptions: const FileOptions(cacheControl: '3600', upsert: true),
        );

    // 2. Get Public URL
    final avatarUrl = supabaseClient.storage.from('avatars').getPublicUrl(fileName);

    // 3. Update Profile
    await supabaseClient
        .from('profiles')
        .update({'avatar_url': avatarUrl})
        .eq('id', user.id);
    
    ref.invalidateSelf();
  }

  /// Delete Avatar
  Future<void> deleteAvatar() async {
    final user = supabaseClient.auth.currentUser;
    if (user == null) return;

    final profile = state.valueOrNull;
    final avatarUrl = profile?.avatarUrl;
    if (avatarUrl == null || avatarUrl.isEmpty) return;

    // Only delete from Supabase Storage if the URL points to our 'avatars' bucket
    // (external Google OAuth avatar URLs don't have an 'avatars' bucket path).
    final uri = Uri.tryParse(avatarUrl);
    if (uri != null) {
      final idx = uri.pathSegments.indexOf('avatars');
      if (idx >= 0 && idx + 1 < uri.pathSegments.length) {
        final fileName = uri.pathSegments.sublist(idx + 1).join('/');
        await supabaseClient.storage.from('avatars').remove([fileName]);
      }
    }

    // Update Profile
    await supabaseClient
        .from('profiles')
        .update({'avatar_url': null})
        .eq('id', user.id);

    ref.invalidateSelf();
  }
}

final profileProvider = AsyncNotifierProvider<ProfileNotifier, UserProfile?>(
  () => ProfileNotifier(),
);

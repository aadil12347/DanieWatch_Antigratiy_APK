import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:daniewatch_app/presentation/providers/playback_settings_provider.dart';
import 'package:daniewatch_app/presentation/providers/watch_history_provider.dart';
import 'package:daniewatch_app/presentation/screens/video_player/frame_capture_helper.dart';

void main() {
  group('PlaybackSettingsProvider & PlaybackQualityHelper', () {
    test('defaults to 720p watch quality and Always Ask download quality, and persists updates', () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      // Initial defaults
      final initial = container.read(playbackSettingsProvider);
      expect(initial.watchQuality, DefaultWatchQuality.p720);
      expect(initial.downloadQuality, DefaultDownloadQuality.ask);

      final notifier = container.read(playbackSettingsProvider.notifier);
      await notifier.setWatchQuality(DefaultWatchQuality.p1080);
      await notifier.setDownloadQuality(DefaultDownloadQuality.p720);

      final updated = container.read(playbackSettingsProvider);
      expect(updated.watchQuality, DefaultWatchQuality.p1080);
      expect(updated.downloadQuality, DefaultDownloadQuality.p720);

      // Verify persistence in a fresh container & static helpers
      final savedWatch = await PlaybackSettingsNotifier.loadSavedWatchQuality();
      expect(savedWatch, DefaultWatchQuality.p1080);
      final savedDownload =
          await PlaybackSettingsNotifier.loadSavedDownloadQuality();
      expect(savedDownload, DefaultDownloadQuality.p720);

      final container2 = ProviderContainer();
      addTearDown(container2.dispose);
      await container2.read(playbackSettingsProvider.notifier).ready;
      final rehydrated = container2.read(playbackSettingsProvider);
      expect(rehydrated.isLoaded, isTrue);
      expect(rehydrated.watchQuality, DefaultWatchQuality.p1080);
      expect(rehydrated.downloadQuality, DefaultDownloadQuality.p720);
    });

    test('canonicalFallbackOrder and rankHeights cascade from preferred tier', () {
      expect(
        PlaybackQualityHelper.canonicalFallbackOrder('720p'),
        ['720p', '1080p', '480p', '360p', 'auto'],
      );
      expect(
        PlaybackQualityHelper.rankHeights(
          [360, 480, 540, 720, 1080],
          preferredQuality: '720p',
        ),
        [720, 1080, 540, 480, 360],
      );
      expect(
        PlaybackQualityHelper.rankResolutionLabels(
          ['480p', '1080p', '360p'],
          preferredQuality: '720p',
        ),
        ['1080p', '480p', '360p'],
      );
    });

    test('parseHeight handles standard labels and widescreen cinemascope WxH dimensions', () {
      expect(PlaybackQualityHelper.parseHeight('720p HD'), 720);
      expect(PlaybackQualityHelper.parseHeight('1920x1080'), 1080);
      expect(PlaybackQualityHelper.parseHeight('1920x800'), 1080);
      expect(PlaybackQualityHelper.parseHeight('1280x534'), 720);
      expect(PlaybackQualityHelper.parseHeight('4K UHD'), 2160);
    });
  });

  group('Continue Watching 3s reverse resume & frame capture filename', () {
    test('WatchHistoryItem.computeResumePosition rewinds 3 seconds and clamps at 0', () {
      expect(WatchHistoryItem.computeResumePosition(42.5), closeTo(39.5, 0.001));
      expect(WatchHistoryItem.computeResumePosition(3.0), 0.0);
      expect(WatchHistoryItem.computeResumePosition(1.8), 0.0);
      expect(WatchHistoryItem.computeResumePosition(0.0), 0.0);
      expect(WatchHistoryItem.computeResumePosition(-5.0), 0.0);

      final item = WatchHistoryItem(
        tmdbId: 1480665,
        mediaType: 'movie',
        title: 'The Hunchback: Soul of Paris',
        currentTime: 18.2,
        duration: 6360.0,
        thumbnailPath: '/data/user/0/com.daniewatch.app/files/continue_thumbnails/cw_1480665_0_0.png',
        timestamp: 1700000000000,
      );
      expect(item.resumeStartSeconds, closeTo(15.2, 0.001));
    });

    test('VideoFrameCaptureHelper.buildFileName formats canonical movie and TV filenames', () {
      expect(
        VideoFrameCaptureHelper.buildFileName(tmdbId: 1480665),
        'cw_1480665_0_0.png',
      );
      expect(
        VideoFrameCaptureHelper.buildFileName(tmdbId: 94997, season: 2, episode: 4),
        'cw_94997_2_4.png',
      );
    });
  });
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// User's preferred default video playback resolution.
///
/// Persisted in `SharedPreferences` via [playbackSettingsProvider].
/// Defaults to [DefaultWatchQuality.p720] (`'720p'`).
enum DefaultWatchQuality {
  auto(
    value: 'auto',
    label: 'Auto',
    shortLabel: 'Auto',
    description: 'Adapts automatically to your network speed',
    targetHeight: null,
  ),
  p1080(
    value: '1080p',
    label: '1080p Full HD',
    shortLabel: '1080p',
    description: 'Sharpest picture · Higher data usage',
    targetHeight: 1080,
  ),
  p720(
    value: '720p',
    label: '720p HD',
    shortLabel: '720p',
    description: 'Recommended balance of clarity & fast start',
    targetHeight: 720,
  ),
  p480(
    value: '480p',
    label: '480p SD',
    shortLabel: '480p',
    description: 'Smooth playback on slower connections',
    targetHeight: 480,
  ),
  p360(
    value: '360p',
    label: '360p Data Saver',
    shortLabel: '360p',
    description: 'Uses minimal mobile data',
    targetHeight: 360,
  );

  final String value;
  final String label;
  final String shortLabel;
  final String description;
  final int? targetHeight;

  const DefaultWatchQuality({
    required this.value,
    required this.label,
    required this.shortLabel,
    required this.description,
    required this.targetHeight,
  });

  static const DefaultWatchQuality defaultValue = DefaultWatchQuality.p720;

  bool get isAuto => this == DefaultWatchQuality.auto;

  /// Canonical fallback tier list starting with this preference.
  List<String> get fallbackChain =>
      PlaybackQualityHelper.canonicalFallbackOrder(value);

  static DefaultWatchQuality fromValue(String? raw) {
    if (raw == null || raw.trim().isEmpty) return defaultValue;
    final normalized = raw.trim().toLowerCase();
    for (final option in DefaultWatchQuality.values) {
      if (option.value == normalized) return option;
    }
    if (normalized == 'auto' || normalized == 'adaptive') {
      return DefaultWatchQuality.auto;
    }
    final h = PlaybackQualityHelper.parseHeight(normalized);
    if (h != null) {
      if (h >= 1000) return DefaultWatchQuality.p1080;
      if (h >= 680) return DefaultWatchQuality.p720;
      if (h >= 440) return DefaultWatchQuality.p480;
      return DefaultWatchQuality.p360;
    }
    return defaultValue;
  }
}

/// User's preferred default download resolution.
///
/// Persisted in `SharedPreferences` via [playbackSettingsProvider].
/// Defaults to [DefaultDownloadQuality.ask] (`'ask'`), allowing users to either
/// pick per-download or auto-select a fixed resolution tier.
enum DefaultDownloadQuality {
  ask(
    value: 'ask',
    label: 'Always Ask',
    shortLabel: 'Always Ask',
    description: 'Choose quality & file size before each download',
    targetHeight: null,
  ),
  p1080(
    value: '1080p',
    label: '1080p Full HD',
    shortLabel: '1080p',
    description: 'Best offline cinema quality · Larger file size',
    targetHeight: 1080,
  ),
  p720(
    value: '720p',
    label: '720p HD',
    shortLabel: '720p',
    description: 'Crisp HD clarity · Balanced storage size',
    targetHeight: 720,
  ),
  p480(
    value: '480p',
    label: '480p SD',
    shortLabel: '480p',
    description: 'Compact downloads · Saves device storage',
    targetHeight: 480,
  ),
  p360(
    value: '360p',
    label: '360p Data Saver',
    shortLabel: '360p',
    description: 'Smallest files · Fastest downloads',
    targetHeight: 360,
  );

  final String value;
  final String label;
  final String shortLabel;
  final String description;
  final int? targetHeight;

  const DefaultDownloadQuality({
    required this.value,
    required this.label,
    required this.shortLabel,
    required this.description,
    required this.targetHeight,
  });

  static const DefaultDownloadQuality defaultValue = DefaultDownloadQuality.ask;

  bool get isAlwaysAsk => this == DefaultDownloadQuality.ask;

  /// Canonical fallback tier list starting with this preference
  /// (defaults to 720p cascade when set to `'ask'`).
  List<String> get fallbackChain => PlaybackQualityHelper.canonicalFallbackOrder(
        isAlwaysAsk ? '720p' : value,
      );

  static DefaultDownloadQuality fromValue(String? raw) {
    if (raw == null || raw.trim().isEmpty) return defaultValue;
    final normalized = raw.trim().toLowerCase();
    for (final option in DefaultDownloadQuality.values) {
      if (option.value == normalized) return option;
    }
    if (normalized == 'ask' || normalized == 'always_ask') {
      return DefaultDownloadQuality.ask;
    }
    final h = PlaybackQualityHelper.parseHeight(normalized);
    if (h != null) {
      if (h >= 1000) return DefaultDownloadQuality.p1080;
      if (h >= 680) return DefaultDownloadQuality.p720;
      if (h >= 440) return DefaultDownloadQuality.p480;
      return DefaultDownloadQuality.p360;
    }
    return defaultValue;
  }
}

/// Immutable snapshot of watch & download quality preferences.
class PlaybackSettingsState {
  final DefaultWatchQuality watchQuality;
  final DefaultDownloadQuality downloadQuality;
  final bool isLoaded;

  const PlaybackSettingsState({
    this.watchQuality = DefaultWatchQuality.defaultValue,
    this.downloadQuality = DefaultDownloadQuality.defaultValue,
    this.isLoaded = false,
  });

  String get watchQualityValue => watchQuality.value;
  String get downloadQualityValue => downloadQuality.value;

  PlaybackSettingsState copyWith({
    DefaultWatchQuality? watchQuality,
    DefaultDownloadQuality? downloadQuality,
    bool? isLoaded,
  }) {
    return PlaybackSettingsState(
      watchQuality: watchQuality ?? this.watchQuality,
      downloadQuality: downloadQuality ?? this.downloadQuality,
      isLoaded: isLoaded ?? this.isLoaded,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlaybackSettingsState &&
        other.watchQuality == watchQuality &&
        other.downloadQuality == downloadQuality &&
        other.isLoaded == isLoaded;
  }

  @override
  int get hashCode => Object.hash(watchQuality, downloadQuality, isLoaded);
}

/// Persists [PlaybackSettingsState] to [SharedPreferences].
class PlaybackSettingsNotifier extends StateNotifier<PlaybackSettingsState> {
  static const String watchQualityPrefsKey =
      'daniewatch_default_watch_quality';
  static const String downloadQualityPrefsKey =
      'daniewatch_default_download_quality';

  late final Future<void> _loadFuture;

  PlaybackSettingsNotifier() : super(const PlaybackSettingsState()) {
    _loadFuture = _load();
  }

  /// Completes once persisted preferences have been hydrated from disk.
  Future<void> get ready => _loadFuture;

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final savedWatch = prefs.getString(watchQualityPrefsKey);
    final savedDownload = prefs.getString(downloadQualityPrefsKey);
    if (!mounted) return;
    state = PlaybackSettingsState(
      watchQuality: DefaultWatchQuality.fromValue(savedWatch),
      downloadQuality: DefaultDownloadQuality.fromValue(savedDownload),
      isLoaded: true,
    );
  }

  /// Direct helper for non-Riverpod controllers (e.g. `PlayerController`)
  /// that need guaranteed hydrated watch quality without a `WidgetRef`.
  static Future<DefaultWatchQuality> loadSavedWatchQuality() async {
    final prefs = await SharedPreferences.getInstance();
    return DefaultWatchQuality.fromValue(prefs.getString(watchQualityPrefsKey));
  }

  /// Direct helper for non-Riverpod callers to read saved download quality.
  static Future<DefaultDownloadQuality> loadSavedDownloadQuality() async {
    final prefs = await SharedPreferences.getInstance();
    return DefaultDownloadQuality.fromValue(
      prefs.getString(downloadQualityPrefsKey),
    );
  }

  Future<void> setWatchQuality(DefaultWatchQuality quality) async {
    state = state.copyWith(watchQuality: quality, isLoaded: true);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(watchQualityPrefsKey, quality.value);
  }

  Future<void> setWatchQualityByValue(String value) =>
      setWatchQuality(DefaultWatchQuality.fromValue(value));

  Future<void> setDownloadQuality(DefaultDownloadQuality quality) async {
    state = state.copyWith(downloadQuality: quality, isLoaded: true);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(downloadQualityPrefsKey, quality.value);
  }

  Future<void> setDownloadQualityByValue(String value) =>
      setDownloadQuality(DefaultDownloadQuality.fromValue(value));
}

/// Primary Riverpod state notifier provider for playback & download quality settings.
final playbackSettingsProvider =
    StateNotifierProvider<PlaybackSettingsNotifier, PlaybackSettingsState>(
  (ref) => PlaybackSettingsNotifier(),
);

/// Convenience selector provider for the user's [DefaultWatchQuality].
final defaultWatchQualityProvider = Provider<DefaultWatchQuality>(
  (ref) => ref.watch(playbackSettingsProvider.select((s) => s.watchQuality)),
);

/// Convenience selector provider for the user's [DefaultDownloadQuality].
final defaultDownloadQualityProvider = Provider<DefaultDownloadQuality>(
  (ref) => ref.watch(playbackSettingsProvider.select((s) => s.downloadQuality)),
);

/// Pure resolution parsing, ranking, and cascading fallback helpers shared by
/// both the video player (`@player`) and download quality selector.
class PlaybackQualityHelper {
  PlaybackQualityHelper._();

  static final RegExp _dimensionsRegex =
      RegExp(r'(\d{3,4})\s*[xX×]\s*(\d{3,4})');
  static final RegExp _heightTokenRegex =
      RegExp(r'(?:^|[^\d])(2160|1440|1080|720|576|540|480|360|240)\s*p?(?:$|[^\d])',
          caseSensitive: false);
  static final RegExp _anyDigitsPRegex =
      RegExp(r'(\d{3,4})\s*p\b', caseSensitive: false);
  static final RegExp _hdWordRegex =
      RegExp(r'(?:^|[^a-z])hd(?:$|[^a-z])', caseSensitive: false);
  static final RegExp _sdWordRegex =
      RegExp(r'(?:^|[^a-z])sd(?:$|[^a-z])', caseSensitive: false);

  /// Returns the canonical fallback order of resolution option strings
  /// starting from [preferredQuality] (`'auto'`, `'1080p'`, `'720p'`, `'480p'`, `'360p'`).
  ///
  /// Example:
  /// - `'720p'`  -> `['720p', '1080p', '480p', '360p', 'auto']`
  /// - `'1080p'` -> `['1080p', '720p', '480p', '360p', 'auto']`
  /// - `'480p'`  -> `['480p', '360p', '720p', '1080p', 'auto']`
  /// - `'360p'`  -> `['360p', '480p', '720p', '1080p', 'auto']`
  /// - `'auto'`  -> `['auto', '720p', '1080p', '480p', '360p']`
  static List<String> canonicalFallbackOrder(String preferredQuality) {
    final watchPref = DefaultWatchQuality.fromValue(preferredQuality);
    switch (watchPref) {
      case DefaultWatchQuality.auto:
        return const ['auto', '720p', '1080p', '480p', '360p'];
      case DefaultWatchQuality.p1080:
        return const ['1080p', '720p', '480p', '360p', 'auto'];
      case DefaultWatchQuality.p720:
        return const ['720p', '1080p', '480p', '360p', 'auto'];
      case DefaultWatchQuality.p480:
        return const ['480p', '360p', '720p', '1080p', 'auto'];
      case DefaultWatchQuality.p360:
        return const ['360p', '480p', '720p', '1080p', 'auto'];
    }
  }

  /// Returns true if [raw] represents an automatic / master / adaptive stream
  /// without a fixed pixel resolution.
  static bool isAutoLabel(String? raw) {
    if (raw == null) return false;
    final lower = raw.trim().toLowerCase();
    if (lower.isEmpty) return false;
    if (lower == 'auto' ||
        lower == 'adaptive' ||
        lower == 'master' ||
        lower == 'hls auto' ||
        lower == 'default') {
      return true;
    }
    return (lower.contains('auto') || lower.contains('adaptive')) &&
        parseHeight(lower) == null;
  }

  /// Extracts a canonical vertical pixel height (e.g. `1080`, `720`, `540`, `480`, `360`, `2160`)
  /// from arbitrary labels or dimensions (`'720p HD'`, `'1920x1080'`, `'1920x800'`, `'4K'`, `'FHD'`).
  ///
  /// Handles anamorphic/cinemascope `WxH` dimensions (e.g. `1920x800` -> `1080`,
  /// `1280x534` -> `720`) so widescreen HLS variants map to the right quality tier.
  static int? parseHeight(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();

    if (lower == 'auto' || lower == 'adaptive' || lower == 'master' || lower == 'ask') {
      return null;
    }

    // 1. Check WxH dimensions (e.g. "1920x1080", "1920x800", "1280x720")
    final dimMatch = _dimensionsRegex.firstMatch(lower);
    if (dimMatch != null) {
      final w = int.tryParse(dimMatch.group(1)!) ?? 0;
      final h = int.tryParse(dimMatch.group(2)!) ?? 0;
      final longEdge = w >= h ? w : h;
      final shortEdge = w >= h ? h : w;
      if (longEdge >= 3600 || shortEdge >= 2000) return 2160;
      if (longEdge >= 2400 || shortEdge >= 1350) return 1440;
      if (longEdge >= 1800 || shortEdge >= 1000) return 1080;
      if (longEdge >= 1200 || shortEdge >= 680) return 720;
      if (longEdge >= 920 || (shortEdge >= 520 && shortEdge < 680)) return 540;
      if (longEdge >= 800 || shortEdge >= 440) return 480;
      if (longEdge >= 600 || shortEdge >= 320) return 360;
      if (shortEdge > 0) return shortEdge;
    }

    // 2. Check explicit standard tier numbers
    final tokenMatch = _heightTokenRegex.firstMatch(lower);
    if (tokenMatch != null) {
      return int.tryParse(tokenMatch.group(1)!);
    }

    // 3. Check arbitrary "<digits>p" (e.g. "504p", "816p")
    final anyPMatch = _anyDigitsPRegex.firstMatch(lower);
    if (anyPMatch != null) {
      return int.tryParse(anyPMatch.group(1)!);
    }

    // 4. Named quality aliases
    if (lower.contains('4k') || lower.contains('uhd')) return 2160;
    if (lower.contains('2k') || lower.contains('qhd')) return 1440;
    if (lower.contains('fhd') || lower.contains('full hd') || lower.contains('fullhd')) {
      return 1080;
    }
    if (_hdWordRegex.hasMatch(lower)) return 720;
    if (_sdWordRegex.hasMatch(lower)) return 480;

    // 5. Pure integer string (e.g. "720")
    final asInt = int.tryParse(lower);
    if (asInt != null && asInt >= 144 && asInt <= 4320) {
      return asInt;
    }

    return null;
  }

  /// Normalizes a resolution label or height into a clean display/key string
  /// (`'4K'`, `'1440p'`, `'1080p'`, `'720p'`, `'540p'`, `'480p'`, `'360p'`, `'Auto'`).
  static String normalizeQualityLabel(String? raw, {int? height}) {
    if (height == null && isAutoLabel(raw)) return 'Auto';
    final h = height != null && height > 0 ? height : parseHeight(raw);
    if (h == null) return raw?.trim().isNotEmpty == true ? raw!.trim() : 'Auto';
    if (h >= 2000) return '4K';
    if (h >= 1350) return '1440p';
    if (h >= 1000) return '1080p';
    if (h >= 680) return '720p';
    if (h >= 520) return '540p';
    if (h >= 440) return '480p';
    if (h >= 300) return '360p';
    return '${h}p';
  }

  /// Approximate target bandwidth (bps) for bitrate-only streams lacking height metadata.
  static int targetBandwidthForQuality(String preferredQuality) {
    final pref = DefaultWatchQuality.fromValue(preferredQuality);
    switch (pref) {
      case DefaultWatchQuality.p1080:
        return 4000000;
      case DefaultWatchQuality.p720:
      case DefaultWatchQuality.auto:
        return 2000000;
      case DefaultWatchQuality.p480:
        return 900000;
      case DefaultWatchQuality.p360:
        return 450000;
    }
  }

  /// Computes a priority score (LOWER = BETTER / EARLIER IN FALLBACK CHAIN)
  /// for a single resolution candidate against [preferredQuality].
  static int scoreCandidate({
    required String preferredQuality,
    int? height,
    String? label,
    int? bandwidth,
    bool isAuto = false,
  }) {
    final normalizedPref = preferredQuality.trim().toLowerCase();
    final effectivePref = (normalizedPref == 'ask' || normalizedPref.isEmpty)
        ? DefaultWatchQuality.p720
        : DefaultWatchQuality.fromValue(normalizedPref);

    final resolvedAuto = isAuto || (height == null || height <= 0) && isAutoLabel(label);
    final resolvedHeight =
        (height != null && height > 0) ? height : parseHeight(label);

    // When preferred is Auto: Auto/master comes first (0), then 720p cascade.
    if (effectivePref == DefaultWatchQuality.auto) {
      if (resolvedAuto) return 0;
      if (resolvedHeight != null) {
        return 1000 + _scoreHeightForTarget(resolvedHeight, 720);
      }
      return 8000;
    }

    // Fixed resolution preference ('1080p', '720p', '480p', '360p')
    if (resolvedAuto) {
      return 6000;
    }

    if (resolvedHeight != null) {
      return _scoreHeightForTarget(
        resolvedHeight,
        effectivePref.targetHeight ?? 720,
      );
    }

    // Bandwidth-only fallback (when HLS variant has BANDWIDTH but no RESOLUTION)
    if (bandwidth != null && bandwidth > 0) {
      final targetBw = targetBandwidthForQuality(effectivePref.value);
      final diffKbps = ((bandwidth - targetBw).abs() ~/ 1000).clamp(0, 4000);
      return 5000 + diffKbps;
    }

    return 7000;
  }

  static int _scoreHeightForTarget(int h, int target) {
    if (target >= 1000) {
      // Preferred 1080p: 1080 -> 720 -> 540 -> 480 -> 360 -> 240 -> 1440 -> 2160
      if (h >= 900 && h <= 1199) return (h - 1080).abs();
      if (h < 900) return 1000 + (1080 - h);
      return 3000 + (h - 1200);
    }

    if (target >= 680) {
      // Preferred 720p: 720 -> 1080 -> 540 -> 480 -> 360 -> 240 -> 1440 -> 2160
      if (h >= 680 && h <= 899) return (h - 720).abs();
      if (h >= 900 && h <= 1199) return 1000 + (h - 1080).abs();
      if (h < 680) return 2000 + (720 - h);
      return 4000 + (h - 1200);
    }

    if (target >= 440) {
      // Preferred 480p: 480 -> 540 -> 360 -> 720 -> 1080 -> 240 -> 2160
      if (h >= 440 && h <= 519) return (h - 480).abs();
      if (h >= 520 && h <= 600) return 900 + (h - 480);
      if (h >= 300 && h < 440) return 1100 + (480 - h);
      if (h > 600) return 2000 + (h - 480);
      return 5000 + (300 - h);
    }

    // Preferred 360p (Data Saver): 360 -> 240 -> 480 -> 540 -> 720 -> 1080 -> 2160
    if (h >= 300 && h <= 420) return (h - 360).abs();
    if (h < 300) return 500 + (360 - h);
    return 1000 + (h - 360);
  }

  /// Generic prioritized sorter for any stream/variant/track collection [T].
  ///
  /// Orders [candidates] starting from [preferredQuality] and cascading cleanly
  /// through remaining fallback tiers. Preserves relative order on exact ties
  /// (using bandwidth as a secondary tie-breaker when available).
  static List<T> rankCandidates<T>(
    Iterable<T> candidates, {
    required String preferredQuality,
    int? Function(T item)? heightOf,
    String? Function(T item)? labelOf,
    int? Function(T item)? bandwidthOf,
    bool Function(T item)? isAutoOf,
  }) {
    final list = candidates.toList(growable: false);
    if (list.length <= 1) return List<T>.from(list);

    final preferDataSaver =
        DefaultWatchQuality.fromValue(preferredQuality) == DefaultWatchQuality.p360;

    final indexed = <({T item, int index, int score, int bandwidth})>[];
    for (var i = 0; i < list.length; i++) {
      final item = list[i];
      final h = heightOf?.call(item);
      final lbl = labelOf?.call(item);
      final bw = bandwidthOf?.call(item) ?? 0;
      final auto = isAutoOf?.call(item) ?? false;
      indexed.add((
        item: item,
        index: i,
        score: scoreCandidate(
          preferredQuality: preferredQuality,
          height: h,
          label: lbl,
          bandwidth: bw,
          isAuto: auto,
        ),
        bandwidth: bw,
      ));
    }

    indexed.sort((a, b) {
      final cmp = a.score.compareTo(b.score);
      if (cmp != 0) return cmp;
      if (a.bandwidth != b.bandwidth && a.bandwidth > 0 && b.bandwidth > 0) {
        // Within the same resolution bucket, prefer lowest bitrate in 360p Data Saver
        // mode and highest bitrate in HD/SD modes.
        return preferDataSaver
            ? a.bandwidth.compareTo(b.bandwidth)
            : b.bandwidth.compareTo(a.bandwidth);
      }
      return a.index.compareTo(b.index);
    });

    return [for (final entry in indexed) entry.item];
  }

  /// Returns the single top-ranked candidate for [preferredQuality], or `null` if empty.
  static T? pickBestCandidate<T>(
    Iterable<T> candidates, {
    required String preferredQuality,
    int? Function(T item)? heightOf,
    String? Function(T item)? labelOf,
    int? Function(T item)? bandwidthOf,
    bool Function(T item)? isAutoOf,
  }) {
    final ranked = rankCandidates<T>(
      candidates,
      preferredQuality: preferredQuality,
      heightOf: heightOf,
      labelOf: labelOf,
      bandwidthOf: bandwidthOf,
      isAutoOf: isAutoOf,
    );
    return ranked.isEmpty ? null : ranked.first;
  }

  /// Ranks resolution label strings (e.g. `['480p', '720p', '1080p']`) in fallback order.
  static List<String> rankResolutionLabels(
    Iterable<String> labels, {
    required String preferredQuality,
  }) {
    return rankCandidates<String>(
      labels,
      preferredQuality: preferredQuality,
      labelOf: (s) => s,
      isAutoOf: isAutoLabel,
    );
  }

  /// Ranks a `resolution -> url` map (such as `initialResolutionMap`) into
  /// non-empty `MapEntry<String, String>` items ordered by fallback priority.
  static List<MapEntry<String, String>> rankResolutionMap(
    Map<String, String> resolutionUrls, {
    required String preferredQuality,
  }) {
    final nonEmpty =
        resolutionUrls.entries.where((e) => e.value.trim().isNotEmpty);
    return rankCandidates<MapEntry<String, String>>(
      nonEmpty,
      preferredQuality: preferredQuality,
      labelOf: (e) => e.key,
      isAutoOf: (e) => isAutoLabel(e.key),
    );
  }

  /// Ranks numeric pixel heights (e.g. `[360, 480, 540, 720, 1080]`) in fallback order.
  static List<int> rankHeights(
    Iterable<int> heights, {
    required String preferredQuality,
  }) {
    return rankCandidates<int>(
      heights,
      preferredQuality: preferredQuality,
      heightOf: (h) => h > 0 ? h : null,
      isAutoOf: (h) => h <= 0,
    );
  }
}

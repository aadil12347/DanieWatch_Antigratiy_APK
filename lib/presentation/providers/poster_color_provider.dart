import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/services/poster_color_service.dart';

/// Async provider that extracts and caches poster colors for a given image URL.
/// Usage: ref.watch(posterColorProvider('https://image.tmdb.org/...'))
final posterColorProvider =
    FutureProvider.family<PosterColorPalette, String>((ref, imageUrl) async {
  if (imageUrl.isEmpty) return PosterColorPalette.fallback;
  final cached = PosterColorService.instance.getCached(imageUrl);
  if (cached != null) return cached;
  return PosterColorService.instance.extractFromUrl(imageUrl);
});

/// Holds the currently active gradient palette for the home hero carousel.
/// Updated via [PosterGradientDebouncer] when the carousel's active index settles.
final activeGradientProvider = StateProvider<PosterColorPalette>((ref) {
  return PosterColorPalette.fallback;
});

/// Coordinates debounced updates to [activeGradientProvider] during rapid
/// carousel swipes so intermediate cards do not trigger image decodes or
/// overlapping gradient animations.
class PosterGradientDebouncer {
  final Ref _ref;
  Timer? _debounceTimer;
  int _requestSeq = 0;

  PosterGradientDebouncer(this._ref) {
    _ref.onDispose(() {
      _debounceTimer?.cancel();
    });
  }

  void scheduleUpdate({
    required String? directPosterUrl,
    required Future<String?> Function() resolvePosterUrl,
    Duration debounce = const Duration(milliseconds: 180),
  }) {
    _debounceTimer?.cancel();
    final seq = ++_requestSeq;

    // Fast path: if URL is already known and its palette is already in the LRU cache,
    // still coalesce rapid back-to-back swipes over a short 80ms window so the
    // gradient AnimationController doesn't restart mid-gesture.
    if (directPosterUrl != null && directPosterUrl.isNotEmpty) {
      final cached = PosterColorService.instance.getCached(directPosterUrl);
      if (cached != null) {
        _debounceTimer = Timer(const Duration(milliseconds: 80), () {
          if (seq != _requestSeq) return;
          if (_ref.read(activeGradientProvider) != cached) {
            _ref.read(activeGradientProvider.notifier).state = cached;
          }
        });
        return;
      }
    }

    _debounceTimer = Timer(debounce, () async {
      if (seq != _requestSeq) return;
      try {
        final posterUrl = (directPosterUrl != null && directPosterUrl.isNotEmpty)
            ? directPosterUrl
            : await resolvePosterUrl();
        if (seq != _requestSeq || posterUrl == null || posterUrl.isEmpty) return;

        final palette = await PosterColorService.instance.extractFromUrl(posterUrl);
        if (seq != _requestSeq) return;

        if (_ref.read(activeGradientProvider) != palette) {
          _ref.read(activeGradientProvider.notifier).state = palette;
        }
      } catch (_) {}
    });
  }
}

final posterGradientDebouncerProvider = Provider<PosterGradientDebouncer>((ref) {
  return PosterGradientDebouncer(ref);
});

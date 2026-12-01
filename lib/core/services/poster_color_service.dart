import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// Single dominant color palette extracted from poster images.
/// Only the most dominant color is used; the rest fall back to the default dark background.
class PosterColorPalette {
  final Color primary;
  final Color secondary;
  final Color tertiary;

  const PosterColorPalette({
    required this.primary,
    required this.secondary,
    required this.tertiary,
  });

  /// Default dark background palette (near-black).
  static const fallback = PosterColorPalette(
    primary: Color(0xFF0D0D0D),
    secondary: Color(0xFF080808),
    tertiary: Color(0xFF050505),
  );

  /// The default dark background color used as the secondary/tertiary.
  static const _defaultDark = Color(0xFF0A0A0A);

  bool get isFallback =>
      primary == fallback.primary &&
      secondary == fallback.secondary &&
      tertiary == fallback.tertiary;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PosterColorPalette &&
          primary == other.primary &&
          secondary == other.secondary &&
          tertiary == other.tertiary;

  @override
  int get hashCode => Object.hash(primary, secondary, tertiary);
}

/// Extracts the single most dominant color from downscaled poster thumbnails
/// off the main UI isolate, with a bounded LRU cache.
class PosterColorService {
  PosterColorService._();
  static final instance = PosterColorService._();

  /// Hard cap on cached palettes to prevent unbounded memory growth.
  static const int _maxCacheEntries = 80;

  /// Downscaled sample width used for color extraction (~48x72 px = ~13KB RGBA).
  static const int _sampleWidth = 48;

  final LinkedHashMap<String, PosterColorPalette> _cache =
      LinkedHashMap<String, PosterColorPalette>();
  final Map<String, Future<PosterColorPalette>> _inFlight = {};

  /// Synchronous O(1) lookup if the palette for [imageUrl] is already cached.
  PosterColorPalette? getCached(String imageUrl) {
    if (imageUrl.isEmpty) return PosterColorPalette.fallback;
    final existing = _cache.remove(imageUrl);
    if (existing != null) {
      // Promote to most-recently-used
      _cache[imageUrl] = existing;
    }
    return existing;
  }

  void _putCache(String imageUrl, PosterColorPalette palette) {
    _cache.remove(imageUrl);
    while (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[imageUrl] = palette;
  }

  Future<PosterColorPalette> extractFromUrl(String imageUrl) {
    if (imageUrl.isEmpty) return Future.value(PosterColorPalette.fallback);

    final cached = getCached(imageUrl);
    if (cached != null) return Future.value(cached);

    final pending = _inFlight[imageUrl];
    if (pending != null) return pending;

    final future = _doExtractFromUrl(imageUrl).whenComplete(() {
      _inFlight.remove(imageUrl);
    });
    _inFlight[imageUrl] = future;
    return future;
  }

  Future<PosterColorPalette> _doExtractFromUrl(String imageUrl) async {
    try {
      // Reuse CachedNetworkImage's disk cache and decode at tiny 48px width
      final ImageProvider provider = ResizeImage(
        CachedNetworkImageProvider(
          imageUrl,
          maxWidth: 96,
          maxHeight: 144,
        ),
        width: _sampleWidth,
        policy: ResizeImagePolicy.fit,
      );

      final Uint8List? rgbaBytes = await _decodeTinyRgbaBytes(provider);
      if (rgbaBytes == null || rgbaBytes.isEmpty) {
        _putCache(imageUrl, PosterColorPalette.fallback);
        return PosterColorPalette.fallback;
      }

      // Quantize pixels in a background isolate so UI thread does 0ms of pixel math
      final int? argb = await Isolate.run(
        () => _extractDominantColorIsolate(rgbaBytes),
      );

      if (argb == null) {
        _putCache(imageUrl, PosterColorPalette.fallback);
        return PosterColorPalette.fallback;
      }

      final palette = _buildPaletteFromColor(Color(argb));
      _putCache(imageUrl, palette);
      return palette;
    } catch (_) {
      _putCache(imageUrl, PosterColorPalette.fallback);
      return PosterColorPalette.fallback;
    }
  }

  Future<Uint8List?> _decodeTinyRgbaBytes(ImageProvider provider) async {
    final completer = Completer<ImageInfo>();
    final ImageStream stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;

    listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        if (!completer.isCompleted) {
          completer.complete(info.clone());
        }
      },
      onError: (Object error, StackTrace? stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );

    stream.addListener(listener);
    ImageInfo? imageInfo;
    try {
      imageInfo = await completer.future.timeout(const Duration(seconds: 4));
      final ByteData? byteData = await imageInfo.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (byteData == null) return null;
      return byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
    } finally {
      stream.removeListener(listener);
      imageInfo?.dispose();
    }
  }

  /// Fast 15-bit quantized color histogram executed inside a background isolate.
  /// Filters out transparent, near-black, and near-white pixels and selects the
  /// most prominent chromatic/dominant color.
  static int? _extractDominantColorIsolate(Uint8List rgba) {
    if (rgba.length < 4) return null;

    // 5 bits per channel -> 32 * 32 * 32 = 32,768 buckets
    const int bucketCount = 32768;
    final counts = Int32List(bucketCount);
    final sumR = Int32List(bucketCount);
    final sumG = Int32List(bucketCount);
    final sumB = Int32List(bucketCount);

    int validPixels = 0;
    for (int i = 0; i + 3 < rgba.length; i += 4) {
      final int a = rgba[i + 3];
      if (a < 128) continue;

      final int r = rgba[i];
      final int g = rgba[i + 1];
      final int b = rgba[i + 2];

      final int maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
      final int minC = r < g ? (r < b ? r : b) : (g < b ? g : b);

      // Ignore extreme near-black shadows and near-white highlights
      if (maxC < 22 || minC > 242) continue;

      final int bucket = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
      counts[bucket]++;
      sumR[bucket] += r;
      sumG[bucket] += g;
      sumB[bucket] += b;
      validPixels++;
    }

    if (validPixels == 0) return null;

    int bestBucket = -1;
    double bestScore = -1.0;
    int fallbackBucket = -1;
    int fallbackCount = 0;

    for (int bucket = 0; bucket < bucketCount; bucket++) {
      final int c = counts[bucket];
      if (c == 0) continue;

      if (c > fallbackCount) {
        fallbackCount = c;
        fallbackBucket = bucket;
      }

      final int avgR = sumR[bucket] ~/ c;
      final int avgG = sumG[bucket] ~/ c;
      final int avgB = sumB[bucket] ~/ c;
      final int maxC =
          avgR > avgG ? (avgR > avgB ? avgR : avgB) : (avgG > avgB ? avgG : avgB);
      final int minC =
          avgR < avgG ? (avgR < avgB ? avgR : avgB) : (avgG < avgB ? avgG : avgB);
      final int chroma = maxC - minC;

      // Prefer colors with actual hue/saturation so muddy grays don't win over poster art
      if (chroma >= 18) {
        final double chromaBoost = 1.0 + (chroma / 255.0) * 0.65;
        final double score = c * chromaBoost;
        if (score > bestScore) {
          bestScore = score;
          bestBucket = bucket;
        }
      }
    }

    final int chosen = bestBucket != -1 ? bestBucket : fallbackBucket;
    if (chosen == -1) return null;

    final int count = counts[chosen];
    final int r = (sumR[chosen] ~/ count).clamp(0, 255);
    final int g = (sumG[chosen] ~/ count).clamp(0, 255);
    final int b = (sumB[chosen] ~/ count).clamp(0, 255);

    return 0xFF000000 | (r << 16) | (g << 8) | b;
  }

  PosterColorPalette _buildPaletteFromColor(Color rawDominant) {
    return PosterColorPalette(
      primary: _richDarken(rawDominant, 0.20),
      secondary: PosterColorPalette._defaultDark,
      tertiary: PosterColorPalette._defaultDark,
    );
  }

  /// Keep full saturation, only darken for background use.
  Color _richDarken(Color color, double targetLightness) {
    final hsl = HSLColor.fromColor(color);
    return HSLColor.fromAHSL(
      1.0,
      hsl.hue,
      hsl.saturation.clamp(0.5, 1.0),
      targetLightness.clamp(0.05, 0.25),
    ).toColor();
  }

  Future<void> preWarm(List<String> urls) async {
    for (final url in urls) {
      if (url.isNotEmpty && !_cache.containsKey(url)) {
        await extractFromUrl(url);
        // Yield generously between background pre-warms so scrolling stays 120 FPS
        await Future<void>.delayed(const Duration(milliseconds: 220));
      }
    }
  }

  void clearCache() {
    _cache.clear();
  }
}

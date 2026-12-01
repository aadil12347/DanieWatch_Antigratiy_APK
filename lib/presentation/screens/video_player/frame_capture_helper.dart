import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Result of capturing a live video frame from the `BetterPlayer` `Texture` boundary.
@immutable
class CapturedFrameResult {
  final String filePath;
  final int updatedAt;

  const CapturedFrameResult({
    required this.filePath,
    required this.updatedAt,
  });
}

/// Captures a compact, non-black live video frame directly from Flutter's
/// `RenderRepaintBoundary` wrapping the `BetterPlayer` `Texture` surface.
class VideoFrameCaptureHelper {
  VideoFrameCaptureHelper._();

  static Directory? _cachedThumbDir;

  static Future<Directory> _getThumbnailDirectory() async {
    if (_cachedThumbDir != null && _cachedThumbDir!.existsSync()) {
      return _cachedThumbDir!;
    }
    final supportDir = await getApplicationSupportDirectory();
    final dir = Directory(p.join(supportDir.path, 'continue_thumbnails'));
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    _cachedThumbDir = dir;
    return dir;
  }

  /// Canonical file name: `cw_<tmdbId>_<s_0>_<e_0>.png`.
  static String buildFileName({
    required int tmdbId,
    int? season,
    int? episode,
  }) {
    final s = season ?? 0;
    final e = episode ?? 0;
    return 'cw_${tmdbId}_${s}_$e.png';
  }

  /// Captures the current rendered video frame at ~480px–540px width, validates
  /// that it is not an empty/pure-black pre-render or torn-down surface, writes
  /// it atomically to `<appSupportDir>/continue_thumbnails/cw_<id>_<s>_<e>.png`,
  /// and evicts any stale entry from Flutter's [ImageCache].
  static Future<CapturedFrameResult?> captureFromBoundary({
    required GlobalKey boundaryKey,
    required int tmdbId,
    int? season,
    int? episode,
    bool hasExistingValidCapture = false,
  }) async {
    if (tmdbId <= 0) return null;

    try {
      final context = boundaryKey.currentContext;
      if (context == null || !context.mounted) return null;

      final renderObject = context.findRenderObject();
      if (renderObject is! RenderRepaintBoundary || !renderObject.hasSize) {
        return null;
      }

      final size = renderObject.size;
      if (size.width < 16 || size.height < 16) return null;

      // Downscale to ~512px wide so GPU readback + PNG encode completes in <20ms
      final double pixelRatio = (512.0 / size.width).clamp(0.25, 0.75);
      final ui.Image image = await renderObject.toImage(pixelRatio: pixelRatio);

      try {
        final int w = image.width;
        final int h = image.height;
        if (w < 8 || h < 8) return null;

        // Fast pixel check via rawRgba to ensure we never overwrite with a pure black frame
        final ByteData? rawRgba =
            await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (rawRgba == null || !_isNonBlackFrame(rawRgba, w, h, hasExistingValidCapture)) {
          debugPrint('[FrameCapture] Skipping blank/black video frame');
          return null;
        }

        final ByteData? pngData =
            await image.toByteData(format: ui.ImageByteFormat.png);
        if (pngData == null || pngData.lengthInBytes < 128) return null;

        final bytes = pngData.buffer.asUint8List(
          pngData.offsetInBytes,
          pngData.lengthInBytes,
        );

        final dir = await _getThumbnailDirectory();
        final fileName = buildFileName(
          tmdbId: tmdbId,
          season: season,
          episode: episode,
        );
        final finalPath = p.join(dir.path, fileName);
        final now = DateTime.now().millisecondsSinceEpoch;
        final tempFile = File(p.join(dir.path, '.$fileName.$now.tmp'));
        final finalFile = File(finalPath);

        await tempFile.writeAsBytes(bytes, flush: true);
        try {
          await tempFile.rename(finalPath);
        } catch (_) {
          await finalFile.writeAsBytes(bytes, flush: true);
          try {
            if (tempFile.existsSync()) await tempFile.delete();
          } catch (_) {}
        }

        // Evict from Flutter's ImageCache so Continue Watching immediately shows the new frame
        final provider = FileImage(finalFile);
        await provider.evict();
        PaintingBinding.instance.imageCache.evict(provider);

        return CapturedFrameResult(
          filePath: finalPath,
          updatedAt: now,
        );
      } finally {
        image.dispose();
      }
    } catch (e) {
      debugPrint('[FrameCapture] Capture error: $e');
      return null;
    }
  }

  /// Samples an 8x6 interior grid (avoiding top/bottom letterbox bars) to verify
  /// the GPU texture actually contains decoded video pixels rather than `(0,0,0)`.
  static bool _isNonBlackFrame(
    ByteData rgba,
    int width,
    int height,
    bool strictBecausePriorFrameExists,
  ) {
    final totalBytes = rgba.lengthInBytes;
    int maxLuma = 0;
    int visibleSamples = 0;

    for (int gy = 0; gy < 6; gy++) {
      final y = ((0.20 + (gy / 5.0) * 0.60) * (height - 1)).round();
      for (int gx = 0; gx < 8; gx++) {
        final x = ((0.12 + (gx / 7.0) * 0.76) * (width - 1)).round();
        final offset = (y * width + x) * 4;
        if (offset + 3 >= totalBytes) continue;

        final r = rgba.getUint8(offset);
        final g = rgba.getUint8(offset + 1);
        final b = rgba.getUint8(offset + 2);
        final a = rgba.getUint8(offset + 3);

        if (a < 16) continue;
        final peak = r > g ? (r > b ? r : b) : (g > b ? g : b);
        if (peak > maxLuma) maxLuma = peak;
        if (peak >= 6) visibleSamples++;
      }
    }

    if (strictBecausePriorFrameExists) {
      return maxLuma >= 8 && visibleSamples >= 2;
    }
    return maxLuma >= 3 && visibleSamples >= 1;
  }
}

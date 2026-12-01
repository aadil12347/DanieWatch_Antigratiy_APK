import 'package:flutter/services.dart';

/// Native Android muxer for TS→MP4 conversion with progress reporting.
class NativeMuxer {
  static const MethodChannel _channel =
      MethodChannel('com.daniewatch.app/native_muxer');

  /// Progress callback: phase, progress(0-1), method, elapsedMs
  static Function(String phase, double progress, String method, int elapsedMs)?
      onMuxProgress;

  static Future<String> muxToMp4({
    required String segmentDir,
    required String outputPath,
  }) async {
    // Listen for progress from native side
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onMuxProgress') {
        final args = call.arguments;
        if (args is Map) {
          onMuxProgress?.call(
            (args['phase'] ?? '').toString(),
            (args['progress'] as num?)?.toDouble() ?? 0.0,
            (args['method'] ?? '').toString(),
            (args['elapsedMs'] as num?)?.toInt() ?? 0,
          );
        }
      }
    });

    final String? result;
    try {
      result = await _channel.invokeMethod<String>('muxToMp4', {
        'segmentDir': segmentDir,
        'outputPath': outputPath,
      });
    } finally {
      _channel.setMethodCallHandler(null);
    }

    if (result == null) {
      throw PlatformException(
        code: 'MUX_FAILED',
        message: 'Native muxer returned null',
      );
    }

    return result;
  }

  /// Returns available free bytes on the filesystem containing [path], or -1 if unknown.
  static Future<int> getAvailableBytes(String path) async {
    try {
      final bytes = await _channel.invokeMethod<int>('getAvailableBytes', {
        'path': path,
      });
      return bytes ?? -1;
    } catch (_) {
      return -1;
    }
  }

  /// Copies [sourcePath] into the user's public Downloads folder (using MediaStore on
  /// Android 10+ when direct file access is restricted) and returns the saved path.
  static Future<String?> saveToPublicDownloads({
    required String sourcePath,
    required String fileName,
    String? mimeType,
  }) async {
    try {
      return await _channel.invokeMethod<String>('saveToPublicDownloads', {
        'sourcePath': sourcePath,
        'fileName': fileName,
        'mimeType': mimeType,
      });
    } catch (_) {
      return null;
    }
  }
}

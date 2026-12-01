import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter/foundation.dart';
import 'package:native_muxer/native_muxer.dart';
import 'package:path/path.dart' as p;
import '../core/utils/error_sanitizer.dart';

/// Robust HLS & direct file downloader with:
///  - 4 parallel workers with atomic `.part` segment writes
///  - AES-128 segment decryption & `#EXT-X-BYTERANGE` support
///  - Per-segment retry with fast exponential backoff & decoupled playlist refresh
///  - HTTP 206 Range validation on partial resumes
///  - `connectivity_plus` auto-pause/resume on network changes
///  - Separate video + audio + sidecar subtitle stream support
///  - Native Android MediaMuxer/Media3 Transformer for `.mp4` with normalized A/V sync
class HlsDownloaderService {
  static const int _maxWorkers = 4;
  static const int _maxRetries = 3;
  static const int _maxDirectRetries = 5;
  static const List<int> _retryDelaysMs = [0, 500, 1500];

  /// HTTP status codes indicating an expired CDN/direct token that requires
  /// fresh VCloud link re-extraction.
  static bool isExpiredStatusCode(int? statusCode) =>
      statusCode == 401 ||
      statusCode == 403 ||
      statusCode == 404 ||
      statusCode == 410;

  late final Dio _dio;

  HlsDownloaderService() {
    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 60),
        headers: {
          'User-Agent': 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
          'Accept': '*/*',
          'Accept-Encoding': 'identity',
        },
      ),
    );
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.badCertificateCallback =
            (X509Certificate cert, String host, int port) => true;
        client.maxConnectionsPerHost = _maxWorkers * 2;
        client.idleTimeout = const Duration(seconds: 5);
        return client;
      },
    );
  }

  Function(
    double progress,
    int completedSegments,
    int totalSegments,
    int downloadedBytes,
    int bytesPerSecond,
  )? onProgress;
  Function(String error)? onError;
  Function(String mp4Path)? onComplete;
  VoidCallback? onConversionStarted;

  /// Mux progress: phase, progress(0-1), method, elapsedMs
  Function(String phase, double progress, String method, int elapsedMs)?
      onMuxProgress;

  /// Fired when CDN links are expired (403/404) and playlist refresh failed.
  Function(String error)? onLinkExpired;

  bool _isCancelled = false;
  bool _hasFatalError = false;
  bool _isPaused = false;
  bool _isNetworkPaused = false;
  bool _completedSuccessfully = false;
  int _completedSegments = 0;
  int _totalSegments = 0;
  int _downloadedBytes = 0;
  bool _isDirectDownload = false;
  final List<_SpeedSample> _speedSamples = [];

  int _playlistRefreshCount = 0;
  static const int _maxPlaylistRefreshes = 2;
  String? _videoPlaylistUrl;
  String? _audioPlaylistUrl;
  String? _subtitlePlaylistUrl;
  String? _saveDirectory;

  CancelToken _cancelToken = CancelToken();
  CancelToken? _activeDirectToken;
  final Map<String, Future<Uint8List>> _keyCache = {};
  Future<bool>? _activePlaylistRefresh;

  int _bytesPerSecond = 0;
  int _lastSpeedBytes = 0;
  int _lastSpeedTime = 0;
  int _lastProgressTime = 0;

  StreamSubscription? _connectivitySub;

  void cancel() {
    _isCancelled = true;
    if (!_cancelToken.isCancelled) {
      _cancelToken.cancel('Download cancelled');
    }
    if (_activeDirectToken != null && !_activeDirectToken!.isCancelled) {
      _activeDirectToken!.cancel('Download cancelled');
    }
    _connectivitySub?.cancel();
  }

  void pause() {
    _isPaused = true;
    if (_activeDirectToken != null && !_activeDirectToken!.isCancelled) {
      _activeDirectToken!.cancel('Download paused');
    }
  }

  void resume() {
    _isPaused = false;
    _isNetworkPaused = false;
  }

  bool get isPaused => _isPaused || _isNetworkPaused;
  bool get isCancelled => _isCancelled;

  void _startConnectivityMonitor() {
    _connectivitySub?.cancel();
    try {
      _connectivitySub = Connectivity().onConnectivityChanged.listen(
        (results) {
          final hasConnection =
              results.any((r) => r != ConnectivityResult.none);

          if (!hasConnection && !_isNetworkPaused) {
            debugPrint('Network lost — auto-pausing download');
            _isNetworkPaused = true;
            if (_activeDirectToken != null &&
                !_activeDirectToken!.isCancelled) {
              _activeDirectToken!.cancel('Network lost');
            }
          } else if (hasConnection && _isNetworkPaused) {
            debugPrint('Network restored — auto-resuming');
            Future.delayed(const Duration(milliseconds: 500), () {
              if (!_isCancelled) {
                _isNetworkPaused = false;
              }
            });
          }
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  String _resolveUrl(String baseUrl, String relativeUrl) {
    final trimmed = relativeUrl.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    return Uri.parse(baseUrl).resolve(trimmed).toString();
  }

  /// Download HLS segments and convert to MP4 (or download a direct media file).
  Future<void> startDownload({
    required String videoM3u8Url,
    String? audioM3u8Url,
    String? subtitleM3u8Url,
    required String saveDirectory,
    required String outputMp4Path,
    Map<String, String>? headers,
  }) async {
    _isCancelled = false;
    _hasFatalError = false;
    _isPaused = false;
    _isNetworkPaused = false;
    _completedSuccessfully = false;
    _isDirectDownload = false;
    _completedSegments = 0;
    _totalSegments = 0;
    _downloadedBytes = 0;
    _playlistRefreshCount = 0;
    _bytesPerSecond = 0;
    _lastSpeedBytes = 0;
    _lastSpeedTime = 0;
    _lastProgressTime = 0;
    _speedSamples.clear();
    _keyCache.clear();
    _activePlaylistRefresh = null;
    _cancelToken = CancelToken();

    _videoPlaylistUrl = videoM3u8Url;
    _audioPlaylistUrl = audioM3u8Url;
    _subtitlePlaylistUrl = subtitleM3u8Url;
    _saveDirectory = saveDirectory;

    _dio.options.headers.removeWhere(
      (k, _) => k != 'User-Agent' && k != 'Accept' && k != 'Accept-Encoding',
    );
    if (headers != null) {
      _dio.options.headers.addAll(headers);
    }

    _startConnectivityMonitor();

    final lower = videoM3u8Url.toLowerCase();
    final isHls = lower.contains('.m3u8') || lower.contains('m3u8');
    if (!isHls) {
      try {
        await _downloadDirectFile(videoM3u8Url, outputMp4Path);
      } finally {
        await _connectivitySub?.cancel();
      }
      return;
    }

    try {
      final dir = Directory(saveDirectory);
      if (!await dir.exists()) await dir.create(recursive: true);

      debugPrint('Parsing video playlist: $videoM3u8Url');
      final videoSegments =
          await _parseMediaPlaylist(videoM3u8Url, saveDirectory, 'v');

      List<_SegmentTask> audioSegments = [];
      if (audioM3u8Url != null && audioM3u8Url.isNotEmpty) {
        debugPrint('Parsing audio playlist: $audioM3u8Url');
        audioSegments =
            await _parseMediaPlaylist(audioM3u8Url, saveDirectory, 'a');
      }

      List<_SegmentTask> subtitleSegments = [];
      if (subtitleM3u8Url != null && subtitleM3u8Url.isNotEmpty) {
        debugPrint('Parsing subtitle playlist: $subtitleM3u8Url');
        subtitleSegments =
            await _parseMediaPlaylist(subtitleM3u8Url, saveDirectory, 's');
      }

      final allSegments = <_SegmentTask>[
        ...videoSegments,
        ...audioSegments,
        ...subtitleSegments,
      ];
      _totalSegments = allSegments.length;

      if (_totalSegments == 0) {
        throw Exception('No segments found to download.');
      }

      debugPrint(
        'HLS: ${videoSegments.length} video + ${audioSegments.length} audio + '
        '${subtitleSegments.length} sub = $_totalSegments total segments',
      );

      await _downloadAllSegments(allSegments);

      if (_isCancelled) throw Exception('Download cancelled');

      onConversionStarted?.call();
      debugPrint('Converting to MP4...');
      await _muxToMp4(
        videoSegments,
        audioSegments,
        subtitleSegments,
        saveDirectory,
        outputMp4Path,
      );

      if (_isCancelled) throw Exception('Download cancelled');

      onComplete?.call(outputMp4Path);
      _completedSuccessfully = true;
    } catch (e, stack) {
      await _connectivitySub?.cancel();
      if (!_isCancelled) {
        debugPrint('Download error: $e');
        debugPrint('StackTrace: $stack');

        if (e is DioException && isExpiredStatusCode(e.response?.statusCode)) {
          debugPrint(
            'Playlist URL expired (HTTP ${e.response?.statusCode}) — signaling re-extraction',
          );
          _isCancelled = true;
          onLinkExpired?.call(
            'Playlist URL expired (HTTP ${e.response?.statusCode})',
          );
          return;
        }

        onError?.call(ErrorSanitizer.sanitize(e));
      }
    } finally {
      if (_completedSuccessfully) {
        try {
          final segDir = Directory(saveDirectory);
          if (await segDir.exists()) {
            await segDir.delete(recursive: true);
          }
        } catch (e) {
          debugPrint('Cleanup warning: $e');
        }
      }
      await _connectivitySub?.cancel();
    }
  }

  /// Parse a media playlist and return ordered segment download tasks.
  Future<List<_SegmentTask>> _parseMediaPlaylist(
    String playlistUrl,
    String saveDir,
    String prefix,
  ) async {
    final content = await _fetchContent(playlistUrl);
    final lines = content.split('\n');
    final segments = <_SegmentTask>[];

    // Master playlist fallback: pick first variant (tolerating blank/comment lines)
    if (content.contains('#EXT-X-STREAM-INF')) {
      debugPrint('Got master playlist instead of media — extracting first variant');
      for (int i = 0; i < lines.length; i++) {
        final line = lines[i].trim();
        if (line.startsWith('#EXT-X-STREAM-INF')) {
          for (int j = i + 1; j < lines.length; j++) {
            final next = lines[j].trim();
            if (next.isEmpty) continue;
            if (next.startsWith('#EXT-X-STREAM-INF')) break;
            if (next.startsWith('#')) continue;
            final variantUrl = _resolveUrl(playlistUrl, next);
            return _parseMediaPlaylist(variantUrl, saveDir, prefix);
          }
        }
      }
    }

    int mediaSequence = 0;
    int segIndex = 0;
    String? currentKeyUrl;
    Uint8List? currentExplicitIv;
    String? pendingByteRange;
    int lastByteRangeEnd = 0;

    for (String rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        final seqStr = line.substring('#EXT-X-MEDIA-SEQUENCE:'.length).trim();
        mediaSequence = int.tryParse(seqStr) ?? 0;
        continue;
      }

      if (line.startsWith('#EXT-X-KEY:')) {
        final methodMatch = RegExp(r'METHOD=([^,\s]+)').firstMatch(line);
        final method = methodMatch?.group(1)?.toUpperCase() ?? 'NONE';
        if (method == 'NONE') {
          currentKeyUrl = null;
          currentExplicitIv = null;
        } else if (method == 'AES-128') {
          final keyMatch = RegExp(r'URI="([^"]+)"').firstMatch(line);
          if (keyMatch != null) {
            currentKeyUrl = _resolveUrl(playlistUrl, keyMatch.group(1)!);
            final ivMatch = RegExp(r'IV=0[xX]([0-9a-fA-F]+)').firstMatch(line);
            currentExplicitIv =
                ivMatch != null ? _parseHexIv(ivMatch.group(1)!) : null;
          }
        } else {
          debugPrint('Unsupported HLS encryption method: $method');
        }
        continue;
      }

      if (line.startsWith('#EXT-X-BYTERANGE:')) {
        final brSpec = line.substring('#EXT-X-BYTERANGE:'.length).trim();
        final rangeInfo = _computeByteRangeHeader(brSpec, lastByteRangeEnd);
        if (rangeInfo != null) {
          pendingByteRange = rangeInfo.$1;
          lastByteRangeEnd = rangeInfo.$2;
        }
        continue;
      }

      if (line.startsWith('#EXT-X-MAP:')) {
        final uriMatch = RegExp(r'URI="([^"]+)"').firstMatch(line);
        if (uriMatch != null) {
          final mapUrl = _resolveUrl(playlistUrl, uriMatch.group(1)!);
          String? mapByteRange;
          final mapBrMatch = RegExp(r'BYTERANGE="([^"]+)"').firstMatch(line);
          if (mapBrMatch != null) {
            final info = _computeByteRangeHeader(mapBrMatch.group(1)!, 0);
            mapByteRange = info?.$1;
          }
          segments.add(
            _SegmentTask(
              url: mapUrl,
              localPath: p.join(
                saveDir,
                '${prefix}_init_${segIndex.toString().padLeft(5, '0')}.mp4',
              ),
              prefix: prefix,
              segmentIndex: segIndex,
              isInitSegment: true,
              keyUrl: currentKeyUrl,
              iv: currentKeyUrl != null
                  ? (currentExplicitIv ?? _sequenceIv(mediaSequence + segIndex))
                  : null,
              byteRangeHeader: mapByteRange,
            ),
          );
        }
        continue;
      }

      if (line.startsWith('#')) continue;

      final segmentUrl = _resolveUrl(playlistUrl, line);
      final ext = _extractSegmentExt(segmentUrl, prefix);
      final segIv = currentKeyUrl != null
          ? (currentExplicitIv ?? _sequenceIv(mediaSequence + segIndex))
          : null;
      segments.add(
        _SegmentTask(
          url: segmentUrl,
          localPath: p.join(
            saveDir,
            '${prefix}_seg_${segIndex.toString().padLeft(5, '0')}.$ext',
          ),
          prefix: prefix,
          segmentIndex: segIndex,
          isTsSegment: true,
          keyUrl: currentKeyUrl,
          iv: segIv,
          byteRangeHeader: pendingByteRange,
        ),
      );
      pendingByteRange = null;
      segIndex++;
    }

    return segments;
  }

  (String, int)? _computeByteRangeHeader(String spec, int previousEndExclusive) {
    final m = RegExp(r'^(\d+)(?:@(\d+))?$').firstMatch(spec);
    if (m == null) return null;
    final length = int.tryParse(m.group(1)!) ?? 0;
    if (length <= 0) return null;
    final start = m.group(2) != null
        ? (int.tryParse(m.group(2)!) ?? previousEndExclusive)
        : previousEndExclusive;
    final endInclusive = start + length - 1;
    return ('bytes=$start-$endInclusive', start + length);
  }

  Uint8List _parseHexIv(String hex) {
    final padded = hex.padLeft(32, '0');
    final normalized =
        padded.length > 32 ? padded.substring(padded.length - 32) : padded;
    final out = Uint8List(16);
    for (int i = 0; i < 16; i++) {
      out[i] = int.parse(normalized.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  Uint8List _sequenceIv(int mediaSeq) {
    final bd = ByteData(16);
    bd.setUint64(8, mediaSeq, Endian.big);
    return bd.buffer.asUint8List();
  }

  String _extractSegmentExt(String url, String prefix) {
    final cleanUrl = url.contains('?') ? url.split('?').first : url;
    final lastPart = cleanUrl.split('/').last;
    if (lastPart.contains('.')) {
      final ext = lastPart.split('.').last.toLowerCase();
      if (ext.isNotEmpty && ext.length <= 4) return ext;
    }
    return prefix == 's' ? 'vtt' : 'ts';
  }

  Future<void> _downloadAllSegments(List<_SegmentTask> segments) async {
    int nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        while (isPaused && !_isCancelled && !_hasFatalError) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
        if (_isCancelled || _hasFatalError) return;

        final myIndex = nextIndex;
        if (myIndex >= segments.length) return;
        nextIndex++;

        final seg = segments[myIndex];

        // Skip already-finalized segments (atomic rename ensures non-partial)
        final file = File(seg.localPath);
        if (await file.exists()) {
          final len = await file.length();
          if (len > 0) {
            _completedSegments++;
            _downloadedBytes += len;
            _reportProgress();
            continue;
          }
        }

        try {
          await _downloadSegmentWithRetry(segments, myIndex);
        } catch (e) {
          _hasFatalError = true;
          rethrow;
        }
      }
    }

    final workerCount =
        segments.length < _maxWorkers ? segments.length : _maxWorkers;
    final workers = <Future<void>>[
      for (int i = 0; i < workerCount; i++) worker(),
    ];
    await Future.wait(workers);
  }

  Future<void> _downloadSegmentWithRetry(
    List<_SegmentTask> segments,
    int listIndex,
  ) async {
    int attempt = 0;
    while (attempt < _maxRetries) {
      if (_isCancelled || _hasFatalError) return;

      if (attempt > 0) {
        final delayMs =
            _retryDelaysMs[attempt.clamp(0, _retryDelaysMs.length - 1)];
        await Future.delayed(Duration(milliseconds: delayMs));
      }

      while (isPaused && !_isCancelled && !_hasFatalError) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      if (_isCancelled || _hasFatalError) return;

      final seg = segments[listIndex];
      try {
        final finished = await _downloadFileWithResume(seg);
        if (!finished) {
          // Paused or cancelled mid-stream; if paused, wait at top of loop without burning attempt
          if (_isCancelled || _hasFatalError) return;
          continue;
        }
        _completedSegments++;
        _reportProgress();
        return;
      } on DioException catch (e) {
        if (_isCancelled || CancelToken.isCancel(e)) return;
        if (isPaused) continue;

        final statusCode = e.response?.statusCode;
        debugPrint(
          '${p.basename(seg.localPath)} attempt ${attempt + 1} failed (HTTP $statusCode): ${e.message}',
        );

        if (isExpiredStatusCode(statusCode)) {
          if (_playlistRefreshCount < _maxPlaylistRefreshes) {
            final refreshed = await _refreshPlaylistsShared(segments);
            if (refreshed) {
              // Retry immediately with fresh URL without incrementing attempt
              continue;
            }
          }
          _isCancelled = true;
          onLinkExpired?.call(
            'CDN link expired (HTTP $statusCode) — re-extraction needed',
          );
          return;
        }

        if (attempt == _maxRetries - 1) {
          throw Exception('Segment download failed after $_maxRetries attempts');
        }
        attempt++;
      } catch (e) {
        if (_isCancelled) return;
        if (isPaused) continue;
        debugPrint(
          '${p.basename(seg.localPath)} attempt ${attempt + 1} failed: $e',
        );
        if (attempt == _maxRetries - 1 || e is FileSystemException) {
          rethrow;
        }
        attempt++;
      }
    }
  }

  /// Coalesces concurrent 403/404 playlist refreshes across parallel workers so
  /// a single refresh heals all remaining segment URLs in place.
  Future<bool> _refreshPlaylistsShared(List<_SegmentTask> allSegments) async {
    if (_activePlaylistRefresh != null) {
      return await _activePlaylistRefresh!;
    }
    final future = _doRefreshPlaylists(allSegments);
    _activePlaylistRefresh = future;
    try {
      return await future;
    } finally {
      _activePlaylistRefresh = null;
    }
  }

  Future<bool> _doRefreshPlaylists(List<_SegmentTask> allSegments) async {
    if (_playlistRefreshCount >= _maxPlaylistRefreshes || _saveDirectory == null) {
      return false;
    }
    _playlistRefreshCount++;
    debugPrint(
      'Refreshing playlists ($_playlistRefreshCount/$_maxPlaylistRefreshes) for expired CDN URLs',
    );

    bool anyUpdated = false;
    Future<void> refreshForPrefix(String? url, String prefix) async {
      if (url == null || url.isEmpty) return;
      try {
        final fresh = await _parseMediaPlaylist(url, _saveDirectory!, prefix);
        final byLocalPath = <String, _SegmentTask>{
          for (final s in fresh) s.localPath: s,
        };
        for (int i = 0; i < allSegments.length; i++) {
          final existing = allSegments[i];
          if (existing.prefix != prefix) continue;
          final replacement = byLocalPath[existing.localPath];
          if (replacement != null && replacement.url != existing.url) {
            allSegments[i] = replacement;
            anyUpdated = true;
          }
        }
      } catch (e) {
        debugPrint('Playlist refresh failed for prefix=$prefix: $e');
      }
    }

    await refreshForPrefix(_videoPlaylistUrl, 'v');
    await refreshForPrefix(_audioPlaylistUrl, 'a');
    await refreshForPrefix(_subtitlePlaylistUrl, 's');
    return anyUpdated;
  }

  Future<Uint8List> _getEncryptionKey(String keyUrl) {
    return _keyCache.putIfAbsent(keyUrl, () async {
      final resp = await _dio.get<List<int>>(
        keyUrl,
        cancelToken: _cancelToken,
        options: Options(responseType: ResponseType.bytes),
      );
      final data = resp.data;
      if (data == null || data.length != 16) {
        throw Exception(
          'Invalid AES-128 key length (${data?.length ?? 0} bytes)',
        );
      }
      return Uint8List.fromList(data);
    });
  }

  Uint8List _decryptAes128(Uint8List cipherBytes, Uint8List key, Uint8List iv) {
    final aesKey = enc.Key(key);
    final aesIv = enc.IV(iv);
    try {
      final decrypter = enc.Encrypter(
        enc.AES(aesKey, mode: enc.AESMode.cbc, padding: 'PKCS7'),
      );
      return Uint8List.fromList(
        decrypter.decryptBytes(enc.Encrypted(cipherBytes), iv: aesIv),
      );
    } catch (_) {
      final rawDecrypter = enc.Encrypter(
        enc.AES(aesKey, mode: enc.AESMode.cbc, padding: null),
      );
      return Uint8List.fromList(
        rawDecrypter.decryptBytes(enc.Encrypted(cipherBytes), iv: aesIv),
      );
    }
  }

  /// Downloads [seg] to `${seg.localPath}.part` and atomically renames on completion.
  /// Returns `true` when the segment is fully written, or `false` if interrupted by pause/cancel.
  Future<bool> _downloadFileWithResume(_SegmentTask seg) async {
    final partFile = File('${seg.localPath}.part');

    // Encrypted or byte-range segments are fetched atomically as bytes
    if (seg.keyUrl != null || seg.byteRangeHeader != null) {
      final response = await _dio.get<List<int>>(
        seg.url,
        cancelToken: _cancelToken,
        options: Options(
          responseType: ResponseType.bytes,
          headers: seg.byteRangeHeader != null
              ? {'Range': seg.byteRangeHeader!}
              : null,
        ),
      );
      if (_isCancelled || isPaused) return false;
      var bytes = Uint8List.fromList(response.data ?? const <int>[]);
      if (seg.keyUrl != null && seg.iv != null) {
        final key = await _getEncryptionKey(seg.keyUrl!);
        bytes = _decryptAes128(bytes, key, seg.iv!);
      }
      await partFile.writeAsBytes(bytes, flush: false);
      await partFile.rename(seg.localPath);
      _downloadedBytes += bytes.length;
      return true;
    }

    int existingBytes = 0;
    if (await partFile.exists()) {
      existingBytes = await partFile.length();
    }

    if (existingBytes > 0) {
      final response = await _dio.get<ResponseBody>(
        seg.url,
        cancelToken: _cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: {'Range': 'bytes=$existingBytes-'},
          validateStatus: (s) =>
              s != null && ((s >= 200 && s < 300) || s == 416),
        ),
      );

      final statusCode = response.statusCode ?? 200;
      if (statusCode == 416) {
        try {
          await partFile.delete();
        } catch (_) {}
        return _downloadFileWithResume(seg);
      }

      // CRITICAL: Only append when server honored Range with HTTP 206!
      final isPartial = statusCode == 206;
      if (!isPartial) {
        existingBytes = 0;
      }

      final sink = partFile.openWrite(
        mode: isPartial ? FileMode.append : FileMode.write,
      );
      bool interrupted = false;
      try {
        await for (final chunk in response.data!.stream) {
          if (_isCancelled || isPaused) {
            interrupted = true;
            break;
          }
          sink.add(chunk);
          _downloadedBytes += chunk.length;
        }
      } finally {
        await sink.close();
      }

      if (interrupted || _isCancelled || isPaused) {
        return false;
      }

      await partFile.rename(seg.localPath);
      return true;
    }

    // Fast path: bulk download complete segment in native I/O
    final response = await _dio.get<List<int>>(
      seg.url,
      cancelToken: _cancelToken,
      options: Options(responseType: ResponseType.bytes),
    );
    if (_isCancelled || isPaused) return false;

    final bytes = response.data!;
    await partFile.writeAsBytes(bytes, flush: false);
    await partFile.rename(seg.localPath);
    _downloadedBytes += bytes.length;
    return true;
  }

  void _reportProgress() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_isDirectDownload) {
      if (_totalSegments > 0 &&
          _downloadedBytes < _totalSegments &&
          now - _lastProgressTime < 300) {
        return;
      }
      if (_totalSegments == 0 && now - _lastProgressTime < 300) {
        return;
      }
      _lastProgressTime = now;

      final progress = _totalSegments > 0
          ? (_downloadedBytes / _totalSegments).clamp(0.0, 1.0)
          : 0.0;
      _updateSpeed();
      onProgress?.call(
        progress,
        _downloadedBytes,
        _totalSegments,
        _downloadedBytes,
        _bytesPerSecond,
      );
    } else if (_totalSegments > 0) {
      if (_completedSegments < _totalSegments && now - _lastProgressTime < 300) {
        return;
      }
      _lastProgressTime = now;

      final progress = (_completedSegments / _totalSegments).clamp(0.0, 1.0);
      _updateSpeed();
      onProgress?.call(
        progress,
        _completedSegments,
        _totalSegments,
        _downloadedBytes,
        _bytesPerSecond,
      );
    }
  }

  void _updateSpeed() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_isDirectDownload) {
      _speedSamples.add(_SpeedSample(now, _downloadedBytes));
      _speedSamples.removeWhere((s) => now - s.timeMs > 2000);

      if (_speedSamples.length >= 2) {
        final oldest = _speedSamples.first;
        final newest = _speedSamples.last;
        final timeDiffMs = newest.timeMs - oldest.timeMs;
        if (timeDiffMs > 100) {
          final bytesDiff = newest.bytes - oldest.bytes;
          _bytesPerSecond =
              bytesDiff > 0 ? (bytesDiff * 1000 ~/ timeDiffMs) : 0;
        }
      } else {
        _bytesPerSecond = 0;
      }

      if (now - _lastProgressTime > 3000) {
        _bytesPerSecond = 0;
      }
    } else {
      if (_lastSpeedTime == 0) {
        _lastSpeedTime = now;
        _lastSpeedBytes = _downloadedBytes;
        return;
      }
      final elapsed = now - _lastSpeedTime;
      if (elapsed >= 1000) {
        final bytesDelta = _downloadedBytes - _lastSpeedBytes;
        final instantSpeed =
            bytesDelta > 0 ? (bytesDelta * 1000 ~/ elapsed) : 0;
        _bytesPerSecond = _bytesPerSecond == 0
            ? instantSpeed
            : (0.3 * instantSpeed + 0.7 * _bytesPerSecond).toInt();
        _lastSpeedTime = now;
        _lastSpeedBytes = _downloadedBytes;
      }
    }
  }

  Future<void> _muxToMp4(
    List<_SegmentTask> videoSegments,
    List<_SegmentTask> audioSegments,
    List<_SegmentTask> subtitleSegments,
    String saveDir,
    String outputMp4Path,
  ) async {
    final sw = Stopwatch()..start();
    debugPrint('NativeMuxer: starting from $saveDir');
    onMuxProgress?.call('muxing', 0.0, 'native_muxer', 0);

    try {
      NativeMuxer.onMuxProgress = (phase, progress, method, elapsedMs) {
        onMuxProgress?.call(phase, progress, method, elapsedMs);
      };

      await NativeMuxer.muxToMp4(
        segmentDir: saveDir,
        outputPath: outputMp4Path,
      );

      final sz = await File(outputMp4Path).length();
      if (sz < 1024) {
        throw Exception('NativeMuxer produced empty/tiny output ($sz bytes)');
      }

      if (subtitleSegments.isNotEmpty) {
        await _exportSubtitleSidecar(subtitleSegments, outputMp4Path);
      }

      onMuxProgress?.call(
        'complete',
        1.0,
        'native_muxer',
        sw.elapsedMilliseconds,
      );
      debugPrint(
        'MP4 done: ${(sz / (1024 * 1024)).toStringAsFixed(1)} MB in ${sw.elapsed.inSeconds}s (native_muxer)',
      );
    } catch (e) {
      debugPrint('NativeMuxer failed: $e');
      rethrow;
    } finally {
      NativeMuxer.onMuxProgress = null;
    }
  }

  Future<void> _exportSubtitleSidecar(
    List<_SegmentTask> subtitleSegments,
    String outputMp4Path,
  ) async {
    try {
      final firstExt = p.extension(subtitleSegments.first.localPath).toLowerCase();
      final isSrt = firstExt == '.srt';
      final sidecarPath =
          '${p.withoutExtension(outputMp4Path)}${isSrt ? '.srt' : '.vtt'}';
      final buffer = StringBuffer();
      bool wroteWebVttHeader = false;

      for (final seg in subtitleSegments) {
        final f = File(seg.localPath);
        if (!await f.exists() || await f.length() == 0) continue;
        var text = utf8.decode(await f.readAsBytes(), allowMalformed: true);
        if (!isSrt) {
          if (!wroteWebVttHeader) {
            if (!text.trimLeft().startsWith('WEBVTT')) {
              buffer.writeln('WEBVTT\n');
            }
            wroteWebVttHeader = true;
          } else {
            // Strip repeated WEBVTT header lines in subsequent HLS VTT segments
            text = text.replaceFirst(
              RegExp(r'^\uFEFF?WEBVTT[^\n]*\n(?:[^\n]+\n)*?\n'),
              '',
            );
          }
        }
        buffer.writeln(text.trim());
        buffer.writeln();
      }

      if (buffer.isNotEmpty) {
        await File(sidecarPath).writeAsString(buffer.toString(), flush: true);
        debugPrint('Saved subtitle sidecar: $sidecarPath');
      }
    } catch (e) {
      debugPrint('Subtitle sidecar export warning (non-fatal): $e');
    }
  }

  Future<void> _downloadDirectFile(String url, String outputPath) async {
    _isDirectDownload = true;
    _speedSamples.clear();
    _bytesPerSecond = 0;
    _lastProgressTime = 0;

    final finalFile = File(outputPath);
    final partFile = File('$outputPath.part');

    try {
      // Migrate legacy partial files written directly to outputPath before .part support
      if (await finalFile.exists() && !await partFile.exists()) {
        try {
          await finalFile.rename(partFile.path);
        } catch (_) {}
      }

      int existingBytes = 0;
      if (await partFile.exists()) {
        existingBytes = await partFile.length();
      }

      int consecutiveErrors = 0;

      while (!_completedSuccessfully && !_isCancelled) {
        while (isPaused && !_isCancelled) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
        if (_isCancelled) break;

        _activeDirectToken = CancelToken();

        try {
          if (await partFile.exists()) {
            existingBytes = await partFile.length();
          } else {
            existingBytes = 0;
          }

          final response = await _dio.get<ResponseBody>(
            url,
            cancelToken: _activeDirectToken,
            options: Options(
              responseType: ResponseType.stream,
              headers:
                  existingBytes > 0 ? {'Range': 'bytes=$existingBytes-'} : null,
              validateStatus: (s) =>
                  s != null && ((s >= 200 && s < 300) || s == 416),
            ),
          );

          final statusCode = response.statusCode ?? 200;
          if (statusCode == 416 && existingBytes > 0) {
            // File was already fully downloaded into .part on previous run
            await partFile.rename(outputPath);
            _completedSuccessfully = true;
            onComplete?.call(outputPath);
            return;
          }

          final bool isResumeSupported = statusCode == 206;
          if (!isResumeSupported && existingBytes > 0) {
            existingBytes = 0;
            if (await partFile.exists()) {
              await partFile.delete();
            }
          }

          final contentLengthStr = response.headers.value('content-length');
          final remainingBytes =
              contentLengthStr != null ? int.tryParse(contentLengthStr) ?? 0 : 0;

          _totalSegments = remainingBytes > 0
              ? (isResumeSupported
                  ? (existingBytes + remainingBytes)
                  : remainingBytes)
              : 0;
          _downloadedBytes = existingBytes;

          final sink = partFile.openWrite(
            mode: isResumeSupported ? FileMode.append : FileMode.write,
          );
          try {
            await for (final chunk in response.data!.stream) {
              if (_isCancelled || isPaused) break;

              sink.add(chunk);
              if (chunk.isNotEmpty) {
                consecutiveErrors = 0;
              }
              _downloadedBytes += chunk.length;
              _reportProgress();
            }
          } finally {
            await sink.close();
          }

          if (!_isCancelled && !isPaused) {
            if (_totalSegments > 0 && _downloadedBytes < _totalSegments) {
              consecutiveErrors++;
              if (consecutiveErrors > _maxDirectRetries) {
                throw Exception(
                  'Connection kept dropping ($_downloadedBytes / $_totalSegments bytes)',
                );
              }
              debugPrint(
                'Direct download disconnected prematurely ($_downloadedBytes / $_totalSegments). Resuming...',
              );
              await Future.delayed(Duration(seconds: consecutiveErrors * 2));
              continue;
            }

            if (_downloadedBytes == 0) {
              throw Exception('Server returned an empty file');
            }

            await partFile.rename(outputPath);
            _completedSuccessfully = true;
            onComplete?.call(outputPath);
            return;
          }
        } catch (e) {
          if (_isCancelled) break;
          if (isPaused || (e is DioException && CancelToken.isCancel(e))) {
            continue;
          }

          if (e is FileSystemException) {
            rethrow;
          }

          if (e is DioException) {
            final code = e.response?.statusCode;
            if (isExpiredStatusCode(code)) {
              debugPrint(
                'Direct download URL expired (HTTP $code) — signaling re-extraction',
              );
              _isCancelled = true;
              onLinkExpired?.call('Direct download URL expired (HTTP $code)');
              return;
            }
            if (code == 400 || code == 405) {
              rethrow;
            }
          }

          consecutiveErrors++;
          if (consecutiveErrors > _maxDirectRetries) {
            rethrow;
          }
          final backoffSec = (1 << (consecutiveErrors - 1)).clamp(1, 16);
          debugPrint(
            'Direct download error ($consecutiveErrors/$_maxDirectRetries): $e. Retrying in ${backoffSec}s...',
          );
          await Future.delayed(Duration(seconds: backoffSec));
        }
      }

      if (_isCancelled) {
        throw Exception('Download cancelled');
      }
    } catch (e, stack) {
      if (!_isCancelled) {
        debugPrint('Direct download fatal error: $e');
        debugPrint('StackTrace: $stack');
        onError?.call(ErrorSanitizer.sanitize(e));
      }
    } finally {
      _activeDirectToken = null;
    }
  }

  Future<String> _fetchContent(String url) async {
    try {
      final response = await _dio.get(url, cancelToken: _cancelToken);
      return response.data.toString();
    } catch (e) {
      debugPrint('Failed to fetch: $url -> $e');
      rethrow;
    }
  }
}

class _SegmentTask {
  final String url;
  final String localPath;
  final String prefix;
  final int segmentIndex;
  final bool isTsSegment;
  final bool isInitSegment;
  final String? keyUrl;
  final Uint8List? iv;
  final String? byteRangeHeader;

  const _SegmentTask({
    required this.url,
    required this.localPath,
    required this.prefix,
    required this.segmentIndex,
    this.isTsSegment = false,
    this.isInitSegment = false,
    this.keyUrl,
    this.iv,
    this.byteRangeHeader,
  });
}

class _SpeedSample {
  final int timeMs;
  final int bytes;
  _SpeedSample(this.timeMs, this.bytes);
}

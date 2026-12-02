// lib/presentation/widgets/quality_selector_sheet.dart
// ─────────────────────────────────────────────────────────
// Flagship dark-cinema Download Quality & Track Selector Modal.
// Always presents explicit, user-controlled resolution and track
// choices (no "Preferred"/"Default" auto-bypass or badge clutter)
// while preserving raw VCloud URLs alongside extracted direct links.
// ─────────────────────────────────────────────────────────

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';
import '../../core/utils/error_sanitizer.dart';
import '../../core/utils/toast_utils.dart';
import '../../services/extraction/site_post_extractor.dart';
import '../../services/m3u8_parser.dart';
import '../../services/peachify_extractor.dart';
import '../../services/vcloud_extractor.dart';
import '../providers/download_modal_provider.dart';
import 'liquid_tap_effect.dart';

// ── What the user selected ────────────────────────────────
class DownloadSelection {
  final StreamVariant quality;
  final AudioTrack? audioTrack;
  final SubtitleTrack? subtitleTrack;
  final String title;
  final String masterUrl;
  final Map<String, String>? headers;
  final String? providerName;
  final String? fileExtension;
  final int? fileSizeBytes;
  final String? vcloudUrl;

  DownloadSelection({
    required this.quality,
    this.audioTrack,
    this.subtitleTrack,
    required this.title,
    required this.masterUrl,
    this.headers,
    this.providerName,
    this.fileExtension,
    this.fileSizeBytes,
    this.vcloudUrl,
  });
}

// ── Show the sheet ────────────────────────────────────────
Future<DownloadSelection?> showQualitySelectorSheet({
  required BuildContext context,
  required WidgetRef ref,
  required String m3u8Url,
  required String title,
  bool isLoading = false,
  int? season,
  int? episode,
  bool isMovie = false,
  String? fallbackQuality,
  String? fallbackLanguage,
  int? runtime,
  List<PeachifyStream>? streams,
  List<String>? availableResolutions,
  Map<String, String>? resolutionUrls,
  Map<String, String>? resolutionSizes,
  String? vcloudUrl,
  void Function(String resolution)? onSelectResolution,
}) async {
  final currentState = ref.read(downloadModalProvider);
  if (currentState.isOpen) {
    currentState.onCancel?.call();
    ref.read(downloadModalProvider.notifier).state = const DownloadModalState();
    await Future.delayed(const Duration(milliseconds: 150));
  }

  final completer = Completer<DownloadSelection?>();
  final sessionId = DownloadModalState.nextSessionId();

  ref.read(downloadModalProvider.notifier).state = DownloadModalState(
    sessionId: sessionId,
    isOpen: true,
    isLoading: isLoading,
    bypassAutoSelect: true,
    m3u8Url: m3u8Url,
    vcloudUrl: vcloudUrl,
    title: title,
    season: season,
    episode: episode,
    isMovie: isMovie,
    fallbackQuality: fallbackQuality,
    fallbackLanguage: fallbackLanguage,
    runtime: runtime,
    streams: streams,
    availableResolutions: availableResolutions,
    resolutionUrls: resolutionUrls,
    resolutionSizes: resolutionSizes,
    onSelectResolution: onSelectResolution,
    onSelected: (sel) {
      ref.read(downloadModalProvider.notifier).state =
          const DownloadModalState();
      if (!completer.isCompleted) completer.complete(sel);
    },
    onCancel: () {
      ref.read(downloadModalProvider.notifier).state =
          const DownloadModalState();
      if (!completer.isCompleted) completer.complete(null);
    },
  );

  return completer.future;
}

class _ResolvedVcloudLink {
  final String directUrl;
  final String providerName;
  final String? exactSize;

  const _ResolvedVcloudLink({
    required this.directUrl,
    required this.providerName,
    this.exactSize,
  });
}

class _ResolutionTierSpec {
  final String title;
  final String shortCode;
  final IconData icon;
  final Color accent;
  final int sortScore;
  final String defaultNote;

  const _ResolutionTierSpec({
    required this.title,
    required this.shortCode,
    required this.icon,
    required this.accent,
    required this.sortScore,
    required this.defaultNote,
  });
}

class QualitySelectorContent extends ConsumerStatefulWidget {
  final String m3u8Url;
  final String title;
  final void Function(DownloadSelection) onSelected;
  final VoidCallback onCancel;

  const QualitySelectorContent({
    super.key,
    required this.m3u8Url,
    required this.title,
    required this.onSelected,
    required this.onCancel,
  });

  @override
  ConsumerState<QualitySelectorContent> createState() =>
      _QualitySelectorContentState();
}

class _QualitySelectorContentState
    extends ConsumerState<QualitySelectorContent>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entranceController;

  PeachifyStream? _selectedStream;
  PlaylistInfo? _playlist;
  bool _internalLoading = true;
  bool _isExtractingM3u8Selection = false;
  String? _error;

  StreamVariant? _selectedVariant;
  AudioTrack? _selectedAudio;
  SubtitleTrack? _selectedSubtitle;
  bool _downloadSubtitles = false;

  int? _fileSizeBytes;
  String? _resolvedExtension;

  /// Maps variant URL -> raw VCloud URL when loaded from `mock_vcloud://`
  final Map<String, String> _mockVariantVcloudUrls = {};

  bool _isDisposed = false;
  int _cancelledSessionId = -1;

  @override
  void initState() {
    super.initState();
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    )..forward();
    if (widget.m3u8Url.isNotEmpty) {
      _internalLoading = true;
      _loadPlaylistFromUrl(widget.m3u8Url);
    } else {
      _internalLoading = false;
    }
  }

  @override
  void didUpdateWidget(QualitySelectorContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.m3u8Url != oldWidget.m3u8Url) {
      _mockVariantVcloudUrls.clear();
      if (widget.m3u8Url.isNotEmpty) {
        if (mounted) {
          setState(() {
            _internalLoading = true;
            _isExtractingM3u8Selection = false;
            _selectedStream = null;
            _playlist = null;
            _error = null;
          });
        }
        _loadPlaylistFromUrl(widget.m3u8Url);
      } else {
        if (mounted) {
          setState(() {
            _internalLoading = false;
            _isExtractingM3u8Selection = false;
            _selectedStream = null;
            _playlist = null;
            _error = null;
          });
        }
      }
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _entranceController.dispose();
    super.dispose();
  }

  void _replayEntrance() {
    if (!mounted || _isDisposed) return;
    if (MediaQuery.disableAnimationsOf(context)) return;
    _entranceController.forward(from: 0.0);
  }

  Widget _buildStaggeredCard(int index, Widget child, bool reduceMotion) {
    if (reduceMotion) return child;
    final start = (index * 0.10).clamp(0.0, 0.52);
    final end = (start + 0.48).clamp(0.0, 1.0);
    final curve = CurvedAnimation(
      parent: _entranceController,
      curve: Interval(start, end, curve: AppMotion.springOut),
    );
    return AnimatedBuilder(
      animation: curve,
      builder: (_, itemChild) {
        final t = curve.value;
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1.0 - t) * 14.0),
            child: Transform.scale(
              scale: 0.97 + 0.03 * t,
              alignment: Alignment.center,
              child: itemChild,
            ),
          ),
        );
      },
      child: child,
    );
  }

  void _handleCancel() {
    final activeSessionId = ref.read(downloadModalProvider).sessionId;
    _cancelledSessionId = activeSessionId;
    widget.onCancel();
  }

  // ── URL Classification & VCloud Direct Extraction ─────────────────────────

  static bool _isVcloudWrapperUrl(String? url) {
    if (url == null || url.isEmpty || !url.startsWith('http')) return false;
    final l = url.toLowerCase();
    return l.contains('vcloud') ||
        l.contains('v-cloud') ||
        l.contains('hubcloud') ||
        l.contains('nexdrive') ||
        l.contains('nextdrive') ||
        l.contains('vgmlink') ||
        l.contains('gdflix') ||
        l.contains('gdlink') ||
        l.contains('driveleech') ||
        l.contains('driveseed') ||
        l.contains('vegadrive') ||
        l.contains('filebee') ||
        l.contains('fastdl.zip') ||
        (l.contains('download.php') && !l.contains('token=')) ||
        l.contains('/drive/');
  }

  static bool _isDirectMediaUrl(String url) {
    if (url.isEmpty || !url.startsWith('http')) return false;
    if (_isVcloudWrapperUrl(url)) return false;
    final l = url.toLowerCase();
    if ((l.endsWith('.php') && !l.contains('token=')) || l.endsWith('.html')) {
      return false;
    }
    return l.contains('r2.cloudflarestorage.com') ||
        l.contains('r2.dev') ||
        l.contains('fsl') ||
        l.contains('fslv2') ||
        l.contains('fastdl') ||
        l.contains('gpdl') ||
        l.contains('workers.dev') ||
        l.contains('googleusercontent.com') ||
        l.contains('pixeldrain.com/api/file/') ||
        l.contains('pixeldrain.dev/api/file/') ||
        l.contains('token=') ||
        l.contains('.mp4') ||
        l.contains('.mkv') ||
        l.contains('.zip') ||
        l.contains('.m3u8') ||
        l.contains('.webm');
  }

  Future<_ResolvedVcloudLink?> _resolveDirectVcloudLink(
    String rawVcloudUrl,
  ) async {
    if (_isDirectMediaUrl(rawVcloudUrl)) {
      return _ResolvedVcloudLink(
        directUrl: rawVcloudUrl,
        providerName: _detectServerTag(rawVcloudUrl) ?? 'Direct Server',
      );
    }

    String? downloadUrl;
    String providerName = 'Direct Server';
    String? extractedSize;

    try {
      final streamRes = await SitePostExtractor.instance.resolveVcloudStream(
        rawVcloudUrl,
      );
      extractedSize = streamRes.fileSize;

      if (streamRes.fslv2Url != null &&
          _isDirectMediaUrl(streamRes.fslv2Url!)) {
        downloadUrl = streamRes.fslv2Url;
        providerName = 'FSLv2 Server';
      } else if (streamRes.fslUrl != null &&
          _isDirectMediaUrl(streamRes.fslUrl!)) {
        downloadUrl = streamRes.fslUrl;
        providerName = 'FSL Server';
      } else if (streamRes.fastDlUrl != null &&
          _isDirectMediaUrl(streamRes.fastDlUrl!)) {
        downloadUrl = streamRes.fastDlUrl;
        providerName = 'FastDL Server';
      } else if (streamRes.pixeldrainUrl != null &&
          _isDirectMediaUrl(streamRes.pixeldrainUrl!)) {
        downloadUrl = streamRes.pixeldrainUrl;
        providerName = 'PixelDrain Server';
      } else if (streamRes.tenGbpsUrl != null &&
          _isDirectMediaUrl(streamRes.tenGbpsUrl!)) {
        downloadUrl = streamRes.tenGbpsUrl;
        providerName = '10Gbps Server';
      }
    } catch (e) {
      debugPrint('[QualitySelector] resolveVcloudStream error: $e');
    }

    if (downloadUrl == null || !_isDirectMediaUrl(downloadUrl)) {
      try {
        final servers =
            await VcloudExtractorService().extractVcloud(rawVcloudUrl);
        if (servers.containsKey('Server 2') &&
            _isDirectMediaUrl(servers['Server 2']!)) {
          downloadUrl = servers['Server 2'];
          providerName = 'FSLv2 Server';
        } else if (servers.containsKey('Server 1') &&
            _isDirectMediaUrl(servers['Server 1']!)) {
          downloadUrl = servers['Server 1'];
          providerName = 'FSL Server';
        } else if (servers.containsKey('PixelServer') &&
            _isDirectMediaUrl(servers['PixelServer']!)) {
          downloadUrl = servers['PixelServer'];
          providerName = 'PixelDrain Server';
        } else if (servers.containsKey('Server 3') &&
            servers['Server 3']!.isNotEmpty) {
          final resolved10g = await VcloudExtractorService()
              .resolveHubCloudRedirect(servers['Server 3']!);
          if (resolved10g != null && _isDirectMediaUrl(resolved10g)) {
            downloadUrl = resolved10g;
            providerName = '10Gbps Server';
          }
        }
      } catch (e) {
        debugPrint('[QualitySelector] extractVcloud fallback error: $e');
      }
    }

    if (downloadUrl != null && _isDirectMediaUrl(downloadUrl)) {
      return _ResolvedVcloudLink(
        directUrl: downloadUrl,
        providerName: providerName,
        exactSize: extractedSize,
      );
    }
    return null;
  }

  Future<void> _handleResolutionCardTap(
    String res,
    DownloadModalState modalState,
  ) async {
    if (modalState.extractingResolution != null || _isExtractingM3u8Selection) {
      return;
    }
    HapticFeedback.mediumImpact();

    final capturedSessionId = modalState.sessionId;
    final mappedUrl = modalState.resolutionUrls?[res];
    final rawVcloudUrl = _isVcloudWrapperUrl(mappedUrl)
        ? mappedUrl
        : (_isVcloudWrapperUrl(modalState.vcloudUrl)
            ? modalState.vcloudUrl
            : null);

    if (rawVcloudUrl != null) {
      ref.read(downloadModalProvider.notifier).update(
            (s) => s.copyWith(vcloudUrl: rawVcloudUrl),
          );
    }

    // Primary callback flow (e.g. details_screen.dart _executeDownloadResolution)
    if (modalState.onSelectResolution != null) {
      modalState.onSelectResolution!(res);
      return;
    }

    // Standalone showQualitySelectorSheet future flow with resolutionUrls
    final targetUrl = mappedUrl ?? rawVcloudUrl;
    if (targetUrl == null || targetUrl.isEmpty) {
      CustomToast.show(
        context,
        'No download link available for ${_tierSpecFor(res).title}',
        type: ToastType.error,
      );
      return;
    }

    ref.read(downloadModalProvider.notifier).update(
          (s) => s.copyWith(
            extractingResolution: res,
            vcloudUrl: rawVcloudUrl,
          ),
        );

    final resolved = await _resolveDirectVcloudLink(targetUrl);

    if (!mounted || _isDisposed || _cancelledSessionId == capturedSessionId) {
      return;
    }
    final latest = ref.read(downloadModalProvider);
    if (!latest.isOpen || latest.sessionId != capturedSessionId) {
      return;
    }

    if (resolved == null) {
      ref.read(downloadModalProvider.notifier).update(
            (s) => s.copyWith(clearExtractingResolution: true),
          );
      CustomToast.show(
        context,
        'Could not extract direct download link for ${_tierSpecFor(res).shortCode}.',
        type: ToastType.error,
      );
      return;
    }

    final exactSizeStr = latest.resolutionSizes?[res] ?? resolved.exactSize;
    final parsedBytes =
        SitePostExtractor.parseBytesFromSizeString(exactSizeStr);
    final ext = resolved.directUrl.toLowerCase().contains('.zip')
        ? '.zip'
        : (resolved.directUrl.toLowerCase().contains('.mp4') ? '.mp4' : '.mkv');

    widget.onSelected(
      DownloadSelection(
        quality: StreamVariant(
          url: resolved.directUrl,
          bandwidth: _bandwidthForRes(res),
          resolution: _resolutionDimsForRes(res),
        ),
        audioTrack: null,
        subtitleTrack: null,
        title: widget.title,
        masterUrl: resolved.directUrl,
        providerName: resolved.providerName,
        fileExtension: ext,
        fileSizeBytes: parsedBytes,
        vcloudUrl: rawVcloudUrl,
      ),
    );
  }

  Future<void> _handleM3u8DownloadTap() async {
    final selectedVariant = _selectedVariant;
    if (selectedVariant == null || _isExtractingM3u8Selection) return;
    HapticFeedback.mediumImpact();

    final modalState = ref.read(downloadModalProvider);
    final capturedSessionId = modalState.sessionId;

    final candidateRawVcloud = _mockVariantVcloudUrls[selectedVariant.url] ??
        (_isVcloudWrapperUrl(selectedVariant.url)
            ? selectedVariant.url
            : (_isVcloudWrapperUrl(_selectedStream?.url)
                ? _selectedStream!.url
                : (_isVcloudWrapperUrl(widget.m3u8Url)
                    ? widget.m3u8Url
                    : modalState.vcloudUrl)));

    // If the selected variant itself points to a raw VCloud wrapper URL,
    // resolve the direct FSLv2/FSL URL first while preserving vcloudUrl.
    if (_isVcloudWrapperUrl(selectedVariant.url)) {
      setState(() => _isExtractingM3u8Selection = true);
      final resolved = await _resolveDirectVcloudLink(selectedVariant.url);

      if (!mounted || _isDisposed || _cancelledSessionId == capturedSessionId) {
        return;
      }
      setState(() => _isExtractingM3u8Selection = false);

      if (resolved == null) {
        CustomToast.show(
          context,
          'Could not extract direct download link.',
          type: ToastType.error,
        );
        return;
      }

      final parsedBytes =
          SitePostExtractor.parseBytesFromSizeString(resolved.exactSize) ??
              _fileSizeBytes;
      final ext = resolved.directUrl.toLowerCase().contains('.zip')
          ? '.zip'
          : (resolved.directUrl.toLowerCase().contains('.mp4')
              ? '.mp4'
              : '.mkv');

      widget.onSelected(
        DownloadSelection(
          quality: StreamVariant(
            url: resolved.directUrl,
            bandwidth: selectedVariant.bandwidth,
            resolution: selectedVariant.resolution,
            codecs: selectedVariant.codecs,
            audioGroupId: selectedVariant.audioGroupId,
          ),
          audioTrack: _selectedAudio,
          subtitleTrack: _selectedSubtitle,
          title: widget.title,
          masterUrl: resolved.directUrl,
          headers: _selectedStream?.headers,
          providerName: resolved.providerName,
          fileExtension: ext,
          fileSizeBytes: parsedBytes,
          vcloudUrl: candidateRawVcloud ?? selectedVariant.url,
        ),
      );
      return;
    }

    widget.onSelected(
      DownloadSelection(
        quality: selectedVariant,
        audioTrack: _selectedAudio,
        subtitleTrack: _selectedSubtitle,
        title: widget.title,
        masterUrl: _selectedStream?.url ?? widget.m3u8Url,
        headers: _selectedStream?.headers,
        providerName: _selectedStream?.providerName,
        fileExtension: _resolvedExtension,
        fileSizeBytes: _fileSizeBytes,
        vcloudUrl: candidateRawVcloud,
      ),
    );
  }

  // ── Actual File Size Probe (HEAD / Range 0-0) ─────────────────────────────

  Future<void> _fetchActualFileSize(
    String url, {
    Map<String, String>? headers,
  }) async {
    if (url.isEmpty ||
        url.startsWith('mock_vcloud://') ||
        _isVcloudWrapperUrl(url)) {
      return;
    }

    if (!mounted) return;
    setState(() {
      _fileSizeBytes = null;
    });

    try {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 4)
        ..badCertificateCallback = (cert, host, port) => true;

      var currentUrl = url;
      var redirectCount = 0;
      HttpClientResponse? response;

      while (redirectCount < 5) {
        final request = await client.headUrl(Uri.parse(currentUrl));
        if (headers != null) {
          headers.forEach((k, v) => request.headers.set(k, v));
        } else {
          request.headers.set(
            'User-Agent',
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          );
        }
        request.followRedirects = false;
        response = await request.close();

        final location = response.headers.value('location');
        if (response.statusCode >= 300 &&
            response.statusCode < 400 &&
            location != null) {
          currentUrl = location.startsWith('http')
              ? location
              : Uri.parse(currentUrl).resolve(location).toString();
          redirectCount++;
        } else {
          break;
        }
      }

      if (response == null ||
          (response.statusCode != 200 && response.statusCode != 206)) {
        redirectCount = 0;
        currentUrl = url;
        while (redirectCount < 5) {
          final request = await client.getUrl(Uri.parse(currentUrl));
          request.headers.set('Range', 'bytes=0-0');
          if (headers != null) {
            headers.forEach((k, v) => request.headers.set(k, v));
          } else {
            request.headers.set(
              'User-Agent',
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
            );
          }
          request.followRedirects = false;
          response = await request.close();

          final location = response.headers.value('location');
          if (response.statusCode >= 300 &&
              response.statusCode < 400 &&
              location != null) {
            currentUrl = location.startsWith('http')
                ? location
                : Uri.parse(currentUrl).resolve(location).toString();
            redirectCount++;
          } else {
            break;
          }
        }
      }

      if (response != null &&
          (response.statusCode == 200 || response.statusCode == 206)) {
        int contentLength = response.headers.contentLength;

        if (response.statusCode == 206) {
          final contentRange = response.headers.value('content-range');
          if (contentRange != null) {
            final slashIdx = contentRange.lastIndexOf('/');
            if (slashIdx != -1) {
              final totalStr = contentRange.substring(slashIdx + 1).trim();
              final parsedTotal = int.tryParse(totalStr);
              if (parsedTotal != null && parsedTotal > 0) {
                contentLength = parsedTotal;
              }
            }
          }
        }

        final contentType = response.headers.value('content-type');
        final contentDisposition =
            response.headers.value('content-disposition');

        String? ext;
        if (contentDisposition != null) {
          final regExp = RegExp(r'filename="?([^"\s]+)"?');
          final match = regExp.firstMatch(contentDisposition);
          if (match != null) {
            final filename = match.group(1)!;
            final dotIdx = filename.lastIndexOf('.');
            if (dotIdx != -1) {
              ext = filename.substring(dotIdx).toLowerCase();
            }
          }
        }

        if (ext == null && contentType != null) {
          if (contentType.contains('matroska') || contentType.contains('mkv')) {
            ext = '.mkv';
          } else if (contentType.contains('mp4')) {
            ext = '.mp4';
          }
        }

        if (contentLength > 0) {
          if (mounted && !_isDisposed) {
            setState(() {
              _fileSizeBytes = contentLength;
              _resolvedExtension = ext;
            });
          }
          client.close();
          return;
        }
      }
      client.close();
    } catch (e) {
      debugPrint('[QualitySelector] Error fetching actual file size: $e');
    }

    if (mounted && !_isDisposed) {
      setState(() {
        _fileSizeBytes = null;
      });
    }
  }

  // ── Playlist Parsing & Track Selection ────────────────────────────────────

  PlaylistInfo? _parseMockPlaylist(String url) {
    if (!url.startsWith('mock_vcloud://')) return null;
    try {
      final payload = url.substring('mock_vcloud://'.length);
      final decodedJson = utf8.decode(base64Decode(payload));
      final Map<String, dynamic> resMap = jsonDecode(decodedJson);

      _mockVariantVcloudUrls.clear();
      final List<StreamVariant> variants = [];
      resMap.forEach((res, streamUrl) {
        final urlStr = streamUrl.toString();
        if (_isVcloudWrapperUrl(urlStr)) {
          _mockVariantVcloudUrls[urlStr] = urlStr;
        }
        variants.add(
          StreamVariant(
            url: urlStr,
            bandwidth: _bandwidthForRes(res),
            resolution: _resolutionDimsForRes(res),
          ),
        );
      });

      variants.sort((a, b) => b.bandwidth.compareTo(a.bandwidth));

      return PlaylistInfo(
        variants: variants,
        audioTracks: [],
        subtitles: [],
        isMasterPlaylist: true,
      );
    } catch (e) {
      debugPrint('[QualitySelector] Error parsing mock vcloud payload: $e');
      return null;
    }
  }

  void _onPlaylistLoaded(PlaylistInfo info) {
    if (!mounted || _isDisposed) return;

    setState(() {
      _playlist = info;
      _selectedAudio = info.defaultAudio;
      final groupVariants = _getFilteredVariants(info, _selectedAudio);
      if (groupVariants.isNotEmpty) {
        final sorted = List<StreamVariant>.from(groupVariants)
          ..sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
        _selectedVariant = sorted.first;
      } else {
        _selectedVariant = info.defaultVariant;
      }
      _selectedSubtitle = null;
      _downloadSubtitles = false;
      _internalLoading = false;
      _resolvedExtension = null;
      _fileSizeBytes = null;
    });

    if (_selectedVariant != null && !_selectedVariant!.url.contains('.m3u8')) {
      _fetchActualFileSize(
        _selectedVariant!.url,
        headers: _selectedStream?.headers,
      );
    }
  }

  Future<void> _loadPlaylistFromUrl(String url) async {
    final mockPlaylist = _parseMockPlaylist(url);
    if (mockPlaylist != null) {
      _onPlaylistLoaded(mockPlaylist);
      return;
    }

    try {
      final parser = M3u8Parser();
      final info = await parser.parse(url);
      _onPlaylistLoaded(info);
    } catch (e) {
      if (mounted && !_isDisposed) {
        setState(() {
          _error = ErrorSanitizer.sanitize(e);
          _internalLoading = false;
        });
      }
    }
  }

  Future<void> _loadPlaylist(PeachifyStream stream) async {
    final mockPlaylist = _parseMockPlaylist(stream.url);
    if (mockPlaylist != null) {
      _onPlaylistLoaded(mockPlaylist);
      return;
    }

    try {
      final parser = M3u8Parser();
      final info = await parser.parse(stream.url, headers: stream.headers);
      _onPlaylistLoaded(info);
    } catch (e) {
      if (mounted && !_isDisposed) {
        CustomToast.show(
          context,
          'Link expired or access denied: ${stream.providerName}',
          type: ToastType.error,
          duration: const Duration(milliseconds: 2500),
        );

        ref.read(downloadModalProvider.notifier).update((state) {
          final currentStreams = state.streams ?? [];
          final filtered =
              currentStreams.where((s) => s.url != stream.url).toList();
          return state.copyWith(streams: filtered);
        });

        setState(() {
          _selectedStream = null;
          _playlist = null;
          _selectedVariant = null;
          _selectedAudio = null;
          _selectedSubtitle = null;
          _internalLoading = false;
          _error = null;
        });
      }
    }
  }

  List<StreamVariant> _getFilteredVariants(
    PlaylistInfo playlist,
    AudioTrack? audio,
  ) {
    if (audio == null) return playlist.variants;
    final filtered = playlist.variants
        .where((v) => v.audioGroupId == audio.groupId)
        .toList();
    return filtered.isEmpty ? playlist.variants : filtered;
  }

  void _onAudioTrackSelected(AudioTrack track) {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedAudio = track;
      if (_playlist != null) {
        final groupVariants = _getFilteredVariants(_playlist!, track);
        if (groupVariants.isNotEmpty) {
          final sorted = List<StreamVariant>.from(groupVariants)
            ..sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
          _selectedVariant = sorted.first;
        }
      }
    });
  }

  // ── Formatting & Metadata Helpers ─────────────────────────────────────────

  static int _bandwidthForRes(String res) {
    final r = res.toLowerCase();
    if (r.contains('2160') || r.contains('4k')) return 8000000;
    if (r.contains('1440') || r.contains('2k')) return 5000000;
    if (r.contains('1080')) return 3200000;
    if (r.contains('720')) return 1600000;
    if (r.contains('480')) return 850000;
    if (r.contains('360')) return 450000;
    return 1500000;
  }

  static String _resolutionDimsForRes(String res) {
    final r = res.toLowerCase();
    if (r.contains('2160') || r.contains('4k')) return '3840x2160';
    if (r.contains('1440') || r.contains('2k')) return '2560x1440';
    if (r.contains('1080')) return '1920x1080';
    if (r.contains('720')) return '1280x720';
    if (r.contains('480')) return '854x480';
    if (r.contains('360')) return '640x360';
    return '1280x720';
  }

  static _ResolutionTierSpec _tierSpecFor(String rawRes) {
    final r = rawRes.toLowerCase();
    if (r.contains('2160') || r.contains('4k') || r.contains('uhd')) {
      return const _ResolutionTierSpec(
        title: '4K UHD',
        shortCode: '4K',
        icon: Icons.four_k_rounded,
        accent: Color(0xFFFBBF24),
        sortScore: 2160,
        defaultNote: 'Ultra High Bitrate',
      );
    }
    if (r.contains('1440') || r.contains('2k') || r.contains('qhd')) {
      return const _ResolutionTierSpec(
        title: '1440p QHD',
        shortCode: '1440p',
        icon: Icons.high_quality_rounded,
        accent: AppColors.primaryOnGlass,
        sortScore: 1440,
        defaultNote: 'Quad HD',
      );
    }
    if (r.contains('1080') || r.contains('fhd')) {
      return const _ResolutionTierSpec(
        title: '1080p Full HD',
        shortCode: '1080p',
        icon: Icons.high_quality_rounded,
        accent: AppColors.primaryOnGlass,
        sortScore: 1080,
        defaultNote: 'Crisp Cinema Detail',
      );
    }
    if (r.contains('720') || (r.contains('hd') && !r.contains('fhd'))) {
      return const _ResolutionTierSpec(
        title: '720p HD',
        shortCode: '720p',
        icon: Icons.hd_rounded,
        accent: AppColors.secondary,
        sortScore: 720,
        defaultNote: 'Balanced HD',
      );
    }
    if (r.contains('480') || r.contains('sd')) {
      return const _ResolutionTierSpec(
        title: '480p SD',
        shortCode: '480p',
        icon: Icons.sd_rounded,
        accent: AppColors.textSecondary,
        sortScore: 480,
        defaultNote: 'Compact Size',
      );
    }
    if (r.contains('360')) {
      return const _ResolutionTierSpec(
        title: '360p SD',
        shortCode: '360p',
        icon: Icons.data_saver_on_rounded,
        accent: AppColors.textMuted,
        sortScore: 360,
        defaultNote: 'Data Saver',
      );
    }
    final parsedNum = int.tryParse(rawRes.replaceAll(RegExp(r'\D'), '')) ?? 500;
    return _ResolutionTierSpec(
      title: rawRes,
      shortCode: rawRes,
      icon: Icons.movie_creation_outlined,
      accent: AppColors.textSecondary,
      sortScore: parsedNum,
      defaultNote: 'Direct Stream',
    );
  }

  static String? _detectServerTag(String? url) {
    if (url == null || url.isEmpty) return null;
    final l = url.toLowerCase();
    if (l.contains('fslv2') || l.contains('r2.cloudflarestorage')) {
      return 'FSLv2';
    }
    if (l.contains('fsl')) return 'FSL';
    if (l.contains('pixeldrain')) return 'PixelDrain';
    if (l.contains('fastdl') || l.contains('googleusercontent')) {
      return 'FastDL';
    }
    return null;
  }

  List<String> _buildResolutionTags(
    String rawRes,
    DownloadModalState modalState,
  ) {
    final tags = <String>[];
    final combined =
        '$rawRes ${widget.title} ${modalState.fallbackQuality ?? ''} ${modalState.fallbackLanguage ?? ''}'
            .toLowerCase();

    // Codec / HDR / Bit depth
    if (combined.contains('hevc') ||
        combined.contains('x265') ||
        combined.contains('h.265') ||
        combined.contains('h265')) {
      tags.add('HEVC');
    } else if (combined.contains('av1')) {
      tags.add('AV1');
    } else if (combined.contains('x264') || combined.contains('h.264')) {
      tags.add('H.264');
    }

    if (combined.contains('10bit') || combined.contains('10-bit')) {
      tags.add('10-Bit');
    } else if (combined.contains('hdr') || combined.contains('dolby vision')) {
      tags.add('HDR');
    }

    // Source quality
    if (combined.contains('bluray') || combined.contains('bdrip')) {
      tags.add('BluRay');
    } else if (combined.contains('web-dl') || combined.contains('webdl')) {
      tags.add('WEB-DL');
    } else if (combined.contains('webrip')) {
      tags.add('WEBRip');
    }

    // Audio / Language
    final langLabel = _conciseLanguageTag(modalState.fallbackLanguage);
    if (langLabel != null && !tags.contains(langLabel)) {
      tags.add(langLabel);
    } else if (combined.contains('dual')) {
      tags.add('Dual Audio');
    } else if (combined.contains('multi')) {
      tags.add('Multi Audio');
    }

    if (tags.isEmpty) {
      tags.add(_tierSpecFor(rawRes).defaultNote);
    }

    return tags.take(3).toList();
  }

  String? _conciseLanguageTag(String? rawLang) {
    if (rawLang == null || rawLang.trim().isEmpty) return null;
    final l = rawLang.trim();
    final lower = l.toLowerCase();
    if (lower.contains('dual') ||
        (lower.contains('hindi') && lower.contains('english'))) {
      return 'Dual Audio';
    }
    if (lower.contains('multi') || l.contains(',') || l.contains('+')) {
      return 'Multi Audio';
    }
    final mapped = _mapNativeToEnglish(l);
    if (mapped.isEmpty || mapped.length > 16) return null;
    return mapped;
  }

  String _formatRuntime(int minutes) {
    if (minutes < 60) return '${minutes}m';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return m == 0 ? '${h}h' : '${h}h ${m}m';
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    return '${(bytes / (1024 * 1024)).round()} MB';
  }

  String _estimateSizeForResolution(String res, int? runtimeMinutes) {
    final mins =
        (runtimeMinutes != null && runtimeMinutes > 0) ? runtimeMinutes : 45;
    final rLower = res.toLowerCase();
    double mb;
    if (rLower.contains('2160') || rLower.contains('4k')) {
      mb = (mins * 60 * 12000000) / (8 * 1024 * 1024);
    } else if (rLower.contains('1440') || rLower.contains('2k')) {
      mb = (mins * 60 * 7500000) / (8 * 1024 * 1024);
    } else if (rLower.contains('1080')) {
      mb = (mins * 60 * 4500000) / (8 * 1024 * 1024);
    } else if (rLower.contains('720')) {
      mb = (mins * 60 * 2000000) / (8 * 1024 * 1024);
    } else if (rLower.contains('480')) {
      mb = (mins * 60 * 900000) / (8 * 1024 * 1024);
    } else if (rLower.contains('360')) {
      mb = (mins * 60 * 480000) / (8 * 1024 * 1024);
    } else {
      mb = (mins * 60 * 1500000) / (8 * 1024 * 1024);
    }
    if (mb >= 1024) {
      return '~${(mb / 1024).toStringAsFixed(1)} GB';
    }
    return '~${mb.round()} MB';
  }

  String _mapNativeToEnglish(String? input) {
    if (input == null) return '';
    const mapping = {
      'hi': 'Hindi',
      'hin': 'Hindi',
      'en': 'English',
      'eng': 'English',
      'ko': 'Korean',
      'kor': 'Korean',
      'ja': 'Japanese',
      'jpn': 'Japanese',
      'es': 'Spanish',
      'spa': 'Spanish',
      'fr': 'French',
      'fra': 'French',
      'ar': 'Arabic',
      'ara': 'Arabic',
      'it': 'Italian',
      'ita': 'Italian',
      'de': 'German',
      'deu': 'German',
      'pt': 'Portuguese',
      'por': 'Portuguese',
      'ru': 'Russian',
      'rus': 'Russian',
      'zh': 'Chinese',
      'zho': 'Chinese',
      'ta': 'Tamil',
      'tam': 'Tamil',
      'te': 'Telugu',
      'tel': 'Telugu',
      'ml': 'Malayalam',
      'mal': 'Malayalam',
      'kn': 'Kannada',
      'kan': 'Kannada',
      'हिन्दी': 'Hindi',
      'हिंदी': 'Hindi',
      '한국어': 'Korean',
      '日本語': 'Japanese',
      'español': 'Spanish',
      'français': 'French',
      'العربية': 'Arabic',
      'தமிழ்': 'Tamil',
      'తెలుగు': 'Telugu',
      'മലയാളം': 'Malayalam',
      'ಕನ್ನಡ': 'Kannada',
    };

    final trimmed = input.trim();
    if (mapping.containsKey(trimmed)) return mapping[trimmed]!;
    final lower = trimmed.toLowerCase();
    if (mapping.containsKey(lower)) return mapping[lower]!;
    return trimmed;
  }

  String _getAudioDisplayName(AudioTrack track) {
    String englishName = _mapNativeToEnglish(track.language);
    if (englishName == track.language || englishName == 'English') {
      final nameMapped = _mapNativeToEnglish(track.name);
      englishName = nameMapped != track.name ? nameMapped : track.name;
    }
    return englishName.trim().isEmpty ? 'Default Audio' : englishName.trim();
  }

  String _getVariantDisplayLabelForPlaylist(
    PlaylistInfo playlist,
    StreamVariant v,
  ) {
    final filtered = _getFilteredVariants(playlist, _selectedAudio);
    final sortedVariants = List<StreamVariant>.from(filtered)
      ..sort((a, b) => a.bandwidth.compareTo(b.bandwidth));

    final uniqueResolutions =
        sortedVariants.map((sv) => sv.qualityLabel).toSet();
    final isSingleResolution = uniqueResolutions.length <= 1;
    final index = sortedVariants.indexWhere((sv) => sv.url == v.url);
    final fbq = ref.read(downloadModalProvider).fallbackQuality;

    if (isSingleResolution) {
      String label;
      final reverseIndex = sortedVariants.length - 1 - index;
      if (reverseIndex == 0) {
        label = '720p';
      } else if (reverseIndex == 1) {
        label = '480p';
      } else if (reverseIndex == 2) {
        label = '360p';
      } else {
        label = v.qualityLabel;
      }

      if (sortedVariants.length == 1 && fbq != null) {
        final upperFbq = fbq.toUpperCase();
        if (upperFbq == 'FHD') return '1080p';
        if (upperFbq == 'HD') return '720p';
        if (upperFbq == 'SD') return '480p';
        if (fbq.contains('p')) return fbq;
      }
      return label;
    }
    return v.qualityLabel;
  }

  String _getVariantDisplayLabel(StreamVariant v) {
    final playlist = _playlist;
    if (playlist == null) return v.qualityLabel;
    return _getVariantDisplayLabelForPlaylist(playlist, v);
  }

  String? _codecLabelForVariant(StreamVariant v) {
    final c = v.codecs?.toLowerCase() ?? '';
    if (c.contains('hvc1') || c.contains('hev1')) return 'HEVC';
    if (c.contains('av01')) return 'AV1';
    if (c.contains('avc1')) return 'H.264';
    return null;
  }

  // ── Build UI ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    ref.listen<DownloadModalState>(downloadModalProvider, (prev, next) {
      final wasLoading = prev?.isLoading ?? true;
      final prevCount = prev?.availableResolutions?.length ?? 0;
      final nextCount = next.availableResolutions?.length ?? 0;
      if ((wasLoading && !next.isLoading) ||
          (prevCount == 0 && nextCount > 0)) {
        _replayEntrance();
      }
    });

    final modalState = ref.watch(downloadModalProvider);
    final isLoading = modalState.isLoading || _internalLoading;
    final streams = modalState.streams ?? const [];
    final hasDirectResolutions = modalState.availableResolutions != null &&
        modalState.availableResolutions!.isNotEmpty;
    final showM3u8Selector = !isLoading &&
        _error == null &&
        !hasDirectResolutions &&
        _playlist != null;

    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final maxModalHeight = (screenHeight * 0.78).clamp(280.0, 560.0);

    final String bodyStageKey = isLoading
        ? 'loading'
        : _error != null
            ? 'error'
            : hasDirectResolutions
                ? 'resolutions_${modalState.availableResolutions!.length}'
                : (_selectedStream == null && _playlist == null)
                    ? 'streams_${streams.length}'
                    : _playlist != null
                        ? 'm3u8'
                        : 'empty';

    final Widget bodyContent = isLoading
        ? const _ModalLoadingSkeleton(key: ValueKey('loading'))
        : _error != null
            ? KeyedSubtree(
                key: const ValueKey('error'),
                child: _buildError(modalState),
              )
            : hasDirectResolutions
                ? KeyedSubtree(
                    key: ValueKey(bodyStageKey),
                    child: _buildResolutionList(modalState, reduceMotion),
                  )
                : (_selectedStream == null && _playlist == null)
                    ? KeyedSubtree(
                        key: ValueKey(bodyStageKey),
                        child: _buildStreamsList(streams, reduceMotion),
                      )
                    : _playlist != null
                        ? KeyedSubtree(
                            key: const ValueKey('m3u8'),
                            child: _buildM3u8Selectors(modalState),
                          )
                        : const SizedBox.shrink(key: ValueKey('empty'));

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxModalHeight),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildHeader(modalState),
          Container(height: 1, color: AppColors.rimSubtle),
          Flexible(
            fit: FlexFit.loose,
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.only(bottom: showM3u8Selector ? 8 : 16),
              child: AnimatedSwitcher(
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                switchInCurve: AppMotion.easeOut,
                switchOutCurve: AppMotion.easeIn,
                child: bodyContent,
              ),
            ),
          ),
          if (showM3u8Selector) ...[
            Container(height: 1, color: AppColors.rimSubtle),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: _buildDownloadButton(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHeader(DownloadModalState modalState) {
    final hasEpisodeTag = !modalState.isMovie &&
        modalState.season != null &&
        modalState.episode != null &&
        modalState.season! > 0;
    final episodePillText = hasEpisodeTag
        ? 'S${modalState.season!.toString().padLeft(2, '0')} · E${modalState.episode!.toString().padLeft(2, '0')}'
        : (modalState.isMovie ? 'MOVIE' : 'EPISODE');

    final runtimeText = (modalState.runtime != null && modalState.runtime! > 0)
        ? _formatRuntime(modalState.runtime!)
        : null;
    final languageTag = _conciseLanguageTag(modalState.fallbackLanguage);

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 14, 14),
      child: Row(
        children: [
          if (_selectedStream != null) ...[
            LiquidTapEffect(
              onTap: () {
                setState(() {
                  _selectedStream = null;
                  _playlist = null;
                  _selectedVariant = null;
                  _selectedAudio = null;
                  _selectedSubtitle = null;
                });
              },
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.rimSubtle),
                ),
                child: const Icon(
                  Icons.arrow_back_ios_new_rounded,
                  color: AppColors.textPrimary,
                  size: 15,
                ),
              ),
            ),
            const SizedBox(width: 10),
          ],
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  AppColors.primary.withValues(alpha: 0.24),
                  AppColors.primary.withValues(alpha: 0.08),
                ],
              ),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: AppColors.primary.withValues(alpha: 0.36),
                width: 1,
              ),
            ),
            child: const Icon(
              Icons.download_rounded,
              color: AppColors.primaryOnGlass,
              size: 19,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.title,
                  style: GoogleFonts.plusJakartaSans(
                    color: AppColors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    height: 1.2,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: hasEpisodeTag
                            ? AppColors.primary.withValues(alpha: 0.15)
                            : Colors.white.withValues(alpha: 0.07),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: hasEpisodeTag
                              ? AppColors.primary.withValues(alpha: 0.32)
                              : AppColors.rimSubtle,
                        ),
                      ),
                      child: Text(
                        episodePillText,
                        style: GoogleFonts.inter(
                          color: hasEpisodeTag
                              ? AppColors.primaryOnGlass
                              : AppColors.textSecondary,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.35,
                          fontFeatures: AppTheme.tabularNums,
                        ),
                      ),
                    ),
                    if (runtimeText != null)
                      _HeaderMetaPill(label: runtimeText),
                    if (languageTag != null)
                      _HeaderMetaPill(label: languageTag),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _ModalCloseButton(onTap: _handleCancel),
        ],
      ),
    );
  }

  Widget _buildError(DownloadModalState modalState) {
    final fallbackVcloud = modalState.vcloudUrl ??
        (_isVcloudWrapperUrl(widget.m3u8Url) ? widget.m3u8Url : null);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: AppColors.errorBg,
              shape: BoxShape.circle,
              border: Border.all(
                color: AppColors.error.withValues(alpha: 0.32),
              ),
            ),
            child: const Icon(
              Icons.error_outline_rounded,
              color: AppColors.error,
              size: 24,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Unable to load stream tracks',
            style: GoogleFonts.plusJakartaSans(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _error ?? 'Unknown extraction error',
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(
              color: AppColors.textSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
          if (widget.m3u8Url.isNotEmpty) ...[
            const SizedBox(height: 18),
            LiquidTapEffect(
              onTap: () => widget.onSelected(
                DownloadSelection(
                  quality: StreamVariant(url: widget.m3u8Url, bandwidth: 0),
                  audioTrack: null,
                  subtitleTrack: null,
                  title: widget.title,
                  masterUrl: widget.m3u8Url,
                  vcloudUrl: fallbackVcloud,
                ),
              ),
              child: Container(
                width: double.infinity,
                height: 46,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: AppColors.rimMedium),
                ),
                alignment: Alignment.center,
                child: Text(
                  'Download Original Stream',
                  style: GoogleFonts.plusJakartaSans(
                    color: AppColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildResolutionList(
    DownloadModalState modalState,
    bool reduceMotion,
  ) {
    final rawList = modalState.availableResolutions ?? const [];
    if (rawList.isEmpty) {
      return _buildEmptyMessage(
        icon: Icons.cloud_off_rounded,
        title: 'No download resolutions found',
        subtitle: 'Please close and try extracting again in a moment.',
      );
    }

    // Sort highest-to-lowest while preserving exact resolution key strings.
    final sortedResolutions = List<String>.from(rawList)
      ..sort(
        (a, b) =>
            _tierSpecFor(b).sortScore.compareTo(_tierSpecFor(a).sortScore),
      );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, right: 2, bottom: 10),
            child: Text(
              'SELECT QUALITY',
              style: GoogleFonts.inter(
                color: AppColors.textMuted,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.9,
              ),
            ),
          ),
          for (var i = 0; i < sortedResolutions.length; i++) ...[
            _buildStaggeredCard(
              i,
              _buildResolutionCard(sortedResolutions[i], modalState),
              reduceMotion,
            ),
            if (i < sortedResolutions.length - 1) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildResolutionCard(String res, DownloadModalState modalState) {
    final spec = _tierSpecFor(res);
    final extractingRes = modalState.extractingResolution;
    final isExtracting = extractingRes == res;
    final isLockedByOther = extractingRes != null && !isExtracting;

    final exactSize = modalState.resolutionSizes?[res];
    final hasExactSize = exactSize != null && exactSize.trim().isNotEmpty;
    final displaySize = hasExactSize
        ? exactSize.trim()
        : _estimateSizeForResolution(res, modalState.runtime);
    final tags = _buildResolutionTags(res, modalState);

    return AnimatedOpacity(
      duration: AppMotion.fast,
      opacity: isLockedByOther ? 0.44 : 1.0,
      child: LiquidTapEffect(
        onTap: (isExtracting || isLockedByOther)
            ? null
            : () => _handleResolutionCardTap(res, modalState),
        child: AnimatedContainer(
          duration: AppMotion.fast,
          curve: AppMotion.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
          decoration: BoxDecoration(
            color: isExtracting
                ? AppColors.primary.withValues(alpha: 0.12)
                : AppColors.surfaceElevated.withValues(alpha: 0.88),
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: isExtracting
                  ? AppColors.primary.withValues(alpha: 0.72)
                  : AppColors.rimSubtle,
              width: isExtracting ? 1.3 : 1.0,
            ),
          ),
          child: Row(
            children: [
              // Tier Accent Icon Tile
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: spec.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: spec.accent.withValues(alpha: 0.26),
                  ),
                ),
                child: Icon(spec.icon, color: spec.accent, size: 19),
              ),
              const SizedBox(width: 12),
              // Title & Codec/Audio/Source Micro-Tags
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      spec.title,
                      style: GoogleFonts.plusJakartaSans(
                        color: isExtracting
                            ? AppColors.primaryOnGlass
                            : AppColors.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        fontFeatures: AppTheme.tabularNums,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    if (isExtracting)
                      Text(
                        'Extracting high-speed link…',
                        style: GoogleFonts.inter(
                          color: AppColors.primaryOnGlass,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    else
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        children: tags
                            .map((t) => _TechMicroTag(label: t))
                            .toList(),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // File Size Pill
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: hasExactSize
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.white.withValues(alpha: 0.035),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: hasExactSize
                        ? AppColors.rimMedium
                        : AppColors.rimSubtle,
                  ),
                ),
                child: Text(
                  displaySize,
                  style: GoogleFonts.inter(
                    color: hasExactSize
                        ? AppColors.textPrimary
                        : AppColors.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: AppTheme.tabularNums,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // Action Indicator / Inline Loading Spinner
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isExtracting
                      ? AppColors.primary.withValues(alpha: 0.18)
                      : Colors.white.withValues(alpha: 0.06),
                  border: Border.all(
                    color: isExtracting
                        ? AppColors.primary.withValues(alpha: 0.45)
                        : AppColors.rimMedium,
                  ),
                ),
                alignment: Alignment.center,
                child: isExtracting
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.0,
                          color: AppColors.primaryOnGlass,
                        ),
                      )
                    : const Icon(
                        Icons.arrow_downward_rounded,
                        color: AppColors.textPrimary,
                        size: 16,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStreamsList(List<PeachifyStream> streams, bool reduceMotion) {
    if (streams.isEmpty) {
      return _buildEmptyMessage(
        icon: Icons.dns_outlined,
        title: 'No active servers available',
        subtitle:
            'All server links expired or failed. Close and try extracting again.',
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 10),
            child: Text(
              'SELECT SERVER',
              style: GoogleFonts.inter(
                color: AppColors.textMuted,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.9,
              ),
            ),
          ),
          for (var i = 0; i < streams.length; i++) ...[
            _buildStaggeredCard(
              i,
              LiquidTapEffect(
                onTap: () {
                  setState(() {
                    _selectedStream = streams[i];
                    _internalLoading = true;
                    _playlist = null;
                    _error = null;
                  });
                  _loadPlaylist(streams[i]);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 13,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated.withValues(alpha: 0.88),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.rimSubtle),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: AppColors.primary.withValues(alpha: 0.28),
                          ),
                        ),
                        child: const Icon(
                          Icons.dns_rounded,
                          color: AppColors.primaryOnGlass,
                          size: 17,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          streams[i].providerName,
                          style: GoogleFonts.plusJakartaSans(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w600,
                            fontSize: 14.5,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: AppColors.textMuted,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
              reduceMotion,
            ),
            if (i < streams.length - 1) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildM3u8Selectors(DownloadModalState modalState) {
    final playlist = _playlist!;
    final filteredVariants = _getFilteredVariants(playlist, _selectedAudio);
    // Sort highest-to-lowest bandwidth
    final sortedVariants = List<StreamVariant>.from(filteredVariants)
      ..sort((a, b) => b.bandwidth.compareTo(a.bandwidth));

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 1. Video Quality Cards
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 8),
            child: Text(
              'VIDEO QUALITY',
              style: GoogleFonts.inter(
                color: AppColors.textMuted,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.9,
              ),
            ),
          ),
          for (var i = 0; i < sortedVariants.length; i++) ...[
            _buildVariantRow(sortedVariants[i], modalState),
            if (i < sortedVariants.length - 1) const SizedBox(height: 8),
          ],

          // 2. Audio Track Chips
          if (playlist.audioTracks.isNotEmpty) ...[
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.only(left: 2, bottom: 8),
              child: Text(
                'AUDIO TRACK',
                style: GoogleFonts.inter(
                  color: AppColors.textMuted,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.9,
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: playlist.audioTracks.map((track) {
                final isSelected = _selectedAudio == track;
                var label = _getAudioDisplayName(track);
                if (playlist.audioTracks.length == 1 &&
                    modalState.fallbackLanguage != null &&
                    modalState.fallbackLanguage!.trim().isNotEmpty) {
                  label = _mapNativeToEnglish(modalState.fallbackLanguage!);
                }

                return LiquidTapEffect(
                  onTap: () => _onAudioTrackSelected(track),
                  child: AnimatedContainer(
                    duration: AppMotion.fast,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppColors.primary.withValues(alpha: 0.15)
                          : AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected
                            ? AppColors.primary.withValues(alpha: 0.7)
                            : AppColors.rimSubtle,
                        width: isSelected ? 1.2 : 1.0,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isSelected
                              ? Icons.check_circle_rounded
                              : Icons.graphic_eq_rounded,
                          size: 15,
                          color: isSelected
                              ? AppColors.primaryOnGlass
                              : AppColors.textMuted,
                        ),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 180),
                          child: Text(
                            label,
                            style: GoogleFonts.inter(
                              color: isSelected
                                  ? AppColors.textPrimary
                                  : AppColors.textSecondary,
                              fontSize: 12.5,
                              fontWeight: isSelected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ],

          // 3. Subtitles Toggle + Track Selector
          if (playlist.subtitles.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated.withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(13),
                border: Border.all(
                  color: _downloadSubtitles
                      ? AppColors.primary.withValues(alpha: 0.45)
                      : AppColors.rimSubtle,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.subtitles_outlined,
                        color: AppColors.textSecondary,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Include Subtitles',
                              style: GoogleFonts.plusJakartaSans(
                                color: AppColors.textPrimary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              'Embed subtitle track in offline download',
                              style: GoogleFonts.inter(
                                color: AppColors.textMuted,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        height: 28,
                        child: Switch(
                          value: _downloadSubtitles,
                          activeThumbColor: Colors.white,
                          activeTrackColor: AppColors.primary,
                          inactiveTrackColor: AppColors.border,
                          onChanged: (val) {
                            HapticFeedback.selectionClick();
                            setState(() {
                              _downloadSubtitles = val;
                              _selectedSubtitle = val
                                  ? (_selectedSubtitle ??
                                      playlist.subtitles.first)
                                  : null;
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                  if (_downloadSubtitles && playlist.subtitles.length > 1) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: playlist.subtitles.map((sub) {
                        final isSubSelected = _selectedSubtitle == sub;
                        final subName = _mapNativeToEnglish(
                          sub.name.isNotEmpty ? sub.name : sub.language,
                        );
                        return GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _selectedSubtitle = sub);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: isSubSelected
                                  ? AppColors.primary.withValues(alpha: 0.16)
                                  : Colors.white.withValues(alpha: 0.05),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: isSubSelected
                                    ? AppColors.primary.withValues(alpha: 0.55)
                                    : AppColors.rimSubtle,
                              ),
                            ),
                            child: Text(
                              subName,
                              style: GoogleFonts.inter(
                                color: isSubSelected
                                    ? AppColors.primaryOnGlass
                                    : AppColors.textSecondary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildVariantRow(StreamVariant v, DownloadModalState modalState) {
    final isSelected = _selectedVariant == v;
    final rawLabel = _getVariantDisplayLabel(v);
    final spec = _tierSpecFor(rawLabel);
    final codec = _codecLabelForVariant(v);
    final mbps = v.bandwidth > 0
        ? '${(v.bandwidth / 1000000).toStringAsFixed(1)} Mbps'
        : null;
    final sizeText = (isSelected && _fileSizeBytes != null && _fileSizeBytes! > 0)
        ? _formatBytes(_fileSizeBytes!)
        : v.estimatedSizeForDuration(modalState.runtime);

    return LiquidTapEffect(
      onTap: () {
        if (_selectedVariant != v) {
          setState(() {
            _selectedVariant = v;
            _fileSizeBytes = null;
          });
          if (!v.url.contains('.m3u8')) {
            _fetchActualFileSize(
              v.url,
              headers: _selectedStream?.headers,
            );
          }
        }
      },
      child: AnimatedContainer(
        duration: AppMotion.fast,
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primary.withValues(alpha: 0.13)
              : AppColors.surfaceElevated.withValues(alpha: 0.88),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isSelected
                ? AppColors.primary.withValues(alpha: 0.72)
                : AppColors.rimSubtle,
            width: isSelected ? 1.3 : 1.0,
          ),
        ),
        child: Row(
          children: [
            Icon(
              isSelected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              size: 19,
              color:
                  isSelected ? AppColors.primaryOnGlass : AppColors.textMuted,
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    spec.title,
                    style: GoogleFonts.plusJakartaSans(
                      color: AppColors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      fontFeatures: AppTheme.tabularNums,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (codec != null || mbps != null) ...[
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        if (codec != null) _TechMicroTag(label: codec),
                        if (mbps != null) _TechMicroTag(label: mbps),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: AppColors.rimSubtle),
              ),
              child: Text(
                sizeText,
                style: GoogleFonts.inter(
                  color: AppColors.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTheme.tabularNums,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDownloadButton() {
    String buttonLabel = 'Select Quality';
    if (_selectedVariant != null) {
      final parts = <String>[
        _tierSpecFor(_getVariantDisplayLabel(_selectedVariant!)).shortCode,
      ];
      if (_selectedAudio != null) {
        final audioName = _getAudioDisplayName(_selectedAudio!);
        if (audioName.isNotEmpty) parts.add(audioName);
      }
      if (_selectedSubtitle != null) {
        parts.add('Subs');
      }
      buttonLabel = 'Download · ${parts.join(' · ')}';
    }

    final isEnabled = _selectedVariant != null && !_isExtractingM3u8Selection;

    return LiquidTapEffect(
      onTap: isEnabled ? _handleM3u8DownloadTap : null,
      child: AnimatedContainer(
        duration: AppMotion.fast,
        width: double.infinity,
        height: 50,
        decoration: BoxDecoration(
          color: isEnabled
              ? AppColors.primary
              : AppColors.border.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isEnabled
                ? Colors.white.withValues(alpha: 0.20)
                : AppColors.rimSubtle,
          ),
        ),
        alignment: Alignment.center,
        child: _isExtractingM3u8Selection
            ? Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    'Extracting Direct Link…',
                    style: GoogleFonts.plusJakartaSans(
                      color: Colors.white,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              )
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.download_rounded,
                    color: Colors.white,
                    size: 19,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      buttonLabel,
                      style: GoogleFonts.plusJakartaSans(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildEmptyMessage({
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: AppColors.textMuted, size: 38),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: GoogleFonts.plusJakartaSans(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(
              color: AppColors.textSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Shared Sub-Widgets (Low-End GPU Friendly) ─────────────────────────────

class _HeaderMetaPill extends StatelessWidget {
  final String label;
  const _HeaderMetaPill({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.rimSubtle),
      ),
      child: Text(
        label,
        style: GoogleFonts.inter(
          color: AppColors.textSecondary,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          fontFeatures: AppTheme.tabularNums,
        ),
      ),
    );
  }
}

class _TechMicroTag extends StatelessWidget {
  final String label;
  const _TechMicroTag({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: AppColors.rimSubtle),
      ),
      child: Text(
        label,
        style: GoogleFonts.inter(
          color: AppColors.textSecondary,
          fontSize: 10,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.15,
          fontFeatures: AppTheme.tabularNums,
        ),
      ),
    );
  }
}

class _ModalCloseButton extends StatelessWidget {
  final VoidCallback onTap;
  const _ModalCloseButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return LiquidTapEffect(
      onTap: onTap,
      child: SizedBox(
        width: 40,
        height: 40,
        child: Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.07),
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.rimMedium),
            ),
            child: const Icon(
              Icons.close_rounded,
              color: AppColors.textSecondary,
              size: 17,
            ),
          ),
        ),
      ),
    );
  }
}

/// Ultra-lightweight single-controller opacity pulse skeleton (zero ShaderMask
/// or BackdropFilter passes so low-end Android GPUs maintain locked 60fps).
class _ModalLoadingSkeleton extends StatefulWidget {
  const _ModalLoadingSkeleton({super.key});

  @override
  State<_ModalLoadingSkeleton> createState() => _ModalLoadingSkeletonState();
}

class _ModalLoadingSkeletonState extends State<_ModalLoadingSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
      lowerBound: 0.45,
      upperBound: 1.0,
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: FadeTransition(
        opacity: _pulseCtrl,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: AppColors.primaryOnGlass,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Scanning available qualities…',
                    style: GoogleFonts.inter(
                      color: AppColors.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < 3; i++) ...[
                Container(
                  height: 62,
                  padding: const EdgeInsets.symmetric(horizontal: 13),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(15),
                    border: Border.all(color: AppColors.rimSubtle),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: i == 0 ? 112 : (i == 1 ? 86 : 74),
                              height: 12,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                            const SizedBox(height: 7),
                            Container(
                              width: 88,
                              height: 9,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.045),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        width: 58,
                        height: 24,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.05),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ),
                ),
                if (i < 2) const SizedBox(height: 8),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

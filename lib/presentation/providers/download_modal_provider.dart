import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../services/peachify_extractor.dart';
import '../widgets/quality_selector_sheet.dart';

class DownloadModalState {
  static int _sessionCounter = 0;

  /// Generates a unique monotonic session identifier for each modal invocation.
  static int nextSessionId() => ++_sessionCounter;

  final int sessionId;
  final bool isOpen;
  final bool isLoading;

  /// Retained for backward compatibility with existing callers/tests.
  /// The Download Modal always presents explicit user-controlled choices.
  final bool bypassAutoSelect;

  final String? m3u8Url;
  final String? vcloudUrl;
  final String? title;
  final int? season;
  final int? episode;
  final bool isMovie;
  final String? fallbackQuality;
  final String? fallbackLanguage;
  final int? runtime; // Episode/movie duration in minutes
  final List<PeachifyStream>? streams;
  final List<String>? availableResolutions;
  final Map<String, String>? resolutionUrls;
  final Map<String, String>? resolutionSizes;
  final String? extractingResolution;
  final void Function(String resolution)? onSelectResolution;
  final void Function(DownloadSelection)? onSelected;
  final void Function()? onCancel;

  const DownloadModalState({
    this.sessionId = 0,
    this.isOpen = false,
    this.isLoading = false,
    this.bypassAutoSelect = false,
    this.m3u8Url,
    this.vcloudUrl,
    this.title,
    this.season,
    this.episode,
    this.isMovie = false,
    this.fallbackQuality,
    this.fallbackLanguage,
    this.runtime,
    this.streams,
    this.availableResolutions,
    this.resolutionUrls,
    this.resolutionSizes,
    this.extractingResolution,
    this.onSelectResolution,
    this.onSelected,
    this.onCancel,
  });

  DownloadModalState copyWith({
    int? sessionId,
    bool? isOpen,
    bool? isLoading,
    bool? bypassAutoSelect,
    String? m3u8Url,
    String? vcloudUrl,
    bool clearVcloudUrl = false,
    String? title,
    int? season,
    int? episode,
    bool? isMovie,
    String? fallbackQuality,
    String? fallbackLanguage,
    int? runtime,
    List<PeachifyStream>? streams,
    List<String>? availableResolutions,
    Map<String, String>? resolutionUrls,
    Map<String, String>? resolutionSizes,
    String? extractingResolution,
    bool clearExtractingResolution = false,
    void Function(String resolution)? onSelectResolution,
    void Function(DownloadSelection)? onSelected,
    void Function()? onCancel,
  }) {
    return DownloadModalState(
      sessionId: sessionId ?? this.sessionId,
      isOpen: isOpen ?? this.isOpen,
      isLoading: isLoading ?? this.isLoading,
      bypassAutoSelect: bypassAutoSelect ?? this.bypassAutoSelect,
      m3u8Url: m3u8Url ?? this.m3u8Url,
      vcloudUrl: clearVcloudUrl ? null : (vcloudUrl ?? this.vcloudUrl),
      title: title ?? this.title,
      season: season ?? this.season,
      episode: episode ?? this.episode,
      isMovie: isMovie ?? this.isMovie,
      fallbackQuality: fallbackQuality ?? this.fallbackQuality,
      fallbackLanguage: fallbackLanguage ?? this.fallbackLanguage,
      runtime: runtime ?? this.runtime,
      streams: streams ?? this.streams,
      availableResolutions: availableResolutions ?? this.availableResolutions,
      resolutionUrls: resolutionUrls ?? this.resolutionUrls,
      resolutionSizes: resolutionSizes ?? this.resolutionSizes,
      extractingResolution: clearExtractingResolution
          ? null
          : (extractingResolution ?? this.extractingResolution),
      onSelectResolution: onSelectResolution ?? this.onSelectResolution,
      onSelected: onSelected ?? this.onSelected,
      onCancel: onCancel ?? this.onCancel,
    );
  }
}

final downloadModalProvider = StateProvider<DownloadModalState>((ref) {
  return const DownloadModalState();
});

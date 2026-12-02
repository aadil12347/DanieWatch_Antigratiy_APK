import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/toast_utils.dart';
import '../../data/local/download_manager.dart';
import '../../domain/models/content_detail.dart';
import '../../services/extraction/site_post_extractor.dart';
import '../../services/google_sheets_catalog_service.dart';
import '../providers/batch_zip_modal_provider.dart';
import 'liquid_tap_effect.dart';

/// Flagship dark-cinema Season Batch/Zip download selector that renders inside
/// AppShell's morphing bottom glass container with zero GPU blur stacking.
class BatchZipSelectorContent extends ConsumerStatefulWidget {
  final ContentDetail content;
  final int seasonNumber;
  final String? postUrl;

  const BatchZipSelectorContent({
    super.key,
    required this.content,
    required this.seasonNumber,
    this.postUrl,
  });

  @override
  ConsumerState<BatchZipSelectorContent> createState() =>
      _BatchZipSelectorContentState();
}

class _BatchZipSelectorContentState
    extends ConsumerState<BatchZipSelectorContent>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entranceController;

  bool _isLoading = true;
  bool _isCancelled = false;
  String? _resolvingHref;
  List<SitePostButton> _options = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    )..forward();
    _loadBatchOptions();
  }

  @override
  void dispose() {
    _isCancelled = true;
    _entranceController.dispose();
    super.dispose();
  }

  void _replayEntrance() {
    if (!mounted || _isCancelled) return;
    if (MediaQuery.disableAnimationsOf(context)) return;
    _entranceController.forward(from: 0.0);
  }

  Widget _buildStaggeredOption(int index, Widget child, bool reduceMotion) {
    if (reduceMotion) return child;
    final start = (index * 0.11).clamp(0.0, 0.52);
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

  void _close() {
    _isCancelled = true;
    ref.read(batchZipModalProvider.notifier).state =
        const BatchZipModalState();
  }

  static int _qualityScore(String q) {
    final l = q.toLowerCase();
    if (l.contains('2160') || l.contains('4k') || l.contains('uhd')) {
      return 2160;
    }
    if (l.contains('1440') || l.contains('2k')) return 1440;
    if (l.contains('1080') || l.contains('fhd')) return 1080;
    if (l.contains('720') || l.contains('hd')) return 720;
    if (l.contains('480') || l.contains('sd')) return 480;
    if (l.contains('360')) return 360;
    return int.tryParse(q.replaceAll(RegExp(r'\D'), '')) ?? 500;
  }

  static String _tierTitle(String q) {
    final l = q.toLowerCase();
    if (l.contains('2160') || l.contains('4k') || l.contains('uhd')) {
      return '4K UHD';
    }
    if (l.contains('1440') || l.contains('2k')) return '1440p QHD';
    if (l.contains('1080') || l.contains('fhd')) return '1080p Full HD';
    if (l.contains('720')) return '720p HD';
    if (l.contains('480')) return '480p SD';
    if (l.contains('360')) return '360p SD';
    return q.trim().isEmpty ? 'Season Archive' : q.trim();
  }

  static Color _tierAccent(String q) {
    final score = _qualityScore(q);
    if (score >= 2160) return const Color(0xFFFBBF24);
    if (score >= 1080) return AppColors.primaryOnGlass;
    if (score >= 720) return AppColors.secondary;
    return AppColors.textSecondary;
  }

  static IconData _tierIcon(String q) {
    final score = _qualityScore(q);
    if (score >= 2160) return Icons.four_k_rounded;
    if (score >= 1080) return Icons.high_quality_rounded;
    if (score >= 720) return Icons.hd_rounded;
    return Icons.sd_rounded;
  }

  List<String> _extractTags(SitePostButton opt) {
    final tags = <String>['ZIP Pack'];
    final combined =
        '${opt.text} ${widget.content.language ?? ''}'.toLowerCase();
    if (combined.contains('hevc') ||
        combined.contains('x265') ||
        combined.contains('h265')) {
      tags.add('HEVC');
    } else if (combined.contains('10bit') || combined.contains('10-bit')) {
      tags.add('10-Bit');
    }
    if (combined.contains('dual')) {
      tags.add('Dual Audio');
    } else if (combined.contains('multi')) {
      tags.add('Multi Audio');
    }
    return tags.take(3).toList();
  }

  Future<void> _loadBatchOptions() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final catalog = await GoogleSheetsCatalogService.instance
          .getSeriesData(widget.content.id);
      if (catalog != null) {
        var batchButtons =
            catalog.getBatchButtonsForSeason(widget.seasonNumber);
        if (batchButtons.isEmpty) {
          batchButtons = catalog.allBatchZips
              .map(
                (bz) => SitePostButton(
                  text: bz.label.isNotEmpty
                      ? bz.label
                      : 'Batch/Zip [${bz.size}]',
                  href: bz.vcloudUrl,
                  quality: bz.quality,
                  seasonNumber: bz.season,
                  isBatchZip: true,
                  sizeLabel: bz.size,
                ),
              )
              .toList();
        }
        if (batchButtons.isNotEmpty) {
          batchButtons.sort(
            (a, b) =>
                _qualityScore(b.quality).compareTo(_qualityScore(a.quality)),
          );
          if (mounted && !_isCancelled) {
            setState(() {
              _options = batchButtons;
              _isLoading = false;
            });
            _replayEntrance();
          }
          return;
        }
      }

      var postUrl = widget.postUrl;
      if (postUrl == null || postUrl.isEmpty) {
        postUrl = await SitePostExtractor.instance.findPostUrl(
          title: widget.content.title,
          tmdbId: widget.content.id,
          year: widget.content.releaseYear,
        );
      }

      if (postUrl == null || postUrl.isEmpty) {
        if (mounted && !_isCancelled) {
          setState(() {
            _isLoading = false;
            _error = 'Could not find source post for batch download.';
          });
        }
        return;
      }

      final buttons =
          await SitePostExtractor.instance.extractPostButtons(postUrl);
      var batchButtons = SitePostExtractor.instance
          .getBatchZipOptions(buttons, widget.seasonNumber);

      if (batchButtons.isEmpty) {
        batchButtons = buttons.where((b) => b.isBatchZip).toList();
      }

      batchButtons.sort(
        (a, b) => _qualityScore(b.quality).compareTo(_qualityScore(a.quality)),
      );

      if (mounted && !_isCancelled) {
        setState(() {
          _options = batchButtons;
          _isLoading = false;
          if (batchButtons.isEmpty) {
            _error =
                'No Batch/Zip archives available for Season ${widget.seasonNumber}.';
          }
        });
        if (batchButtons.isNotEmpty) {
          _replayEntrance();
        }
      }
    } catch (e) {
      if (mounted && !_isCancelled) {
        setState(() {
          _isLoading = false;
          _error = 'Failed to load batch archives.';
        });
      }
    }
  }

  Future<void> _startBatchDownload(SitePostButton option) async {
    if (_resolvingHref != null) return;
    HapticFeedback.mediumImpact();

    setState(() {
      _resolvingHref = option.href;
    });

    try {
      final directZipUrl = await SitePostExtractor.instance
          .resolveBatchZipDirectLink(option.href);

      if (!mounted || _isCancelled) return;

      if (directZipUrl != null && directZipUrl.isNotEmpty) {
        final seasonStr = widget.seasonNumber.toString().padLeft(2, '0');
        final batchTitle = '${widget.content.title} S$seasonStr';
        final parsedBytes =
            SitePostExtractor.parseBytesFromSizeString(option.sizeLabel);
        final resolvedBackdrop = (widget.content.backdropUrl != null &&
                widget.content.backdropUrl!.isNotEmpty)
            ? (widget.content.backdropUrl!.startsWith('/')
                ? 'https://image.tmdb.org/t/p/w1280${widget.content.backdropUrl}'
                : widget.content.backdropUrl!)
            : null;

        await DownloadManager.instance.startDownload(
          url: directZipUrl,
          title: batchTitle,
          season: widget.seasonNumber,
          episode: 0,
          posterUrl: widget.content.posterUrl,
          logoUrl: widget.content.displayLogoUrl,
          backdropUrl: resolvedBackdrop,
          description: widget.content.overview ?? widget.content.description,
          genres: (widget.content.genres != null &&
                  widget.content.genres!.isNotEmpty)
              ? widget.content.genres
              : null,
          year: widget.content.releaseYear,
          context: context,
          fileExtension: 'zip',
          qualityLabel: option.quality,
          tmdbId: widget.content.id,
          mediaType: 'tv',
          providerName: 'Direct Batch',
          originalEmbedUrl: option.href,
          vcloudUrl: option.href,
          fileSizeBytes: parsedBytes,
        );

        if (mounted && !_isCancelled) {
          _close();
          CustomToast.show(
            context,
            'Season archive download started',
            type: ToastType.info,
            icon: Icons.download_done_rounded,
          );
        }
      } else {
        setState(() {
          _resolvingHref = null;
        });
        if (mounted) {
          CustomToast.show(
            context,
            'Could not resolve direct archive link.',
            type: ToastType.error,
          );
        }
      }
    } catch (e) {
      if (mounted && !_isCancelled) {
        setState(() {
          _resolvingHref = null;
        });
        CustomToast.show(
          context,
          'Error resolving archive link.',
          type: ToastType.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final maxModalHeight = (screenHeight * 0.72).clamp(260.0, 500.0);
    final seasonLabel = 'S${widget.seasonNumber.toString().padLeft(2, '0')}';

    final stageKey = _isLoading
        ? 'loading'
        : _error != null
            ? 'error'
            : 'options_${_options.length}';

    return ConstrainedBox(
      key: const ValueKey('batch_zip_modal'),
      constraints: BoxConstraints(maxHeight: maxModalHeight),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 14, 14),
            child: Row(
              children: [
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
                    ),
                  ),
                  child: const Icon(
                    Icons.folder_zip_rounded,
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
                        widget.content.title,
                        style: GoogleFonts.plusJakartaSans(
                          color: AppColors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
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
                              color: AppColors.primary.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color:
                                    AppColors.primary.withValues(alpha: 0.32),
                              ),
                            ),
                            child: Text(
                              '$seasonLabel · BATCH ZIP',
                              style: GoogleFonts.inter(
                                color: AppColors.primaryOnGlass,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.35,
                                fontFeatures: AppTheme.tabularNums,
                              ),
                            ),
                          ),
                          Text(
                            'Full Season Pack',
                            style: GoogleFonts.inter(
                              color: AppColors.textMuted,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                LiquidTapEffect(
                  onTap: _close,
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
                ),
              ],
            ),
          ),
          Container(height: 1, color: AppColors.rimSubtle),

          // Body
          Flexible(
            fit: FlexFit.loose,
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: AnimatedSwitcher(
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                switchInCurve: AppMotion.easeOut,
                switchOutCurve: AppMotion.easeIn,
                child: _isLoading
                    ? Padding(
                        key: const ValueKey('loading'),
                        padding: const EdgeInsets.symmetric(vertical: 22),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const SizedBox(
                              width: 17,
                              height: 17,
                              child: CircularProgressIndicator(
                                color: AppColors.primaryOnGlass,
                                strokeWidth: 2,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Flexible(
                              child: Text(
                                'Checking season archives…',
                                style: GoogleFonts.inter(
                                  color: AppColors.textSecondary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      )
                    : _error != null
                        ? Padding(
                            key: const ValueKey('error'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 18,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(
                                  Icons.inventory_2_outlined,
                                  size: 20,
                                  color: AppColors.textMuted,
                                ),
                                const SizedBox(width: 10),
                                Flexible(
                                  child: Text(
                                    _error!,
                                    style: GoogleFonts.inter(
                                      color: AppColors.textSecondary,
                                      fontSize: 13,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : Column(
                            key: ValueKey(stageKey),
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(
                                  left: 2,
                                  bottom: 10,
                                ),
                                child: Text(
                                  'SELECT ARCHIVE QUALITY',
                                  style: GoogleFonts.inter(
                                    color: AppColors.textMuted,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.9,
                                  ),
                                ),
                              ),
                              for (var i = 0; i < _options.length; i++) ...[
                                _buildStaggeredOption(
                                  i,
                                  _buildOptionCard(_options[i]),
                                  reduceMotion,
                                ),
                                if (i < _options.length - 1)
                                  const SizedBox(height: 8),
                              ],
                            ],
                          ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOptionCard(SitePostButton opt) {
    final isResolving = _resolvingHref == opt.href;
    final isLockedByOther = _resolvingHref != null && !isResolving;
    final accent = _tierAccent(opt.quality);
    final tags = _extractTags(opt);
    final hasSize = opt.sizeLabel != null && opt.sizeLabel!.trim().isNotEmpty;

    return AnimatedOpacity(
      duration: AppMotion.fast,
      opacity: isLockedByOther ? 0.44 : 1.0,
      child: LiquidTapEffect(
        onTap: (isResolving || isLockedByOther)
            ? null
            : () => _startBatchDownload(opt),
        child: AnimatedContainer(
          duration: AppMotion.fast,
          curve: AppMotion.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
          decoration: BoxDecoration(
            color: isResolving
                ? AppColors.primary.withValues(alpha: 0.12)
                : AppColors.surfaceElevated.withValues(alpha: 0.88),
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: isResolving
                  ? AppColors.primary.withValues(alpha: 0.72)
                  : AppColors.rimSubtle,
              width: isResolving ? 1.3 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: accent.withValues(alpha: 0.26)),
                ),
                child: Icon(_tierIcon(opt.quality), color: accent, size: 19),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _tierTitle(opt.quality),
                      style: GoogleFonts.plusJakartaSans(
                        color: isResolving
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
                    if (isResolving)
                      Text(
                        'Extracting archive link…',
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
                            .map(
                              (t) => Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.045),
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(
                                    color: AppColors.rimSubtle,
                                  ),
                                ),
                                child: Text(
                                  t,
                                  style: GoogleFonts.inter(
                                    color: AppColors.textSecondary,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            )
                            .toList(),
                      ),
                  ],
                ),
              ),
              if (hasSize) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.rimMedium),
                  ),
                  child: Text(
                    opt.sizeLabel!.trim(),
                    style: GoogleFonts.inter(
                      color: AppColors.textPrimary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      fontFeatures: AppTheme.tabularNums,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isResolving
                      ? AppColors.primary.withValues(alpha: 0.18)
                      : Colors.white.withValues(alpha: 0.06),
                  border: Border.all(
                    color: isResolving
                        ? AppColors.primary.withValues(alpha: 0.45)
                        : AppColors.rimMedium,
                  ),
                ),
                alignment: Alignment.center,
                child: isResolving
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          color: AppColors.primaryOnGlass,
                          strokeWidth: 2.0,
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
}

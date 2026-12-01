import 'dart:ui';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:daniewatch_app/core/theme/app_theme.dart';

/// Blur intensity presets for liquid glass surfaces.
enum GlassIntensity { light, medium, heavy, ultra }

/// Per-instance shader cache so multiple on-screen [LiquidGlass] widgets of
/// different sizes never thrash each other's cached shaders every frame.
class _GlassShaderCache {
  Size size = Size.zero;
  double edgeGlow = -1;
  Color fillColor = Colors.transparent;
  Shader? causticShader;
  Shader? depthShader;
  Shader? edgeGlowShader;
}

/// iOS-style Liquid Glass container widget.
class LiquidGlass extends StatefulWidget {
  final Widget child;
  final double borderRadius;
  final GlassIntensity intensity;
  final Color? tintColor;
  final double tintOpacity;
  final bool enableAnimatedBorder;
  final bool enableTouchRipple;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;
  final BoxConstraints? constraints;
  final bool isCircular;
  final double edgeGlow;
  final VoidCallback? onTap;

  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = 20,
    this.intensity = GlassIntensity.medium,
    this.tintColor,
    this.tintOpacity = 0.06,
    this.enableAnimatedBorder = false,
    this.enableTouchRipple = true,
    this.padding,
    this.margin,
    this.width,
    this.height,
    this.constraints,
    this.isCircular = false,
    this.edgeGlow = 0.0,
    this.onTap,
  });

  @override
  State<LiquidGlass> createState() => _LiquidGlassState();
}

class _LiquidGlassState extends State<LiquidGlass>
    with TickerProviderStateMixin {
  late AnimationController _specularController;
  late AnimationController _rippleController;
  late Animation<double> _rippleCurve;
  Offset _rippleOrigin = Offset.zero;
  late Listenable _mergedAnimation;
  final _GlassShaderCache _shaderCache = _GlassShaderCache();

  double get _blurSigma {
    switch (widget.intensity) {
      case GlassIntensity.light:
        return 6;
      case GlassIntensity.medium:
        return 10;
      case GlassIntensity.heavy:
        return 22;
      case GlassIntensity.ultra:
        return 30;
    }
  }

  Color get _fillColor {
    final tint = widget.tintColor;
    if (tint != null) return tint.withValues(alpha: widget.tintOpacity);
    switch (widget.intensity) {
      case GlassIntensity.light:
        return Color.lerp(
            Colors.white.withValues(alpha: 0.04), AppColors.glassTintRed, 0.5)!;
      case GlassIntensity.medium:
        return Color.lerp(
            Colors.white.withValues(alpha: 0.06), AppColors.glassTintRed, 0.4)!;
      case GlassIntensity.heavy:
        return Color.lerp(
            Colors.white.withValues(alpha: 0.14), AppColors.glassTintRed, 0.3)!;
      case GlassIntensity.ultra:
        return Color.lerp(
            Colors.white.withValues(alpha: 0.20), AppColors.glassTintRed, 0.25)!;
    }
  }

  @override
  void initState() {
    super.initState();
    _specularController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 8),
    );
    _rippleController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _rippleCurve = CurvedAnimation(
      parent: _rippleController,
      curve: Curves.easeOutCubic,
    );
    _mergedAnimation = Listenable.merge([_specularController, _rippleCurve]);
    if (widget.enableAnimatedBorder) {
      _specularController.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant LiquidGlass oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enableAnimatedBorder != oldWidget.enableAnimatedBorder) {
      if (widget.enableAnimatedBorder) {
        _specularController.repeat();
      } else {
        _specularController.stop();
      }
    }
  }

  @override
  void dispose() {
    _specularController.dispose();
    _rippleController.dispose();
    super.dispose();
  }

  void _triggerRipple(Offset globalPos) {
    if (!widget.enableTouchRipple) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    _rippleOrigin = box.globalToLocal(globalPos);
    _rippleController.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final sigma = _blurSigma;
    final fill = _fillColor;
    final radius = widget.isCircular ? 999.0 : widget.borderRadius;

    return GestureDetector(
      onTap: widget.onTap,
      onTapDown: (d) => _triggerRipple(d.globalPosition),
      behavior: widget.onTap != null
          ? HitTestBehavior.opaque
          : HitTestBehavior.translucent,
      child: Container(
        width: widget.width,
        height: widget.height,
        constraints: widget.constraints,
        margin: widget.margin,
        child: RepaintBoundary(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
              child: AnimatedBuilder(
                animation: _mergedAnimation,
                builder: (context, child) {
                  return CustomPaint(
                    painter: _LiquidSurfacePainter(
                      shaderCache: _shaderCache,
                      fillColor: fill,
                      borderRadius: radius,
                      specularPhase: _specularController.value,
                      enableSpecular: widget.enableAnimatedBorder,
                      rippleOrigin: _rippleOrigin,
                      rippleProgress: _rippleCurve.value,
                      enableRipple: widget.enableTouchRipple,
                      edgeGlow: widget.edgeGlow,
                    ),
                    child: Container(
                      padding: widget.padding,
                      child: child,
                    ),
                  );
                },
                child: RepaintBoundary(child: widget.child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LiquidSurfacePainter extends CustomPainter {
  final _GlassShaderCache shaderCache;
  final Color fillColor;
  final double borderRadius;
  final double specularPhase;
  final bool enableSpecular;
  final Offset rippleOrigin;
  final double rippleProgress;
  final bool enableRipple;
  final double edgeGlow;

  static final Paint _fillPaint = Paint();
  static final Paint _causticPaint = Paint();
  static final Paint _depthPaint = Paint();
  static final Paint _specPaint1 = Paint();
  static final Paint _specPaint2 = Paint();
  static final Paint _edgeGlowPaint = Paint()..style = PaintingStyle.stroke;
  static final Paint _borderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.8;
  static final List<Paint> _rippleRingPaints = List.generate(
    3,
    (_) => Paint()..style = PaintingStyle.stroke,
  );
  static final Paint _rippleGlowPaint = Paint();

  static final List<Color> _specular1Colors = [
    Color.lerp(
        Colors.white.withValues(alpha: 0.06), AppColors.glassHighlightRed, 0.35)!,
    Color.lerp(
        Colors.white.withValues(alpha: 0.02), AppColors.glassHighlightRed, 0.2)!,
    Colors.transparent,
  ];
  static final List<Color> _specular2Colors = [
    Color.lerp(
        Colors.white.withValues(alpha: 0.03), AppColors.glassHighlightRed, 0.25)!,
    Colors.transparent,
  ];
  static final List<Color> _borderGradientColors = [
    Colors.white.withValues(alpha: 0.20),
    Color.lerp(
        Colors.white.withValues(alpha: 0.35), AppColors.glassBorderRed, 0.4)!,
    Colors.white.withValues(alpha: 0.12),
    Colors.white.withValues(alpha: 0.05),
    Color.lerp(
        Colors.white.withValues(alpha: 0.20), AppColors.glassBorderRed, 0.25)!,
  ];

  _LiquidSurfacePainter({
    required this.shaderCache,
    required this.fillColor,
    required this.borderRadius,
    required this.specularPhase,
    required this.enableSpecular,
    required this.rippleOrigin,
    required this.rippleProgress,
    required this.enableRipple,
    required this.edgeGlow,
  });

  void _rebuildStaticShaders(Size size) {
    if (size == shaderCache.size &&
        edgeGlow == shaderCache.edgeGlow &&
        fillColor == shaderCache.fillColor) {
      return;
    }

    shaderCache.size = size;
    shaderCache.edgeGlow = edgeGlow;
    shaderCache.fillColor = fillColor;

    final causticRect = Rect.fromLTWH(0, 0, size.width, size.height * 0.45);
    shaderCache.causticShader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color.lerp(
            Colors.white.withValues(alpha: 0.12), AppColors.glassRedCaustic, 0.3)!,
        Color.lerp(
            Colors.white.withValues(alpha: 0.04), AppColors.glassRedCaustic, 0.2)!,
        Colors.transparent,
      ],
      stops: const [0.0, 0.3, 1.0],
    ).createShader(causticRect);

    final depthRect =
        Rect.fromLTWH(0, size.height * 0.75, size.width, size.height * 0.25);
    shaderCache.depthShader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Colors.transparent,
        Colors.black.withValues(alpha: 0.08),
      ],
    ).createShader(depthRect);

    if (edgeGlow > 0) {
      final rect = Offset.zero & size;
      shaderCache.edgeGlowShader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.lerp(
            Colors.white.withValues(alpha: edgeGlow * 0.45),
            AppColors.glassHighlightRed,
            0.2,
          )!,
          Color.lerp(
            Colors.white.withValues(alpha: edgeGlow * 0.08),
            AppColors.glassBorderRed,
            0.15,
          )!,
          Color.lerp(
            Colors.white.withValues(alpha: edgeGlow * 0.20),
            AppColors.glassHighlightRed,
            0.1,
          )!,
        ],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(rect);
    } else {
      shaderCache.edgeGlowShader = null;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(borderRadius));

    _rebuildStaticShaders(size);

    _fillPaint.color = fillColor;
    canvas.drawRRect(rrect, _fillPaint);

    canvas.save();
    canvas.clipRRect(rrect);

    final causticRect = Rect.fromLTWH(0, 0, size.width, size.height * 0.45);
    _causticPaint.shader = shaderCache.causticShader;
    canvas.drawRect(causticRect, _causticPaint);

    final depthRect =
        Rect.fromLTWH(0, size.height * 0.75, size.width, size.height * 0.25);
    _depthPaint.shader = shaderCache.depthShader;
    canvas.drawRect(depthRect, _depthPaint);

    if (enableSpecular) {
      final sweepAngle = specularPhase * 2 * math.pi;
      final spotX = size.width * (0.3 + 0.4 * math.sin(sweepAngle));
      final spotY = size.height * (0.2 + 0.15 * math.cos(sweepAngle * 0.7));
      final spotRadius = size.shortestSide * 0.6;

      _specPaint1.shader = RadialGradient(
        colors: _specular1Colors,
        stops: const [0.0, 0.4, 1.0],
      ).createShader(
        Rect.fromCircle(center: Offset(spotX, spotY), radius: spotRadius),
      );
      canvas.drawCircle(Offset(spotX, spotY), spotRadius, _specPaint1);

      final sweepAngle2 = specularPhase * 2 * math.pi * 1.4;
      final spotX2 = size.width * (0.6 + 0.25 * math.cos(sweepAngle2 * 0.8));
      final spotY2 = size.height * (0.5 + 0.2 * math.sin(sweepAngle2));
      final spotRadius2 = size.shortestSide * 0.35;

      _specPaint2.shader = RadialGradient(
        colors: _specular2Colors,
        stops: const [0.0, 1.0],
      ).createShader(
        Rect.fromCircle(center: Offset(spotX2, spotY2), radius: spotRadius2),
      );
      canvas.drawCircle(Offset(spotX2, spotY2), spotRadius2, _specPaint2);
    }

    if (enableRipple && rippleProgress > 0 && rippleProgress < 1) {
      final maxR = size.longestSide * 0.8;
      final fadeOut = 1.0 - rippleProgress;

      for (int i = 0; i < 3; i++) {
        final ringProgress = (rippleProgress - i * 0.1).clamp(0.0, 1.0);
        if (ringProgress <= 0) continue;

        final ringRadius = maxR * ringProgress;
        final ringOpacity = 0.08 * fadeOut * (1.0 - i * 0.3);

        _rippleRingPaints[i]
          ..strokeWidth = 2.0 - i * 0.5
          ..color = Color.lerp(
            Colors.white.withValues(alpha: ringOpacity.clamp(0.0, 1.0)),
            AppColors.glassBorderRed,
            0.3,
          )!;
        canvas.drawCircle(rippleOrigin, ringRadius, _rippleRingPaints[i]);
      }

      if (rippleProgress < 0.5) {
        final glowOpacity = 0.15 * (1.0 - rippleProgress * 2);
        _rippleGlowPaint.shader = RadialGradient(
          colors: [
            Colors.white.withValues(alpha: glowOpacity),
            Colors.transparent,
          ],
        ).createShader(
          Rect.fromCircle(
              center: rippleOrigin, radius: 20 * rippleProgress + 1),
        );
        canvas.drawCircle(rippleOrigin, 20 * rippleProgress, _rippleGlowPaint);
      }
    }

    canvas.restore();

    if (edgeGlow > 0 && shaderCache.edgeGlowShader != null) {
      _edgeGlowPaint
        ..strokeWidth = 2.0 + edgeGlow * 6.0
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2.0 + edgeGlow * 6.0)
        ..shader = shaderCache.edgeGlowShader;
      canvas.drawRRect(rrect.deflate(1.0), _edgeGlowPaint);
    }

    if (enableSpecular) {
      final angle = specularPhase * 2 * math.pi;
      _borderPaint.shader = SweepGradient(
        center: Alignment.center,
        startAngle: angle,
        endAngle: angle + 2 * math.pi,
        colors: _borderGradientColors,
        stops: const [0.0, 0.2, 0.4, 0.7, 1.0],
      ).createShader(rect);
    } else {
      _borderPaint
        ..shader = null
        ..color = Colors.white.withValues(alpha: 0.15);
    }

    canvas.drawRRect(rrect, _borderPaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidSurfacePainter old) =>
      specularPhase != old.specularPhase ||
      rippleProgress != old.rippleProgress ||
      fillColor != old.fillColor ||
      edgeGlow != old.edgeGlow;
}

import 'dart:ui';

import 'package:flutter/material.dart';

import '../design_tokens.dart';
import '../../controllers/theme_controller.dart';

/// 全局中性背景。液态玻璃开启时只增加一层极轻的主题色顶部渐隐。
class LiquidGlassBackground extends StatelessWidget {
  const LiquidGlassBackground({
    super.key,
    required this.child,
    this.showOrbs = true,
  });

  final Widget child;
  final bool showOrbs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final baseBgColor = isDark
        ? const Color(0xFF050506)
        : const Color(0xFFF7F8FA);
    final hasCustomBackground = ThemeController.instance.backgroundEnabled;
    final primaryWash = colorScheme.primary.withValues(
      alpha: isDark ? .09 : .045,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: hasCustomBackground ? Colors.transparent : baseBgColor,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (showOrbs && ThemeController.instance.liquidGlassEnabled)
            RepaintBoundary(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: const Alignment(0, .55),
                      colors: [primaryWash, primaryWash.withValues(alpha: 0)],
                    ),
                  ),
                ),
              ),
            ),
          child,
        ],
      ),
    );
  }
}

/// 全局通用的液态玻璃卡片容器组件。
/// 采用原生 GPU 高斯模糊 + 物理菲涅尔微光高光边框 + 触控弹性。
/// 彻底杜绝滑动过头时的 Shader 越界采样黑块与色彩脏斑。
class LiquidGlassCard extends StatefulWidget {
  const LiquidGlassCard({
    super.key,
    required this.child,
    this.borderRadius = AppRadius.xl,
    this.padding,
    this.margin,
    this.width,
    this.height,
    this.onTap,
    this.enableTouchFlex = true,
    this.backgroundColor,
    this.borderColor,
    this.blurSigma = 0.0,
  });

  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;
  final VoidCallback? onTap;
  final bool enableTouchFlex;
  final Color? backgroundColor;
  final Color? borderColor;
  final double blurSigma;

  @override
  State<LiquidGlassCard> createState() => _LiquidGlassCardState();
}

class _LiquidGlassCardState extends State<LiquidGlassCard> {
  bool _isPressed = false;

  void _handleTapDown(TapDownDetails _) {
    if (widget.enableTouchFlex && widget.onTap != null) {
      setState(() => _isPressed = true);
    }
  }

  void _handleTapUp(TapUpDetails _) {
    if (widget.enableTouchFlex && widget.onTap != null) {
      setState(() => _isPressed = false);
    }
  }

  void _handleTapCancel() {
    if (widget.enableTouchFlex && widget.onTap != null) {
      setState(() => _isPressed = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    final effectiveBgColor = widget.backgroundColor ?? colorScheme.surface;

    final effectiveBorderColor =
        widget.borderColor ?? colorScheme.outlineVariant;

    Widget cardBody = Container(
      width: widget.width,
      height: widget.height,
      padding: widget.padding ?? const EdgeInsets.all(AppSpacing.md),
      child: widget.child,
    );

    if (widget.onTap != null) {
      cardBody = Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(widget.borderRadius),
          onTap: widget.onTap,
          splashColor: colorScheme.primary.withValues(alpha: .12),
          highlightColor: colorScheme.primary.withValues(alpha: .06),
          child: cardBody,
        ),
      );
    }

    final isLiquidGlass = ThemeController.instance.liquidGlassEnabled;
    final hasBlur = isLiquidGlass && widget.blurSigma > 0;
    final cardDecoration = BoxDecoration(
      color: effectiveBgColor,
      borderRadius: BorderRadius.circular(widget.borderRadius),
      border: Border.all(color: effectiveBorderColor, width: 1.1),
    );

    final Widget innerContent = DecoratedBox(
      decoration: cardDecoration,
      child: cardBody,
    );

    Widget glass = Container(
      margin: widget.margin,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        boxShadow: AppShadow.card,
      ),
      child: hasBlur
          ? ClipRRect(
              borderRadius: BorderRadius.circular(widget.borderRadius),
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: widget.blurSigma,
                  sigmaY: widget.blurSigma,
                ),
                child: innerContent,
              ),
            )
          : innerContent,
    );

    if (widget.enableTouchFlex && widget.onTap != null) {
      return GestureDetector(
        onTapDown: _handleTapDown,
        onTapUp: _handleTapUp,
        onTapCancel: _handleTapCancel,
        behavior: HitTestBehavior.translucent,
        child: AnimatedScale(
          scale: _isPressed ? 0.982 : 1.0,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          child: glass,
        ),
      );
    }

    return glass;
  }
}

/// 全局通用的液态玻璃胶囊按钮/标签组件（Stadium/Pill 形态）。
class LiquidGlassCapsule extends StatefulWidget {
  const LiquidGlassCapsule({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    this.margin,
    this.onTap,
    this.isActive = false,
    this.activeColor,
    this.blurSigma = 0.0,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final VoidCallback? onTap;
  final bool isActive;
  final Color? activeColor;
  final double blurSigma;

  @override
  State<LiquidGlassCapsule> createState() => _LiquidGlassCapsuleState();
}

class _LiquidGlassCapsuleState extends State<LiquidGlassCapsule> {
  bool _isPressed = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final effectiveActiveColor = widget.activeColor ?? colorScheme.primary;

    final effectiveBgColor = widget.isActive
        ? effectiveActiveColor.withValues(alpha: isDark ? .20 : .11)
        : colorScheme.surfaceContainerLow;

    final effectiveBorderColor = widget.isActive
        ? effectiveActiveColor.withValues(alpha: .52)
        : colorScheme.outlineVariant;

    Widget content = Padding(padding: widget.padding, child: widget.child);

    if (widget.onTap != null) {
      content = Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(100),
          onTap: widget.onTap,
          splashColor: effectiveActiveColor.withValues(alpha: .15),
          highlightColor: effectiveActiveColor.withValues(alpha: .08),
          child: content,
        ),
      );
    }

    final isLiquidGlass = ThemeController.instance.liquidGlassEnabled;
    final hasBlur = isLiquidGlass && widget.blurSigma > 0;
    final capsuleDecoration = BoxDecoration(
      color: effectiveBgColor,
      borderRadius: BorderRadius.circular(100),
      border: Border.all(
        color: effectiveBorderColor,
        width: widget.isActive ? 1.4 : 1.0,
      ),
    );

    final Widget innerContent = DecoratedBox(
      decoration: capsuleDecoration,
      child: content,
    );

    Widget capsule = Container(
      margin: widget.margin,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(100),
        boxShadow: AppShadow.card,
      ),
      child: hasBlur
          ? ClipRRect(
              borderRadius: BorderRadius.circular(100),
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: widget.blurSigma,
                  sigmaY: widget.blurSigma,
                ),
                child: innerContent,
              ),
            )
          : innerContent,
    );

    if (widget.onTap != null) {
      return GestureDetector(
        onTapDown: (_) => setState(() => _isPressed = true),
        onTapUp: (_) => setState(() => _isPressed = false),
        onTapCancel: () => setState(() => _isPressed = false),
        behavior: HitTestBehavior.translucent,
        child: AnimatedScale(
          scale: _isPressed ? 0.96 : 1.0,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          child: capsule,
        ),
      );
    }

    return capsule;
  }
}

/// 全局通用的液态玻璃列表行组件（LiquidGlassTile）。
class LiquidGlassTile extends StatelessWidget {
  const LiquidGlassTile({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.borderRadius = AppRadius.md,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassCard(
      borderRadius: borderRadius,
      padding: padding,
      onTap: onTap,
      child: Row(
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 12)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                title,
                if (subtitle != null) ...[const SizedBox(height: 3), subtitle!],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 10), trailing!],
        ],
      ),
    );
  }
}

/// 全局通用的液态玻璃底板面板（用于 BottomSheet、Dialog 等）。
class LiquidGlassSheetContainer extends StatelessWidget {
  const LiquidGlassSheetContainer({
    super.key,
    required this.child,
    this.borderRadius = AppRadius.xxl,
    this.padding,
    this.constraints,
  });

  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final BoxConstraints? constraints;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      constraints: constraints,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.vertical(top: Radius.circular(borderRadius)),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: .45)
                : const Color(0x18000000),
            blurRadius: 32,
            offset: const Offset(0, -8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.vertical(top: Radius.circular(borderRadius)),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(
                context,
              ).colorScheme.surface.withValues(alpha: .94),
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(borderRadius),
              ),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
                width: 1.2,
              ),
            ),
            child: Padding(
              padding: padding ?? const EdgeInsets.all(AppSpacing.lg),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Liquid-glass tuning: defaults baked in v43 from the user's own
/// slider session (refraction 30 / band 8 / blur 3 / saturation 1.5 /
/// tint 0.30 / specular 0.45). Temporary tuning panel removed in
/// v52 at the user's request; values stay baked.
class LiquidGlassTuning {
  const LiquidGlassTuning({
    this.refraction = 30,
    this.band = 8,
    this.blur = 3,
    this.saturation = 1.5,
    this.tint = 0.30,
    this.specular = 0.45,
  });
  final double refraction; // dp
  final double band; // dp
  final double blur; // sigma
  final double saturation;
  final double tint; // dock tint alpha
  final double specular;
  LiquidGlassTuning copyWith({
    double? refraction,
    double? band,
    double? blur,
    double? saturation,
    double? tint,
    double? specular,
  }) => LiquidGlassTuning(
    refraction: refraction ?? this.refraction,
    band: band ?? this.band,
    blur: blur ?? this.blur,
    saturation: saturation ?? this.saturation,
    tint: tint ?? this.tint,
    specular: specular ?? this.specular,
  );
  String describe() =>
      '折射 ${refraction.toStringAsFixed(1)} / 折射带 ${band.toStringAsFixed(1)} / '
      '模糊 ${blur.toStringAsFixed(1)} / 饱和度 ${saturation.toStringAsFixed(2)} / '
      '染色 ${tint.toStringAsFixed(2)} / 高光 ${specular.toStringAsFixed(2)}';
}

final liquidGlassTuning = ValueNotifier(const LiquidGlassTuning());

/// Shader liquid-glass backdrop: rim refraction, clean center, bright
/// specular rim. The shader runs in device pixels from the screen origin
/// over the whole backdrop snapshot (engine sets uSize), so the capsule's
/// global rect is measured after layout and passed in device pixels.
class LiquidGlassShaderBackdrop extends StatefulWidget {
  const LiquidGlassShaderBackdrop({super.key, required this.child});
  final Widget child;
  @override
  State<LiquidGlassShaderBackdrop> createState() =>
      _LiquidGlassShaderBackdropState();
}

class _LiquidGlassShaderBackdropState extends State<LiquidGlassShaderBackdrop> {
  static const _radius = 32.0;
  static FragmentProgram? _program;
  static Future<FragmentProgram>? _loading;
  FragmentShader? _shader;
  final _bodyKey = GlobalKey();
  Rect? _globalRect;

  @override
  void initState() {
    super.initState();
    if (!ImageFilter.isShaderFilterSupported) return;
    if (_program != null) {
      _shader = _program!.fragmentShader();
    } else {
      _loading ??= FragmentProgram.fromAsset('shaders/liquid_glass.frag');
      _loading!
          .then((p) {
            _program = p;
            if (mounted) setState(() => _shader = p.fragmentShader());
          })
          .catchError((Object e) {
            debugPrint('liquid glass shader failed to load: $e');
          });
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  void _measure() {
    final box = _bodyKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    if (rect != _globalRect && mounted) {
      setState(() => _globalRect = rect);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LiquidGlassTuning>(
      valueListenable: liquidGlassTuning,
      builder: (context, tuning, _) => _buildWith(context, tuning),
    );
  }

  Widget _buildWith(BuildContext context, LiquidGlassTuning tuning) {
    // Re-measure after every layout (rotation, resize, dock movement).
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final rect = _globalRect;
    if (_shader == null || rect == null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(_radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(
            sigmaX: tuning.blur + 9.5,
            sigmaY: tuning.blur + 9.5,
          ),
          child: KeyedSubtree(key: _bodyKey, child: widget.child),
        ),
      );
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Floats 0-1 are uSize, set by the engine to the backdrop texture
    // size in device pixels. Do not write them.
    final shader = _shader!
      ..setFloat(2, rect.left * dpr)
      ..setFloat(3, rect.top * dpr)
      ..setFloat(4, rect.width * dpr)
      ..setFloat(5, rect.height * dpr)
      ..setFloat(6, _radius * dpr)
      ..setFloat(7, tuning.refraction * dpr)
      ..setFloat(8, isDark ? 1.0 : 0.0)
      ..setFloat(9, tuning.band * dpr)
      ..setFloat(10, tuning.saturation)
      ..setFloat(11, tuning.specular);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(_radius),
              child: BackdropFilter(
                filter: ImageFilter.compose(
                  outer: ImageFilter.shader(shader),
                  inner: ImageFilter.blur(
                    sigmaX: tuning.blur,
                    sigmaY: tuning.blur,
                  ),
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
        KeyedSubtree(key: _bodyKey, child: widget.child),
      ],
    );
  }
}

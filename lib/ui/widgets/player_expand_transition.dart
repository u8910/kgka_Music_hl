import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../adaptive_layout.dart';
import 'artwork.dart';

/// 慢-快-慢 easeInOut 物理曲线（主页与二级页播放栏展开共用）。
const barExpandCurve = Cubic(.75, 0, .25, 1);

/// Inverse of [barExpandCurve] (monotonic): drag fraction -> raw
/// controller value whose eased height matches the finger exactly.
double inverseBarExpandCurve(double target) {
  target = target.clamp(0.0, 1.0);
  var lo = 0.0, hi = 1.0;
  for (var i = 0; i < 24; i++) {
    final mid = (lo + hi) / 2;
    if (barExpandCurve.transform(mid) < target) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return ((lo + hi) / 2).clamp(.001, 1.0);
}

/// 下滑关闭拖动映射：fraction -> transition value，页顶与手指 1:1。
double barExpandDragValue(double fraction) =>
    inverseBarExpandCurve(1 - fraction);

/// 胶囊展开成播放页的几何（一个物体连贯过渡）：框体四边同一
/// 进度从胶囊矩形长到全屏；内容按宽度填满框体、底边锚定，
/// 框长高时内容从下往上被揭示；封面 morph 从黑胶内圈出发，
/// 终点与真实封面矩形完全一致。纯函数供测试验证连贯性。
({Rect rect, double contentScale, Rect? morphRect, Rect morphClip})
barExpandGeometry({
  required Rect source,
  required Size screen,
  required double t,
  Rect? thumb,
  Rect? finalCover,
}) {
  // 逐帧分析椒盐原版：框宽先接近全屏、框高后跟上；封面中心
  // 横向先到中心、纵向后升，轨迹向右下弯成弧线。
  final wt = (t * 1.12).clamp(0.0, 1.0);
  final widthT = wt * wt * (3 - 2 * wt); // smoothstep 慢-快-慢，横向略先行
  final rect = Rect.fromLTRB(
    source.left + (0 - source.left) * widthT,
    source.top + (0 - source.top) * t,
    source.right + (screen.width - source.right) * widthT,
    source.bottom + (screen.height - source.bottom) * t,
  );
  final contentScale = (rect.width / screen.width).clamp(.05, 1.0);
  Rect? morphRect;
  if (thumb != null && finalCover != null) {
    final w = thumb.width + (finalCover.width - thumb.width) * t;
    final h = thumb.height + (finalCover.height - thumb.height) * t;
    final c0 = thumb.center;
    final c1 = finalCover.center;
    final ctrl = Offset(
      c0.dx + (c1.dx - c0.dx) * .78,
      c0.dy + (c1.dy - c0.dy) * .22,
    );
    final u = 1 - t;
    final center = Offset(
      u * u * c0.dx + 2 * u * t * ctrl.dx + t * t * c1.dx,
      u * u * c0.dy + 2 * u * t * ctrl.dy + t * t * c1.dy,
    );
    morphRect = Rect.fromCenter(center: center, width: w, height: h);
  }
  return (
    rect: rect,
    contentScale: contentScale,
    morphRect: morphRect,
    morphClip: rect.inflate((1 - t) * 12),
  );
}

/// v79: icon opacity during pill-expand. Icons stay hidden
/// while the cover leads (raw <.45), then gradient-fade in
/// late (.45-.92), full before settle. Small-area opacity
/// only -- background/content remain present, so no flash.
double expandIconOpacity(double raw) {
  final r = raw.clamp(0.0, 1.0);
  if (r >= .92) return 1;
  return const Interval(.45, .92, curve: Curves.easeOutCubic).transform(r);
}

/// v80: frame gradient colors lerp from the pill surface to the
/// player dark with expand progress. Previously the frame was
/// dark from the first frame and only a white handoff overlay
/// faded over 12% -- on a slow swipe-up the inverse drag curve
/// eats that 12% in the first few pixels, so the pill visibly
/// snapped white->dark the instant the swipe started. Now the
/// color itself travels with progress (0=pill, .5=dark), so
/// any swipe speed sees a continuous gradient, no jump.
({Color top, Color bottom}) expandFrameColors(
  double raw,
  Brightness brightness,
) {
  final pill = brightness == Brightness.dark
      ? const Color(0xFF232328)
      : Colors.white;
  final k = const Interval(
    0,
    .5,
    curve: Curves.easeInOutQuad,
  ).transform(raw.clamp(0.0, 1.0));
  return (
    top: Color.lerp(pill, const Color(0xFF33261A), k)!,
    bottom: Color.lerp(pill, Colors.black, k)!,
  );
}

/// v80: pill-color veil over the frame content, opacity travels
/// with progress (1 at pill, 0 by .55). The artwork background
/// covers the frame gradient, so the visible color transition
/// is this veil dissolving into the player background.
double expandVeilOpacity(double raw) {
  final r = raw.clamp(0.0, 1.0);
  if (r >= .55) return 0;
  return 1 - const Interval(0, .55, curve: Curves.easeInOutQuad).transform(r);
}

/// v73 (C+): exposes the expand frame rect (in player-page local
/// coordinates) so the artwork background can cover-fit to the
/// frame and grow with it instead of being revealed full-screen
/// ahead of the content. Null when settled / not transitioning.
class ExpandFrameScope extends InheritedWidget {
  const ExpandFrameScope({
    super.key,
    required this.backgroundRect,
    required this.progress,
    required super.child,
  });

  final ValueListenable<Rect?> backgroundRect;

  /// Raw expand progress (0=pill, 1=settled). v79: icon groups
  /// fade in only in the late segment so the cover leads and
  /// small-area opacity never flashes the whole page.
  final Animation<double> progress;

  static ExpandFrameScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ExpandFrameScope>();

  @override
  bool updateShouldNotify(ExpandFrameScope oldWidget) =>
      backgroundRect != oldWidget.backgroundRect ||
      progress != oldWidget.progress;
}

/// 椒盐式连贯过渡：整个播放胶囊展开成播放页，关闭/下滑跟手
/// 缩回原胶囊。主页覆盖层与二级页 PlayerRoute 共用同一实现，
/// 保证其他页面点播放栏也有同样的展开动画（v53）。
class BarExpandTransition extends StatefulWidget {
  const BarExpandTransition({
    super.key,
    required this.animation,
    required this.sourceRect,
    required this.thumbRect,
    required this.coverUrl,
    required this.coverKey,
    required this.pageIndex,
    required this.child,
    this.handoffTitle,
    this.handoffArtist,
    this.handoffPlaying,
  });

  final Animation<double> animation;

  /// 胶囊矩形（主页实测回调 / 二级页点按时捕获）。
  final Rect? Function() sourceRect;

  /// 黑胶内圈矩形。
  final Rect? Function() thumbRect;
  final String? Function() coverUrl;
  final GlobalKey coverKey;

  /// 播放页当前页（0=封面页才做封面 morph，歌词页不归位）。
  final int Function() pageIndex;
  final Widget child;

  /// Capsule content handed off over the first 12% of the expand:
  /// the pill surface + title/play stay in place and fade as the
  /// frame grows past pill height, instead of the frame revealing
  /// a bottom-bar slice that does not match the pill.
  final String? Function()? handoffTitle;
  final String? Function()? handoffArtist;
  final bool Function()? handoffPlaying;

  @override
  State<BarExpandTransition> createState() => _BarExpandTransitionState();
}

class _BarExpandTransitionState extends State<BarExpandTransition> {
  /// 上次实测的大封面最终矩形：展开首帧封面尚未布局时 morph
  /// 先用它出发，避免封面缺席一帧再弹出。
  Rect? _lastCoverRect;

  final ValueNotifier<Rect?> _backgroundRect = ValueNotifier(null);

  @override
  void dispose() {
    _backgroundRect.dispose();
    super.dispose();
  }

  void _publishBackgroundRect(Rect? rect) {
    final old = _backgroundRect.value;
    final changed =
        (old == null) != (rect == null) ||
        (old != null &&
            rect != null &&
            (old.top - rect.top).abs() +
                    (old.left - rect.left).abs() +
                    (old.width - rect.width).abs() +
                    (old.height - rect.height).abs() >
                .5);
    if (!changed) return;
    // Notify after this frame: listeners are descendants built
    // earlier in the same build pass.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _backgroundRect.value = rect;
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final expandable =
        size.height >= size.width && !AdaptiveLayout.isWatchSize(size);
    if (!expandable) return widget.child;
    final padding = MediaQuery.paddingOf(context);
    return AnimatedBuilder(
      animation: widget.animation,
      child: ExpandFrameScope(
        backgroundRect: _backgroundRect,
        progress: widget.animation,
        child: widget.child,
      ),
      builder: (context, child) {
        final raw = widget.animation.value.clamp(0.0, 1.0);
        final t = barExpandCurve.transform(raw);
        final source =
            widget.sourceRect() ??
            Rect.fromLTWH(
              12,
              size.height - padding.bottom - 52 - 8 - 54,
              size.width - 24,
              54,
            );
        // 全屏落定必须是直角铺满整屏：之前落点是设备屏幕圆角，
        // 下拉通知栏时四角露出底下背景（用户截图）。过渡中保留圆角，
        // 随展开收平到 0。
        final radius = BorderRadius.lerp(
          BorderRadius.circular(27),
          BorderRadius.zero,
          t,
        )!;
        final prelim = barExpandGeometry(source: source, screen: size, t: t);
        final rect = prelim.rect;
        final contentScale = prelim.contentScale;
        final pivot = Offset(rect.center.dx, rect.bottom);
        final boxOrigin = Offset(
          rect.center.dx - size.width / 2,
          rect.bottom - size.height,
        );
        final coverUrl = widget.coverUrl();
        Rect? thumb;
        Rect? finalCover;
        if (widget.pageIndex() == 0 && coverUrl != null && raw < 1.0) {
          thumb = widget.thumbRect()?.deflate(4.5);
          finalCover = _lastCoverRect;
          final coverBox =
              widget.coverKey.currentContext?.findRenderObject() as RenderBox?;
          if (coverBox != null && coverBox.hasSize) {
            final scaledOrigin = coverBox.localToGlobal(Offset.zero);
            final origin =
                pivot + (scaledOrigin - pivot) / contentScale - boxOrigin;
            finalCover = origin & coverBox.size;
            _lastCoverRect = finalCover;
          }
        }
        final geo = barExpandGeometry(
          source: source,
          screen: size,
          t: t,
          thumb: thumb,
          finalCover: finalCover,
        );
        final morphRect = geo.morphRect;
        // Background bound to frame geometry: frame rect mapped
        // into page-local coordinates (inverse of the content
        // scale about the bottom-center pivot).
        if (raw >= 1) {
          _publishBackgroundRect(null);
        } else {
          Offset toLocal(Offset screenPoint) =>
              pivot + (screenPoint - pivot) / contentScale - boxOrigin;
          _publishBackgroundRect(
            Rect.fromPoints(toLocal(rect.topLeft), toLocal(rect.bottomRight)),
          );
        }
        // v80: frame color lerps pill->dark with progress (see
        // expandFrameColors); no instant color snap on swipe-up.
        final frameColors = expandFrameColors(
          raw,
          Theme.of(context).brightness,
        );
        final glassTop = frameColors.top;
        final glassBottom = frameColors.bottom;
        // v73 (C+): frame is opaque from the first frame and
        // takes over the pill rect directly; the old 15% crossfade
        // left a semi-transparent frame over the pill.
        final handoffOpacity = (1 - raw / .3).clamp(0.0, 1.0);
        final handoffTitle = widget.handoffTitle?.call();
        final morphRadius = morphRect == null
            ? 12.0
            : morphRect.width / 2 * (1 - t) + 12 * t;
        final morphClip = geo.morphClip;
        return Stack(
          children: [
            Positioned.fromRect(
              rect: rect,
              child: IgnorePointer(
                ignoring: raw < .99,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0x40070C16),
                        blurRadius: 8 + 30 * (1 - t) * (1 - t),
                        offset: const Offset(0, -4),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: radius,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [glassTop, glassBottom],
                              ),
                              border: Border.all(
                                color: Colors.white.withValues(
                                  alpha: .28 * (1 - t),
                                ),
                                width: .8,
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: rect.center.dx - rect.left - size.width / 2,
                          top: rect.height - size.height,
                          width: size.width,
                          height: size.height,
                          child: Transform.scale(
                            scale: contentScale,
                            alignment: Alignment.bottomCenter,
                            child: child!,
                          ),
                        ),
                        // v80: pill-color veil dissolving with
                        // progress over the content (under the
                        // handoff title and cover morph).
                        if (expandVeilOpacity(raw) > 0)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: ColoredBox(
                                color:
                                    (Theme.of(context).brightness ==
                                                Brightness.dark
                                            ? const Color(0xFF232328)
                                            : Colors.white)
                                        .withValues(
                                          alpha: expandVeilOpacity(raw),
                                        ),
                              ),
                            ),
                          ),
                        // Capsule handoff (first 12%): pill
                        // surface + title/play anchored at the
                        // pill's absolute position, fading as
                        // the frame grows past it.
                        if (handoffOpacity > 0 && handoffTitle != null)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: Opacity(
                                opacity: handoffOpacity,
                                // v80: no surface of its own --
                                // the frame gradient underneath
                                // already starts at pill color
                                // and lerps to dark.
                                child: Align(
                                  alignment: Alignment.topLeft,
                                  child: Padding(
                                    padding: EdgeInsets.only(
                                      top: (source.top - rect.top).clamp(
                                        0.0,
                                        rect.height,
                                      ),
                                    ),
                                    child: SizedBox(
                                      height: source.height,
                                      child: Row(
                                        children: [
                                          const SizedBox(width: 50),
                                          Expanded(
                                            child: RichText(
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              text: TextSpan(
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  color: Theme.of(
                                                    context,
                                                  ).colorScheme.onSurface,
                                                ),
                                                children: [
                                                  TextSpan(text: handoffTitle),
                                                  if (widget.handoffArtist
                                                          ?.call() !=
                                                      null)
                                                    TextSpan(
                                                      text:
                                                          ' - ${widget.handoffArtist!.call()}',
                                                      style: TextStyle(
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .onSurfaceVariant,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ),
                                          Icon(
                                            (widget.handoffPlaying?.call() ??
                                                    false)
                                                ? Icons.pause
                                                : Icons.play_arrow,
                                            size: 22,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurface,
                                          ),
                                          const SizedBox(width: 18),
                                          Icon(
                                            Icons.queue_music,
                                            size: 22,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurface,
                                          ),
                                          const SizedBox(width: 12),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (morphRect != null && coverUrl != null)
              Positioned.fromRect(
                rect: morphClip,
                child: IgnorePointer(
                  child: ClipRRect(
                    borderRadius: radius,
                    child: Stack(
                      children: [
                        Positioned(
                          left: morphRect.left - morphClip.left,
                          top: morphRect.top - morphClip.top,
                          width: morphRect.width,
                          height: morphRect.height,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(morphRadius),
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(0x38070C16),
                                  blurRadius: 6 + 24 * t,
                                  offset: Offset(0, 2 + 10 * t),
                                ),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(morphRadius),
                              child: Artwork(
                                url: coverUrl,
                                size: morphRect.width,
                                borderRadius: morphRadius,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

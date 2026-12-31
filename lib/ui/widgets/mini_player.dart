import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../pages/player_page.dart';
import 'song_artwork.dart';
import 'player_expand_transition.dart';
import 'player_queue_view.dart';

/// 全局迷你播放栏：与主页底栏同一个网易云式胶囊（v52 统一），
/// 黑胶封面在栏内旋转、单行歌名-歌手、进度圈播放键、播放列表。
/// 点击打开播放器；主页的展开过渡由 AppShell 直接用
/// [NetEaseMiniPill] 并传入手势/测量 key。
class MiniPlayer extends StatefulWidget {
  const MiniPlayer({
    super.key,
    required this.player,
    required this.auth,
    this.onOpenPlayer,
  });

  final PlayerController player;
  final AuthController auth;
  final VoidCallback? onOpenPlayer;

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer>
    with SingleTickerProviderStateMixin {
  final _dockKey = GlobalKey();
  final _discKey = GlobalKey();
  final _coverKey = GlobalKey();
  late final AnimationController _expand = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 440),
    reverseDuration: const Duration(milliseconds: 380),
  );
  OverlayEntry? _overlay;
  LocalHistoryEntry? _historyEntry;
  bool _historyEntryConsumed = false;
  Rect? _sourceRect;
  Rect? _thumbRect;
  int _pageIndex = 0;
  double _dragFraction = 0;
  bool _dragging = false;

  Rect? _rectOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  // v81: 其他界面展开走覆盖层（与主页同一套），不推路由。
  // 推 PlayerRoute 后底层页手势识别器收不到后续拖动更新，
  // 手动上滑只能走第一帧就断（用户反馈拉不起来）。
  void _showOverlay() {
    if (_overlay != null) return;
    _sourceRect = _rectOf(_dockKey);
    _thumbRect = _rectOf(_discKey);
    _pageIndex = 0;
    // v82: 覆盖层不在路由内，PopScope 注册不到 ModalRoute，
    // 返回键会直接 pop 底下歌单页、覆盖层随页面销毁一起消失，
    // 看起来退到上上级。改挂 LocalHistoryEntry 到当前路由：
    // 第一次返回先消费它只关播放层，第二次才 pop 歌单页。
    _historyEntryConsumed = false;
    final entry = LocalHistoryEntry(
      onRemove: () {
        if (_historyEntryConsumed) return;
        _historyEntryConsumed = true;
        _historyEntry = null;
        _closeOverlay();
      },
    );
    _historyEntry = entry;
    ModalRoute.of(context)?.addLocalHistoryEntry(entry);
    _overlay = OverlayEntry(
      builder: (context) => BarExpandTransition(
        animation: _expand,
        sourceRect: () => _sourceRect,
        thumbRect: () => _thumbRect,
        coverUrl: () => widget.player.currentSong?.coverUrl,
        coverKey: _coverKey,
        pageIndex: () => _pageIndex,
        handoffTitle: () => widget.player.currentSong?.title,
        handoffArtist: () => widget.player.currentSong?.artist,
        handoffPlaying: () => widget.player.isPlaying,
        child: PlayerRouteSemantics(
          animation: _expand,
          child: PlayerPage(
            player: widget.player,
            auth: widget.auth,
            onClose: _closeOverlay,
            transition: _expand,
            coverKey: _coverKey,
            onPageChanged: (page) => _pageIndex = page,
            dragTravel: _sourceRect?.top,
            dragValueMapper: barExpandDragValue,
          ),
        ),
      ),
    );
    Overlay.of(context, rootOverlay: true).insert(_overlay!);
  }

  void _removeOverlay() {
    _overlay?.remove();
    _overlay = null;
    _pageIndex = 0;
    // 非返回键关闭（下滑/按钮）时摘掉历史条目，避免下一次返回
    // 被它吞掉；onRemove 里有 consumed 守卫不会递归关闭。
    final entry = _historyEntry;
    _historyEntry = null;
    entry?.remove();
  }

  void _closeOverlay() {
    if (_overlay == null) return;
    if (_expand.isDismissed) {
      _removeOverlay();
      return;
    }
    _expand.reverse().then((_) {
      if (_expand.isDismissed) _removeOverlay();
    });
  }

  void _open() {
    if (widget.onOpenPlayer != null) {
      widget.onOpenPlayer!();
      return;
    }
    _showOverlay();
    _expand.forward(from: 0);
  }

  void _dragStart(DragStartDetails details) {
    if (widget.onOpenPlayer != null || _overlay != null) return;
    _dragging = true;
    _dragFraction = 0;
  }

  void _dragUpdate(DragUpdateDetails details) {
    if (!_dragging) return;
    final travel =
        _rectOf(_dockKey)?.top ?? MediaQuery.sizeOf(context).height * .8;
    _dragFraction = (_dragFraction - details.delta.dy / travel).clamp(0.0, 1.0);
    if (_dragFraction <= 0) return;
    _showOverlay();
    _expand.value = inverseBarExpandCurve(_dragFraction);
  }

  void _dragEnd(DragEndDetails details) {
    if (!_dragging) return;
    _dragging = false;
    if (_overlay == null) {
      _dragFraction = 0;
      return;
    }
    final velocity = details.primaryVelocity ?? 0;
    if (_dragFraction >= .18 || velocity < -750) {
      final remaining = (440 * (1 - _expand.value)).clamp(140, 440);
      _expand.animateTo(1, duration: Duration(milliseconds: remaining.round()));
    } else {
      _closeOverlay();
    }
    _dragFraction = 0;
  }

  void _dragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _dragFraction = 0;
    _closeOverlay();
  }

  @override
  void dispose() {
    _removeOverlay();
    _expand.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (size.width > size.height && ThemeController.instance.carModeEnabled) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: widget.player,
      builder: (context, _) {
        if (widget.player.currentSong == null) return const SizedBox.shrink();
        return Align(
          alignment: Alignment.bottomCenter,
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: NetEaseMiniPill(
                player: widget.player,
                dockKey: _dockKey,
                discKey: _discKey,
                onOpenPlayer: _open,
                onDragUpStart: _dragStart,
                onDragUpUpdate: _dragUpdate,
                onDragUpEnd: _dragEnd,
                onDragUpCancel: _dragCancel,
                onQueue: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (context) => SizedBox(
                    height: MediaQuery.sizeOf(context).height * .72,
                    child: PlayerQueueView(
                      player: widget.player,
                      auth: widget.auth,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 与首页覆盖层使用同一套位移和拖动逻辑。路由仍由 Navigator 管理返回栈。
class PlayerRoute extends PageRoute<void> {
  PlayerRoute(this.player, this.auth, {this.sourceRect, this.thumbRect});

  final PlayerController player;
  final AuthController auth;

  /// 点按/上滑时捕获的胶囊与黑胶矩形，展开过渡的起点。
  final Rect? sourceRect;
  final Rect? thumbRect;
  final GlobalKey _coverKey = GlobalKey();
  int _pageIndex = 0;

  /// 上滑跟手展开时由迷你栏直接驱动路由过渡进度。
  AnimationController? get transitionController => controller;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 440);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 380);
  @override
  bool get maintainState => true;
  @override
  bool get opaque => false;
  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;

  void _close() {
    if (!isActive || !isCurrent) return;
    navigator?.pop();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return PlayerRouteSemantics(
      animation: animation,
      child: PlayerPage(
        player: player,
        auth: auth,
        onClose: _close,
        transition: controller,
        coverKey: _coverKey,
        onPageChanged: (page) => _pageIndex = page,
        dragTravel: sourceRect?.top,
        dragValueMapper: barExpandDragValue,
      ),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // 与主页同一套胶囊展开过渡：其他页面点播放栏不再无动画。
    return BarExpandTransition(
      animation: animation,
      sourceRect: () => sourceRect,
      thumbRect: () => thumbRect,
      coverUrl: () => player.currentSong?.coverUrl,
      coverKey: _coverKey,
      pageIndex: () => _pageIndex,
      handoffTitle: () => player.currentSong?.title,
      handoffArtist: () => player.currentSong?.artist,
      handoffPlaying: () => player.isPlaying,
      child: child,
    );
  }
}

class NetEaseMiniPill extends StatefulWidget {
  const NetEaseMiniPill({
    super.key,
    required this.player,
    required this.onOpenPlayer,
    this.onQueue,
    this.dockKey,
    this.discKey,
    this.onTouchAnchor,
    this.onDragUpStart,
    this.onDragUpUpdate,
    this.onDragUpEnd,
    this.onDragUpCancel,
  });
  final PlayerController player;
  final VoidCallback onOpenPlayer;
  final VoidCallback? onQueue;
  final GlobalKey? dockKey;
  final GlobalKey? discKey;
  final ValueChanged<Offset?>? onTouchAnchor;
  final GestureDragStartCallback? onDragUpStart;
  final GestureDragUpdateCallback? onDragUpUpdate;
  final GestureDragEndCallback? onDragUpEnd;
  final GestureDragCancelCallback? onDragUpCancel;

  @override
  State<NetEaseMiniPill> createState() => NetEaseMiniPillState();
}

class NetEaseMiniPillState extends State<NetEaseMiniPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rotation = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  );

  @override
  void initState() {
    super.initState();
    widget.player.addListener(_syncRotation);
    _syncRotation();
  }

  void _syncRotation() {
    if (widget.player.isPlaying) {
      if (!_rotation.isAnimating) _rotation.repeat();
    } else if (_rotation.isAnimating) {
      _rotation.stop(canceled: false);
    }
  }

  @override
  void dispose() {
    widget.player.removeListener(_syncRotation);
    _rotation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final song = widget.player.currentSong!;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      // 底部不留间隔：胶囊底边直接贴在 tab 栏顶边上。
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
      // opaque 包住整个胶囊含黑胶：其他界面胶囊底下是可滚动
      // 列表，translucent 会让列表滚动抢走上滑（v81）。
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onOpenPlayer,
        onVerticalDragStart: widget.onDragUpStart,
        onVerticalDragUpdate: widget.onDragUpUpdate,
        onVerticalDragEnd: widget.onDragUpEnd,
        onVerticalDragCancel: widget.onDragUpCancel,
        child: Listener(
          onPointerDown: (e) => widget.onTouchAnchor?.call(e.position),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                key: widget.dockKey,
                height: 46,
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF232328) : Colors.white,
                  borderRadius: BorderRadius.circular(23),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: .35),
                    width: .5,
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x14000000),
                      blurRadius: 12,
                      offset: Offset(0, -2),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    const SizedBox(width: 50),
                    Expanded(
                      // 原版单行「歌名 - 歌手」，歌手灰色。
                      child: RichText(
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        text: TextSpan(
                          style: TextStyle(
                            fontSize: 14,
                            color: colorScheme.onSurface,
                          ),
                          children: [
                            TextSpan(text: song.title),
                            TextSpan(
                              text: ' - ${song.artist}',
                              style: TextStyle(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // 原版：进度条就是播放按钮周围的圈。
                    SizedBox.square(
                      dimension: 34,
                      child: ValueListenableBuilder<Duration>(
                        valueListenable: widget.player.positionNotifier,
                        builder: (context, position, _) {
                          final total = widget.player.duration.inMilliseconds;
                          final progress = total <= 0
                              ? 0.0
                              : (position.inMilliseconds / total).clamp(
                                  0.0,
                                  1.0,
                                );
                          return IconButton(
                            tooltip: widget.player.isPlaying ? '暂停' : '播放',
                            padding: EdgeInsets.zero,
                            onPressed: () =>
                                unawaited(widget.player.togglePlay()),
                            icon: CustomPaint(
                              size: const Size.square(30),
                              painter: PlayRingPainter(
                                progress: progress,
                                playing: widget.player.isPlaying,
                                color: colorScheme.onSurface,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    SizedBox.square(
                      dimension: 40,
                      child: IconButton(
                        tooltip: '播放列表',
                        padding: EdgeInsets.zero,
                        onPressed: widget.onQueue,
                        icon: CustomPaint(
                          size: const Size.square(24),
                          painter: QueueIconPainter(
                            color: colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                  ],
                ),
              ),
              // 封面在播放栏里面：黑胶完整收进胶囊，不凸出，
              // 播放时旋转。
              Positioned(
                left: 3,
                top: 3,
                child: Container(
                  key: widget.discKey,
                  width: 40,
                  height: 40,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFF141416),
                    border: Border.all(
                      color: isDark ? const Color(0xFF3A3A40) : Colors.white,
                      width: 1,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x33000000),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: ClipOval(
                    child: RotationTransition(
                      turns: _rotation,
                      child: SongArtwork(
                        song: song,
                        size: 32,
                        borderRadius: 50,
                        forPlayback: true,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 原版播放键：细圆圈即进度条，圈内小三角/双竖线，细描边风格。
class PlayRingPainter extends CustomPainter {
  const PlayRingPainter({
    required this.progress,
    required this.playing,
    required this.color,
  });
  final double progress;
  final bool playing;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2 - 1;
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = color.withValues(alpha: .28);
    canvas.drawCircle(center, radius, track);
    if (progress > 0) {
      final arc = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = color;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -1.5708,
        6.2832 * progress,
        false,
        arc,
      );
    }
    final ink = Paint()..color = color;
    if (playing) {
      // 双细竖线
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(center.dx - 4.5, center.dy - 5, 2.4, 10),
          const Radius.circular(1.2),
        ),
        ink,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(center.dx + 2.1, center.dy - 5, 2.4, 10),
          const Radius.circular(1.2),
        ),
        ink,
      );
    } else {
      final tri = Path()
        ..moveTo(center.dx - 3.5, center.dy - 5.5)
        ..lineTo(center.dx + 5.5, center.dy)
        ..lineTo(center.dx - 3.5, center.dy + 5.5)
        ..close();
      canvas.drawPath(tri, ink);
    }
  }

  @override
  bool shouldRepaint(PlayRingPainter old) =>
      old.progress != progress || old.playing != playing || old.color != color;
}

/// 原版播放列表图标：三条细横线 + 音符，细描边圆头。
class QueueIconPainter extends CustomPainter {
  const QueueIconPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..color = color;
    // 三条横线，右侧为音符让位逐行缩短（原版样式）
    canvas.drawLine(const Offset(3, 6), const Offset(15, 6), paint);
    canvas.drawLine(const Offset(3, 12), const Offset(12, 12), paint);
    canvas.drawLine(const Offset(3, 18), const Offset(9, 18), paint);
    // 音符：竖杆 + 旗 + 符头
    canvas.drawLine(const Offset(19.5, 9), const Offset(19.5, 18), paint);
    canvas.drawLine(const Offset(19.5, 9), const Offset(22.5, 10.5), paint);
    final head = Paint()..color = color;
    canvas.drawOval(
      Rect.fromCenter(center: const Offset(17.3, 18.6), width: 5, height: 3.8),
      head,
    );
  }

  @override
  bool shouldRepaint(QueueIconPainter old) => old.color != color;
}

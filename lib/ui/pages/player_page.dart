import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import '../widgets/crossfade_artwork.dart';
import '../widgets/status_bar_overlay.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lyric/flutter_lyric.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../../core/lyric_timeline.dart';
import '../../models/music_models.dart';
import '../../services/lyric_converter.dart';
import '../../services/macos_system_service.dart';
import '../widgets/audio_effects_sheet.dart';
import '../widgets/audio_quality_sheet.dart';
import '../widgets/blurred_lyric_view.dart';
import '../widgets/baked_cover_image.dart';
import '../widgets/desktop_player_bar.dart';
import '../widgets/playback_speed_sheet.dart';
import '../widgets/player_queue_view.dart';
import '../widgets/sleep_timer_sheet.dart';
import '../widgets/favorite_button.dart';
import '../widgets/song_action_sheets.dart';
import '../widgets/state_selector.dart';
import '../widgets/toast.dart';
import '../widgets/marquee_text.dart';
import '../widgets/player_expand_transition.dart';
import '../widgets/clickable_artist_text.dart';
import 'comment_page.dart';
import 'song_detail_page.dart';
import 'desktop_lyrics_settings_page.dart';
import 'rhythm_game/rhythm_game_page.dart';

/// 首页覆盖层和独立路由共用读屏范围。macOS 转场结束后再公开播放控件。
class PlayerRouteSemantics extends StatelessWidget {
  const PlayerRouteSemantics({
    super.key,
    required this.animation,
    required this.child,
  });

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      child: child,
    );
    if (defaultTargetPlatform != TargetPlatform.macOS) return scope;
    return AnimatedBuilder(
      animation: animation,
      child: scope,
      builder: (context, child) =>
          ExcludeSemantics(excluding: !animation.isCompleted, child: child),
    );
  }
}

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.player,
    required this.auth,
    this.onClose,
    this.transition,
    this.coverKey,
    this.onPageChanged,
    this.dragTravel,
    this.dragValueMapper,
    this.onDragAnchor,
  });

  static const Key landscapeCoverKey = ValueKey('player_landscape_cover');

  final PlayerController player;
  final AuthController auth;
  final VoidCallback? onClose;
  final AnimationController? transition;
  final GlobalKey? coverKey;
  final ValueChanged<int>? onPageChanged;

  /// Finger-follow dismiss (Salt-style): drag distance in px that maps
  /// to a full shrink toward the mini bar (defaults to screen height),
  /// a mapper from drag fraction to transition value so the page top
  /// tracks the finger 1:1 despite the non-linear expand curve, and a
  /// touch-anchor report so the shrink can lean toward the fingertip.
  final double? dragTravel;
  final double Function(double fraction)? dragValueMapper;
  final ValueChanged<Offset?>? onDragAnchor;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  static const _screenChannel = MethodChannel('kgka_music_hl/screen');
  Song? _currentSong;
  bool _isScreenOn = false;
  bool _isAppVisible = true;
  bool _isRouteCurrent = true;

  static bool _isLifecycleVisible(AppLifecycleState? state) {
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isAppVisible = _isLifecycleVisible(WidgetsBinding.instance.lifecycleState);
    _currentSong = widget.player.currentSong;
    widget.player.addListener(_onPlayerStateChanged);
    _syncKeepScreenOn();
    // 不在此处调用 setPreferredOrientations：方向策略由 ThemeController 全局管理。
    // 如果这里解锁方向，即使用户在设置里没开横屏模式，旋转手机时播放页也会
    // 跟着旋转，影响竖屏体验。
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final isCurrent = route == null || route.isCurrent;
    if (_isRouteCurrent != isCurrent) {
      _isRouteCurrent = isCurrent;
      _syncKeepScreenOn();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = _isLifecycleVisible(state);
    if (_isAppVisible == visible) return;
    _isAppVisible = visible;
    _syncKeepScreenOn();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.player.removeListener(_onPlayerStateChanged);
    if (_isScreenOn) {
      unawaited(_setKeepScreenOn(false));
      _isScreenOn = false;
    }
    super.dispose();
  }

  void _syncKeepScreenOn() {
    final desired =
        widget.player.keepScreenOnEnabled && _isAppVisible && _isRouteCurrent;
    if (_isScreenOn == desired) return;
    _isScreenOn = desired;
    unawaited(_setKeepScreenOn(desired));
  }

  void _onPlayerStateChanged() {
    final newSong = widget.player.currentSong;
    _syncKeepScreenOn();
    if (!identical(_currentSong, newSong)) {
      setState(() {
        _currentSong = newSong;
      });
    }
  }

  Future<void> _setKeepScreenOn(bool enabled) async {
    try {
      await _screenChannel.invokeMethod<void>('setKeepScreenOn', enabled);
    } on MissingPluginException {
      // Non-Android targets can ignore this page-level screen setting.
    } on PlatformException {
      // Keeping playback usable is more important than failing the page open.
    }
  }

  @override
  Widget build(BuildContext context) {
    final close =
        widget.onClose ??
        () {
          final route = ModalRoute.of(context);
          if (route == null || route.isCurrent) {
            Navigator.of(context).pop();
          }
        };
    final song = _currentSong;
    final Widget body = song == null
        ? StatusBarOverlay(
            brightness: Brightness.dark,
            child: Scaffold(
              backgroundColor: Colors.black,
              body: Stack(
                fit: StackFit.expand,
                children: [
                  const _FallbackBackground(),
                  SafeArea(
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 5),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: _GlassIconButton(
                              tooltip: '返回',
                              size: 40,
                              onPressed: close,
                              icon: Icons.keyboard_arrow_down_rounded,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.music_note_rounded,
                                  size: 48,
                                  color: Colors.white.withValues(alpha: .42),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  '暂无正在播放的歌曲',
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(
                                        color: Colors.white.withValues(
                                          alpha: .72,
                                        ),
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          )
        : _PlayerBody(
            transition: widget.transition,
            player: widget.player,
            auth: widget.auth,
            song: song,
            onClose: close,
            onQueue: () => _showQueue(context),
            coverKey: widget.coverKey,
            onPageChanged: widget.onPageChanged,
            dragTravel: widget.dragTravel,
            dragValueMapper: widget.dragValueMapper,
            onDragAnchor: widget.onDragAnchor,
          );
    final transition = widget.transition;
    if (transition == null) return body;
    final size = MediaQuery.sizeOf(context);
    final vertical =
        !AdaptiveLayout.isWatchSize(size) && size.height >= size.width;
    // 全窗横移时，倒放单向减速曲线会把大部分位移挤在最后几帧。
    final curve = !vertical && MacosSystemService.isMacOS
        ? Curves.easeInOutSine
        : Curves.decelerate;
    if (vertical) {
      // 竖屏连贯过渡：底栏展开框在首页覆盖层长高，内容在此
      // 同步淡入上浮；关闭时整页随框缩回底栏，歌词页同理。
      return AnimatedBuilder(
        animation: transition,
        child: RepaintBoundary(child: ClipRect(child: body)),
        builder: (context, child) {
          // Geometry is owned by the shell overlay.
          // 不做内容淡入：展开框与胶囊已在同一矩形交叉淡入，
          // 内容再淡入会让框里先空一截，看着像两个东西。
          return child!;
        },
      );
    }
    return SlideTransition(
      position: transition.drive(
        Tween<Offset>(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).chain(CurveTween(curve: curve)),
      ),
      child: RepaintBoundary(child: ClipRect(child: body)),
    );
  }

  void _showQueue(BuildContext context) {
    showPlayerQueue(context, player: widget.player, auth: widget.auth);
  }
}

class _PlayerBody extends StatefulWidget {
  const _PlayerBody({
    required this.transition,
    required this.player,
    required this.auth,
    required this.song,
    required this.onClose,
    required this.onQueue,
    this.coverKey,
    this.onPageChanged,
    this.dragTravel,
    this.dragValueMapper,
    this.onDragAnchor,
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onClose;
  final VoidCallback onQueue;
  final AnimationController? transition;
  final GlobalKey? coverKey;
  final ValueChanged<int>? onPageChanged;
  final double? dragTravel;
  final double Function(double fraction)? dragValueMapper;
  final ValueChanged<Offset?>? onDragAnchor;

  @override
  State<_PlayerBody> createState() => _PlayerBodyState();
}

enum _DismissState { open, dragging, settling, closing }

/// 网格操作项的音质副标题：一行内同时表达设置档位与服务端真实回传档位。
///
/// 网格副标题只有一行，不能照搬横屏列表版的「请求 X，实际 Y」；
/// 降级时（如请求无损只回 320K）显示 `FLAC → 320K`，
/// 一致或接口未返回码率时只显示设置档位，避免无信息量的提示挤占空间。
String _gridQualitySubtitle(PlayerController player) {
  if (player.isLocalPlaybackFile ||
      player.isPlayingDownload ||
      defaultTargetPlatform == TargetPlatform.macOS) {
    return player.playbackQualityBadge;
  }
  final badge = player.audioQuality.badge;
  final actual = player.currentActualQualityLabel;
  if (actual.isEmpty || actual == badge) return badge;
  return '$badge → $actual';
}

/// 播放页菜单的音质子标题：显示实际码率与设置档位是否一致。
String _actualQualitySubtitle(PlayerController player) {
  if (player.isLocalPlaybackFile) return '本地文件无法切换音质';
  if (player.isPlayingDownload) return '正在播放已下载文件';
  final actual = player.playbackQualityBadge;
  if (player.canRetryQuality) {
    return '已选 ${player.audioQuality.badge}，当前 $actual · 点按重试';
  }
  return player.playbackDetails;
}

/// v76: ONE fixed shared bar layer above the PageView. Between
/// cover and default lyric (and queue) it is stationary while
/// pages slide under it -- truly shared. When lyric fullscreen
/// is on, the shared bar belongs to the cover/queue side: it
/// slides horizontally away with the cover direction, and the
/// fullscreen circle row slides in horizontally with the lyric
/// page. Neither rises from the bottom during a swipe. Only the
/// in-place fullscreen toggle (settled on the lyric page) uses
/// the vertical slide+fade below, driven by _fsChrome alone.
/// chromeMorphT drives the top bar heart/title.
@visibleForTesting
double chromeMorphT({required double page, required double fullscreenAnim}) {
  final proximity = (1 - (page - 1).abs()).clamp(0.0, 1.0);
  return (fullscreenAnim.clamp(0.0, 1.0) * proximity).clamp(0.0, 1.0);
}

double _smoothstep(double t, double a, double b) {
  final x = ((t - a) / (b - a)).clamp(0.0, 1.0);
  return x * x * (3 - 2 * x);
}

/// Shared bar opacity: gone by t=.35.
@visibleForTesting
double sharedBarAlpha(double t) => 1 - _smoothstep(t, .05, .35);

/// Fullscreen circle row opacity: appears from t=.65.
@visibleForTesting
double fullscreenRowAlpha(double t) => _smoothstep(t, .65, .95);

/// Shared bar horizontal offset during a swipe. Default lyric
/// (fullscreenAnim 0): always 0, stationary/shared. Fullscreen:
/// attached to the cover side (page 0 -> 0, page 1 -> -width)
/// and to the queue side (page 1 -> +width, page 2 -> 0); the
/// sign flip at page 1 happens fully off-screen.
@visibleForTesting
double sharedBarOffsetX({
  required double page,
  required double width,
  required double fullscreenAnim,
}) {
  final t = fullscreenAnim.clamp(0.0, 1.0);
  if (t == 0) return 0;
  final attachment = page <= 1 ? -page * width : (2 - page) * width;
  return attachment * t;
}

/// Fullscreen circle row horizontal offset during a swipe:
/// attached to the lyric page (page 1 -> 0), entering from the
/// right from cover and from the left from queue.
@visibleForTesting
double fullscreenRowOffsetX({required double page, required double width}) =>
    (1 - page) * width;

class _ParallaxPage extends StatelessWidget {
  const _ParallaxPage({
    required this.controller,
    required this.index,
    required this.child,
  });
  final PageController controller;
  final int index;
  final Widget child;
  @override
  Widget build(BuildContext context) => ClipRect(child: child);
}

class _PlayerBodyState extends State<_PlayerBody>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const _posterPage = 0;
  static const _lyricPage = 1;
  static const _queuePage = 2;

  final _pageController = PageController();
  final _returnSnapshot = MacosSystemService.isMacOS
      ? SnapshotController()
      : null;
  var _page = 0;
  var _pageScrolling = false;
  final _coverWidth = ValueNotifier<double?>(null);
  bool _coverMeasureScheduled = false;

  /// Measured shared-bar height. Pages reserve this much bottom
  /// space (fullscreen lyric reserves 0), so the bar can overlay
  /// the PageView bottom and slide with its page while page
  /// layouts stay fixed during a swipe.
  final _barHeight = ValueNotifier<double>(220);
  final _barKey = GlobalKey();
  bool _barMeasureScheduled = false;

  void _scheduleBarMeasure() {
    if (_barMeasureScheduled) return;
    _barMeasureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _barMeasureScheduled = false;
      final size = _barKey.currentContext?.size;
      if (size != null && size.height > 0 && _barHeight.value != size.height) {
        _barHeight.value = size.height;
      }
    });
  }

  void _scheduleCoverMeasure() {
    if (_coverMeasureScheduled) return;
    _coverMeasureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _coverMeasureScheduled = false;
      final size = widget.coverKey?.currentContext?.size;
      if (size != null && size.width > 0 && _coverWidth.value != size.width) {
        _coverWidth.value = size.width;
      }
    });
  }

  bool get _lyricFullscreen => _lyricFullscreenNotifier.value;
  void _setLyricFullscreen(bool v) => _setLyricFullscreenGlobal(v);

  /// Fullscreen driver. In-place toggle animates
  /// 320ms; swiping uses page proximity against the settled value.
  late final AnimationController _fsChrome = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    value: _lyricFullscreenNotifier.value ? 1 : 0,
  );

  double _pageValue() =>
      _pageController.hasClients &&
          _pageController.position.hasContentDimensions
      ? (_pageController.page ?? _page.toDouble())
      : _page.toDouble();

  double get _chromeT =>
      chromeMorphT(page: _pageValue(), fullscreenAnim: _fsChrome.value);
  bool? _lastSystemUiLandscape;
  _DismissState _dismissState = _DismissState.open;
  double? _dragFraction;

  bool get _lyricPageVisible => _page == _lyricPage || _pageScrolling;

  /// 歌词页本身按偏好恒定布局：滑入途中就已是全屏样子，
  /// 不等落定才切换（旧逻辑 !_pageScrolling 导致先露播放控件再收起）。
  bool get _fullscreenActive => _lyricFullscreen;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lyricFullscreenNotifier.addListener(_onLyricFullscreenChanged);
    _loadLyricPrefsOnce();
    widget.transition?.addStatusListener(_onTransitionStatus);
    _onTransitionStatus(widget.transition?.status);
  }

  @override
  void didUpdateWidget(covariant _PlayerBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transition != widget.transition) {
      oldWidget.transition?.removeStatusListener(_onTransitionStatus);
      widget.transition?.addStatusListener(_onTransitionStatus);
      _onTransitionStatus(widget.transition?.status);
    }
  }

  void _onLyricFullscreenChanged() {
    if (!mounted) return;
    final settledLyric =
        (_pageValue() - _lyricPage).abs() < .001 && !_pageScrolling;
    if (settledLyric) {
      _fsChrome.animateTo(
        _lyricFullscreen ? 1 : 0,
        curve: Curves.easeInOutCubic,
      );
    } else {
      _fsChrome.value = _lyricFullscreen ? 1 : 0;
    }
    setState(() {});
  }

  void _onTransitionStatus(AnimationStatus? status) {
    // 收起时只平移最后一帧，避免每帧重新绘制封面和歌词。中断或结束就释放快照。
    _returnSnapshot?.allowSnapshotting = status == AnimationStatus.reverse;
    if (status == AnimationStatus.reverse ||
        status == AnimationStatus.dismissed) {
      // 系统返回或关闭按钮已开始收起，立刻作废手势，防止旧拖动写回进度或二次关闭。
      _dismissState = _DismissState.closing;
      _dragFraction = null;
    } else if (status == AnimationStatus.completed) {
      if (_dismissState != _DismissState.dragging) {
        _dismissState = _DismissState.open;
      }
    }
  }

  @override
  void didChangeMetrics() {
    if (_dismissState == _DismissState.dragging ||
        _dismissState == _DismissState.settling) {
      _restoreOpenImmediately();
    }
  }

  void _restoreOpenImmediately() {
    _dragFraction = null;
    final transition = widget.transition;
    if (transition == null) {
      _dismissState = _DismissState.open;
      return;
    }
    if (transition.status == AnimationStatus.reverse ||
        transition.status == AnimationStatus.dismissed) {
      _dismissState = _DismissState.closing;
      return;
    }
    _dismissState = _DismissState.open;
    if (transition.value != 1.0) {
      transition.value = 1.0;
    }
  }

  void _requestClose() {
    if (_dismissState == _DismissState.closing) return;
    _dismissState = _DismissState.closing;
    _dragFraction = null;
    widget.onClose();
  }

  void _goToPage(int page) {
    if (!_pageController.hasClients) return;
    unawaited(
      _pageController.animateToPage(
        page,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeInOutCubic,
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lyricFullscreenNotifier.removeListener(_onLyricFullscreenChanged);
    widget.transition?.removeStatusListener(_onTransitionStatus);
    if (_dismissState == _DismissState.dragging ||
        _dismissState == _DismissState.settling) {
      _restoreOpenImmediately();
    }
    _coverWidth.dispose();
    _barHeight.dispose();
    _fsChrome.dispose();
    _pageController.dispose();
    _returnSnapshot?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (size.height < 150 || size.width < 150) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: SizedBox.shrink(),
      );
    }
    final landscape = size.width > size.height;
    _syncSystemUi(landscape);
    // 横屏（普通横屏与车机模式）统一使用左封面右歌词的分栏布局。
    // 手表等极小屏（shortestSide < 300dp）：一屏放不下全部内容，
    // 播放页需要切换成"纵向可滚动 + 压缩尺寸"的布局。
    final isWatch = AdaptiveLayout.isWatchSize(size);

    final content = _buildContent(landscape, isWatch);
    if (isWatch || landscape) {
      if (_dismissState == _DismissState.dragging ||
          _dismissState == _DismissState.settling) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _restoreOpenImmediately();
        });
      }
      if (_returnSnapshot != null && widget.transition != null) {
        return SnapshotWidget(
          controller: _returnSnapshot,
          mode: SnapshotMode.permissive,
          autoresize: true,
          child: content,
        );
      }
      return content;
    }
    final canDrag =
        _page == _posterPage &&
        !_pageScrolling &&
        _dismissState != _DismissState.closing;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: canDrag ? _startDrag : null,
      onVerticalDragUpdate: canDrag ? _updateDrag : null,
      onVerticalDragEnd: canDrag ? _endDrag : null,
      onVerticalDragCancel: canDrag ? _cancelDrag : null,
      child: content,
    );
  }

  void _startDrag(DragStartDetails details) {
    if (_dismissState != _DismissState.open) return;
    final transition = widget.transition;
    if (transition != null && !transition.isCompleted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    _dismissState = _DismissState.dragging;
    _dragFraction = 0;
    widget.onDragAnchor?.call(details.globalPosition);
  }

  void _updateDrag(DragUpdateDetails details) {
    if (_dismissState != _DismissState.dragging || _dragFraction == null) {
      return;
    }
    final transition = widget.transition;
    if (transition != null &&
        (transition.status == AnimationStatus.reverse ||
            transition.status == AnimationStatus.dismissed)) {
      _dismissState = _DismissState.closing;
      _dragFraction = null;
      return;
    }
    final travel = widget.dragTravel ?? MediaQuery.sizeOf(context).height;
    final fraction = (_dragFraction! + details.delta.dy / travel).clamp(
      0.0,
      1.0,
    );
    _dragFraction = fraction;
    widget.onDragAnchor?.call(details.globalPosition);
    // 整页缩回迷你栏：映射后页顶与手指 1:1 同步。未松手前不进入 dismissed。
    transition?.value =
        widget.dragValueMapper?.call(fraction) ?? math.max(.001, 1 - fraction);
  }

  void _cancelDrag() {
    if (_dismissState != _DismissState.dragging) return;
    _dragFraction = null;
    final transition = widget.transition;
    if (transition == null) {
      _dismissState = _DismissState.open;
      return;
    }
    if (transition.status == AnimationStatus.reverse ||
        transition.status == AnimationStatus.dismissed) {
      _dismissState = _DismissState.closing;
      return;
    }
    _dismissState = _DismissState.settling;
    transition.animateTo(1, duration: const Duration(milliseconds: 190)).then((
      _,
    ) {
      if (mounted &&
          _dismissState == _DismissState.settling &&
          transition.isCompleted) {
        _dismissState = _DismissState.open;
      }
    });
  }

  void _endDrag(DragEndDetails details) {
    if (_dismissState != _DismissState.dragging) return;
    final fraction = _dragFraction;
    if (fraction == null) {
      _dismissState = _DismissState.open;
      return;
    }
    final velocity = details.primaryVelocity ?? 0;
    if (fraction >= .18 || (fraction > .025 && velocity > 750)) {
      _requestClose();
    } else {
      _cancelDrag();
    }
  }

  Widget _buildContent(bool isSplitLayout, bool isWatch) {
    if (!isSplitLayout && !isWatch) {
      _scheduleCoverMeasure();
      _scheduleBarMeasure();
    }
    return StatusBarOverlay(
      brightness: Brightness.dark,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            ArtworkBackground(song: widget.song),
            if (isSplitLayout &&
                !kIsWeb &&
                defaultTargetPlatform == TargetPlatform.macOS)
              const Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0x0A090C12), Color(0x4A090C12)],
                    ),
                  ),
                ),
              ),
            SafeArea(
              // 横屏时同样需要处理顶部状态栏和底部系统导航栏（如车机空调控制栏）的遮挡。
              // 竖屏已由外层 Scaffold 处理，这里对所有方向统一保留 SafeArea。
              child: Column(
                children: [
                  if (!isSplitLayout)
                    // v73: no segmented fade (C+); content is
                    // revealed by the expanding frame at full
                    // opacity, like the background.
                    // v74: single top bar; heart opacity/scale and
                    // title reserve interpolate continuously with
                    // the chrome morph t (no boolean pop / squeeze).
                    // v77: top bar built once; swipe/fullscreen ticks
                    // only update its transform/reserve layer inside.
                    _TopBar(
                      player: widget.player,
                      auth: widget.auth,
                      song: widget.song,
                      // v83: top-left back always closes the player
                      // (shrinks to the mini bar), even in fullscreen
                      // lyric. Exiting fullscreen is the shrink
                      // button in the circle row only.
                      onClose: _requestClose,
                      onArtistTap: _openArtist,
                      compact: isWatch,
                      fullscreenListenable: Listenable.merge([
                        _pageController,
                        _fsChrome,
                      ]),
                      fullscreenTValue: () => _chromeT,
                    ),
                  Expanded(
                    child: isSplitLayout
                        ? ExcludeSemantics(
                            excluding:
                                !kIsWeb &&
                                defaultTargetPlatform == TargetPlatform.windows,
                            child: _LandscapePlayerContent(
                              player: widget.player,
                              auth: widget.auth,
                              song: widget.song,
                              onClose: _requestClose,
                              onQueue: widget.onQueue,
                              onArtistTap: _openArtist,
                            ),
                          )
                        : LayoutBuilder(
                            builder: (context, constraints) => Stack(
                              children: [
                                NotificationListener<ScrollNotification>(
                                  onNotification: _handlePageScrollNotification,
                                  child: PageView(
                                    controller: _pageController,
                                    allowImplicitScrolling: true,
                                    onPageChanged: (value) =>
                                        _setPageState(page: value),
                                    children: [
                                      _ParallaxPage(
                                        controller: _pageController,
                                        index: _posterPage,
                                        child: RepaintBoundary(
                                          child: _reserveBottom(
                                            reserve: !isWatch,
                                            child: _PosterPlayerPage(
                                              key: const PageStorageKey(
                                                'poster-player-page',
                                              ),
                                              transition: widget.transition,
                                              coverKey: widget.coverKey,
                                              player: widget.player,
                                              song: widget.song,
                                              onQueue: () =>
                                                  _goToPage(_queuePage),
                                              onTapCover: () =>
                                                  _goToPage(_lyricPage),
                                              isPageVisible:
                                                  _page == _posterPage ||
                                                  _pageScrolling,
                                              isWatch: isWatch,
                                            ),
                                          ),
                                        ),
                                      ),
                                      _ParallaxPage(
                                        controller: _pageController,
                                        index: _lyricPage,
                                        child: RepaintBoundary(
                                          child: _reserveBottom(
                                            reserve: !isWatch,
                                            // v77: constant reserve; lyric
                                            // viewport never changes height
                                            // on fullscreen toggle.
                                            reserveHeight: 68,
                                            child: _LyricPlayerPage(
                                              key: const PageStorageKey(
                                                'lyric-player-page',
                                              ),
                                              player: widget.player,
                                              auth: widget.auth,
                                              song: widget.song,
                                              onQueue: () =>
                                                  _goToPage(_queuePage),
                                              coverWidth: _coverWidth,
                                              onTapBack: () =>
                                                  _goToPage(_posterPage),
                                              fullscreen: _fullscreenActive,
                                              pageController: _pageController,
                                              pageIndex: _lyricPage,
                                              onToggleFullscreen: () =>
                                                  _setLyricFullscreen(
                                                    !_lyricFullscreen,
                                                  ),
                                              isPageVisible: _lyricPageVisible,
                                              isWatch: isWatch,
                                              barHeight: _barHeight,
                                            ),
                                          ),
                                        ),
                                      ),
                                      _ParallaxPage(
                                        controller: _pageController,
                                        index: _queuePage,
                                        child: RepaintBoundary(
                                          child: _reserveBottom(
                                            reserve: !isWatch,
                                            child: Theme(
                                              data: ThemeData.dark(
                                                useMaterial3: true,
                                              ),
                                              child: Material(
                                                color: Colors.transparent,
                                                child: PlayerQueueView(
                                                  key: const PageStorageKey(
                                                    'player-queue-page',
                                                  ),
                                                  player: widget.player,
                                                  auth: widget.auth,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (!isWatch)
                                  _chromeOverlay(constraints.maxWidth),
                              ],
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Bottom space a page reserves for the chrome overlay.
  /// v77: never animated -- a changing reserve resized the lyric
  /// viewport every frame of the fullscreen toggle.
  Widget _reserveBottom({
    required Widget child,
    bool reserve = true,
    double? reserveHeight,
  }) => ValueListenableBuilder<double>(
    valueListenable: _barHeight,
    builder: (context, barH, _) => Padding(
      padding: EdgeInsets.only(bottom: reserve ? (reserveHeight ?? barH) : 0),
      child: child,
    ),
  );

  /// v76: single fixed chrome layer above the PageView.
  /// Default lyric: shared bar stationary while cover/default
  /// pages slide under it. Fullscreen swipe: shared bar slides
  /// horizontally away with the cover/queue direction, circle
  /// row slides in horizontally with the lyric page -- no rise
  /// from the bottom, no fade. In-place toggle (settled on the
  /// lyric page) keeps the 320ms vertical slide+fade cross.
  Widget _chromeOverlay(double width) {
    // v77: build both control rows once per parent build; swipe /
    // fullscreen ticks reuse these instances and only update the
    // Transform/Opacity/Offstage wrappers below.
    final sharedBar = RepaintBoundary(child: _ownBottomBar(measure: true));
    final circleRow = RepaintBoundary(child: _fullscreenCircleRow());
    return AnimatedBuilder(
      animation: Listenable.merge([_pageController, _fsChrome]),
      builder: (context, _) {
        final page = _pageValue();
        final t = _fsChrome.value;
        final inPlace = (page - _lyricPage).abs() < .001 && !_pageScrolling;
        final double sharedDx;
        final double sharedDy;
        final double sharedOpacity;
        final double circleDx;
        final double circleDy;
        final double circleOpacity;
        if (inPlace) {
          final sharedA = sharedBarAlpha(t);
          final circleA = fullscreenRowAlpha(t);
          sharedDx = 0;
          sharedDy = (1 - sharedA) * (_barHeight.value + 48);
          sharedOpacity = sharedA;
          circleDx = 0;
          circleDy = (1 - circleA) * 28;
          circleOpacity = circleA;
        } else {
          sharedDx = sharedBarOffsetX(
            page: page,
            width: width,
            fullscreenAnim: t,
          );
          sharedDy = 0;
          sharedOpacity = 1;
          circleDx = fullscreenRowOffsetX(page: page, width: width);
          circleDy = 0;
          circleOpacity = t > 0 ? 1 : 0;
        }
        Widget wrap(Widget child, double dx, double dy, double opacity) {
          // Fully hidden / off-screen: Offstage, no paint at all.
          if (opacity <= 0 || dx.abs() >= width) {
            return Offstage(child: child);
          }
          Widget w = IgnorePointer(
            ignoring: opacity < .5 || dx.abs() > width * .9,
            child: child,
          );
          // Settled at full opacity: no saveLayer.
          if (opacity < 1) w = Opacity(opacity: opacity, child: w);
          return Transform.translate(offset: Offset(dx, dy), child: w);
        }

        return Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: wrap(sharedBar, sharedDx, sharedDy, sharedOpacity),
            ),
            Positioned(
              left: _lyricPageInset,
              right: _lyricPageInset,
              bottom: 18,
              child: wrap(circleRow, circleDx, circleDy, circleOpacity),
            ),
          ],
        );
      },
    );
  }

  Widget _fullscreenCircleRow() => ListenableBuilder(
    listenable: Listenable.merge([widget.player, _lyricDisplayModeNotifier]),
    builder: (context, _) {
      final availableModes = _availableLyricDisplayModes(widget.player.lyrics);
      final displayMode = _resolveLyricDisplayMode(
        widget.player.lyrics,
        _lyricDisplayModeNotifier.value,
      );
      final playing = widget.player.isPlaying;
      Widget circle({
        required String label,
        required Widget child,
        required VoidCallback? onTap,
        bool active = false,
      }) => Tooltip(
        message: label,
        child: ClipOval(
          child: Material(
            color: Colors.white.withValues(alpha: active ? .22 : .12),
            shape: CircleBorder(
              side: BorderSide(
                color: Colors.white.withValues(alpha: active ? .5 : .22),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox(
                width: 40,
                height: 40,
                child: Center(child: child),
              ),
            ),
          ),
        ),
      );
      return _ExpandIconFade(
        child: Row(
          children: [
            circle(
              label: '缩小歌词',
              onTap: () => _setLyricFullscreen(false),
              child: const Icon(
                Icons.fullscreen_exit_rounded,
                size: 20,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 8),
            circle(
              label: '查看评论',
              onTap: supportsComments(widget.song)
                  ? () => openCommentPage(context, widget.song)
                  : null,
              child: Icon(
                Icons.mode_comment_outlined,
                size: 19,
                color: Colors.white.withValues(
                  alpha: supportsComments(widget.song) ? 1 : .35,
                ),
              ),
            ),
            const Spacer(),
            circle(
              label: '发音',
              active: displayMode == _LyricDisplayMode.lyricsWithRomanization,
              onTap:
                  availableModes.contains(
                    _LyricDisplayMode.lyricsWithRomanization,
                  )
                  ? () => _setLyricDisplayModeGlobal(
                      displayMode == _LyricDisplayMode.lyricsWithRomanization
                          ? _LyricDisplayMode.lyricsOnly
                          : _LyricDisplayMode.lyricsWithRomanization,
                    )
                  : null,
              child: Icon(
                Icons.record_voice_over_rounded,
                size: 19,
                color: Colors.white.withValues(
                  alpha:
                      availableModes.contains(
                        _LyricDisplayMode.lyricsWithRomanization,
                      )
                      ? 1
                      : .35,
                ),
              ),
            ),
            const SizedBox(width: 8),
            circle(
              label: '翻译',
              active: displayMode == _LyricDisplayMode.lyricsWithTranslation,
              onTap:
                  availableModes.contains(
                    _LyricDisplayMode.lyricsWithTranslation,
                  )
                  ? () => _setLyricDisplayModeGlobal(
                      displayMode == _LyricDisplayMode.lyricsWithTranslation
                          ? _LyricDisplayMode.lyricsOnly
                          : _LyricDisplayMode.lyricsWithTranslation,
                    )
                  : null,
              child: Icon(
                Icons.translate_rounded,
                size: 19,
                color: Colors.white.withValues(
                  alpha:
                      availableModes.contains(
                        _LyricDisplayMode.lyricsWithTranslation,
                      )
                      ? 1
                      : .35,
                ),
              ),
            ),
            const SizedBox(width: 8),
            circle(
              label: playing ? '暂停' : '播放',
              onTap: widget.player.togglePlay,
              child: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 21,
                color: Colors.white,
              ),
            ),
          ],
        ),
      );
    },
  );

  /// The single shared SaltBottomBar instance (v76 fixed layer).
  /// It measures its own height for page bottom reserves.
  Widget _ownBottomBar({bool measure = false}) => RepaintBoundary(
    key: measure ? _barKey : null,
    child: _SaltBottomBar(
      player: widget.player,
      auth: widget.auth,
      song: widget.song,
      onQueue: () => _goToPage(_queuePage),
      coverWidth: _coverWidth,
    ),
  );

  void _syncSystemUi(bool landscape) {
    if (_lastSystemUiLandscape == landscape) {
      return;
    }
    _lastSystemUiLandscape = landscape;
    // 仅在 Android 上保持沉浸式全屏；iOS 上重置 SystemUiMode 会污染状态栏前景色，
    // 由本页的 StatusBarOverlay（及全局 _SystemUiOverlay）负责状态栏样式。
    if (!kIsWeb && Platform.isAndroid) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      });
    }
  }

  bool _handlePageScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }

    if (notification is ScrollStartNotification) {
      _cancelDrag();
      _setPageState(scrolling: true);
    } else if (notification is ScrollEndNotification) {
      _setPageState(scrolling: false);
    }
    return false;
  }

  void _setPageState({int? page, bool? scrolling}) {
    final nextPage = page ?? _page;
    final nextScrolling = scrolling ?? _pageScrolling;

    if (nextPage == _page && nextScrolling == _pageScrolling) {
      return;
    }

    setState(() {
      _page = nextPage;
      _pageScrolling = nextScrolling;
    });
    widget.onPageChanged?.call(nextPage);
  }

  Future<void> _openArtist(Song song) async {
    await openArtistDetail(
      context: context,
      api: widget.player.api,
      auth: widget.auth,
      player: widget.player,
      song: song,
    );
  }
}

const _lyricDisplayModeKey = 'settings.lyric_display_mode';

enum _LyricDisplayMode {
  lyricsWithTranslation,
  lyricsOnly,
  lyricsWithRomanization,
}

_LyricDisplayMode _parseLyricDisplayMode(String? raw) {
  for (final mode in _LyricDisplayMode.values) {
    if (mode.name == raw) return mode;
  }
  return _LyricDisplayMode.lyricsWithTranslation;
}

/// 根据当前歌曲实际具备的音轨计算本次生效的显示模式，不覆写用户的偏好设置。
_LyricDisplayMode _resolveLyricDisplayMode(
  List<LyricLine> lyrics,
  _LyricDisplayMode preferred,
) {
  final availableModes = _availableLyricDisplayModes(lyrics);
  if (availableModes.isEmpty) {
    return _LyricDisplayMode.lyricsOnly;
  }
  if (availableModes.contains(preferred)) {
    return preferred;
  }
  return _LyricDisplayMode.lyricsOnly;
}

List<_LyricDisplayMode> _availableLyricDisplayModes(List<LyricLine> lyrics) {
  if (lyrics.isEmpty) {
    return const [];
  }

  final modes = <_LyricDisplayMode>[];
  final hasTranslation = lyrics.any(
    (line) => line.translation != null && line.translation!.isNotEmpty,
  );
  final hasRomanization = lyrics.any(
    (line) => line.romanization != null && line.romanization!.isNotEmpty,
  );

  if (hasTranslation) {
    modes.add(_LyricDisplayMode.lyricsWithTranslation);
  }
  modes.add(_LyricDisplayMode.lyricsOnly);
  if (hasRomanization) {
    modes.add(_LyricDisplayMode.lyricsWithRomanization);
  }
  return modes;
}

String _lyricDisplayModeLabel(_LyricDisplayMode mode) {
  return switch (mode) {
    _LyricDisplayMode.lyricsWithTranslation => '歌词 + 翻译',
    _LyricDisplayMode.lyricsWithRomanization => '歌词 + 音译',
    _LyricDisplayMode.lyricsOnly => '仅歌词',
  };
}

// v17: lyric font size lives in the top-right more menu, so scale and
// display mode are shared notifiers the menu and both lyric panels use.
const _lyricScaleKey = 'settings.lyric_scale';
const _lyricFullscreenKey = 'settings.lyric_fullscreen';
final _lyricFullscreenNotifier = ValueNotifier<bool>(false);
final _lyricScaleNotifier = ValueNotifier<double>(1.0);
final _lyricDisplayModeNotifier = ValueNotifier<_LyricDisplayMode>(
  _LyricDisplayMode.lyricsWithTranslation,
);
bool _lyricPrefsLoaded = false;
bool _lyricPrefsUserChanged = false;

Future<void> _loadLyricPrefsOnce() async {
  if (_lyricPrefsLoaded) return;
  _lyricPrefsLoaded = true;
  final prefs = await SharedPreferences.getInstance();
  if (_lyricPrefsUserChanged) return;
  _lyricScaleNotifier.value = (prefs.getDouble(_lyricScaleKey) ?? 1.0).clamp(
    0.7,
    1.6,
  );
  _lyricDisplayModeNotifier.value = _parseLyricDisplayMode(
    prefs.getString(_lyricDisplayModeKey),
  );
  _lyricFullscreenNotifier.value = prefs.getBool(_lyricFullscreenKey) ?? false;
}

Future<void> _setLyricFullscreenGlobal(bool fullscreen) async {
  _lyricPrefsUserChanged = true;
  _lyricFullscreenNotifier.value = fullscreen;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool(_lyricFullscreenKey, fullscreen);
}

Future<void> _setLyricScaleGlobal(double scale) async {
  _lyricPrefsUserChanged = true;
  final clamped = scale.clamp(0.7, 1.6);
  _lyricScaleNotifier.value = clamped;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setDouble(_lyricScaleKey, clamped);
}

Future<void> _setLyricDisplayModeGlobal(_LyricDisplayMode mode) async {
  _lyricPrefsUserChanged = true;
  _lyricDisplayModeNotifier.value = mode;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_lyricDisplayModeKey, mode.name);
}

double get _backgroundBlur =>
    ThemeController.maybeInstance?.playerBackgroundBlur ??
    ThemeController.defaultPlayerBackgroundBlur;

// 大图首帧就绪前，前景复用背景解码的原图。主题变化时两层一起更新。
int _coverPreviewPixels() => _backgroundBlur > 0 ? 360 : 720;

/// 新旧封面各自保留烘焙结果，背景和前景使用相同的过渡规则。
class ArtworkBackground extends StatelessWidget {
  const ArtworkBackground({super.key, required this.song});

  final Song song;

  @override
  Widget build(BuildContext context) {
    // v73 (C+): during the pill-expand transition the background is
    // bound to the frame geometry (cover-fit to the frame rect in
    // page-local coordinates) so background and content grow as one
    // object; settled / no transition it fills the page as before.
    final scope = ExpandFrameScope.maybeOf(context);
    Widget layers() => Stack(
      fit: StackFit.expand,
      children: [
        const _FallbackBackground(),
        ArtworkTransition(
          song: song,
          fit: StackFit.expand,
          builder: (url) => _BakedBackgroundLayer(url: url),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0, .16, .4, .72, 1],
              colors: [
                Color(0x55090C12),
                Color(0x4D090C12),
                Color(0x29090C12),
                Color(0x51090C12),
                Color(0x6B090C12),
              ],
            ),
          ),
        ),
      ],
    );
    return RepaintBoundary(
      child: ExcludeSemantics(
        child: scope == null
            ? layers()
            : ValueListenableBuilder<Rect?>(
                valueListenable: scope.backgroundRect,
                builder: (context, rect, _) => rect == null
                    ? layers()
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          Positioned.fromRect(rect: rect, child: layers()),
                        ],
                      ),
              ),
      ),
    );
  }
}

class _BakedBackgroundLayer extends StatelessWidget {
  const _BakedBackgroundLayer({required this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    final coverUrl = url;
    if (coverUrl == null || coverUrl.isEmpty) return const SizedBox.shrink();
    final blur = _backgroundBlur;
    final maxDimension = MediaQuery.sizeOf(context).longestSide;
    final decodeSize = _coverPreviewPixels();
    // 屏幕上的逻辑像素换算为烘焙图像的像素。
    final sigma = maxDimension > 0 ? blur * decodeSize / maxDimension : 0.0;
    // 桌面连续拖动窗口时，半像素内的变化复用同一张背景。
    final bakeSigma = AdaptiveLayout.isDesktop && sigma > 0
        ? math.max(0.5, (sigma * 2).round() / 2)
        : sigma;
    return ClipRect(
      child: BakedCoverImage(
        url: coverUrl,
        decodeWidth: decodeSize,
        decodeHeight: decodeSize,
        blurSigma: bakeSigma,
        // 保留封面色彩，并抬高暗部亮度。
        // dart format off
        colorFilter: const ColorFilter.matrix([
          .70, -.20, -.02, 0, 46,
          -.06, .56, -.02, 0, 46,
          -.06, -.20, .74, 0, 46,
          0, 0, 0, 1, 0,
        ]),
        // dart format on
        filterQuality: blur > 0 ? FilterQuality.low : FilterQuality.medium,
      ),
    );
  }
}

class _FallbackBackground extends StatelessWidget {
  const _FallbackBackground();

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(const Color(0xFF414852), accent, .26)!,
            Color.lerp(const Color(0xFF293440), accent, .16)!,
            const Color(0xFF222832),
          ],
        ),
      ),
    );
  }
}

class _LandscapePlayerContent extends StatelessWidget {
  const _LandscapePlayerContent({
    required this.player,
    required this.auth,
    required this.song,
    required this.onClose,
    required this.onQueue,
    required this.onArtistTap,
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onClose;
  final VoidCallback onQueue;
  final ValueChanged<Song> onArtistTap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 350;
        // 原生窗口最窄为 840。嵌入更窄的容器时沿用紧凑横屏布局。
        final mac =
            !kIsWeb &&
            defaultTargetPlatform == TargetPlatform.macOS &&
            constraints.maxWidth >= 800;
        final header = _LandscapeHeader(
          player: player,
          auth: auth,
          song: song,
          onClose: onClose,
          compact: compact,
          trackInfo: _trackInfo(context, compact: compact, mac: mac),
        );
        if (mac) {
          return _buildMacPlayer(header, constraints);
        }
        return Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? 14 : 24,
            compact ? 4 : 10,
            compact ? 16 : 30,
            compact ? 24 : 36,
          ),
          child: Column(
            children: [
              header,
              SizedBox(height: compact ? 2 : 10),
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      flex: 9,
                      child: _LandscapeArtworkShowcase(
                        player: player,
                        song: song,
                        compact: compact,
                      ),
                    ),
                    SizedBox(width: compact ? 18 : 34),
                    Expanded(
                      flex: 12,
                      child: _LandscapeRightPanel(
                        player: player,
                        auth: auth,
                        onQueue: onQueue,
                        compact: compact,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _trackInfo(
    BuildContext context, {
    required bool compact,
    required bool mac,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MarqueeText(
          text: song.title,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: Colors.white.withValues(alpha: .96),
            fontSize: mac ? 18 : (compact ? 14 : 16),
            fontWeight: FontWeight.w700,
          ),
        ),
        if (!compact)
          ClickableArtistText(
            song: song,
            api: player.api,
            auth: auth,
            player: player,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontSize: mac ? 13 : null,
              color: Colors.white.withValues(alpha: mac ? .72 : .58),
              fontWeight: FontWeight.w500,
            ),
          ),
      ],
    );
  }

  Widget _buildMacPlayer(Widget header, BoxConstraints constraints) {
    final inset = (constraints.maxWidth * .035).clamp(24.0, 52.0);
    final gap = (constraints.maxWidth * .05).clamp(36.0, 76.0);

    // 唱句与封面使用同一块高度。底栏内容变化不影响两者的中线。
    Widget content(Widget lyrics) => ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: math.min(1320, constraints.maxHeight * 1.9),
      ),
      // 歌词右边预留选句时间按钮，封面侧留出相应的阅读边距。
      child: Padding(
        padding: EdgeInsets.only(left: inset),
        child: Row(
          children: [
            Expanded(
              flex: 9,
              child: _LandscapeArtworkShowcase(
                player: player,
                song: song,
                compact: false,
              ),
            ),
            SizedBox(width: gap),
            Expanded(flex: 11, child: lyrics),
          ],
        ),
      ),
    );

    Widget footer(Widget? tools) => Row(
      children: [
        const Spacer(),
        _Controls(
          player: player,
          bright: true,
          onQueue: onQueue,
          compactOverride: true,
        ),
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (tools != null) ...[tools, const SizedBox(width: 12)],
                _CommentEntry(player: player, song: song),
              ],
            ),
          ),
        ),
      ],
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 26),
      child: Column(
        children: [
          header,
          const SizedBox(height: 8),
          Expanded(
            child: _LandscapeLyricPanel(
              player: player,
              songHash: song.hash,
              lyrics: player.lyrics,
              compact: false,
              layoutBuilder: (lyrics, tools) => Column(
                children: [
                  Expanded(child: content(lyrics)),
                  const SizedBox(height: 18),
                  _Progress(player: player, bright: true, inlineTimes: true),
                  const SizedBox(height: 10),
                  footer(tools),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LandscapeHeader extends StatelessWidget {
  const _LandscapeHeader({
    required this.player,
    required this.auth,
    required this.song,
    required this.onClose,
    required this.compact,
    required this.trackInfo,
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onClose;
  final bool compact;
  final Widget trackInfo;

  @override
  Widget build(BuildContext context) {
    if (!compact) {
      // Salt-style header: large title + artist left, cast icon right.
      // Close via swipe-down / system back; favorite etc. in more sheet.
      return Padding(
        padding: const EdgeInsets.fromLTRB(28, 18, 28, 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  MarqueeText(
                    text: song.title,
                    textAlign: TextAlign.left,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 28,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 3),
                  ClickableArtistText(
                    song: song,
                    api: player.api,
                    auth: auth,
                    player: player,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .55),
                      fontWeight: FontWeight.w500,
                      fontSize: 15,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '更多',
              color: Colors.white,
              iconSize: 26,
              padding: const EdgeInsets.only(top: 10),
              onPressed: () =>
                  _showPlayerMoreSheet(context, player, auth, song),
              icon: const Icon(Icons.sensors_rounded),
            ),
          ],
        ),
      );
    }
    return AnimatedBuilder(
      animation: auth,
      builder: (context, _) {
        final liked = auth.isLiked(song);
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: compact ? 40 : 48),
          child: Row(
            children: [
              _LandscapeHeaderButton(
                tooltip: '返回',
                size: compact ? 36 : 42,
                iconSize: compact ? 20 : 22,
                onPressed: onClose,
                icon: Icons.keyboard_arrow_left_rounded,
              ),
              SizedBox(width: compact ? 10 : 18),
              Expanded(child: trackInfo),
              if (AdaptiveLayout.isDesktop) ...[
                DesktopVolumeButton(
                  player: player,
                  size: compact ? 36 : 42,
                  iconSize: compact ? 20 : 22,
                ),
                SizedBox(width: compact ? 6 : 8),
              ],
              _LandscapeHeaderButton(
                tooltip: liked ? '取消收藏' : '收藏',
                size: compact ? 36 : 42,
                iconSize: compact ? 20 : 22,
                onPressed:
                    FavoriteAction.canToggle(song) && !auth.isLikePending(song)
                    ? () => FavoriteAction.toggle(context, auth, song)
                    : null,
                iconColor: liked ? Colors.redAccent : Colors.white,
                icon: liked
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
              ),
              SizedBox(width: compact ? 6 : 8),
              _LandscapeHeaderButton(
                tooltip: '更多',
                size: compact ? 36 : 42,
                iconSize: compact ? 20 : 22,
                onPressed: () => _showMoreSheet(context),
                icon: Icons.more_horiz_rounded,
              ),
            ],
          ),
        );
      },
    );
  }

  void _showMoreSheet(BuildContext context) {
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final isMac = !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    showSongActionSheet(
      context: context,
      song: song,
      actions: [
        SongSheetAction(
          icon: Icons.speed_rounded,
          title: '倍速播放',
          subtitle: player.playbackSpeedLabel,
          onTap: () => showPlaybackSpeedSheet(context: context, player: player),
        ),
        SongSheetAction(
          icon: Icons.high_quality_rounded,
          title: '音质：${player.playbackQualityLabel}',
          subtitle: _actualQualitySubtitle(player),
          onTap: () => showPlaybackQualityPicker(context, player),
        ),
        SongSheetAction(
          icon: Icons.auto_awesome_rounded,
          title: '试听高潮',
          subtitle: '播放歌曲高潮片段',
          onTap: () async {
            if (!isAndroid && !player.isClimaxSupported) {
              Toast.error(
                player.currentSong?.source == SongSource.netease
                    ? '网易云歌曲暂不支持高潮片段'
                    : '这首歌暂不支持高潮片段',
              );
              return;
            }
            final ok = await player.playClimaxPreview();
            if (!ok) Toast.error('暂无高潮片段');
          },
        ),
        if (player.isAudioEffectsSupported)
          SongSheetAction(
            icon: Icons.graphic_eq_rounded,
            title: '音效',
            subtitle: player.audioEffectsLabel,
            onTap: () =>
                showAudioEffectsSheet(context: context, player: player),
          ),
        if (!isAndroid)
          SongSheetAction(
            icon: Icons.info_outline_rounded,
            title: '详细信息',
            subtitle: '专辑、发行年份、时长、音源',
            onTap: () => openSongDetailPage(
              context,
              song,
              api: player.api,
              auth: auth,
              player: player,
            ),
          ),
        if (!isAndroid && supportsComments(song))
          SongSheetAction(
            icon: Icons.comment_outlined,
            title: '查看评论',
            subtitle: '热门 / 最新、楼层回复',
            onTap: () => openCommentPage(context, song),
          ),
        if (song.source == SongSource.kugou)
          SongSheetAction(
            icon: Icons.playlist_add_rounded,
            title: '添加到歌单',
            onTap: () => showAddToPlaylistSheet(
              context: context,
              auth: auth,
              song: song,
            ),
          ),
        SongSheetAction(
          icon: Icons.bedtime_rounded,
          title: '定时播放',
          subtitle: player.isSleepTimerActive
              ? '剩余 ${_formatSleepRemaining(player.sleepTimerRemaining)}'
              : player.isSleepFinishCurrentSong
              ? '播完歌曲后停止'
              : null,
          onTap: () => showSleepTimerSheet(context: context, player: player),
        ),
        if (!isAndroid && player.playerGameEnabled)
          SongSheetAction(
            icon: Icons.sports_esports_rounded,
            title: '进入音乐游戏',
            subtitle: '伴随当前歌曲开始节奏挑战',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => RhythmGamePage(player: player),
              ),
            ),
          ),
        if (!isAndroid)
          SongSheetAction(
            icon: Icons.sports_esports_outlined,
            title: '播放页音乐游戏',
            subtitle: player.playerGameEnabled ? '已开启（点击隐藏）' : '已关闭（点击开启）',
            onTap: () async {
              final next = !player.playerGameEnabled;
              await player.setPlayerGameEnabled(next);
              Toast.info(next ? '已开启播放页音乐游戏入口' : '已隐藏播放页音乐游戏入口');
            },
          ),
        if (player.isDesktopLyricsSupported) ...[
          SongSheetAction(
            icon: player.desktopLyricsEnabled
                ? Icons.lyrics_rounded
                : Icons.lyrics_outlined,
            title: isMac ? '状态栏歌词' : '桌面歌词',
            subtitle: player.desktopLyricsEnabled ? '已开启' : '已关闭',
            onTap: () async {
              // 操作面板已关闭，不能再 pop 承载播放器的页面。
              await player.setDesktopLyricsEnabled(
                !player.desktopLyricsEnabled,
              );
            },
          ),
          if (player.desktopLyricsEnabled &&
              player.isDesktopLyricsStyleSupported)
            SongSheetAction(
              icon: Icons.tune_rounded,
              title: '歌词设置',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => DesktopLyricsSettingsPage(player: player),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _LandscapeHeaderButton extends StatelessWidget {
  const _LandscapeHeaderButton({
    required this.tooltip,
    required this.size,
    required this.iconSize,
    required this.onPressed,
    required this.icon,
    this.iconColor = Colors.white,
  });

  final String tooltip;
  final double size;
  final double iconSize;
  final VoidCallback? onPressed;
  final IconData icon;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return _ExpandIconFade(
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.white.withValues(alpha: .075),
          shape: CircleBorder(
            side: BorderSide(color: Colors.white.withValues(alpha: .13)),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox.square(
            dimension: size,
            child: IconButton(
              iconSize: iconSize,
              padding: EdgeInsets.zero,
              constraints: BoxConstraints.tightFor(width: size, height: size),
              onPressed: onPressed,
              icon: Icon(
                icon,
                color: onPressed == null
                    ? iconColor.withValues(alpha: .4)
                    : iconColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LandscapeArtworkShowcase extends StatefulWidget {
  const _LandscapeArtworkShowcase({
    required this.player,
    required this.song,
    required this.compact,
  });

  final PlayerController player;
  final Song song;
  final bool compact;

  @override
  State<_LandscapeArtworkShowcase> createState() =>
      _LandscapeArtworkShowcaseState();
}

class _LandscapeArtworkShowcaseState extends State<_LandscapeArtworkShowcase> {
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0.0;
        if (velocity < -200) {
          widget.player.next();
        } else if (velocity > 200) {
          widget.player.previous();
        }
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final available = math.min(
            constraints.maxWidth,
            constraints.maxHeight,
          );
          final coverSize = (available * (widget.compact ? .82 : .9))
              .clamp(
                140.0,
                !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS
                    ? 480.0
                    : 360.0,
              )
              .toDouble();

          return Center(
            child: RepaintBoundary(
              child: ExcludeSemantics(
                child: Container(
                  width: coverSize,
                  height: coverSize,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(
                      widget.compact ? 16 : 22,
                    ),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: .12),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0x38070C16),
                        blurRadius: 36,
                        offset: const Offset(0, 14),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      widget.compact ? 15 : 21,
                    ),
                    child: CrossfadeArtwork(
                      key: PlayerPage.landscapeCoverKey,
                      song: widget.song,
                      size: double.infinity,
                      previewPixels: _coverPreviewPixels,
                      borderRadius: widget.compact ? 15 : 21,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _LandscapeRightPanel extends StatelessWidget {
  const _LandscapeRightPanel({
    required this.player,
    required this.auth,
    required this.onQueue,
    required this.compact,
  });

  final PlayerController player;
  final AuthController auth;
  final VoidCallback onQueue;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final song = player.currentSong;
    return LayoutBuilder(
      builder: (context, constraints) {
        final veryTight = constraints.maxHeight < 250;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _LandscapeLyricPanel(
                player: player,
                songHash: song?.hash ?? '',
                lyrics: player.lyrics,
                compact: compact || veryTight,
              ),
            ),
            if (defaultTargetPlatform != TargetPlatform.android &&
                song != null &&
                !veryTight) ...[
              const SizedBox(height: 2),
              _CommentEntry(player: player, song: song),
            ],
            SizedBox(height: veryTight ? 2 : 6),
            _Progress(player: player, bright: true, compact: true),
            SizedBox(height: veryTight ? 0 : 4),
            _Controls(
              player: player,
              bright: true,
              onQueue: onQueue,
              compactOverride: true,
              denseOverride: veryTight,
            ),
          ],
        );
      },
    );
  }
}

class _LandscapeLyricPanel extends StatefulWidget {
  const _LandscapeLyricPanel({
    required this.player,
    required this.songHash,
    required this.lyrics,
    required this.compact,
    this.layoutBuilder,
  });

  final PlayerController player;
  final String songHash;
  final List<LyricLine> lyrics;
  final bool compact;
  final Widget Function(Widget lyrics, Widget? tools)? layoutBuilder;

  @override
  State<_LandscapeLyricPanel> createState() => _LandscapeLyricPanelState();
}

// 分栏和竖屏共用定位规则。连续播放只更新进度，手动定位和补偿变化
// 则结束浏览，并让视口立即跟上新的当前行。
class _PlayerLyricController extends LyricController {
  int? _seekRevision;
  int? _offsetMs;

  // Tap-a-line jump pending flag. v18/v19 optimistically called
  // setProgress(tappedTime) and suppressed stale ticker updates
  // until a >800ms discontinuity / 1.5s expiry; in practice the
  // active line flipped tapped->old->tapped (seek landing vs
  // expiry races), restarting the switch animation and ghosting.
  // v20: never touch progress here. The flag only (a) lets the
  // switch choreography run for the jump and (b) stops
  // stopSelection scrolling back to the old line before the seek
  // lands, so the wave eases directly to the tapped line.
  bool _tapJumpPending = false;
  DateTime? _tapJumpUntil;

  bool get tapJumpPending {
    if (!_tapJumpPending) return false;
    if (_tapJumpUntil != null && DateTime.now().isAfter(_tapJumpUntil!)) {
      _tapJumpPending = false;
      _tapJumpUntil = null;
      return false;
    }
    return true;
  }

  void markTapJump(Duration time) {
    final lines = lyricNotifier.value?.lines;
    if (lines != null && lines.isNotEmpty) {
      var idx = 0;
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].start <= time) idx = i;
      }
      if (idx == activeIndexNotifiter.value) return;
    }
    _tapJumpPending = true;
    _tapJumpUntil = DateTime.now().add(const Duration(milliseconds: 2500));
  }

  void clearTapJump() {
    _tapJumpPending = false;
    _tapJumpUntil = null;
  }

  // Visibility snap: while the lyric page is off-screen the ticker
  // is stopped, so the active index goes stale. On entry the
  // progress sync jumps it straight to the current line; mark that
  // one synchronous change so the view lands at the anchor instead
  // of animated-scrolling through every line in between (v52).
  bool _snapPending = false;
  bool get snapPending => _snapPending;
  void markSnap() => _snapPending = true;
  void clearSnap() => _snapPending = false;

  void resetForEmptyLyrics() {
    // 视图卸载后就收不到新歌词的重置事件了，先取消浏览并清掉旧曲行号。
    stopSelection();
    selectedIndexNotifier.value = 0;
  }

  void syncPosition(PlayerController player) {
    setProgress(player.lyricPosition);
    final jump =
        player.isScrubbing ||
        _seekRevision != player.seekRevision ||
        _offsetMs != player.lyricOffsetMs;
    _seekRevision = player.seekRevision;
    _offsetMs = player.lyricOffsetMs;
    if (jump) stopSelection();
  }
}

LyricScrollAnimationConfig _macLyricScrollAnimationBuilder(double _) =>
    LyricScrollAnimationConfig(
      duration: const Duration(milliseconds: 110),
      curve: Curves.easeOutCubic,
    );

LyricStyle _playbackLyricStyle(LyricStyle style) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return style;
  // 不再让上一句的淡出和当前句的渐显遮住实时逐字进度。
  return style.copyWith(
    enableSwitchAnimation: false,
    switchEnterDuration: Duration.zero,
    switchExitDuration: Duration.zero,
    scrollAnimationBuilder: _macLyricScrollAnimationBuilder,
  );
}

class _LandscapeLyricPanelState extends State<_LandscapeLyricPanel>
    with SingleTickerProviderStateMixin {
  late final _PlayerLyricController _lyricController;
  late final Ticker _ticker;
  late bool _playing;
  final _selectedCenter = ValueNotifier<double?>(null);
  bool get _useBlurredLandscapeView =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// 已加载歌词的快照：用于区分"歌词为空但准备中"与"歌词为空且加载完成"。
  List<LyricLine> _loadedLyrics = const [];

  /// 上次的准备状态快照：isPreparing 变化时也要刷新（"正在准备音乐..."->"暂无歌词"）。
  bool _lastPreparing = false;
  double get _lyricScale => _lyricScaleNotifier.value;
  _LyricDisplayMode get _preferredDisplayMode =>
      _lyricDisplayModeNotifier.value;

  @override
  void initState() {
    super.initState();
    _playing = widget.player.isPlaying;
    _loadedLyrics = widget.lyrics;
    _lastPreparing = widget.player.isPreparing;
    _lyricScaleNotifier.addListener(_onLyricPrefsChanged);
    _lyricDisplayModeNotifier.addListener(_onLyricPrefsChanged);
    _loadLyricPreferences();
    _lyricController = _PlayerLyricController();
    _lyricController.setOnTapLineCallback(_jumpToLine);
    if (!_useBlurredLandscapeView) {
      _lyricController.isSelectingNotifier.addListener(_syncTicker);
    }
    // 横屏分栏布局下，歌词并非由父级 rebuild 传入（_PlayerPage 仅在
    // currentSong 变化时 setState），切歌后 isPreparing/lyrics 的后续变化
    // 必须由本组件自己监听 player，否则歌词会一直卡在"正在准备音乐..."。
    widget.player.addListener(_onPlayerChanged);
    widget.player.positionNotifier.addListener(_onScrubPositionChanged);
    _syncLyrics();
    _ticker = createTicker(_onTick);
    _syncTicker();
  }

  void _onLyricPrefsChanged() {
    if (!mounted) return;
    setState(_syncLyrics);
  }

  Future<void> _loadLyricPreferences() => _loadLyricPrefsOnce();

  Future<void> _setLyricScale(double scale) => _setLyricScaleGlobal(scale);

  Future<void> _setPreferredDisplayMode(_LyricDisplayMode mode) =>
      _setLyricDisplayModeGlobal(mode);

  void _toggleDisplayMode() {
    final modes = _availableLyricDisplayModes(_loadedLyrics);
    if (modes.length <= 1) return;
    final effective = _resolveLyricDisplayMode(
      _loadedLyrics,
      _preferredDisplayMode,
    );
    final idx = modes.indexOf(effective);
    final nextIdx = idx >= 0 ? (idx + 1) % modes.length : 0;
    unawaited(_setPreferredDisplayMode(modes[nextIdx]));
  }

  @override
  void didUpdateWidget(covariant _LandscapeLyricPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_onPlayerChanged);
      oldWidget.player.positionNotifier.removeListener(_onScrubPositionChanged);
      widget.player.addListener(_onPlayerChanged);
      widget.player.positionNotifier.addListener(_onScrubPositionChanged);
    }
    if (oldWidget.songHash != widget.songHash ||
        oldWidget.lyrics != widget.lyrics) {
      _loadedLyrics = widget.lyrics;
      _syncLyrics();
    }
    _syncTicker();
  }

  @override
  void dispose() {
    _lyricScaleNotifier.removeListener(_onLyricPrefsChanged);
    _lyricDisplayModeNotifier.removeListener(_onLyricPrefsChanged);
    widget.player.removeListener(_onPlayerChanged);
    widget.player.positionNotifier.removeListener(_onScrubPositionChanged);
    _selectedCenter.dispose();
    _lyricController.isSelectingNotifier.removeListener(_syncTicker);
    _ticker.dispose();
    _lyricController.dispose();
    super.dispose();
  }

  void _jumpToLine(Duration time) {
    _lyricController.markTapJump(time);
    _lyricController.stopSelection();
    unawaited(widget.player.seek(widget.player.lyricSeekTarget(time)));
  }

  /// player 状态变化（切歌/加载完成/歌词到达）时自动刷新，不依赖父级 rebuild。
  void _onPlayerChanged() {
    if (!mounted) return;
    final incoming = widget.player.lyrics;
    final lyricsChanged =
        !identical(incoming, _loadedLyrics) &&
        !listEquals(incoming, _loadedLyrics);
    final changed =
        lyricsChanged || _lastPreparing != widget.player.isPreparing;
    if (changed ||
        (_useBlurredLandscapeView && _playing != widget.player.isPlaying)) {
      setState(() {
        _playing = widget.player.isPlaying;
        if (changed) {
          _loadedLyrics = lyricsChanged ? incoming : _loadedLyrics;
          _lastPreparing = widget.player.isPreparing;
          _syncLyrics();
        }
      });
    }
    _syncTicker();
  }

  void _onScrubPositionChanged() {
    if (!mounted || !_useBlurredLandscapeView || !widget.player.isScrubbing) {
      return;
    }
    if (_loadedLyrics.isNotEmpty) {
      _lyricController.syncPosition(widget.player);
    }
  }

  void _syncLyrics() {
    final lyrics = _loadedLyrics;
    if (lyrics.isEmpty) {
      _lyricController.resetForEmptyLyrics();
    } else {
      final mode = _resolveLyricDisplayMode(lyrics, _preferredDisplayMode);
      final model = convertToFlutterLyricModel(
        lyrics,
        showTranslation: mode == _LyricDisplayMode.lyricsWithTranslation,
        showRomanization: mode == _LyricDisplayMode.lyricsWithRomanization,
      );
      _lyricController.loadLyricModel(model);
    }
  }

  void _syncTicker() {
    final player = widget.player;
    if (_loadedLyrics.isNotEmpty &&
        (_useBlurredLandscapeView || !player.isScrubbing)) {
      _lyricController.syncPosition(player);
    }
    final shouldTick =
        widget.player.isPlaying &&
        _loadedLyrics.isNotEmpty &&
        !widget.player.isScrubbing &&
        // 浏览歌词时只固定视口，实际播放行和逐字高亮继续按音频时间更新。
        (_useBlurredLandscapeView ||
            !_lyricController.isSelectingNotifier.value);
    if (shouldTick && !_ticker.isActive) {
      _ticker.start();
    } else if (!shouldTick && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted || widget.player.isScrubbing) {
      return;
    }
    _lyricController.setProgress(widget.player.lyricPosition);
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final lyrics = _loadedLyrics;
    final layoutBuilder = widget.layoutBuilder;
    final mac = layoutBuilder != null;
    if (lyrics.isEmpty) {
      final empty = Align(
        alignment: Alignment.centerLeft,
        child: Text(
          player.isPreparing ? '正在准备音乐...' : '暂无歌词',
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            color: Colors.white.withValues(alpha: .62),
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      return layoutBuilder?.call(empty, null) ?? empty;
    }

    final baseSize = mac
        ? (MediaQuery.sizeOf(context).width * .031)
              .clamp(28.0, 40.0)
              .roundToDouble()
        : (widget.compact ? 26.0 : 34.0);
    final fontSize = baseSize * _lyricScale;
    final inactiveFontSize = mac
        ? fontSize * .72
        : (widget.compact ? 18.0 : 24.0) * _lyricScale;
    final translationFontSize = mac
        ? fontSize * .54
        : (widget.compact ? 14.0 : 18.0) * _lyricScale;
    final availableModes = _availableLyricDisplayModes(lyrics);
    final canToggleMode = availableModes.length > 1;
    final displayMode = _resolveLyricDisplayMode(lyrics, _preferredDisplayMode);

    final style = LyricStyles.default1.copyWith(
      anchorPosition: mac ? .5 : LyricStyles.default1.selectionAnchorPosition,
      activeAnchorPosition: mac
          ? .5
          : LyricStyles.default1.activeAnchorPosition,
      textStyle: Theme.of(context).textTheme.titleLarge!.copyWith(
        color: Colors.white.withValues(alpha: mac ? .48 : .36),
        fontSize: inactiveFontSize,
        height: 1.24,
        fontWeight: FontWeight.w400,
      ),
      activeStyle: Theme.of(context).textTheme.headlineMedium!.copyWith(
        color: Colors.white.withValues(alpha: .55),
        // v13 unified size: every line lays out at this size, the
        // current line is only 10% larger than the rest (Salt-like).
        fontSize: inactiveFontSize * 1.10,
        height: 1.24,
        fontWeight: FontWeight.w500,
      ),
      translationStyle: Theme.of(context).textTheme.bodyMedium!.copyWith(
        color: Colors.white.withValues(alpha: .48),
        fontSize: translationFontSize,
        height: 1.24,
        fontWeight: FontWeight.w500,
      ),
      lineGap: widget.compact ? 17 : 28,
      contentPadding: EdgeInsets.fromLTRB(
        mac ? 12 : 24,
        // 首句同样允许滚到中线，不能被默认的 32 点上边距卡在顶部。
        mac
            ? MediaQuery.sizeOf(context).height / 2
            : (widget.compact ? 16 : 32),
        _useBlurredLandscapeView ? 78 : 24,
        widget.compact ? 16 : 32,
      ),
      fadeRange: mac
          ? FadeRange(top: 68, bottom: 68)
          : FadeRange(top: 56, bottom: 56),
      textAlign: TextAlign.left,
      contentAlignment: CrossAxisAlignment.start,
      activeHighlightColor: Colors.white,
      // Salt-style karaoke gradient: solid white sung, fading tail
      // across the character being sung into the grey unsung text.
      activeHighlightTailGradientWidth: 16,
      enableSwitchAnimation: true,
      switchEnterDuration: const Duration(milliseconds: 460),
      switchExitDuration: const Duration(milliseconds: 500),
      switchEnterCurve: Curves.easeInOutCubic,
      switchExitCurve: Curves.easeOutCubic,
      scrollDuration: const Duration(milliseconds: 500),
      scrollDurationMap: {
        0: Duration(milliseconds: 500),
        200: Duration(milliseconds: 820),
        450: Duration(milliseconds: 980),
        800: Duration(milliseconds: 1120),
      },
      scrollCurve: const Cubic(0.45, 0.0, 0.25, 1.0),
    );
    final view = _useBlurredLandscapeView
        ? _withLyricSelection(
            controller: _lyricController,
            player: player,
            lyrics: lyrics,
            compact: true,
            selectedCenter: _selectedCenter,
            jumpToLine: _jumpToLine,
            child: BlurredLyricView(
              isTapJumpPending: () => _lyricController.tapJumpPending,
              onTapJumpConsumed: _lyricController.clearTapJump,
              onSelectedCenterChanged: (center) =>
                  _selectedCenter.value = center,
              controller: _lyricController,
              playing: player.isPlaying,
              style: _playbackLyricStyle(style),
              maxBlurSigma: 0,
            ),
          )
        : ExcludeSemantics(
            // Windows 上隔离歌词高频重绘，避免触发 AXTree 竞态。
            child: LyricView(controller: _lyricController, style: style),
          );
    final tools = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_useBlurredLandscapeView)
          ValueListenableBuilder<bool>(
            valueListenable: _lyricController.isSelectingNotifier,
            builder: (_, selecting, _) => selecting
                ? Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: _GlassIconButton(
                      tooltip: '回到当前歌词',
                      size: 32,
                      onPressed: _lyricController.stopSelection,
                      icon: Icons.my_location_rounded,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        _GlassIconButton(
          tooltip: '缩小歌词',
          size: 32,
          onPressed: () => _setLyricScale(_lyricScale - 0.1),
          icon: Icons.text_decrease_rounded,
        ),
        const SizedBox(width: 6),
        _GlassIconButton(
          tooltip: '放大歌词',
          size: 32,
          onPressed: () => _setLyricScale(_lyricScale + 0.1),
          icon: Icons.text_increase_rounded,
        ),
        if (canToggleMode) ...[
          const SizedBox(width: 6),
          _GlassIconButton(
            tooltip: '切换歌词模式（当前：${_lyricDisplayModeLabel(displayMode)}）',
            size: 32,
            onPressed: _toggleDisplayMode,
            icon: switch (displayMode) {
              _LyricDisplayMode.lyricsWithTranslation =>
                Icons.translate_rounded,
              _LyricDisplayMode.lyricsWithRomanization =>
                Icons.record_voice_over_rounded,
              _LyricDisplayMode.lyricsOnly => Icons.lyrics_rounded,
            },
          ),
        ],
      ],
    );
    if (layoutBuilder != null) return layoutBuilder(view, tools);
    return Stack(
      children: [
        view,
        Positioned(right: 4, bottom: 4, child: tools),
      ],
    );
  }
}

class _TopBar extends StatefulWidget {
  const _TopBar({
    required this.player,
    required this.auth,
    required this.song,
    required this.onClose,
    required this.onArtistTap,
    this.compact = false,
    this.fullscreenListenable,
    this.fullscreenTValue,
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onClose;
  final ValueChanged<Song> onArtistTap;

  /// 手表等极小屏：压缩内边距与按钮尺寸，避免横向溢出。
  final bool compact;

  /// v74: fullscreen morph t 0..1. Heart opacity/scale and title
  /// reserve interpolate continuously; no boolean pop.
  /// v77: t arrives via listenable so swipe ticks only rebuild
  /// the wrapper layer; title/artist/buttons are cached children
  /// and the title measure is cached by text+style.
  final Listenable? fullscreenListenable;
  final double Function()? fullscreenTValue;

  @override
  State<_TopBar> createState() => _TopBarState();
}

class _TopBarState extends State<_TopBar> {
  // Title natural-width cache: measuring every swipe frame with a
  // fresh TextPainter was pure waste; width only depends on the
  // text, style and direction.
  static final _titleWidthCache = <String, double>{};

  Widget? _cachedTitleColumn;
  String? _cachedTitleKey;
  Widget? _cachedBack;
  Widget? _cachedMore;

  PlayerController get player => widget.player;
  AuthController get auth => widget.auth;
  Song get song => widget.song;
  bool get compact => widget.compact;

  @override
  Widget build(BuildContext context) {
    final listenable = widget.fullscreenListenable;
    return AnimatedBuilder(
      animation: listenable == null
          ? auth
          : Listenable.merge([auth, listenable]),
      builder: (context, _) {
        final buttonSize = compact ? 32.0 : 40.0; // 全屏按钮与正常大小一致
        final isDesktop =
            !kIsWeb &&
            (defaultTargetPlatform == TargetPlatform.macOS ||
                defaultTargetPlatform == TargetPlatform.windows ||
                defaultTargetPlatform == TargetPlatform.linux);
        // v65: title/artist truly centered on screen. A plain Row
        // centered them in the leftover space, so fullscreen (heart +
        // more on the right, only back on the left) shifted the title
        // left. Stack: title centered absolutely, buttons overlaid at
        // the edges; symmetric side reserve keeps long titles clear
        // of the buttons without moving the center.
        final t = (widget.fullscreenTValue?.call() ?? 0).clamp(0.0, 1.0);
        // v78: reserve must be symmetric. Asymmetric left/right
        // padding centered the title in the leftover space, so in
        // fullscreen (heart + more on the right) the title/artist
        // sat left of screen center. Use the larger side on both
        // sides: title stays at absolute screen center in every
        // mode, and long titles shrink/marquee inside the symmetric
        // box instead of overlapping the buttons.
        final sideReserve = math.max(
          buttonSize + 8,
          buttonSize +
              8 +
              t * (buttonSize + 8) +
              (isDesktop && !compact ? buttonSize + 6 : 0),
        );
        final leftReserve = sideReserve;
        final rightReserve = sideReserve;
        return Padding(
          padding: compact
              ? const EdgeInsets.fromLTRB(8, 3, 8, 3)
              : const EdgeInsets.fromLTRB(16, 8, 16, 5),
          child: SizedBox(
            height: buttonSize,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: EdgeInsets.only(
                    left: leftReserve,
                    right: rightReserve,
                  ),
                  child: _titleColumn(context, leftReserve, rightReserve),
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: _cachedBack ??= _GlassIconButton(
                      tooltip: '返回',
                      size: buttonSize,
                      onPressed: widget.onClose,
                      icon: Icons.keyboard_arrow_down_rounded,
                    ),
                  ),
                ),
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isDesktop && !compact) ...[
                          DesktopVolumeButton(
                            player: player,
                            size: buttonSize,
                            iconSize: 20,
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (t > 0) ...[
                          Opacity(
                            opacity: t,
                            child: Transform.scale(
                              scale: .6 + .4 * t,
                              child: IgnorePointer(
                                ignoring: t < .5,
                                child: _GlassIconButton(
                                  tooltip: auth.isLiked(song) ? '取消收藏' : '收藏',
                                  size: buttonSize,
                                  iconColor: auth.isLiked(song)
                                      ? Colors.redAccent
                                      : Colors.white,
                                  onPressed:
                                      FavoriteAction.canToggle(song) &&
                                          !auth.isLikePending(song)
                                      ? () => FavoriteAction.toggle(
                                          context,
                                          auth,
                                          song,
                                        )
                                      : null,
                                  icon: auth.isLiked(song)
                                      ? Icons.favorite_rounded
                                      : Icons.favorite_border_rounded,
                                ),
                              ),
                            ),
                          ),
                          SizedBox(width: 8 * t),
                        ],
                        _cachedMore ??= _GlassIconButton(
                          tooltip: '更多',
                          size: buttonSize,
                          onPressed: () => _showMoreSheet(context),
                          icon: Icons.more_horiz_rounded,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _titleColumn(
    BuildContext context,
    double leftReserve,
    double rightReserve,
  ) {
    final base = compact ? 13.0 : 15.0;
    final style = Theme.of(context).textTheme.titleMedium?.copyWith(
      color: Colors.white.withValues(alpha: .96),
      fontWeight: FontWeight.w700,
      fontSize: base,
    );
    // Available width from screen width (same geometry the old
    // LayoutBuilder measured: outer padding 16/8 each side).
    final outer = compact ? 16.0 : 32.0;
    final available =
        MediaQuery.sizeOf(context).width - outer - leftReserve - rightReserve;
    var fontSize = base;
    if (available > 0) {
      final dir = Directionality.of(context);
      final key = '${song.title}|$base|$dir|${style?.fontFamily}';
      final width = _titleWidthCache.putIfAbsent(key, () {
        final tp = TextPainter(
          text: TextSpan(text: song.title, style: style),
          maxLines: 1,
          textDirection: dir,
        )..layout();
        return tp.width;
      });
      if (width > available) {
        fontSize = (base * available / width).clamp(13.0, base);
      }
    }
    // Rebuild the column only when song or shrunk size bucket
    // changes; swipe ticks reuse the same instance.
    final key = '${song.id}|${(fontSize * 2).round()}|$compact';
    if (_cachedTitleColumn == null || _cachedTitleKey != key) {
      _cachedTitleKey = key;
      _cachedTitleColumn = Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          MarqueeText(
            text: song.title,
            textAlign: TextAlign.center,
            style: style?.copyWith(fontSize: fontSize),
          ),
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.center,
            child: ClickableArtistText(
              song: song,
              api: player.api,
              auth: auth,
              player: player,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Colors.white.withValues(alpha: .72),
                fontWeight: FontWeight.w500,
                fontSize: compact ? 10 : 12,
              ),
            ),
          ),
        ],
      );
    }
    return _cachedTitleColumn!;
  }

  void _showMoreSheet(BuildContext context) =>
      _showPlayerMoreSheet(context, player, auth, song);
}

void _showPlayerMoreSheet(
  BuildContext context,
  PlayerController player,
  AuthController auth,
  Song song,
) {
  final isMac = !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
  showSongActionSheet(
    context: context,
    song: song,
    actions: [
      SongSheetAction(
        icon: auth.isLiked(song)
            ? Icons.favorite_rounded
            : Icons.favorite_border_rounded,
        title: auth.isLiked(song) ? '取消收藏' : '收藏',
        isGrid: true,
        onTap: () {
          if (FavoriteAction.canToggle(song) && !auth.isLikePending(song)) {
            FavoriteAction.toggle(context, auth, song);
          }
        },
      ),
      SongSheetAction(
        icon: Icons.text_decrease_rounded,
        title: '歌词缩小',
        subtitle: '${(_lyricScaleNotifier.value * 100).round()}%',
        isGrid: true,
        onTap: () => _setLyricScaleGlobal(_lyricScaleNotifier.value - 0.1),
      ),
      SongSheetAction(
        icon: Icons.text_increase_rounded,
        title: '歌词放大',
        subtitle: '${(_lyricScaleNotifier.value * 100).round()}%',
        isGrid: true,
        onTap: () => _setLyricScaleGlobal(_lyricScaleNotifier.value + 0.1),
      ),
      // Grid actions
      SongSheetAction(
        icon: Icons.speed_rounded,
        title: '倍速',
        subtitle: player.playbackSpeedLabel,
        isGrid: true,
        onTap: () => showPlaybackSpeedSheet(context: context, player: player),
      ),
      SongSheetAction(
        icon: Icons.high_quality_rounded,
        title: '音质',
        subtitle: _gridQualitySubtitle(player),
        isGrid: true,
        onTap: () => showPlaybackQualityPicker(context, player),
      ),
      if (player.isAudioEffectsSupported)
        SongSheetAction(
          icon: Icons.graphic_eq_rounded,
          title: '音效',
          isGrid: true,
          onTap: () => showAudioEffectsSheet(context: context, player: player),
        ),
      SongSheetAction(
        icon: Icons.auto_awesome_rounded,
        title: '高潮',
        isGrid: true,
        onTap: () async {
          if (!player.isClimaxSupported) {
            Toast.error(
              player.currentSong?.source == SongSource.netease
                  ? '网易云歌曲暂不支持高潮片段'
                  : '这首歌暂不支持高潮片段',
            );
            return;
          }
          final ok = await player.playClimaxPreview();
          if (!ok) Toast.error('暂无高潮片段');
        },
      ),
      SongSheetAction(
        icon: Icons.bedtime_rounded,
        title: '定时',
        isGrid: true,
        onTap: () => showSleepTimerSheet(context: context, player: player),
      ),

      if (player.isDesktopLyricsSupported) ...[
        SongSheetAction(
          icon: player.desktopLyricsEnabled
              ? Icons.lyrics_rounded
              : Icons.lyrics_outlined,
          title: isMac ? '状态栏歌词' : '桌面歌词',
          isGrid: true,
          onTap: () async {
            // 操作面板已关闭，不能再 pop 承载播放器的页面。
            await player.setDesktopLyricsEnabled(!player.desktopLyricsEnabled);
          },
        ),
        if (player.desktopLyricsEnabled && player.isDesktopLyricsStyleSupported)
          SongSheetAction(
            icon: Icons.tune_rounded,
            title: '歌词设置',
            isGrid: true,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => DesktopLyricsSettingsPage(player: player),
              ),
            ),
          ),
      ],
      // List actions
      SongSheetAction(
        icon: Icons.info_outline_rounded,
        title: '详细信息',
        subtitle: '专辑、发行年份、时长、音源',
        onTap: () => openSongDetailPage(
          context,
          song,
          api: player.api,
          auth: auth,
          player: player,
        ),
      ),
      if (supportsComments(song))
        SongSheetAction(
          icon: Icons.comment_outlined,
          title: '查看评论',
          subtitle: '热门 / 最新、楼层回复',
          onTap: () => openCommentPage(context, song),
        ),
      if (song.source == SongSource.kugou)
        SongSheetAction(
          icon: Icons.playlist_add_rounded,
          title: '添加到歌单',
          onTap: () =>
              showAddToPlaylistSheet(context: context, auth: auth, song: song),
        ),
      SongSheetAction(
        icon: Icons.sports_esports_outlined,
        title: '播放页音乐游戏',
        subtitle: player.playerGameEnabled ? '已开启（点击隐藏）' : '已关闭（点击开启）',
        onTap: () async {
          final next = !player.playerGameEnabled;
          await player.setPlayerGameEnabled(next);
          Toast.info(next ? '已开启播放页音乐游戏入口' : '已隐藏播放页音乐游戏入口');
        },
      ),
    ],
  );
}

String _formatSleepRemaining(Duration? remaining) {
  if (remaining == null || remaining <= Duration.zero) return '';
  final minutes = remaining.inMinutes;
  final seconds = remaining.inSeconds.remainder(60);
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}

bool _isPhonePortrait(BuildContext context) {
  if (kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.iOS)) {
    return false;
  }
  final size = MediaQuery.sizeOf(context);
  return size.height > size.width &&
      !AdaptiveLayout.isWatchSize(size) &&
      !AdaptiveLayout.isTablet(context);
}

class _PosterPlayerPage extends StatefulWidget {
  const _PosterPlayerPage({
    super.key,
    required this.player,
    required this.song,
    required this.onQueue,
    this.onTapCover,
    this.isPageVisible = true,
    this.isWatch = false,
    this.transition,
    this.coverKey,
  });

  final PlayerController player;
  final Song song;
  final VoidCallback onQueue;
  final VoidCallback? onTapCover;
  final bool isPageVisible;

  /// 手表等极小屏：整页改为纵向滚动，控件尺寸同时压缩。
  final bool isWatch;
  final AnimationController? transition;
  final GlobalKey? coverKey;

  @override
  State<_PosterPlayerPage> createState() => _PosterPlayerPageState();
}

class _PosterPlayerPageState extends State<_PosterPlayerPage>
    with AutomaticKeepAliveClientMixin {
  void _openMoreMenu(BuildContext context) {
    showSongActionSheet(
      context: context,
      song: widget.song,
      actions: [
        SongSheetAction(
          icon: Icons.speed_rounded,
          title: '倍速',
          subtitle: widget.player.playbackSpeedLabel,
          isGrid: true,
          onTap: () =>
              showPlaybackSpeedSheet(context: context, player: widget.player),
        ),
        SongSheetAction(
          icon: Icons.high_quality_rounded,
          title: '音质',
          subtitle: _gridQualitySubtitle(widget.player),
          isGrid: true,
          onTap: () => showPlaybackQualityPicker(context, widget.player),
        ),
        if (widget.player.isAudioEffectsSupported)
          SongSheetAction(
            icon: Icons.graphic_eq_rounded,
            title: '音效',
            isGrid: true,
            onTap: () =>
                showAudioEffectsSheet(context: context, player: widget.player),
          ),
        SongSheetAction(
          icon: Icons.bedtime_outlined,
          title: '定时关闭',
          subtitle: widget.player.sleepTimerRemaining == null
              ? null
              : formatDuration(widget.player.sleepTimerRemaining!),
          isGrid: true,
          onTap: () =>
              showSleepTimerSheet(context: context, player: widget.player),
        ),
      ],
    );
  }

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (widget.isWatch) {
          return _buildWatchScrollable(constraints);
        }

        final compact = constraints.maxHeight < 620;
        // 极矮横屏（某些分辨率）下：唱片区弹性缩放，控制按钮永不被挤出屏幕
        final tiny = constraints.maxHeight < 460;
        final portrait = constraints.maxHeight > constraints.maxWidth;
        final phonePortrait = _isPhonePortrait(context);
        // 原项目封面几何 (upstream _PosterPlayerPage): 竖屏封面宽
        // = 屏宽 80% (上限 400), 圆角 18, 居中排布.
        final artworkMaxWidth = portrait
            ? math.min(constraints.maxWidth * (phonePortrait ? .8 : .74), 400.0)
            : math.min(constraints.maxWidth - 56, 400.0);
        final artworkRadius = compact ? 14.0 : 18.0;

        final artwork = AnimatedBuilder(
          animation: widget.transition ?? kAlwaysCompleteAnimation,
          builder: (context, child) => Opacity(
            // morph 封面在 raw==1 消失，真实封面同一帧出现，
            // 两者矩形一致；提前出现会和 morph 重影。
            opacity:
                (widget.transition != null && widget.transition!.value < 1.0)
                ? 0
                : 1,
            child: child,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: artworkMaxWidth),
            child: AspectRatio(
              aspectRatio: 1,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTapCover ?? () => _openMoreMenu(context),
                child: DecoratedBox(
                  key: widget.coverKey,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(artworkRadius),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0x38070C16),
                        blurRadius: 30,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(artworkRadius),
                    child: Hero(
                      tag: 'player_cover',
                      child: CrossfadeArtwork(
                        song: widget.song,
                        size: double.infinity,
                        previewPixels: _coverPreviewPixels,
                        borderRadius: artworkRadius,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        // 原项目布局: Padding(28,8,28), 封面+歌词整组垂直居中,
        // 间距 20, 歌词宽与封面实际宽度对齐. 控件已解耦在页内
        // 下方 (_ownBottomBar), 不在此重复.
        return Padding(
          padding: const EdgeInsets.fromLTRB(28, 8, 28, 8),
          child: LayoutBuilder(
            builder: (context, space) {
              if (tiny) return Center(child: artwork);
              final gap = compact ? 12.0 : 20.0;
              final available =
                  space.maxHeight -
                  gap -
                  _PosterLyricPreview.heightFor(compact);
              return Center(
                child: SizedBox(
                  width: phonePortrait
                      ? math.min(artworkMaxWidth, math.max(0.0, available))
                      : space.maxWidth,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(child: artwork),
                      SizedBox(height: gap),
                      _PosterLyricPreview(
                        player: widget.player,
                        isPageVisible: widget.isPageVisible,
                        compact: compact,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  /// 手表等极小屏布局：内容一屏放不下，改为纵向滚动。
  ///
  /// 封面按屏宽弹性缩放，歌词预览 / 进度条 / 控制按钮依次排布；
  /// 使用 [AlwaysScrollableScrollPhysics] 保证即使内容刚好铺满也能拖动，
  /// 不会出现"整页滑不动、底部控件看不到"的情况。
  Widget _buildWatchScrollable(BoxConstraints constraints) {
    final artworkSize = (constraints.maxWidth * .58).clamp(64.0, 132.0);
    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(
        parent: ClampingScrollPhysics(),
      ),
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: artworkSize.toDouble(),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Hero(
                tag: 'player_cover',
                child: CrossfadeArtwork(
                  song: widget.song,
                  size: double.infinity,
                  previewPixels: _coverPreviewPixels,
                  borderRadius: 12,
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          _PosterLyricPreview(
            player: widget.player,
            isPageVisible: widget.isPageVisible,
            compact: true,
          ),
          const SizedBox(height: 2),
          _CommentEntry(player: widget.player, song: widget.song),
          _Progress(player: widget.player, bright: true, compact: true),
          const SizedBox(height: 2),
          // 控件行最宽约 220dp，小屏上等比缩小到可见区域内，避免横向溢出。
          FittedBox(
            fit: BoxFit.scaleDown,
            child: _Controls(
              player: widget.player,
              bright: true,
              compactOverride: true,
              denseOverride: true,
              onQueue: widget.onQueue,
            ),
          ),
        ],
      ),
    );
  }
}

class _PosterLyricPreview extends StatefulWidget {
  static double heightFor(bool compact) => compact ? 58 : 108;

  const _PosterLyricPreview({
    required this.player,
    this.isPageVisible = true,
    this.compact = false,
  });

  final PlayerController player;
  final bool isPageVisible;

  /// 手表等极小屏：缩小行高与字号，减少占用的竖向空间。
  final bool compact;

  @override
  State<_PosterLyricPreview> createState() => _PosterLyricPreviewState();
}

class _PosterLyricPreviewState extends State<_PosterLyricPreview>
    with TickerProviderStateMixin {
  late final Ticker _ticker;
  final _positionNotifier = ValueNotifier<Duration>(Duration.zero);
  int _currentIndex = -1;
  List<LyricLine> _lastLyrics = const [];
  bool _lastIsPreparing = false;
  bool _lastIsPlaying = false;

  @override
  void initState() {
    super.initState();
    _positionNotifier.value = widget.player.lyricPosition;
    _lastLyrics = widget.player.lyrics;
    _lastIsPreparing = widget.player.isPreparing;
    _lastIsPlaying = widget.player.isPlaying;
    _currentIndex = lyricIndexAt(_lastLyrics, _positionNotifier.value);
    _ticker = createTicker(_onTick);
    widget.player.addListener(_syncTicker);
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant _PosterLyricPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_syncTicker);
      widget.player.addListener(_syncTicker);
      _lastIsPlaying = widget.player.isPlaying;
    }
    if (!widget.player.isScrubbing) {
      _positionNotifier.value = widget.player.lyricPosition;
    }
    _syncTicker();
  }

  @override
  void dispose() {
    widget.player.removeListener(_syncTicker);
    _ticker.dispose();
    _positionNotifier.dispose();
    super.dispose();
  }

  void _syncTicker() {
    final lyricsChanged = !identical(widget.player.lyrics, _lastLyrics);
    final preparingChanged = widget.player.isPreparing != _lastIsPreparing;
    final playingChanged = widget.player.isPlaying != _lastIsPlaying;
    if (lyricsChanged || preparingChanged || playingChanged) {
      _lastLyrics = widget.player.lyrics;
      _lastIsPreparing = widget.player.isPreparing;
      _lastIsPlaying = widget.player.isPlaying;
      _positionNotifier.value = widget.player.lyricPosition;
      _currentIndex = lyricIndexAt(_lastLyrics, _positionNotifier.value);
      if (mounted) {
        setState(() {});
      }
    } else if (widget.isPageVisible && !widget.player.isScrubbing) {
      // 暂停时没有逐帧回调，seek 和切页也要刷新预览行号。
      _updatePreview();
    }
    final shouldTick =
        widget.isPageVisible &&
        widget.player.isPlaying &&
        widget.player.lyrics.isNotEmpty &&
        !widget.player.isScrubbing;
    if (shouldTick && !_ticker.isActive) {
      _ticker.start();
    } else if (!shouldTick && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted || widget.player.isScrubbing) {
      return;
    }
    _updatePreview();
  }

  void _updatePreview() {
    final lyrics = widget.player.lyrics;
    if (lyrics.isEmpty) return;
    final newPos = widget.player.lyricPosition;
    _positionNotifier.value = newPos;
    final newIndex = lyricIndexAt(lyrics, newPos);
    // 只有换行时才调用 setState 重建组件树，避免卡拉OK逐字进度每帧全量 rebuild
    if (newIndex != _currentIndex) {
      setState(() => _currentIndex = newIndex);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lyrics = widget.player.lyrics;
    final compact = widget.compact;
    // 封面与歌词整体居中，切歌时占位和正文必须等高。
    final previewHeight = _PosterLyricPreview.heightFor(compact);
    if (lyrics.isEmpty) {
      final phonePortrait = _isPhonePortrait(context);
      return SizedBox(
        height: previewHeight,
        child: Align(
          alignment: phonePortrait ? Alignment.centerLeft : Alignment.center,
          child: Text(
            widget.player.isPreparing ? '歌词加载中...' : '暂无歌词',
            textAlign: phonePortrait ? TextAlign.left : TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              color: Colors.white.withValues(alpha: .78),
              fontWeight: FontWeight.w800,
              fontSize: compact ? 15 : null,
            ),
          ),
        ),
      );
    }

    final index = _currentIndex >= 0 && _currentIndex < lyrics.length
        ? _currentIndex
        : lyricIndexAt(lyrics, _positionNotifier.value);
    final current = lyrics[index];
    final next = index + 1 < lyrics.length ? lyrics[index + 1] : null;
    final currentStyle = Theme.of(context).textTheme.titleLarge!.copyWith(
      color: Colors.white.withValues(alpha: .96),
      // v67: cover preview enlarged more (current 36sp, translation/next 20sp).
      fontSize: compact ? 15 : 36,
      height: 1.2,
      fontWeight: FontWeight.w700,
    );
    final nextStyle = Theme.of(context).textTheme.titleMedium!.copyWith(
      color: Colors.white.withValues(alpha: .55),
      fontSize: compact ? 12 : 20,
      height: 1.24,
      fontWeight: FontWeight.w500,
    );

    // 逐行歌词可能没有时长，也可能标到了下一句之后。
    final songEnd =
        widget.player.duration -
        Duration(milliseconds: widget.player.lyricOffsetMs);
    final available = (next?.time ?? songEnd) - current.time;
    var duration = lyricDurationAt(lyrics, index, songEnd) ?? Duration.zero;
    if (available > Duration.zero &&
        (duration <= Duration.zero || duration > available)) {
      duration = available;
    }
    if (duration <= Duration.zero) duration = const Duration(seconds: 5);
    Widget scrollingText(String text, TextStyle style) => Flow(
      delegate: _PreviewScroll(_positionNotifier, current.time, duration),
      children: [
        Text(
          text,
          textAlign: TextAlign.left,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.visible,
          style: style,
        ),
      ],
    );

    final curH = compact ? 22.0 : 54.0;
    final gap = compact ? 3.0 : 6.0;
    final nextH = compact ? 16.0 : 30.0;
    Widget currentLine(LyricLine line, TextStyle style) => line.words.isEmpty
        ? scrollingText(line.text, style)
        : RepaintBoundary(
            child: ClipRect(
              child: Align(
                alignment: Alignment.centerLeft,
                child: _LyricText(
                  line: line,
                  active: true,
                  positionListenable: _positionNotifier,
                  styleOverride: style,
                  textAlign: TextAlign.left,
                  singleLine: true,
                ),
              ),
            ),
          );
    // v58: preview nudged down 16dp (visual only).
    return ExcludeSemantics(
      child: Transform.translate(
        offset: const Offset(0, 16),
        child: SizedBox(
          height: previewHeight,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(height: curH, child: currentLine(current, currentStyle)),
              SizedBox(height: gap),
              SizedBox(
                height: nextH,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    current.translation?.isNotEmpty == true
                        ? current.translation!
                        : (next?.text ?? ''),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: nextStyle,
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

/// 用歌词时钟定位，不另起计时器。约束变化时直接使用本帧排版后的宽度。
class _PreviewScroll extends FlowDelegate {
  _PreviewScroll(this.position, this.start, this.duration)
    : super(repaint: position);

  final ValueListenable<Duration> position;
  final Duration start;
  final Duration duration;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints(maxHeight: constraints.maxHeight);

  @override
  void paintChildren(FlowPaintingContext context) {
    final size = context.getChildSize(0)!;
    final overflow = size.width - context.size.width;
    var offset = 0.0;
    if (overflow > 0) {
      final elapsed = (position.value - start).inMicroseconds;
      final total = duration.inMicroseconds;
      // 留出读句首和句尾的时间，短句按比例缩短停留。
      final hold = math.min(300000, total ~/ 10);
      final progress = ((elapsed - hold) / (total - hold * 2)).clamp(0.0, 1.0);
      offset = overflow * progress;
    }
    context.paintChild(
      0,
      transform: Matrix4.translationValues(
        -offset,
        (context.size.height - size.height) / 2,
        0,
      ),
    );
  }

  @override
  bool shouldRepaint(_PreviewScroll oldDelegate) =>
      position != oldDelegate.position ||
      start != oldDelegate.start ||
      duration != oldDelegate.duration;
}

const _lyricPageInset = 28.0;

class _LyricPlayerPage extends StatefulWidget {
  const _LyricPlayerPage({
    super.key,
    required this.player,
    required this.auth,
    required this.song,
    required this.onQueue,
    this.coverWidth,
    required this.isPageVisible,
    this.onTapBack,
    this.isWatch = false,
    this.fullscreen = false,
    this.onToggleFullscreen,
    this.pageController,
    this.pageIndex = 1,
    this.barHeight,
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onQueue;
  final ValueListenable<double?>? coverWidth;
  final bool isPageVisible;
  final VoidCallback? onTapBack;
  final bool fullscreen;
  final VoidCallback? onToggleFullscreen;
  final PageController? pageController;
  final int pageIndex;

  /// Measured shared-bar height; positions the normal-mode row
  /// above the shared bar without resizing the lyric viewport.
  final ValueListenable<double>? barHeight;

  /// 手表等极小屏：压缩内边距、字号与悬浮按钮尺寸。
  final bool isWatch;

  @override
  State<_LyricPlayerPage> createState() => _LyricPlayerPageState();
}

class _LyricPlayerPageState extends State<_LyricPlayerPage>
    with AutomaticKeepAliveClientMixin, SingleTickerProviderStateMixin {
  // v71: fullscreen <-> default toggle = vertical slide + fade.
  late final AnimationController _fsShift = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    value: 1,
  );
  bool _fsEntering = true;
  _LyricDisplayMode get _preferredDisplayMode =>
      _lyricDisplayModeNotifier.value;
  List<LyricLine> _lastLyrics = const [];

  double get _lyricScale => _lyricScaleNotifier.value;
  bool _showBottomControls = true;
  // v83 default lyric only: fade ends at the visible clip edge,
  // and a return-to-current button floats above the mode row
  // while browsing away. Fullscreen keeps its in-viewport button.
  final _fadeBottomInset = ValueNotifier<double>(0);
  final _fadeTopInset = ValueNotifier<double>(0);
  final _browsingAway = ValueNotifier<bool>(false);
  final _viewportKey = GlobalKey<_LyricViewportState>();
  late bool _playing;

  bool _lastLyricBlurEnabled = false;
  bool _lastIsPreparing = false;

  @override
  void initState() {
    super.initState();
    _playing = widget.player.isPlaying;
    _lastLyrics = widget.player.lyrics;
    _lastLyricBlurEnabled = widget.player.lyricBlurEnabled;
    _lastIsPreparing = widget.player.isPreparing;
    _lyricScaleNotifier.addListener(_onLyricPrefsChanged);
    _lyricDisplayModeNotifier.addListener(_onLyricPrefsChanged);
    _loadLyricPreferences();
    widget.player.addListener(_onPlayerLyricsChanged);
  }

  void _onLyricPrefsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _fadeBottomInset.dispose();
    _fadeTopInset.dispose();
    _browsingAway.dispose();
    _fsShift.dispose();
    _lyricScaleNotifier.removeListener(_onLyricPrefsChanged);
    _lyricDisplayModeNotifier.removeListener(_onLyricPrefsChanged);
    widget.player.removeListener(_onPlayerLyricsChanged);
    super.dispose();
  }

  void _onPlayerLyricsChanged() {
    final blurChanged = widget.player.lyricBlurEnabled != _lastLyricBlurEnabled;
    final preparingChanged = widget.player.isPreparing != _lastIsPreparing;
    if (widget.player.lyrics != _lastLyrics ||
        blurChanged ||
        _playing != widget.player.isPlaying ||
        preparingChanged) {
      _playing = widget.player.isPlaying;
      _lastLyrics = widget.player.lyrics;
      _lastLyricBlurEnabled = widget.player.lyricBlurEnabled;
      _lastIsPreparing = widget.player.isPreparing;
      setState(() {});
    }
  }

  Future<void> _loadLyricPreferences() => _loadLyricPrefsOnce();

  Future<void> _setPreferredDisplayMode(_LyricDisplayMode mode) =>
      _setLyricDisplayModeGlobal(mode);

  @override
  bool get wantKeepAlive => true;

  @override
  void didUpdateWidget(covariant _LyricPlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fullscreen != widget.fullscreen) {
      _fsEntering = widget.fullscreen;
      _fsShift.forward(from: 0);
    }
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_onPlayerLyricsChanged);
      widget.player.addListener(_onPlayerLyricsChanged);
    }
  }

  Widget _lyricModePill({
    required String label,
    required IconData icon,
    required bool active,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    final color = !enabled
        ? Colors.white.withValues(alpha: .28)
        : active
        ? Colors.white
        : Colors.white.withValues(alpha: .62);
    return Material(
      color: active && enabled
          ? Colors.white.withValues(alpha: .18)
          : Colors.transparent,
      shape: CircleBorder(
        side: BorderSide(
          color: Colors.white.withValues(alpha: active && enabled ? .55 : .28),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: enabled ? onTap : null,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Center(
            // Icon only (no text label), per user request; label is
            // kept as the semantics/tooltip text.
            child: Tooltip(
              message: label,
              child: Icon(icon, size: 19, color: color),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final availableModes = _availableLyricDisplayModes(widget.player.lyrics);
    final displayMode = _resolveLyricDisplayMode(
      widget.player.lyrics,
      _preferredDisplayMode,
    );

    // v77: constant lyric viewport. Fullscreen toggle no longer
    // animates padding/size (that resized + repainted the whole
    // lyric view every frame) and no whole-page Opacity saveLayer.
    // The viewport keeps its fullscreen height; in normal mode a
    // bottom clip + upward translate (compositor only) reproduce
    // the old shorter viewport and anchor position exactly.
    final viewport = _LyricViewport(
      key: _viewportKey,
      fullscreen: widget.fullscreen,
      fadeBottomInsetListenable: _fadeBottomInset,
      fadeTopInsetListenable: _fadeTopInset,
      onBrowsingAwayChanged: (v) {
        if (_browsingAway.value != v) _browsingAway.value = v;
      },
      player: widget.player,
      lyrics: widget.player.lyrics,
      isPreparing: widget.player.isPreparing,
      displayMode: displayMode,
      isPageVisible: widget.isPageVisible,
      lyricScale: _lyricScale,
      compact: widget.isWatch,
      // v77: tapping blank lyric area no longer exits fullscreen;
      // only the shrink button / top back arrow do.
      onEmptyTap: widget.fullscreen
          ? () {}
          : widget.onTapBack ??
                () =>
                    setState(() => _showBottomControls = !_showBottomControls),
    );
    final modeRow = widget.isWatch
        ? null
        : Row(
            children: [
              _lyricModePill(
                label: '歌词全屏',
                icon: Icons.fullscreen_rounded,
                active: false,
                enabled: widget.onToggleFullscreen != null,
                onTap: () => widget.onToggleFullscreen?.call(),
              ),
              const Spacer(),
              _lyricModePill(
                label: '翻译',
                icon: Icons.translate_rounded,
                active: displayMode == _LyricDisplayMode.lyricsWithTranslation,
                enabled: availableModes.contains(
                  _LyricDisplayMode.lyricsWithTranslation,
                ),
                onTap: () => _setPreferredDisplayMode(
                  displayMode == _LyricDisplayMode.lyricsWithTranslation
                      ? _LyricDisplayMode.lyricsOnly
                      : _LyricDisplayMode.lyricsWithTranslation,
                ),
              ),
              const SizedBox(width: 8),
              _lyricModePill(
                label: '发音',
                icon: Icons.record_voice_over_rounded,
                active: displayMode == _LyricDisplayMode.lyricsWithRomanization,
                enabled: availableModes.contains(
                  _LyricDisplayMode.lyricsWithRomanization,
                ),
                onTap: () => _setPreferredDisplayMode(
                  displayMode == _LyricDisplayMode.lyricsWithRomanization
                      ? _LyricDisplayMode.lyricsOnly
                      : _LyricDisplayMode.lyricsWithRomanization,
                ),
              ),
            ],
          );
    Widget page(double barH) => AnimatedBuilder(
      animation: _fsShift,
      builder: (context, _) {
        final t = Curves.easeInOutCubic.transform(_fsShift.value);
        final progress = widget.fullscreen ? t : 1 - t;
        // Vertical slide retained (v71), fade only on the small
        // mode row below -- never the whole page.
        final dy = (1 - t) * (_fsEntering ? 28.0 : -28.0);
        // v83: default lyric bottom expands downward closer to
        // the controls: visible bottom (stackH - 1.43*inset) now
        // lands at the mode-row top instead of ~65dp above it.
        final inset = widget.isWatch
            ? 0.0
            : (1 - progress) * ((barH - 28).clamp(0.0, double.infinity) / 1.43);
        if ((_fadeBottomInset.value - inset).abs() > .5) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _fadeBottomInset.value = inset;
          });
        }
        // v84: default lyric top boundary moves down a bit
        // (24dp clip + fade start); fullscreen settles at 0.
        final topInset = widget.isWatch ? 0.0 : (1 - progress) * 24.0;
        if ((_fadeTopInset.value - topInset).abs() > .5) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _fadeTopInset.value = topInset;
          });
        }
        return Padding(
          padding: widget.isWatch
              ? const EdgeInsets.fromLTRB(6, 2, 6, 6)
              : const EdgeInsets.fromLTRB(
                  _lyricPageInset,
                  8,
                  _lyricPageInset,
                  6,
                ),
          child: Stack(
            children: [
              Positioned.fill(
                child: Transform.translate(
                  offset: Offset(0, dy - inset * .43),
                  child: ClipRect(
                    clipper: _BottomInsetClipper(inset, topInset: topInset),
                    child: viewport,
                  ),
                ),
              ),
              if (modeRow != null && progress < 1)
                ValueListenableBuilder<bool>(
                  valueListenable: _browsingAway,
                  builder: (context, browsing, _) => browsing
                      ? Positioned(
                          right: 0,
                          bottom: (barH - 68).clamp(0.0, double.infinity) + 48,
                          child: Transform.translate(
                            offset: Offset(0, dy + progress * 28),
                            child: Opacity(
                              opacity: (1 - progress).clamp(0.0, 1.0),
                              child: IgnorePointer(
                                ignoring: progress > .5,
                                child: _GlassIconButton(
                                  tooltip: '回到当前歌词',
                                  onPressed: () => _viewportKey.currentState
                                      ?.returnToCurrentLine(),
                                  icon: Icons.my_location_rounded,
                                ),
                              ),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              if (modeRow != null && progress < 1)
                Positioned(
                  left: 0,
                  right: 0,
                  // Above the shared bar (page bottom is the
                  // constant 68 reserve above the screen bottom).
                  bottom: (barH - 68).clamp(0.0, double.infinity),
                  child: Transform.translate(
                    offset: Offset(0, dy + progress * 28),
                    child: Opacity(
                      opacity: (1 - progress).clamp(0.0, 1.0),
                      child: IgnorePointer(
                        ignoring: progress > .5,
                        child: modeRow,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
    final barHeight = widget.barHeight;
    if (barHeight == null) return page(220);
    return ValueListenableBuilder<double>(
      valueListenable: barHeight,
      builder: (context, barH, _) => page(barH),
    );
  }
}

/// Clips [inset] dp off the bottom without changing layout size.
class _BottomInsetClipper extends CustomClipper<Rect> {
  const _BottomInsetClipper(this.inset, {this.topInset = 0});
  final double inset;
  final double topInset;
  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    0,
    topInset.clamp(0, size.height),
    size.width,
    (size.height - inset).clamp(0, size.height),
  );
  @override
  bool shouldReclip(_BottomInsetClipper old) =>
      old.inset != inset || old.topInset != topInset;
}

class _LyricViewport extends StatefulWidget {
  const _LyricViewport({
    super.key,
    this.fullscreen = false,
    this.fadeBottomInsetListenable,
    this.fadeTopInsetListenable,
    this.onBrowsingAwayChanged,
    required this.onEmptyTap,
    required this.player,
    required this.lyrics,
    required this.isPreparing,
    required this.displayMode,
    required this.isPageVisible,
    required this.lyricScale,
    this.compact = false,
  });

  final bool fullscreen;
  final ValueListenable<double>? fadeBottomInsetListenable;
  final ValueListenable<double>? fadeTopInsetListenable;
  final ValueChanged<bool>? onBrowsingAwayChanged;
  final VoidCallback onEmptyTap;
  final PlayerController player;
  final List<LyricLine> lyrics;
  final bool isPreparing;
  final _LyricDisplayMode displayMode;
  final bool isPageVisible;
  final double lyricScale;

  /// 手表等极小屏：整体缩小歌词字号与行距。
  final bool compact;

  @override
  State<_LyricViewport> createState() => _LyricViewportState();
}

const double _lyricAnchorFraction = 0.43;

class _LyricViewportState extends State<_LyricViewport>
    with SingleTickerProviderStateMixin {
  static const double _lyricBlurSigma = 3.4;
  static const double _lyricBlurStep = 1.2;

  late final _PlayerLyricController _lyricController;
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    _lyricController = _PlayerLyricController();
    _lyricController.setOnTapLineCallback(_jumpToLine);

    _syncLyrics();
    _lyricController.isSelectingNotifier.addListener(_reportBrowsing);
    _lyricController.selectedIndexNotifier.addListener(_reportBrowsing);
    _lyricController.activeIndexNotifiter.addListener(_reportBrowsing);
    _ticker = createTicker(_onTick);
    widget.player.addListener(_syncTicker);
    if (widget.isPageVisible) _lyricController.markSnap();
    _syncTicker();
    _lyricController.clearSnap();
  }

  @override
  void didUpdateWidget(covariant _LyricViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_syncTicker);
      widget.player.addListener(_syncTicker);
    }
    if (widget.lyrics.isEmpty) {
      _lyricController.resetForEmptyLyrics();
    } else if (oldWidget.isPageVisible && !widget.isPageVisible) {
      _lyricController.stopSelection();
    }
    // Entering the lyric page: the sync in _syncTicker below jumps
    // the stale active index to the current line. Mark it as a snap
    // (consumed synchronously by the view, cleared right after so a
    // no-change sync cannot eat the next normal line switch).
    final enteringLyricPage = !oldWidget.isPageVisible && widget.isPageVisible;
    if (enteringLyricPage) _lyricController.markSnap();
    if (oldWidget.lyrics != widget.lyrics ||
        oldWidget.displayMode != widget.displayMode) {
      _syncLyrics();
    }
    _syncTicker();
    if (enteringLyricPage) _lyricController.clearSnap();
  }

  @override
  void dispose() {
    _lyricController.isSelectingNotifier.removeListener(_reportBrowsing);
    _lyricController.selectedIndexNotifier.removeListener(_reportBrowsing);
    _lyricController.activeIndexNotifiter.removeListener(_reportBrowsing);
    widget.player.removeListener(_syncTicker);
    _ticker.dispose();
    _lyricController.dispose();
    super.dispose();
  }

  void _reportBrowsing() {
    widget.onBrowsingAwayChanged?.call(
      _lyricController.isSelectingNotifier.value &&
          _lyricController.selectedIndexNotifier.value !=
              _lyricController.activeIndexNotifiter.value,
    );
  }

  void returnToCurrentLine() => _lyricController.stopSelection();

  void _jumpToLine(Duration time) {
    _lyricController.markTapJump(time);
    _lyricController.stopSelection();
    unawaited(widget.player.seek(widget.player.lyricSeekTarget(time)));
  }

  void _syncLyrics() {
    final lyrics = widget.lyrics;
    if (lyrics.isEmpty) return;
    final showTranslation =
        widget.displayMode == _LyricDisplayMode.lyricsWithTranslation;
    final showRomanization =
        widget.displayMode == _LyricDisplayMode.lyricsWithRomanization;
    _lyricController.loadLyricModel(
      convertToFlutterLyricModel(
        lyrics,
        showTranslation: showTranslation,
        showRomanization: showRomanization,
      ),
    );
  }

  void _syncTicker() {
    final visible =
        widget.isPageVisible &&
        widget.lyrics.isNotEmpty &&
        !widget.player.isScrubbing;
    // 同步离散的进度变化（切页、暂停、seek、歌词加载），无需启动帧循环。
    if (visible) _lyricController.syncPosition(widget.player);
    final shouldTick = visible && widget.player.isPlaying;
    if (shouldTick && !_ticker.isActive) {
      _ticker.start();
    } else if (!shouldTick && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted || widget.player.isScrubbing) {
      return;
    }
    _lyricController.setProgress(widget.player.lyricPosition);
  }

  @override
  Widget build(BuildContext context) {
    final lyrics = widget.lyrics;
    if (lyrics.isEmpty) {
      return Center(
        child: Text(
          widget.isPreparing ? '正在准备音乐...' : '暂无歌词',
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w800,
            fontSize: widget.compact ? 15 : null,
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // 手机两侧各留 7.5%，扣除页面外层边距。其他布局保留原内边距。
        var inset = widget.compact ? 8.0 : 20.0;
        if (_isPhonePortrait(context)) {
          final pageWidth = constraints.maxWidth + 2 * _lyricPageInset;
          // Keep text + its blur clear of the left edge (was ~7.5%,
          // blurred glyphs looked clipped on narrow screens).
          inset = math.max(6.0, pageWidth * .082 - _lyricPageInset);
        }
        return _buildLyrics(context, lyrics, inset);
      },
    );
  }

  Widget _buildLyrics(
    BuildContext context,
    List<LyricLine> lyrics,
    double inset,
  ) {
    final scale = widget.lyricScale;
    // 手表等极小屏上再乘一个基础缩小系数，避免一行歌词占满整屏。
    final baseScale = widget.compact ? .58 : 1.0;
    // v13 unified size: layout/wrap at 33, non-current drawn at 30,
    // current only 10% larger (was 38 vs 30).
    final mainFontSize = 33.0 * scale * baseScale;
    final inactiveFontSize = 30.0 * scale * baseScale;
    final subtitleFontSize = 20.0 * scale * baseScale;

    final lyricStyle = LyricStyles.default1.copyWith(
      textStyle: Theme.of(context).textTheme.headlineSmall!.copyWith(
        color: Colors.white.withValues(alpha: .42),
        fontSize: inactiveFontSize,
        height: 1.24,
        fontWeight: FontWeight.w400,
        letterSpacing: 0,
      ),
      activeStyle: Theme.of(context).textTheme.headlineMedium!.copyWith(
        color: Colors.white.withValues(alpha: .55),
        fontSize: mainFontSize,
        height: 1.24,
        fontWeight: FontWeight.w500,
        letterSpacing: 0,
      ),
      translationStyle: Theme.of(context).textTheme.titleLarge!.copyWith(
        color: Colors.white.withValues(alpha: .40),
        fontSize: subtitleFontSize,
        height: 1.3,
        fontWeight: FontWeight.w400,
      ),
      translationActiveColor: Colors.white.withValues(alpha: .95),
      lineGap: 28 * scale * baseScale,
      translationLineGap: 6 * scale * baseScale,
      contentPadding: EdgeInsets.symmetric(
        horizontal: inset,
        vertical: 40 * scale * baseScale,
      ),
      activeLineResumeDuration: const Duration(milliseconds: 8000),
      anchorPosition: _lyricAnchorFraction,
      activeAnchorPosition: _lyricAnchorFraction,
      fadeRange: widget.fullscreen
          ? FadeRange(top: 90, bottom: 80)
          : FadeRange(top: 130, bottom: 130),
      textAlign: TextAlign.left,
      contentAlignment: CrossAxisAlignment.start,
      activeHighlightColor: Colors.white,
      activeHighlightTailGradientWidth: 16 * scale * baseScale,
      // 开启行切换动画：上一句缩小淡出、下一句放大淡入并平滑过渡颜色。
      enableSwitchAnimation: true,
      switchEnterDuration: const Duration(milliseconds: 460),
      switchExitDuration: const Duration(milliseconds: 500),
      switchEnterCurve: Curves.easeInOutCubic,
      switchExitCurve: Curves.easeOutCubic,
      scrollDuration: const Duration(milliseconds: 500),
      scrollDurationMap: {
        0: Duration(milliseconds: 500),
        200: Duration(milliseconds: 820),
        450: Duration(milliseconds: 980),
        800: Duration(milliseconds: 1120),
      },
      scrollCurve: const Cubic(0.45, 0.0, 0.25, 1.0),
    );

    final blurEnabled = widget.player.lyricBlurEnabled;
    final maxBlurSigma = blurEnabled ? _lyricBlurSigma : 0.0;
    final blurStep = blurEnabled ? _lyricBlurStep : 0.0;

    final lyricView = BlurredLyricView(
      fadeBottomInsetListenable: widget.fullscreen
          ? null
          : widget.fadeBottomInsetListenable,
      // Always passed: value interpolates 24 -> 0 with the
      // fullscreen toggle and settles at 0 in fullscreen.
      fadeTopInsetListenable: widget.fadeTopInsetListenable,
      isTapJumpPending: () => _lyricController.tapJumpPending,
      onTapJumpConsumed: _lyricController.clearTapJump,
      isSnapPending: () => _lyricController.snapPending,
      onSnapConsumed: _lyricController.clearSnap,
      controller: _lyricController,
      playing: widget.player.isPlaying,
      onEmptyTap: widget.onEmptyTap,
      style: _playbackLyricStyle(lyricStyle),
      maxBlurSigma: maxBlurSigma,
      blurStep: blurStep,
    );

    return _withLyricSelection(
      controller: _lyricController,
      player: widget.player,
      lyrics: lyrics,
      compact: widget.compact,
      jumpToLine: _jumpToLine,
      // Default mode: return button floats in the page overlay
      // (in-viewport one would be clipped). Fullscreen unchanged.
      showReturnButton: widget.fullscreen,
      child: lyricView,
    );
  }
}

Widget _lyricSemantics(
  LyricController controller,
  List<LyricLine> lyrics,
  Widget lyricView,
) {
  return defaultTargetPlatform == TargetPlatform.windows
      // Windows 上避免逐字高频重绘进入 AXTree 竞态崩溃，保留隔离。
      ? ExcludeSemantics(child: lyricView)
      : ListenableBuilder(
          listenable: Listenable.merge([
            controller.activeIndexNotifiter,
            controller.selectedIndexNotifier,
            controller.isSelectingNotifier,
          ]),
          builder: (context, child) {
            final isSelecting = controller.isSelectingNotifier.value;
            final index = isSelecting
                ? controller.selectedIndexNotifier.value
                : controller.activeIndexNotifiter.value;
            final text = index >= 0 && index < lyrics.length
                ? lyrics[index].text
                : '';
            final label = text.isEmpty
                ? '歌词区域'
                : (isSelecting ? '已定位歌词：$text' : '当前歌词：$text');
            return Semantics(
              container: true,
              label: label,
              hint: '上下滑动浏览歌词，点击歌词文字可跳转播放',
              child: child,
            );
          },
          child: ExcludeSemantics(child: lyricView),
        );
}

Widget _withLyricSelection({
  required LyricController controller,
  required PlayerController player,
  required List<LyricLine> lyrics,
  required bool compact,
  ValueListenable<double?>? selectedCenter,
  required ValueChanged<Duration> jumpToLine,
  bool showReturnButton = true,
  required Widget child,
}) {
  return LayoutBuilder(
    builder: (context, constraints) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _lyricSemantics(controller, lyrics, child),
          // 无痕线浏览选句：在目标行右侧浮现轻量化时间与跳转按钮，不画横贯全屏的线。
          ListenableBuilder(
            listenable: Listenable.merge([
              controller.isSelectingNotifier,
              controller.selectedIndexNotifier,
              controller.anchorPositionNotifier,
              ?selectedCenter,
            ]),
            builder: (context, _) {
              final index = controller.selectedIndexNotifier.value;
              if (!controller.isSelectingNotifier.value ||
                  index < 0 ||
                  index >= lyrics.length) {
                return const SizedBox.shrink();
              }
              final line = lyrics[index];
              final time = formatDuration(player.lyricSeekTarget(line.time));
              final anchorY = controller.anchorPositionNotifier.value > 0
                  ? controller.anchorPositionNotifier.value
                  : constraints.maxHeight * _lyricAnchorFraction;
              final maxTop = math.max(
                8.0,
                constraints.maxHeight - (compact ? 44.0 : 118.0),
              );
              final pillTop = (anchorY - (compact ? 16.0 : 20.0)).clamp(
                8.0,
                maxTop,
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    top: selectedCenter == null
                        ? pillTop
                        : (selectedCenter.value ?? anchorY).clamp(
                            18.0,
                            math.max(18.0, constraints.maxHeight - 56),
                          ),
                    right: 0,
                    child: FractionalTranslation(
                      translation: Offset(0, selectedCenter == null ? 0 : -0.5),
                      child: Semantics(
                        button: true,
                        label: '跳转到 $time ${line.text}',
                        child: Tooltip(
                          message: '跳转到 $time',
                          child: Material(
                            color: Colors.white.withValues(alpha: .14),
                            shape: StadiumBorder(
                              side: BorderSide(
                                color: Colors.white.withValues(alpha: .22),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => jumpToLine(line.time),
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 8 : 11,
                                  vertical: compact ? 5 : 7,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      time,
                                      style: TextStyle(
                                        color: Colors.white.withValues(
                                          alpha: .94,
                                        ),
                                        fontSize: compact ? 11 : 12,
                                        fontWeight: FontWeight.w600,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    Icon(
                                      Icons.play_arrow_rounded,
                                      size: compact ? 15 : 17,
                                      color: Colors.white,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (selectedCenter == null && showReturnButton)
                    Positioned(
                      right: 0,
                      bottom: compact ? 38 : 66,
                      child: _GlassIconButton(
                        tooltip: '回到当前歌词',
                        size: compact ? 30 : null,
                        onPressed: controller.stopSelection,
                        icon: Icons.my_location_rounded,
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      );
    },
  );
}

class _LyricText extends StatelessWidget {
  const _LyricText({
    required this.line,
    required this.active,
    this.positionListenable,
    this.styleOverride,
    this.textAlign = TextAlign.start,
    this.singleLine = false,
  });

  final LyricLine line;
  final bool active;
  final ValueListenable<Duration>? positionListenable;
  final TextStyle? styleOverride;
  final TextAlign textAlign;
  final bool singleLine;

  @override
  Widget build(BuildContext context) {
    final style =
        styleOverride ??
        Theme.of(context).textTheme.headlineMedium!.copyWith(
          color: Colors.white,
          fontSize: active ? 34 : 27,
          height: 1.24,
          fontWeight: active ? FontWeight.w900 : FontWeight.w800,
        );

    if (!active || line.words.isEmpty) {
      if (singleLine) {
        return Text(
          line.text,
          textAlign: textAlign,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.visible,
          style: style,
        );
      }
      return Text(line.text, textAlign: textAlign, style: style);
    }

    if (singleLine) {
      return _KaraokeLineView(
        line: line,
        positionListenable: positionListenable,
        style: style,
        baseColor: Colors.white.withValues(alpha: .34),
        activeColor: Colors.white,
        textDirection: Directionality.of(context),
        textAlign: textAlign,
        maxLines: 1,
        maxWidth: double.infinity,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return _KaraokeLineView(
          line: line,
          positionListenable: positionListenable,
          style: style,
          baseColor: Colors.white.withValues(alpha: .34),
          activeColor: Colors.white,
          textDirection: Directionality.of(context),
          textAlign: textAlign,
          maxLines: null,
          maxWidth: constraints.maxWidth,
        );
      },
    );
  }
}

/// 持有并释放 [TextPainter]，同时在排版时预计算每个词的几何框，
/// 避免每帧逐词调用 native `getBoxesForSelection` 与多次全段重绘。
class _KaraokeLineView extends StatefulWidget {
  const _KaraokeLineView({
    required this.line,
    this.positionListenable,
    required this.style,
    required this.baseColor,
    required this.activeColor,
    required this.textDirection,
    required this.textAlign,
    required this.maxLines,
    required this.maxWidth,
  });

  final LyricLine line;
  final ValueListenable<Duration>? positionListenable;
  final TextStyle style;
  final Color baseColor;
  final Color activeColor;
  final TextDirection textDirection;
  final TextAlign textAlign;
  final int? maxLines;
  final double maxWidth;

  @override
  State<_KaraokeLineView> createState() => _KaraokeLineViewState();
}

class _KaraokeLineViewState extends State<_KaraokeLineView> {
  TextPainter? _textPainter;
  TextPainter? _highlightPainter;
  List<List<Rect>> _wordRects = const [];
  int _layoutVersion = 0;

  @override
  void initState() {
    super.initState();
    _rebuildLayout();
  }

  @override
  void didUpdateWidget(covariant _KaraokeLineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.line != widget.line ||
        oldWidget.style != widget.style ||
        oldWidget.baseColor != widget.baseColor ||
        oldWidget.activeColor != widget.activeColor ||
        oldWidget.textDirection != widget.textDirection ||
        oldWidget.textAlign != widget.textAlign ||
        oldWidget.maxLines != widget.maxLines ||
        oldWidget.maxWidth != widget.maxWidth) {
      _rebuildLayout();
    }
  }

  void _rebuildLayout() {
    _textPainter?.dispose();
    _highlightPainter?.dispose();
    final layoutWidth = widget.maxLines == 1
        ? double.infinity
        : widget.maxWidth;
    final basePainter = TextPainter(
      text: TextSpan(
        text: widget.line.text,
        style: widget.style.copyWith(color: widget.baseColor),
      ),
      textDirection: widget.textDirection,
      textAlign: widget.textAlign,
      maxLines: widget.maxLines,
    )..layout(maxWidth: layoutWidth);

    final highlightPainter = TextPainter(
      text: TextSpan(
        text: widget.line.text,
        style: widget.style.copyWith(color: widget.activeColor),
      ),
      textDirection: widget.textDirection,
      textAlign: widget.textAlign,
      maxLines: widget.maxLines,
    )..layout(maxWidth: layoutWidth);

    final rects = <List<Rect>>[];
    var start = 0;
    for (final word in widget.line.words) {
      final end = start + word.text.length;
      final boxes = basePainter.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      );
      rects.add([for (final box in boxes) box.toRect()]);
      start = end;
    }

    _textPainter = basePainter;
    _highlightPainter = highlightPainter;
    _wordRects = rects;
    _layoutVersion++;
  }

  @override
  void dispose() {
    _textPainter?.dispose();
    _highlightPainter?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textPainter = _textPainter!;
    final highlightPainter = _highlightPainter!;
    final width = widget.maxLines == 1 ? textPainter.width : widget.maxWidth;
    return CustomPaint(
      size: Size(width, textPainter.height),
      painter: _KaraokeLinePainter(
        line: widget.line,
        positionListenable: widget.positionListenable,
        textPainter: textPainter,
        highlightPainter: highlightPainter,
        wordRects: _wordRects,
        singleLine: widget.maxLines == 1,
        layoutVersion: _layoutVersion,
      ),
    );
  }
}

class _KaraokeLinePainter extends CustomPainter {
  _KaraokeLinePainter({
    required this.line,
    required this.positionListenable,
    required this.textPainter,
    required this.highlightPainter,
    required this.wordRects,
    required this.singleLine,
    required this.layoutVersion,
  }) : super(repaint: positionListenable);

  final LyricLine line;
  final ValueListenable<Duration>? positionListenable;
  final TextPainter textPainter;
  final TextPainter highlightPainter;
  final List<List<Rect>> wordRects;
  final bool singleLine;
  final int layoutVersion;

  Duration get _currentPosition => positionListenable?.value ?? Duration.zero;

  @override
  void paint(Canvas canvas, Size size) {
    final currentPos = _currentPosition;
    final words = line.words;
    if (singleLine) {
      // 单行卡拉OK只需计算最右高亮边界，单次 clipRect + 单次 paint 完成整行高亮。
      var minLeft = double.infinity;
      var maxRight = 0.0;
      for (var i = 0; i < words.length && i < wordRects.length; i++) {
        final progress = _wordProgress(words[i], currentPos);
        if (progress <= 0) continue;
        for (final rect in wordRects[i]) {
          final right = rect.left + rect.width * progress;
          if (rect.left < minLeft) minLeft = rect.left;
          if (right > maxRight) maxRight = right;
        }
      }
      // 直接跟随逐字高亮的实际像素边界，变速和长停顿时仍能看到当前词。
      final overflow = math.max(0.0, textPainter.width - size.width);
      final offset = (maxRight - size.width / 2).clamp(0.0, overflow);
      canvas.save();
      canvas.translate(-offset, 0);
      textPainter.paint(canvas, Offset.zero);
      if (minLeft < maxRight) {
        _paintGradientHighlight(
          canvas,
          Rect.fromLTRB(minLeft, 0, maxRight, size.height),
          maxRight,
          size.height * 0.9,
        );
      }
      canvas.restore();
      return;
    }

    textPainter.paint(canvas, Offset.zero);
    for (var i = 0; i < words.length && i < wordRects.length; i++) {
      final progress = _wordProgress(words[i], currentPos);
      if (progress <= 0) continue;
      for (final rect in wordRects[i]) {
        final clipWidth = rect.width * progress;
        if (clipWidth <= 0) continue;
        if (progress >= 1) {
          canvas.save();
          canvas.clipRect(rect);
          highlightPainter.paint(canvas, Offset.zero);
          canvas.restore();
        } else {
          _paintGradientHighlight(
            canvas,
            Rect.fromLTWH(rect.left, rect.top, clipWidth, rect.height),
            rect.left + clipWidth,
            rect.height * 0.9,
          );
        }
      }
    }
  }

  /// Salt-style karaoke edge: solid white behind, gradient fading
  /// across the character being sung into the grey unsung text.
  void _paintGradientHighlight(
    Canvas canvas,
    Rect bounds,
    double edgeX,
    double fadeWidth,
  ) {
    if (bounds.width <= 0 || bounds.height <= 0) return;
    final fadeStart = (edgeX - fadeWidth).clamp(bounds.left, bounds.right);
    canvas.saveLayer(bounds, Paint());
    canvas.save();
    canvas.clipRect(bounds);
    highlightPainter.paint(canvas, Offset.zero);
    canvas.restore();
    final gradientRect = Rect.fromLTRB(
      fadeStart,
      bounds.top,
      edgeX,
      bounds.bottom,
    );
    if (gradientRect.width > 0) {
      // Fade only the tail strip of the highlight layer.
      canvas.drawRect(
        gradientRect,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = const LinearGradient(
            colors: [Colors.white, Colors.transparent],
          ).createShader(gradientRect),
      );
    }
    canvas.restore();
  }

  double _wordProgress(LyricWord word, Duration currentPos) {
    if (currentPos < word.time) return 0;
    final durationMs = word.duration.inMilliseconds;
    if (durationMs <= 0) return 1;
    final elapsed = currentPos.inMilliseconds - word.time.inMilliseconds;
    return (elapsed / durationMs).clamp(0, 1).toDouble();
  }

  @override
  bool shouldRepaint(covariant _KaraokeLinePainter oldDelegate) {
    return oldDelegate.positionListenable != positionListenable ||
        oldDelegate.layoutVersion != layoutVersion ||
        oldDelegate.line != line;
  }
}

/// 只改变手指下面的白点，轨道、命中范围和高潮标记的坐标保持不变。
class _SeekThumb extends RoundSliderThumbShape {
  const _SeekThumb({required super.enabledThumbRadius});

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final radius = enabledThumbRadius - .5 + 3 * activationAnimation.value;
    context.canvas.drawCircle(
      center,
      radius,
      Paint()..color = sliderTheme.thumbColor!,
    );
  }
}

class _Progress extends StatefulWidget {
  const _Progress({
    required this.player,
    this.bright = false,
    this.compact = false,
    this.inlineTimes = false,
  });

  final PlayerController player;
  final bool bright;
  final bool compact;
  final bool inlineTimes;

  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> {
  Song? _draggingSong;
  int? _draggingRequestSerial;

  bool _sameTrack(Song? a, Song? b) {
    if (a == null || b == null) return false;
    return a.source == b.source && a.id == b.id && a.hash == b.hash;
  }

  bool _isDragValid() {
    return _draggingSong != null &&
        _sameTrack(_draggingSong, widget.player.currentSong) &&
        _draggingRequestSerial == widget.player.playRequestSerial;
  }

  void _clearDrag() {
    _draggingSong = null;
    _draggingRequestSerial = null;
  }

  void _onSliderChangeStart(double _) {
    _draggingSong = widget.player.currentSong;
    _draggingRequestSerial = widget.player.playRequestSerial;
  }

  void _onSliderChanged(double value) {
    if (_draggingSong == null) {
      _draggingSong = widget.player.currentSong;
      _draggingRequestSerial = widget.player.playRequestSerial;
    }
    if (!_isDragValid()) return;
    widget.player.previewSeek(Duration(milliseconds: value.round()));
  }

  void _onSliderChangeEnd(double value) {
    final dragSong = _draggingSong;
    final dragSerial = _draggingRequestSerial;
    final valid = _isDragValid();
    _clearDrag();
    if (!valid) return;
    unawaited(
      widget.player.seek(
        Duration(milliseconds: value.round()),
        expectedSong: dragSong,
        expectedPlayRequest: dragSerial,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final bright = widget.bright;
    final compact = widget.compact;
    final textColor = bright
        ? Colors.white.withValues(alpha: .82)
        : Theme.of(context).colorScheme.onSurfaceVariant;
    final timeStyle = TextStyle(
      color: textColor,
      fontSize: widget.inlineTimes ? 12 : (compact ? 10 : 11),
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final sliderThemeData = SliderTheme.of(context).copyWith(
      trackHeight: compact ? 2 : 2,
      thumbShape: _SeekThumb(enabledThumbRadius: compact ? 3 : 2.5),
      overlayShape: RoundSliderOverlayShape(overlayRadius: compact ? 9 : 12),
      activeTrackColor: bright
          ? Colors.white.withValues(alpha: .92)
          : Theme.of(context).colorScheme.primary,
      inactiveTrackColor: bright
          ? Colors.white.withValues(alpha: .20)
          : Theme.of(context).colorScheme.surfaceContainerHighest,
      thumbColor: bright
          ? Colors.white
          : Theme.of(context).colorScheme.onSurface,
    );

    // 外层仅订阅歌曲时长与高潮点（每首歌变化一次），避免 5Hz 进度推进反复触发
    // LayoutBuilder、Overlay.wrap 与总时长文本重建；内层仅更新 Slider 与按秒变化的当前时间。
    return RepaintBoundary(
      child: ListenableSelector<({Duration duration, int? climaxMs})>(
        listenable: player,
        selector: () {
          final climax = player.climax;
          return (
            duration: player.duration,
            climaxMs: climax != null && climax.isValid
                ? climax.startTime.inMilliseconds
                : null,
          );
        },
        builder: (context, meta, _) {
          final max = meta.duration.inMilliseconds <= 0
              ? 1.0
              : meta.duration.inMilliseconds.toDouble();
          final climaxFraction =
              meta.climaxMs != null && max > 0 && meta.climaxMs! <= max.toInt()
              ? meta.climaxMs! / max
              : null;

          Widget sliderChild = TickerAwareListenableBuilder(
            listenable: player.positionNotifier,
            builder: (context, _) {
              final value = player.positionNotifier.value.inMilliseconds
                  .clamp(0, max.toInt())
                  .toDouble();
              return Slider(
                value: value,
                max: max,
                onChangeStart: _onSliderChangeStart,
                onChanged: _onSliderChanged,
                onChangeEnd: _onSliderChangeEnd,
              );
            },
          );
          if (defaultTargetPlatform == TargetPlatform.macOS) {
            // macOS 切换播放页时同步移除滑块与其 OverlayPortal，避免 AXTree 竞态；
            // 将 Overlay.wrap 置于 5Hz 监听之外，保持相同卸载语义且避免逐次触发布局。
            sliderChild = Overlay.wrap(
              alwaysSizeToContent: true,
              child: sliderChild,
            );
          }

          final slider = LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final trackInset = widget.inlineTimes
                  ? 12.0
                  : (compact ? 3.0 : 4.0);
              final dotSize = compact ? 5.0 : 6.0;
              return Stack(
                alignment: Alignment.centerLeft,
                clipBehavior: Clip.none,
                children: [
                  SliderTheme(data: sliderThemeData, child: sliderChild),
                  if (climaxFraction != null)
                    // 用 Stack 的 Alignment 定位垂直方向，而不是写死 top 值：
                    // Slider 的实际高度随主题 / 紧凑档变化，硬编码会错位（手表上会跑到轨道下方）。
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: EdgeInsets.only(
                          left:
                              trackInset +
                              climaxFraction * (width - 2 * trackInset) -
                              dotSize / 2,
                        ),
                        child: IgnorePointer(
                          child: Container(
                            width: dotSize,
                            height: dotSize,
                            decoration: BoxDecoration(
                              color: bright
                                  ? Colors.white
                                  : Theme.of(context).colorScheme.primary,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: bright
                                    ? Colors.black.withValues(alpha: .4)
                                    : Colors.white,
                                width: 1.2,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          );
          final elapsed = ListenableSelector<String>(
            listenable: player.positionNotifier,
            selector: () => formatDuration(player.positionNotifier.value),
            builder: (context, elapsed, _) => Text(elapsed, style: timeStyle),
          );
          final duration = Text(
            formatDuration(meta.duration),
            style: timeStyle,
          );
          if (widget.inlineTimes) {
            return Row(
              children: [
                elapsed,
                const SizedBox(width: 6),
                Expanded(child: slider),
                const SizedBox(width: 6),
                duration,
              ],
            );
          }
          return Column(
            children: [
              slider,
              Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 2 : 4),
                child: Row(children: [elapsed, const Spacer(), duration]),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Controls extends StatefulWidget {
  const _Controls({
    required this.player,
    required this.onQueue,
    this.bright = false,
    this.compactOverride = false,
    this.denseOverride = false,
  });

  final PlayerController player;
  final VoidCallback onQueue;
  final bool bright;
  final bool compactOverride;
  final bool denseOverride;

  @override
  State<_Controls> createState() => _ControlsState();
}

class _ControlsState extends State<_Controls> {
  late bool _isPlaying;
  late String _playbackModeLabel;
  late bool _isBuffering;

  @override
  void initState() {
    super.initState();
    _isPlaying = widget.player.isPlaying;
    _playbackModeLabel = widget.player.playbackModeLabel;
    _isBuffering = widget.player.isBuffering;
    widget.player.addListener(_onPlayerChanged);
  }

  @override
  void didUpdateWidget(covariant _Controls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_onPlayerChanged);
      _isPlaying = widget.player.isPlaying;
      _playbackModeLabel = widget.player.playbackModeLabel;
      _isBuffering = widget.player.isBuffering;
      widget.player.addListener(_onPlayerChanged);
    }
  }

  @override
  void dispose() {
    widget.player.removeListener(_onPlayerChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    final newIsPlaying = widget.player.isPlaying;
    final newPlaybackMode = widget.player.playbackModeLabel;
    final newIsBuffering = widget.player.isBuffering;

    if (newIsPlaying != _isPlaying ||
        newPlaybackMode != _playbackModeLabel ||
        newIsBuffering != _isBuffering) {
      setState(() {
        _isPlaying = newIsPlaying;
        _playbackModeLabel = newPlaybackMode;
        _isBuffering = newIsBuffering;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.bright
        ? Colors.white
        : Theme.of(context).colorScheme.onSurface;
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.width > size.height;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = widget.compactOverride || constraints.maxWidth < 360;
        final dense = widget.denseOverride;
        // 超大按钮仅在车机模式开启时使用，普通横屏用标准尺寸。
        final isCar = isLandscape && ThemeController.instance.carModeEnabled;
        final edgeButtonSize = dense
            ? 34.0
            : (isCar ? 52.0 : (compact ? 38.0 : 42.0));
        final edgeIconSize = dense
            ? 20.0
            : (isCar ? 30.0 : (compact ? 22.0 : 24.0));
        final skipButtonSize = dense
            ? 42.0
            : (isCar ? 64.0 : (compact ? 46.0 : 50.0));
        final skipIconSize = dense
            ? 31.0
            : (isCar ? 44.0 : (compact ? 35.0 : 39.0));
        final playButtonSize = dense
            ? 56.0
            : (isCar ? 86.0 : (compact ? 64.0 : 72.0));
        final playIconSize = dense
            ? 42.0
            : (isCar ? 58.0 : (compact ? 46.0 : 52.0));
        final gap = dense ? 3.0 : (isCar ? 18.0 : (compact ? 6.0 : 10.0));
        final playFill = widget.bright
            ? Colors.white
            : Theme.of(context).colorScheme.onSurface;
        final playInk = widget.bright
            ? const Color(0xFF111216)
            : Theme.of(context).colorScheme.surface;

        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox.square(
              dimension: edgeButtonSize,
              child: PlaybackModeButton(
                player: widget.player,
                color: color,
                iconSize: edgeIconSize,
              ),
            ),
            SizedBox(width: gap),
            SizedBox.square(
              dimension: skipButtonSize,
              child: IconButton(
                tooltip: '上一首',
                color: color,
                iconSize: skipIconSize,
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  shape: const CircleBorder(),
                  splashFactory: InkRipple.splashFactory,
                ),
                onPressed: widget.player.previous,
                icon: const Icon(Icons.skip_previous_rounded),
              ),
            ),
            SizedBox(width: gap),
            SizedBox.square(
              dimension: playButtonSize,
              child: Material(
                color: playFill,
                shape: const CircleBorder(),
                child: IconButton(
                  tooltip: _isPlaying ? '暂停' : '播放',
                  color: playInk,
                  iconSize: playIconSize,
                  padding: EdgeInsets.zero,
                  style: IconButton.styleFrom(
                    shape: const CircleBorder(),
                    splashFactory: InkRipple.splashFactory,
                  ),
                  onPressed: widget.player.togglePlay,
                  icon: _PlayPauseIcon(
                    isPlaying: _isPlaying,
                    isBuffering: _isBuffering,
                    spinnerSize: playIconSize * .58,
                    color: playInk,
                  ),
                ),
              ),
            ),
            SizedBox(width: gap),
            SizedBox.square(
              dimension: skipButtonSize,
              child: IconButton(
                tooltip: '下一首',
                color: color,
                iconSize: skipIconSize,
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  shape: const CircleBorder(),
                  splashFactory: InkRipple.splashFactory,
                ),
                onPressed: widget.player.next,
                icon: const Icon(Icons.skip_next_rounded),
              ),
            ),
            SizedBox(width: gap),
            SizedBox.square(
              dimension: edgeButtonSize,
              child: IconButton(
                tooltip: '播放列表',
                color: color,
                iconSize: edgeIconSize,
                padding: EdgeInsets.zero,
                onPressed: widget.onQueue,
                icon: const Icon(Icons.queue_music_rounded),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Play/pause icon that only swaps to a buffering spinner after
/// buffering has lasted a while. A tap-lyric seek buffers for a
/// few hundred ms; swapping the pause icon for a spinner and
/// back in that window made the whole bottom bar look like it
/// flashed. Brief buffering keeps the play/pause icon.
class _PlayPauseIcon extends StatefulWidget {
  const _PlayPauseIcon({
    required this.isPlaying,
    required this.isBuffering,
    required this.spinnerSize,
    required this.color,
  });

  final bool isPlaying;
  final bool isBuffering;
  final double spinnerSize;
  final Color color;

  @override
  State<_PlayPauseIcon> createState() => _PlayPauseIconState();
}

class _PlayPauseIconState extends State<_PlayPauseIcon> {
  Timer? _timer;
  bool _showSpinner = false;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _PlayPauseIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isBuffering != widget.isBuffering) _sync();
  }

  void _sync() {
    _timer?.cancel();
    _timer = null;
    if (widget.isBuffering) {
      _timer = Timer(const Duration(milliseconds: 700), () {
        if (mounted && widget.isBuffering) {
          setState(() => _showSpinner = true);
        }
      });
    } else if (_showSpinner) {
      _showSpinner = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_showSpinner && widget.isBuffering) {
      return SizedBox.square(
        dimension: widget.spinnerSize,
        child: CircularProgressIndicator(strokeWidth: 2.4, color: widget.color),
      );
    }
    return Icon(
      widget.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
    );
  }
}

/// Salt-style shared bottom bar: progress, prev/play/next, icon row.
class _SaltBottomBar extends StatelessWidget {
  const _SaltBottomBar({
    required this.player,
    required this.auth,
    required this.song,
    required this.onQueue,
    this.coverWidth,
  });

  final PlayerController player;
  final AuthController auth;
  final Song song;
  final VoidCallback onQueue;

  /// Measured cover width: progress bar is exactly this wide
  /// (left-aligned with the cover), per user request.
  final ValueListenable<double?>? coverWidth;

  @override
  Widget build(BuildContext context) {
    Widget iconBtn(String tip, IconData icon, VoidCallback? onTap) =>
        IconButton(
          tooltip: tip,
          color: Colors.white,
          iconSize: 26,
          onPressed: onTap,
          icon: Icon(icon),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 2, 24, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              Widget bar(double? coverW) {
                final w = coverW == null
                    ? constraints.maxWidth
                    : coverW.clamp(0.0, constraints.maxWidth);
                return Align(
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: w,
                    child: _Progress(player: player, bright: true),
                  ),
                );
              }

              final listenable = coverWidth;
              if (listenable == null) return bar(null);
              return ValueListenableBuilder<double?>(
                valueListenable: listenable,
                builder: (context, coverW, _) => bar(coverW),
              );
            },
          ),
          const SizedBox(height: 8),
          _ExpandIconFade(
            child: ListenableBuilder(
              listenable: player,
              builder: (context, _) => Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: '上一首',
                    color: Colors.white,
                    iconSize: 40,
                    style: IconButton.styleFrom(
                      shape: const CircleBorder(),
                      highlightColor: Colors.white.withValues(alpha: .16),
                      splashFactory: InkRipple.splashFactory,
                    ),
                    onPressed: player.previous,
                    icon: const Icon(Icons.skip_previous_rounded),
                  ),
                  const SizedBox(width: 36),
                  IconButton(
                    tooltip: player.isPlaying ? '暂停' : '播放',
                    color: Colors.white,
                    iconSize: 58,
                    // v66: pressed ripple/highlight circular, not
                    // the default rounded-square IconButton shape.
                    style: IconButton.styleFrom(
                      shape: const CircleBorder(),
                      highlightColor: Colors.white.withValues(alpha: .16),
                      splashFactory: InkRipple.splashFactory,
                    ),
                    onPressed: player.togglePlay,
                    icon: _PlayPauseIcon(
                      isPlaying: player.isPlaying,
                      isBuffering: player.isBuffering,
                      spinnerSize: 34,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 36),
                  IconButton(
                    tooltip: '下一首',
                    color: Colors.white,
                    iconSize: 40,
                    style: IconButton.styleFrom(
                      shape: const CircleBorder(),
                      highlightColor: Colors.white.withValues(alpha: .16),
                      splashFactory: InkRipple.splashFactory,
                    ),
                    onPressed: player.next,
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          _ExpandIconFade(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                PlaybackModeButton(
                  player: player,
                  color: Colors.white,
                  iconSize: 26,
                ),
                iconBtn(
                  '定时关闭',
                  Icons.timer_outlined,
                  () => showSleepTimerSheet(context: context, player: player),
                ),
                iconBtn(
                  '查看评论',
                  Icons.mode_comment_outlined,
                  supportsComments(song)
                      ? () => openCommentPage(context, song)
                      : null,
                ),
                ListenableBuilder(
                  listenable: auth,
                  builder: (context, _) => IconButton(
                    tooltip: auth.isLiked(song) ? '取消收藏' : '收藏',
                    color: auth.isLiked(song) ? Colors.redAccent : Colors.white,
                    iconSize: 26,
                    onPressed:
                        FavoriteAction.canToggle(song) &&
                            !auth.isLikePending(song)
                        ? () => FavoriteAction.toggle(context, auth, song)
                        : null,
                    icon: Icon(
                      auth.isLiked(song)
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// v79: during pill-expand, icons fade in only in the late
/// segment (raw .45-.92) so the cover is the main actor and
/// controls do not pop at full opacity early. Small-area
/// opacity only; background/content stay present, no flash.
/// Settled / no transition: no Opacity layer at all.
class _ExpandIconFade extends StatelessWidget {
  const _ExpandIconFade({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final scope = ExpandFrameScope.maybeOf(context);
    if (scope == null) return child;
    return AnimatedBuilder(
      animation: scope.progress,
      child: child,
      builder: (context, child) {
        final opacity = expandIconOpacity(scope.progress.value);
        if (opacity >= 1) return child!;
        return Opacity(opacity: opacity, child: child);
      },
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    required this.tooltip,
    required this.onPressed,
    required this.icon,
    this.size,
    this.iconColor = Colors.white,
  });

  final String tooltip;
  final VoidCallback? onPressed;
  final IconData icon;
  final Color iconColor;

  /// 传入后按钮按此边长渲染（手表等极小屏使用）；
  /// 为空时保持 IconButton 的默认尺寸与点击热区。
  final double? size;

  @override
  Widget build(BuildContext context) {
    final buttonSize = size ?? 40.0;
    final color = onPressed == null
        ? iconColor.withValues(alpha: .4)
        : iconColor;
    return _ExpandIconFade(
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.white.withValues(alpha: .075),
          shape: CircleBorder(
            side: BorderSide(color: Colors.white.withValues(alpha: .13)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            child: SizedBox.square(
              dimension: buttonSize,
              child: Icon(icon, size: buttonSize * .55, color: color),
            ),
          ),
        ),
      ),
    );
  }
}

class _CommentEntry extends StatelessWidget {
  const _CommentEntry({required this.player, required this.song});

  final PlayerController player;
  final Song song;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final showComments = supportsComments(song);
        final showGame = player.playerGameEnabled;
        if (!showComments && !showGame) {
          return const SizedBox.shrink();
        }
        return Align(
          alignment: Alignment.centerRight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 评论按钮（与进度条右缘对齐）
              if (showComments)
                Tooltip(
                  message: '查看评论',
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      onTap: () => openCommentPage(context, song),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 6,
                        ),
                        child: Icon(
                          Icons.comment_outlined,
                          size: 22,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                  ),
                ),

              if (showComments && showGame) const SizedBox(width: 4),

              // 音乐游戏按钮（默认关闭，可在右上角更多菜单或设置中开启）
              if (showGame)
                Tooltip(
                  message: '音乐游戏',
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => RhythmGamePage(player: player),
                          ),
                        );
                      },
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 6,
                        ),
                        child: Icon(
                          Icons.sports_esports_outlined,
                          size: 22,
                          color: Colors.white54,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

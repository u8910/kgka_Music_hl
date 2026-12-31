import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';

import '../design_tokens.dart';

import 'package:flutter/services.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/download_controller.dart';
import '../../controllers/player_controller.dart';
import '../../controllers/theme_controller.dart';
import '../../controllers/local_music_controller.dart';
import '../../services/cache_service.dart';
import '../../services/app_events.dart';
import '../../services/macos_system_service.dart';
import '../../services/music_api.dart';
import '../widgets/desktop_player_bar.dart';
import '../widgets/liquid_glass_ui.dart';
import '../widgets/mini_player.dart';
import '../widgets/player_expand_transition.dart';

export '../widgets/player_expand_transition.dart' show barExpandGeometry;
import '../widgets/artwork.dart';
import '../widgets/car_left_player_panel.dart';
import '../widgets/player_queue_view.dart';
import '../widgets/toast.dart';
import '../adaptive_layout.dart';
import 'home_page.dart';
import 'library_page.dart';
import 'player_page.dart';
import 'radio_page.dart';
import 'rank_page.dart';
import 'search_page.dart';
import 'settings_page.dart';

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.cache,
    required this.downloads,
    required this.theme,
    required this.localMusic,
    this.playbackRestored,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final CacheService cache;
  final DownloadController downloads;
  final ThemeController theme;
  final LocalMusicController localMusic;
  final Future<void>? playbackRestored;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell>
    with SingleTickerProviderStateMixin {
  var _index = 1; // 0=我的, 1=推荐(首页), 2=电台, 3=排行榜
  final _navigatorKey = GlobalKey<NavigatorState>();

  // 播放页覆盖层与桌面右侧队列抽屉
  final ValueNotifier<({bool visible, bool occluded})> _playerOverlayState =
      ValueNotifier((visible: false, occluded: false));
  bool get _playerVisible => _playerOverlayState.value.visible;
  bool get _shellOccluded => _playerOverlayState.value.occluded;
  bool _waitingForPlayback = false;
  PlayerRoute? _linkedPlayerRoute;
  Route<void>? _settingsRoute;
  Route<void>? _searchRoute;
  bool _desktopQueueVisible = false;
  late final AnimationController _playerController;
  final _dockKey = GlobalKey();
  final _discKey = GlobalKey();
  final _coverKey = GlobalKey();

  /// Fingertip anchor for the Salt-style expand/shrink: the glass bar
  /// grows from where it was touched and, on drag-down, leans toward
  /// the finger while the page top tracks it 1:1.
  final ValueNotifier<Offset?> _touchAnchor = ValueNotifier(null);
  DateTime? _touchAnchorAt;

  void _setTouchAnchor(Offset? pos) {
    _touchAnchor.value = pos;
    _touchAnchorAt = pos == null ? null : DateTime.now();
  }

  // 速度曲线：慢-快-慢 easeInOut，起步柔、中间加速、落定柔。

  static double _inverseExpandCurve(double target) =>
      inverseBarExpandCurve(target);

  static double _dragValueForFraction(double fraction) =>
      barExpandDragValue(fraction);

  /// 手动上滑底栏展开：跟手进度（0=底栏，1=全屏）。
  final ValueNotifier<bool> _dockDragging = ValueNotifier(false);
  double _dockDragFraction = 0;
  var _playerPageIndex = 0;
  double _playerDragStartValue = 1.0; // 手势开始时动画值
  double _playerDragDistance = 0; // 跟随手指的累计拖动距离
  double _playerScreenWidth = 1;
  late List<Widget> _portraitPages;
  late List<Widget> _carPages;

  void _switchToMyTab() => setState(() => _index = 0);

  void _rebuildCachedPages() {
    final homePage = HomePage(
      api: widget.api,
      auth: widget.auth,
      player: widget.player,
      cache: widget.cache,
      theme: widget.theme,
      downloads: widget.downloads,
      localMusic: widget.localMusic,
      onSwitchToMyTab: _switchToMyTab,
    );
    final radioPage = RadioPage(api: widget.api, player: widget.player);
    final rankPage = RankPage(
      api: widget.api,
      auth: widget.auth,
      player: widget.player,
      embedded: true,
    );
    final libraryPage = LibraryPage(
      api: widget.api,
      auth: widget.auth,
      player: widget.player,
      downloads: widget.downloads,
      theme: widget.theme,
      localMusic: widget.localMusic,
    );
    _portraitPages = [homePage, rankPage, radioPage, libraryPage];
    _carPages = [homePage, libraryPage, radioPage, rankPage];
  }

  void _setOverlayState({bool? visible, bool? occluded}) {
    final next = (
      visible: visible ?? _playerVisible,
      occluded: occluded ?? _shellOccluded,
    );
    if (_playerOverlayState.value != next) {
      _playerOverlayState.value = next;
    }
  }

  @override
  void initState() {
    super.initState();
    _rebuildCachedPages();
    _playerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 440),
      reverseDuration: const Duration(milliseconds: 380),
    )..addListener(_syncShellOccluded);
    AppEvents.pendingSearch.addListener(_onSearchRequest);
    widget.auth.addListener(_onSearchRequest);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onSearchRequest());
    AppEvents.openPlayerRequest.addListener(_onOpenPlayerRequest);
    AppEvents.openSettingsRequest.addListener(_onOpenSettingsRequest);
    AppEvents.escapeRequest.addListener(_onEscapeRequest);
    // 冷启动深链（如小部件点击或外部链接）可能早于本组件挂载：统一等待会话与队列恢复。
    widget.auth.addListener(_onOpenPlayerRequest);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onOpenPlayerRequest());
  }

  NavigatorState _activeNavigator(BuildContext context) {
    return _navigatorKey.currentState ??
        Toast.navigatorKey.currentState ??
        Navigator.of(context);
  }

  void _openSearch(BuildContext context, {String initialKeyword = ''}) {
    final navigator = _activeNavigator(context);
    _closePlayer();
    if (_searchRoute?.isCurrent == true && initialKeyword.isEmpty) {
      return;
    }
    final route = MaterialPageRoute<void>(
      builder: (_) => SearchPage(
        api: widget.api,
        auth: widget.auth,
        player: widget.player,
        initialKeyword: initialKeyword,
      ),
    );
    final future = _searchRoute?.isCurrent == true
        ? navigator.pushReplacement(route)
        : navigator.push(route);
    _searchRoute = route;
    future.whenComplete(() {
      if (identical(_searchRoute, route)) _searchRoute = null;
    });
  }

  void _onSearchRequest() {
    final keyword = AppEvents.pendingSearch.value;
    if (!mounted ||
        keyword == null ||
        widget.auth.isRestoring ||
        !widget.auth.isLoggedIn) {
      return;
    }
    AppEvents.pendingSearch.value = null;
    _openSearch(context, initialKeyword: keyword);
  }

  void _onOpenPlayerRequest() {
    if (!mounted || !AppEvents.hasPendingOpenPlayer) return;
    if (widget.auth.isRestoring ||
        !widget.auth.isLoggedIn ||
        _waitingForPlayback) {
      return;
    }
    if (widget.player.currentSong == null && widget.playbackRestored != null) {
      _waitingForPlayback = true;
      unawaited(
        widget.playbackRestored!.whenComplete(() {
          _waitingForPlayback = false;
          _presentLinkedPlayer();
        }),
      );
      return;
    }
    _presentLinkedPlayer();
  }

  void _presentLinkedPlayer() {
    if (!mounted ||
        widget.auth.isRestoring ||
        !widget.auth.isLoggedIn ||
        !AppEvents.consumePendingOpenPlayer()) {
      return;
    }
    if (MacosSystemService.isMacOS) {
      unawaited(MacosSystemService.showMainWindow());
    }
    // 二级页在首页覆盖层之上，使用迷你播放器路由，返回时保留原页面。
    if (widget.player.currentSong != null &&
        ModalRoute.of(context)?.isCurrent == false) {
      if (_linkedPlayerRoute?.isCurrent == true) return;
      final route = PlayerRoute(widget.player, widget.auth);
      _linkedPlayerRoute = route;
      Navigator.of(context, rootNavigator: true).push(route).whenComplete(() {
        if (identical(_linkedPlayerRoute, route)) _linkedPlayerRoute = null;
      });
    } else if (!_playerVisible) {
      _openPlayer();
    }
  }

  void _onOpenSettingsRequest() {
    if (!mounted || widget.auth.isRestoring || !widget.auth.isLoggedIn) return;
    _closePlayer();
    _openSettings(context);
  }

  void _onEscapeRequest() {
    if (!mounted) return;
    _handleEscape();
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.api != widget.api ||
        oldWidget.auth != widget.auth ||
        oldWidget.player != widget.player ||
        oldWidget.cache != widget.cache ||
        oldWidget.downloads != widget.downloads ||
        oldWidget.theme != widget.theme ||
        oldWidget.localMusic != widget.localMusic) {
      if (oldWidget.auth != widget.auth) {
        oldWidget.auth.removeListener(_onSearchRequest);
        oldWidget.auth.removeListener(_onOpenPlayerRequest);
        widget.auth.addListener(_onSearchRequest);
        widget.auth.addListener(_onOpenPlayerRequest);
      }
      _rebuildCachedPages();
    }
  }

  @override
  void dispose() {
    widget.auth.removeListener(_onSearchRequest);
    widget.auth.removeListener(_onOpenPlayerRequest);
    AppEvents.pendingSearch.removeListener(_onSearchRequest);
    AppEvents.openPlayerRequest.removeListener(_onOpenPlayerRequest);
    AppEvents.openSettingsRequest.removeListener(_onOpenSettingsRequest);
    AppEvents.escapeRequest.removeListener(_onEscapeRequest);
    _playerController.removeListener(_syncShellOccluded);
    _playerController.dispose();
    _playerOverlayState.dispose();
    _touchAnchor.dispose();
    _dockDragging.dispose();
    super.dispose();
  }

  void _syncShellOccluded() {
    if ((_playerController.isCompleted || _playerController.isDismissed) &&
        _touchAnchor.value != null) {
      _touchAnchor.value = null;
    }
    final occluded = _playerVisible && _playerController.value >= 1.0;
    if (occluded != _shellOccluded && mounted) {
      _setOverlayState(occluded: occluded);
    }
  }

  void _openPlayer() {
    if (widget.player.currentSong == null) {
      Toast.info('当前暂无正在播放的歌曲');
      return;
    }
    // Only a fresh fingertip (dock tap just now) anchors the
    // expansion; stale anchors from play/list taps are dropped.
    if (_touchAnchorAt == null ||
        DateTime.now().difference(_touchAnchorAt!) >
            const Duration(seconds: 1)) {
      _touchAnchor.value = null;
    }
    _playerPageIndex = 0;
    _setOverlayState(visible: true, occluded: false);
    _playerController.forward(from: 0);
  }

  void _closePlayer() {
    if (!_playerVisible) return;
    if (_playerController.status == AnimationStatus.reverse ||
        _playerController.isDismissed) {
      return;
    }
    if (_shellOccluded) {
      _setOverlayState(occluded: false);
    }
    _playerController.reverse().then((_) {
      if (mounted && _playerController.isDismissed) {
        _playerPageIndex = 0;
        _setOverlayState(visible: false, occluded: false);
      }
    });
  }

  void _dockDragStart(DragStartDetails details) {
    if (_playerVisible || widget.player.currentSong == null) return;
    _dockDragging.value = true;
    _dockDragFraction = 0;
    _playerPageIndex = 0;
    _setTouchAnchor(details.globalPosition);
    // 覆盖层等真正上滑（fraction>0）再出现，下滑不闪一下。
  }

  void _dockDragUpdate(DragUpdateDetails details) {
    if (!_dockDragging.value) return;
    final travel =
        _rectOf(_dockKey)?.top ?? MediaQuery.sizeOf(context).height * .8;
    _dockDragFraction = (_dockDragFraction - details.delta.dy / travel).clamp(
      0.0,
      1.0,
    );
    _setTouchAnchor(details.globalPosition);
    if (_dockDragFraction <= 0) return;
    if (!_playerVisible) {
      _playerPageIndex = 0;
      _setOverlayState(visible: true, occluded: false);
    }
    _playerController.value = _inverseExpandCurve(_dockDragFraction);
  }

  void _dockDragEnd(DragEndDetails details) {
    if (!_dockDragging.value) return;
    _dockDragging.value = false;
    final velocity = details.primaryVelocity ?? 0;
    if (!_playerVisible) {
      _dockDragFraction = 0;
      return;
    }
    if (_dockDragFraction >= .18 || velocity < -750) {
      final remaining = (440 * (1 - _playerController.value)).clamp(140, 440);
      _playerController.animateTo(
        1,
        duration: Duration(milliseconds: remaining.round()),
      );
    } else {
      _playerController.reverse().then((_) {
        if (mounted && _playerController.isDismissed) {
          _playerPageIndex = 0;
          _setOverlayState(visible: false, occluded: false);
        }
      });
    }
    _dockDragFraction = 0;
  }

  void _dockDragCancel() {
    if (!_dockDragging.value) return;
    _dockDragging.value = false;
    _dockDragFraction = 0;
    if (!_playerVisible) return;
    _playerController.reverse().then((_) {
      if (mounted && _playerController.isDismissed) {
        _playerPageIndex = 0;
        _setOverlayState(visible: false, occluded: false);
      }
    });
  }

  Widget _wrapPlayerOverlay(Widget shell) {
    return ValueListenableBuilder<({bool visible, bool occluded})>(
      valueListenable: _playerOverlayState,
      child: RepaintBoundary(child: shell),
      builder: (context, overlay, cachedShell) {
        return Stack(
          children: [
            // 底层页面单独隔离成合成层：播放页滑入/滑出时只重绘覆盖层；
            // 完全展开遮挡后关闭底层 Ticker 与 Offstage，避免黑胶旋转、进度环和模糊底栏空转。
            ExcludeSemantics(
              excluding: overlay.visible,
              child: TickerMode(
                enabled: !overlay.occluded,
                child: Offstage(offstage: overlay.occluded, child: cachedShell),
              ),
            ),
            if (overlay.visible) _buildBarExpand(),
          ],
        );
      },
    );
  }

  Rect? _rectOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// 椒盐式连贯过渡：与二级页 PlayerRoute 共用
  /// BarExpandTransition，整个胶囊展开成播放页。
  Widget _buildBarExpand() {
    final page = PlayerRouteSemantics(
      animation: _playerController,
      child: _buildPlayerOverlay(),
    );
    return BarExpandTransition(
      animation: _playerController,
      sourceRect: () => _rectOf(_dockKey),
      thumbRect: () => _rectOf(_discKey),
      coverUrl: () => widget.player.currentSong?.coverUrl,
      coverKey: _coverKey,
      pageIndex: () => _playerPageIndex,
      handoffTitle: () => widget.player.currentSong?.title,
      handoffArtist: () => widget.player.currentSong?.artist,
      handoffPlaying: () => widget.player.isPlaying,
      child: page,
    );
  }

  Widget _buildPlayerOverlay() {
    final size = MediaQuery.sizeOf(context);
    // Mac 的主界面覆盖层与二级页路由统一由 PlayerPage 驱动进出动画。
    if (MacosSystemService.isMacOS ||
        (!AdaptiveLayout.isWatchSize(size) && size.height >= size.width)) {
      return PlayerPage(
        player: widget.player,
        auth: widget.auth,
        onClose: _closePlayer,
        transition: _playerController,
        coverKey: _coverKey,
        onPageChanged: (page) => _playerPageIndex = page,
        // 跟手下滑：行程 = 原底栏顶到屏顶的距离，映射后页顶
        // 与手指 1:1；触点上报给展开框做横向牵引。
        dragTravel: _rectOf(_dockKey)?.top ?? size.height * .8,
        dragValueMapper: _dragValueForFraction,
        onDragAnchor: _setTouchAnchor,
      );
    }
    // 手表等极小屏上左缘手势条按比例收窄，否则 60dp 会吞掉近 1/3 屏宽的
    // 触摸事件，导致播放页中部竖滑失效（内容看着"滑不动"）。
    final isWatch = AdaptiveLayout.isWatch(context);
    // 左缘手势条起点：TopBar（SafeArea + 8 padding + 48 按钮）之下，
    // 避免 opaque 条遮挡播放页左上角返回按钮。
    final topBarBottom =
        MediaQuery.paddingOf(context).top + (isWatch ? 40 : 64);
    // 底部留出控制按钮与歌词缩放按钮区域，避免 opaque 条遮挡点击。
    final bottomControlsHeight =
        MediaQuery.paddingOf(context).bottom + (isWatch ? 48 : 96);
    return Stack(
      children: [
        SlideTransition(
          position: _playerController.drive(
            Tween<Offset>(
              begin: const Offset(1.0, 0.0),
              end: Offset.zero,
            ).chain(CurveTween(curve: Curves.easeOutCubic)),
          ),
          // ClipRect 必须放在 SlideTransition 内部、包着 PlayerPage：
          // 1) 播放页内的 _ArtworkBackground 使用 OverflowBox 把封面放大
          //    1.5 倍 + ImageFiltered(blur 34)，模糊层是 offscreen layer
          //    合成，会绕过外层 Stack 的 clip；ClipRect 作为 ImageFiltered
          //    的 RenderObject 祖先能约束其绘制边界；
          // 2) ClipRect 跟随 SlideTransition 移动，裁剪边界 = 移动后的
          //    播放页边界，关闭时放大溢出的模糊封面被裁掉，不再盖在底层
          //    首页上造成"模糊遮罩"。
          child: RepaintBoundary(
            child: ClipRect(
              child: PlayerPage(
                player: widget.player,
                auth: widget.auth,
                onClose: _closePlayer,
                transition: _playerController,
              ),
            ),
          ),
        ),
        // 左缘手势条：仅触屏移动端使用，避免桌面横屏左侧 60px 区域被隐形遮挡。
        if (!AdaptiveLayout.isDesktop)
          Positioned(
            left: 0,
            top: topBarBottom,
            bottom: bottomControlsHeight,
            width: isWatch ? 24 : 60,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (details) {
                _playerDragStartValue = _playerController.value;
                _playerScreenWidth = MediaQuery.sizeOf(context).width;
                _playerDragDistance = 0;
              },
              onHorizontalDragUpdate: (details) {
                final delta = details.primaryDelta ?? 0;
                _playerDragDistance += delta;
                final maxDrag = _playerScreenWidth;
                final progress =
                    (_playerDragStartValue - (_playerDragDistance / maxDrag))
                        .clamp(0.0, 1.0);
                _playerController.value = progress;
              },
              onHorizontalDragEnd: (details) {
                final velocity = details.primaryVelocity ?? 0;
                final shouldClose =
                    _playerDragDistance > _playerScreenWidth * 0.25 ||
                    (velocity > 200 && _playerDragDistance > 0);
                _playerDragDistance = 0;
                if (shouldClose) {
                  _closePlayer();
                } else {
                  _playerController.animateBack(1.0);
                }
              },
              onHorizontalDragCancel: () {
                _playerDragDistance = 0;
                if (_playerController.value < 1.0) {
                  _playerController.animateBack(1.0);
                }
              },
            ),
          ),
      ],
    );
  }

  /// 竖屏/侧栏页面索引：0=首页(推荐)、1=排行榜、2=电台、3=我的。
  int _getPortraitIndex() {
    if (_index == 1) return 0;
    if (_index == 3) return 1;
    if (_index == 2) return 2;
    return 3;
  }

  void _setPortraitIndex(int index) {
    setState(() {
      _index = switch (index) {
        0 => 1,
        1 => 3,
        2 => 2,
        _ => 0,
      };
    });
  }

  void _handleEscape() {
    if (_playerVisible) {
      _closePlayer();
      return;
    }
    if (_desktopQueueVisible) {
      setState(() => _desktopQueueVisible = false);
      return;
    }
    final innerNav = _navigatorKey.currentState;
    if (innerNav != null && innerNav.canPop()) {
      unawaited(innerNav.maybePop());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!AdaptiveLayout.isDesktop) {
      return AppShortcutScope(
        player: widget.player,
        child: _buildShell(context),
      );
    }
    // 完整应用已由 KaMusicApp 的 MaterialApp.builder 在根 Navigator 外层挂载全局
    // AppShortcutScope，此处仅在独立挂载 AppShell（如单页测试）时兜底包裹。
    if (context.findAncestorWidgetOfExactType<AppShortcutScope>() != null) {
      return _buildShell(context);
    }
    return AppShortcutScope(
      player: widget.player,
      navigatorKey: Toast.navigatorKey,
      onEscape: _handleEscape,
      onOpenSearch: () => _openSearch(context),
      onOpenSettings: () {
        _closePlayer();
        _openSettings(context);
      },
      child: _buildShell(context),
    );
  }

  Widget _buildShell(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final colorScheme = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.width > size.height;

    // 车机布局：仅在横屏且开启车机模式时启用（左侧播放面板 + 顶栏）。
    // 关闭时回到普通布局（宽屏用 NavigationRail），与原项目行为一致；
    // 平板横屏适配留给上游后续开发。
    if (isLandscape && widget.theme.carModeEnabled) {
      // 车机模式下文字相对放大（保留系统无障碍设置）。
      final baseTextScaler = MediaQuery.textScalerOf(context);
      final scaledTextScaler = _RelativeTextScaler(
        base: baseTextScaler,
        multiplier: widget.theme.carModeScale,
      );
      return _wrapPlayerOverlay(
        MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: scaledTextScaler),
          child: PopScope(
            // 拦截 Android 返回键：先尝试 pop 内层 Navigator（搜索/设置/歌单等
            // push 到内层 Navigator 的页面），内层无法 pop 时才退出应用。
            // 不加 PopScope 会导致返回键只 pop root Navigator（只有一个 AppShell
            // route），从歌单页面返回直接退出应用。
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) return;
              if (_playerVisible) {
                _closePlayer();
                return;
              }
              final nav = _navigatorKey.currentState;
              if (nav != null && nav.canPop()) {
                nav.pop();
              } else {
                SystemNavigator.pop();
              }
            },
            child: Scaffold(
              body: Row(
                children: [
                  // ExcludeSemantics 规避 CarLeftPlayerPanel 频繁响应 player 更新
                  // 导致的 Windows AXTree 竞态崩溃（Flutter Windows 引擎 bug）
                  ExcludeSemantics(
                    excluding:
                        !kIsWeb &&
                        defaultTargetPlatform == TargetPlatform.windows,
                    child: CarLeftPlayerPanel(
                      player: widget.player,
                      auth: widget.auth,
                      onOpenPlayer: _openPlayer,
                    ),
                  ),
                  const VerticalDivider(width: 1, thickness: 1),
                  Expanded(
                    child: Navigator(
                      key: _navigatorKey,
                      onGenerateRoute: (settings) {
                        return MaterialPageRoute(
                          builder: (navContext) {
                            final activePageIndex = switch (_index) {
                              0 => 1,
                              2 => 2,
                              3 => 3,
                              _ => 0,
                            };

                            return Scaffold(
                              body: Column(
                                children: [
                                  _buildCarTopNavBar(navContext, colorScheme),
                                  const Divider(height: 1),
                                  Expanded(
                                    child: _LazyIndexedStack(
                                      index: activePageIndex,
                                      children: _carPages,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // Original Portrait / Desktop Layout
    final useNavRail = size.width >= 720;
    final useDesktopBar = useNavRail && AdaptiveLayout.isDesktop;
    final portraitIndex = _getPortraitIndex();

    Widget pageArea = Stack(
      children: [
        Positioned.fill(
          child: _LazyIndexedStack(
            index: portraitIndex,
            children: _portraitPages,
          ),
        ),
        if (useNavRail && !useDesktopBar)
          Positioned(
            left: 0,
            right: 0,
            bottom: bottomInset + 16,
            child: MiniPlayer(
              player: widget.player,
              auth: widget.auth,
              onOpenPlayer: _openPlayer,
            ),
          ),
        if (useDesktopBar && _desktopQueueVisible) ...[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _desktopQueueVisible = false),
              child: ColoredBox(color: Colors.black.withValues(alpha: .28)),
            ),
          ),
          Positioned(
            top: 0,
            right: 0,
            bottom: 0,
            width: 360,
            child: Material(
              elevation: 16,
              color: colorScheme.surface,
              child: SafeArea(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                      child: Row(
                        children: [
                          Text(
                            '播放队列',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: '关闭队列 (Esc)',
                            icon: const Icon(Icons.close_rounded, size: 20),
                            onPressed: () =>
                                setState(() => _desktopQueueVisible = false),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: PlayerQueueView(
                        player: widget.player,
                        auth: widget.auth,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );

    Widget mainContent = pageArea;
    if (useNavRail) {
      final railAndContent = Row(
        children: [
          _KaNavigationRail(
            currentIndex: portraitIndex,
            auth: widget.auth,
            onTap: _setPortraitIndex,
            onSearch: useDesktopBar ? () => _openSearch(context) : null,
            onSettings: () => _openSettings(context),
          ),
          Expanded(child: pageArea),
        ],
      );
      mainContent = useDesktopBar
          ? Column(
              children: [
                Expanded(child: railAndContent),
                DesktopPlayerBar(
                  player: widget.player,
                  auth: widget.auth,
                  onOpenPlayer: _openPlayer,
                  queueOpen: _desktopQueueVisible,
                  onToggleQueue: () => setState(
                    () => _desktopQueueVisible = !_desktopQueueVisible,
                  ),
                ),
              ],
            )
          : railAndContent;
    }

    return _wrapPlayerOverlay(
      // 底层 Scaffold 会被缓存，返回拦截仍须随浮层开关同步更新。
      ValueListenableBuilder<({bool visible, bool occluded})>(
        valueListenable: _playerOverlayState,
        builder: (context, overlay, child) => PopScope(
          canPop: !overlay.visible,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _playerVisible) _closePlayer();
          },
          child: child!,
        ),
        child: Scaffold(
          extendBody: true,
          backgroundColor: Colors.transparent,
          body: LiquidGlassBackground(
            child: AdaptiveContentPadding(child: mainContent),
          ),
          bottomNavigationBar: useNavRail
              ? null
              : _KaBottomDock(
                  currentIndex: portraitIndex,
                  onTap: _setPortraitIndex,
                  player: widget.player,
                  onOpenPlayer: _openPlayer,
                  onSearch: () => _openSearch(context),
                  onQueue: _showQueueSheet,
                  dockKey: _dockKey,
                  discKey: _discKey,
                  overlayState: _playerOverlayState,
                  transition: _playerController,
                  onTouchAnchor: _setTouchAnchor,
                  dockDragging: _dockDragging,
                  onDragUpStart: _dockDragStart,
                  onDragUpUpdate: _dockDragUpdate,
                  onDragUpEnd: _dockDragEnd,
                  onDragUpCancel: _dockDragCancel,
                ),
        ),
      ),
    );
  }

  void _showQueueSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SizedBox(
        height: MediaQuery.sizeOf(context).height * .72,
        child: PlayerQueueView(player: widget.player, auth: widget.auth),
      ),
    );
  }

  void _openSettings(BuildContext context) {
    if (_settingsRoute?.isCurrent == true) return;
    final route = MaterialPageRoute<void>(
      builder: (_) => SettingsPage(
        api: widget.api,
        auth: widget.auth,
        player: widget.player,
        theme: widget.theme,
        downloads: widget.downloads,
        cache: widget.cache,
        localMusic: widget.localMusic,
      ),
    );
    _settingsRoute = route;
    _activeNavigator(context).push(route).whenComplete(() {
      if (identical(_settingsRoute, route)) _settingsRoute = null;
    });
  }

  Widget _buildCarTopNavBar(BuildContext context, ColorScheme colorScheme) {
    final tabs = ['我的', '推荐', '电台', '排行榜'];
    final topInset = MediaQuery.paddingOf(context).top;
    return Container(
      // 顶部加上状态栏高度，避免导航栏内容被状态栏遮挡
      padding: EdgeInsets.fromLTRB(16, topInset, 16, 0),
      height: 72 + topInset, // Increased from 64
      child: Row(
        children: [
          // Search Pill Button
          GestureDetector(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => SearchPage(
                  api: widget.api,
                  auth: widget.auth,
                  player: widget.player,
                ),
              ),
            ),
            child: Container(
              height: 46, // Increased from 38
              padding: const EdgeInsets.symmetric(
                horizontal: 20,
              ), // Increased from 16
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: .54,
                ),
                borderRadius: BorderRadius.circular(
                  AppRadius.xxl,
                ), // Increased from 19 (height/2)
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.search_rounded,
                    color: colorScheme.onSurfaceVariant,
                    size: 22, // Increased from 20
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '搜索',
                    style: TextStyle(
                      color: colorScheme.onSurfaceVariant,
                      fontSize: 16, // Increased from default
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 32), // Increased from 24
          // Choice Chip Tabs
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final entry in tabs.indexed)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                      ), // Increased from 6
                      child: ChoiceChip(
                        showCheckmark: false,
                        label: Text(
                          entry.$2,
                          style: TextStyle(
                            fontSize: 17, // Increased from default
                            fontWeight: _index == entry.$1
                                ? FontWeight.w900
                                : FontWeight.w600,
                          ),
                        ),
                        selected: _index == entry.$1,
                        onSelected: (selected) {
                          if (selected) {
                            setState(() {
                              _index = entry.$1;
                            });
                          }
                        },
                        selectedColor: colorScheme.primary.withValues(
                          alpha: 0.18,
                        ),
                        labelStyle: TextStyle(
                          color: _index == entry.$1
                              ? colorScheme.primary
                              : colorScheme.onSurfaceVariant,
                        ),
                        backgroundColor: Colors.transparent,
                        side: BorderSide.none,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ), // Added explicit padding
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            AppRadius.md,
                          ), // Added explicit shape for larger tap area
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          // Settings Icon
          IconButton(
            tooltip: '设置',
            iconSize: 28, // Increased iconSize from default (24)
            icon: const Icon(Icons.settings_rounded),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => SettingsPage(
                    api: widget.api,
                    auth: widget.auth,
                    player: widget.player,
                    theme: widget.theme,
                    downloads: widget.downloads,
                    cache: widget.cache,
                    localMusic: widget.localMusic,
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// 只在首次被选中时才构建对应 child 的 [IndexedStack]。
///
/// 普通 IndexedStack 会一次性构建全部 children，导致所有页面
/// 都在 initState 中发起网络请求。这里通过懒构建
/// 保证只有被访问过的 tab 才会真正初始化，避免重复请求与重复监听。
class _LazyIndexedStack extends StatefulWidget {
  const _LazyIndexedStack({required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  State<_LazyIndexedStack> createState() => _LazyIndexedStackState();
}

class _LazyIndexedStackState extends State<_LazyIndexedStack> {
  final _built = <int>{};

  @override
  void initState() {
    super.initState();
    _built.add(widget.index);
  }

  @override
  void didUpdateWidget(covariant _LazyIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    _built.add(widget.index);
  }

  @override
  Widget build(BuildContext context) {
    return IndexedStack(
      index: widget.index,
      children: [
        for (var i = 0; i < widget.children.length; i++)
          _built.contains(i)
              ? TickerMode(
                  enabled: i == widget.index,
                  child: widget.children[i],
                )
              : const SizedBox.shrink(),
      ],
    );
  }
}

/// 在已有 [TextScaler] 基础上再乘固定倍数（Flutter 内置 TextScaler 无 `*` 运算符）。
class _RelativeTextScaler extends TextScaler {
  const _RelativeTextScaler({required this.base, required this.multiplier});

  final TextScaler base;
  final double multiplier;

  @override
  double scale(double fontSize) => base.scale(fontSize) * multiplier;

  @override
  double get textScaleFactor {
    // ignore: deprecated_member_use
    final baseFactor = base.textScaleFactor;
    return baseFactor * multiplier;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _RelativeTextScaler &&
          base == other.base &&
          multiplier == other.multiplier;

  @override
  int get hashCode => Object.hash(base, multiplier);

  @override
  String toString() => '$base × $multiplier';
}

/// 全局快捷键作用域（桌面端）：
/// - 空格播放/暂停、左右键切歌（在文本输入框聚焦时自动禁用放行，避免吞空格和方向键）
/// - Esc 关闭播放页或队列抽屉
/// - Cmd/Ctrl+Up/Down 调节应用内音量
/// - Cmd/Ctrl+F 搜索，Cmd+, 打开设置
class AppShortcutScope extends StatefulWidget {
  const AppShortcutScope({
    super.key,
    required this.player,
    required this.child,
    this.navigatorKey,
    this.onEscape,
    this.onOpenSearch,
    this.onOpenSettings,
  });

  final PlayerController player;
  final Widget child;
  final GlobalKey<NavigatorState>? navigatorKey;
  final VoidCallback? onEscape;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenSettings;

  @override
  State<AppShortcutScope> createState() => _AppShortcutScopeState();
}

class _AppShortcutScopeState extends State<AppShortcutScope> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'AppShortcutScope');

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _handleEscape() {
    final nav = widget.navigatorKey?.currentState;
    if (nav != null && nav.canPop()) {
      unawaited(nav.maybePop());
      return;
    }
    widget.onEscape?.call();
  }

  @override
  Widget build(BuildContext context) {
    final isMac = !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    return Shortcuts(
      shortcuts: {
        const SingleActivator(LogicalKeyboardKey.space):
            const _PlayPauseIntent(),
        const SingleActivator(LogicalKeyboardKey.arrowRight):
            const _NextIntent(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft):
            const _PreviousIntent(),
        if (AdaptiveLayout.isDesktop) ...{
          const SingleActivator(LogicalKeyboardKey.escape):
              const _EscapeIntent(),
          SingleActivator(
            LogicalKeyboardKey.arrowUp,
            meta: isMac,
            control: !isMac,
          ): const _VolumeUpIntent(),
          SingleActivator(
            LogicalKeyboardKey.arrowDown,
            meta: isMac,
            control: !isMac,
          ): const _VolumeDownIntent(),
          SingleActivator(
            LogicalKeyboardKey.keyF,
            meta: isMac,
            control: !isMac,
          ): const _OpenSearchIntent(),
          if (isMac)
            const SingleActivator(LogicalKeyboardKey.comma, meta: true):
                const _OpenSettingsIntent(),
        },
      },
      child: Actions(
        actions: {
          _PlayPauseIntent: _NonEditingCallbackAction<_PlayPauseIntent>(
            onInvoke: () => unawaited(widget.player.togglePlay()),
          ),
          _NextIntent: _NonEditingCallbackAction<_NextIntent>(
            onInvoke: () => unawaited(widget.player.next()),
          ),
          _PreviousIntent: _NonEditingCallbackAction<_PreviousIntent>(
            onInvoke: () => unawaited(widget.player.previous()),
          ),
          _EscapeIntent: _EscapeCallbackAction(
            onEscape: _handleEscape,
            scopeFocusNode: _focusNode,
          ),
          _VolumeUpIntent: _NonEditingCallbackAction<_VolumeUpIntent>(
            onInvoke: () => unawaited(widget.player.adjustVolume(0.05)),
          ),
          _VolumeDownIntent: _NonEditingCallbackAction<_VolumeDownIntent>(
            onInvoke: () => unawaited(widget.player.adjustVolume(-0.05)),
          ),
          _OpenSearchIntent: CallbackAction<_OpenSearchIntent>(
            onInvoke: (_) {
              widget.onOpenSearch?.call();
              return null;
            },
          ),
          _OpenSettingsIntent: CallbackAction<_OpenSettingsIntent>(
            onInvoke: (_) {
              widget.onOpenSettings?.call();
              return null;
            },
          ),
        },
        child: Focus(
          focusNode: _focusNode,
          autofocus: true,
          skipTraversal: AdaptiveLayout.isDesktop,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 仅在非文本编辑态启用的快捷键 Action：输入框聚焦时返回 `isEnabled = false`，
/// 令 Flutter 放行按键事件给平台输入法，不吞掉空格与方向键。
class _NonEditingCallbackAction<T extends Intent> extends Action<T> {
  _NonEditingCallbackAction({required this.onInvoke});

  final VoidCallback onInvoke;

  @override
  bool isEnabled(T intent) {
    final focused = FocusManager.instance.primaryFocus;
    final editing = focused?.context
        ?.findAncestorWidgetOfExactType<EditableText>();
    return editing == null;
  }

  @override
  Object? invoke(T intent) {
    onInvoke();
    return null;
  }
}

/// 桌面端 Esc 动作：
/// - 处于中文/日文 IME 组合输入态时放行给原生输入法取消候选词；
/// - 处于普通文本编辑聚焦态时先失焦，二次按 Esc 再关闭弹窗或退出当前页。
class _EscapeCallbackAction extends Action<_EscapeIntent> {
  _EscapeCallbackAction({required this.onEscape, required this.scopeFocusNode});

  final VoidCallback onEscape;
  final FocusNode scopeFocusNode;

  EditableTextState? _focusedEditable() {
    final focused = FocusManager.instance.primaryFocus;
    return focused?.context?.findAncestorStateOfType<EditableTextState>();
  }

  @override
  bool isEnabled(_EscapeIntent intent) {
    final editable = _focusedEditable();
    if (editable != null) {
      final composing = editable.textEditingValue.composing;
      if (composing.isValid && !composing.isCollapsed) {
        return false;
      }
    }
    return true;
  }

  @override
  Object? invoke(_EscapeIntent intent) {
    final focused = FocusManager.instance.primaryFocus;
    final editable = _focusedEditable();
    if (editable != null && focused != null) {
      final enclosing = focused.enclosingScope;
      final staysInsideScope =
          enclosing != null &&
          (enclosing == scopeFocusNode ||
              enclosing.ancestors.contains(scopeFocusNode));
      focused.unfocus();
      if (!staysInsideScope) {
        scopeFocusNode.requestFocus();
      }
      return null;
    }
    onEscape();
    return null;
  }
}

class _PlayPauseIntent extends Intent {
  const _PlayPauseIntent();
}

class _NextIntent extends Intent {
  const _NextIntent();
}

class _PreviousIntent extends Intent {
  const _PreviousIntent();
}

class _EscapeIntent extends Intent {
  const _EscapeIntent();
}

class _VolumeUpIntent extends Intent {
  const _VolumeUpIntent();
}

class _VolumeDownIntent extends Intent {
  const _VolumeDownIntent();
}

class _OpenSearchIntent extends Intent {
  const _OpenSearchIntent();
}

class _OpenSettingsIntent extends Intent {
  const _OpenSettingsIntent();
}

/// 桌面主导航：参考 Levyra 的窄侧栏结构，使用 BitChord 的中性选中态。
class _KaNavigationRail extends StatelessWidget {
  const _KaNavigationRail({
    required this.currentIndex,
    required this.auth,
    required this.onTap,
    required this.onSettings,
    this.onSearch,
  });

  final int currentIndex;
  final AuthController auth;
  final ValueChanged<int> onTap;
  final VoidCallback onSettings;
  final VoidCallback? onSearch;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final profile = auth.profile;
    final isMac = !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    return Container(
      width: 88,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        border: Border(right: BorderSide(color: colorScheme.outlineVariant)),
      ),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return Column(
              children: [
                SizedBox(height: isMac ? 4 : 14),
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  child: Image.asset(
                    'lib/assets/logo_app.png',
                    width: 44,
                    height: 44,
                    cacheWidth: 128,
                    cacheHeight: 128,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (onSearch != null) ...[
                          _KaRailDestination(
                            label: '搜索',
                            icon: Icons.search_rounded,
                            selectedIcon: Icons.search_rounded,
                            selected: false,
                            onTap: onSearch!,
                          ),
                          const SizedBox(height: 4),
                        ],
                        _KaRailDestination(
                          label: '首页',
                          icon: Icons.home_outlined,
                          selectedIcon: Icons.home_rounded,
                          selected: currentIndex == 0,
                          onTap: () => onTap(0),
                        ),
                        const SizedBox(height: 4),
                        _KaRailDestination(
                          label: '排行榜',
                          icon: Icons.leaderboard_rounded,
                          selectedIcon: Icons.leaderboard_rounded,
                          selected: currentIndex == 1,
                          onTap: () => onTap(1),
                        ),
                        const SizedBox(height: 4),
                        _KaRailDestination(
                          label: '电台',
                          icon: Icons.radio_rounded,
                          selectedIcon: Icons.radio_rounded,
                          selected: currentIndex == 2,
                          onTap: () => onTap(2),
                        ),
                        const SizedBox(height: 4),
                        _KaRailDestination(
                          label: '我的',
                          icon: Icons.library_music_outlined,
                          selectedIcon: Icons.library_music_rounded,
                          selected: currentIndex == 3,
                          onTap: () => onTap(3),
                        ),
                        const SizedBox(height: 12),
                        _KaRailDestination(
                          label: '设置',
                          icon: Icons.settings_outlined,
                          selectedIcon: Icons.settings_rounded,
                          selected: false,
                          onTap: onSettings,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Tooltip(
                  message: profile?.nickname ?? 'KA Music 用户',
                  child: Artwork(
                    url: profile?.avatarUrl,
                    size: 40,
                    borderRadius: AppRadius.pill,
                    icon: Icons.person_rounded,
                  ),
                ),
                const SizedBox(height: 14),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _KaRailDestination extends StatelessWidget {
  const _KaRailDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: AnimatedContainer(
            duration: AppMotion.fast,
            curve: AppMotion.ease,
            height: 58,
            decoration: BoxDecoration(
              color: selected
                  ? colorScheme.primary.withValues(alpha: .10)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  selected ? selectedIcon : icon,
                  color: selected
                      ? colorScheme.onSurface
                      : colorScheme.onSurfaceVariant,
                  size: 22,
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: selected
                        ? colorScheme.onSurface
                        : colorScheme.onSurfaceVariant,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 移动端胶囊底栏：首页、排行榜、中央唱片、电台、我的。

/// 网易云式底部：悬浮白色迷你播放胶囊（圆形黑胶封面左叠、
/// 歌名、播放圆钮、播放列表）+ 下方简单四图标 tab 栏（无文字）。
/// 展开过渡从迷你胶囊出发，封面由黑胶 morph 成大封面；
/// 点按/上滑胶囊展开，下滑播放页缩回胶囊。
class _KaBottomDock extends StatelessWidget {
  const _KaBottomDock({
    required this.currentIndex,
    required this.onTap,
    required this.player,
    required this.onOpenPlayer,
    this.onSearch,
    this.onQueue,
    this.dockKey,
    this.discKey,
    this.overlayState,
    this.transition,
    this.onTouchAnchor,
    this.dockDragging,
    this.onDragUpStart,
    this.onDragUpUpdate,
    this.onDragUpEnd,
    this.onDragUpCancel,
  });

  final int currentIndex;
  final ValueChanged<int> onTap;
  final PlayerController player;
  final VoidCallback onOpenPlayer;
  final VoidCallback? onSearch;
  final VoidCallback? onQueue;
  final GlobalKey? dockKey;
  final GlobalKey? discKey;
  final ValueNotifier<({bool visible, bool occluded})>? overlayState;
  final AnimationController? transition;
  final ValueChanged<Offset?>? onTouchAnchor;
  final ValueNotifier<bool>? dockDragging;
  final GestureDragStartCallback? onDragUpStart;
  final GestureDragUpdateCallback? onDragUpUpdate;
  final GestureDragEndCallback? onDragUpEnd;
  final GestureDragCancelCallback? onDragUpCancel;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    // 胶囊与 tab 栏贴在一起：白色背景只铺 tab 区域，胶囊底边直接
    // 落在 tab 栏顶边上（无间隔、无分隔线），黑胶下缘凸出压在
    // 白色区域上，所以背景层先画、内容层后画。
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // 原版底栏渐变过渡：内容向上淡出、向下渐成白色，
        // 渐变层从胶囊上方一段开始，tab 区为实色。
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 46 + 50 + bottomInset + 12 + 36,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  (isDark ? const Color(0xFF17171B) : Colors.white).withValues(
                    alpha: 0,
                  ),
                  (isDark ? const Color(0xFF17171B) : Colors.white).withValues(
                    alpha: .88,
                  ),
                  isDark ? const Color(0xFF17171B) : Colors.white,
                ],
                stops: const [0, .38, .55],
              ),
            ),
          ),
        ),
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListenableBuilder(
              listenable: player,
              builder: (context, _) {
                if (player.currentSong == null) return const SizedBox.shrink();
                Widget pill = NetEaseMiniPill(
                  player: player,
                  onOpenPlayer: onOpenPlayer,
                  onQueue: onQueue,
                  dockKey: dockKey,
                  discKey: discKey,
                  onTouchAnchor: onTouchAnchor,
                  onDragUpStart: onDragUpStart,
                  onDragUpUpdate: onDragUpUpdate,
                  onDragUpEnd: onDragUpEnd,
                  onDragUpCancel: onDragUpCancel,
                );
                if (overlayState != null && transition != null) {
                  pill = AnimatedBuilder(
                    animation: Listenable.merge([
                      overlayState!,
                      transition!,
                      ?dockDragging,
                    ]),
                    builder: (context, child) {
                      final v = transition!.value.clamp(0.0, 1.0);
                      final expanding = overlayState!.value.visible && v > .02;
                      // 与展开框在同一矩形原地交叉淡出/淡入，不瞬间消失。
                      final opacity = overlayState!.value.visible
                          ? (1 - v / .15).clamp(0.0, 1.0)
                          : 1.0;
                      return IgnorePointer(
                        ignoring: expanding && !(dockDragging?.value ?? false),
                        child: Opacity(opacity: opacity, child: child),
                      );
                    },
                    child: pill,
                  );
                }
                return pill;
              },
            ),
            Padding(
              // 网易云式间距：整体往上抬，tab 图标不贴屏幕底边。
              padding: EdgeInsets.only(bottom: bottomInset + 12),
              child: SizedBox(
                height: 50,
                child: Row(
                  children: [
                    _NetEaseTab(
                      icon: Icons.explore_outlined,
                      selected: currentIndex == 0,
                      onTap: () => onTap(0),
                    ),
                    _NetEaseTab(
                      icon: Icons.search_outlined,
                      selected: false,
                      onTap: onSearch ?? () {},
                    ),
                    _NetEaseTab(
                      icon: Icons.library_music_outlined,
                      selected: currentIndex == 2,
                      onTap: () => onTap(2),
                    ),
                    _NetEaseTab(
                      icon: Icons.person_outline_rounded,
                      selected: currentIndex == 3,
                      onTap: () => onTap(3),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _NetEaseTab extends StatelessWidget {
  const _NetEaseTab({
    required this.icon,
    required this.selected,
    required this.onTap,
  });
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Center(
          // 原版是简洁描边图标，选中变黑、未选灰，不换实心图标。
          child: Icon(
            icon,
            size: 24,
            color: selected
                ? colorScheme.onSurface
                : colorScheme.onSurfaceVariant.withValues(alpha: .65),
          ),
        ),
      ),
    );
  }
}

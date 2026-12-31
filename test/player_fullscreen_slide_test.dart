import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kgka_music_hl/controllers/auth_controller.dart';
import 'package:kgka_music_hl/controllers/player_controller.dart';
import 'package:kgka_music_hl/controllers/theme_controller.dart';
import 'package:kgka_music_hl/core/api_client.dart';
import 'package:kgka_music_hl/models/music_models.dart';
import 'package:kgka_music_hl/services/cache_service.dart';
import 'package:kgka_music_hl/services/music_api.dart';
import 'package:kgka_music_hl/services/music_audio_handler.dart';
import 'package:kgka_music_hl/ui/pages/player_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _AudioHandler extends MusicAudioHandler {
  @override
  Future<void> seek(Duration position) async {}
}

/// v76: 共用栏固定单层。封面↔默认歌词滑动时控件不动、共用；
/// 全屏时共用栏随封面方向横向滑走、圆钮随歌词页横向进来
/// （不从底下升起）；全屏落定只有圆钮；标题只有一份。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channels = [
    'com.ryanheise.just_audio.methods',
    'com.ryanheise.audio_service.client.methods',
    'com.ryanheise.audio_service.handler.methods',
    'kgka_music_hl/audio_effects',
    'kgka_music_hl/super_lyric',
    'kgka_music_hl/bluetooth_lyrics',
    'kgka_music_hl/desktop_lyrics',
  ];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    for (final name in channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (call) async {
            if (name == 'com.ryanheise.just_audio.methods') {
              return call.method == 'init'
                  ? {'id': 'player-fullscreen-slide-test'}
                  : {};
            }
            if (call.method == 'checkPermission') return true;
            if (name == 'kgka_music_hl/super_lyric') return true;
            return null;
          });
    }
  });

  tearDown(() {
    for (final name in channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), null);
    }
  });

  test('in-place toggle alphas: only one set visible at any t', () {
    expect(chromeMorphT(page: 0, fullscreenAnim: 1), 0);
    expect(chromeMorphT(page: 0.5, fullscreenAnim: 1), 0.5);
    expect(chromeMorphT(page: 1, fullscreenAnim: 1), 1);
    expect(chromeMorphT(page: 2, fullscreenAnim: 1), 0);
    expect(chromeMorphT(page: 1, fullscreenAnim: 0), 0);
    for (var i = 0; i <= 20; i++) {
      final t = i / 20;
      expect(
        sharedBarAlpha(t) == 0 || fullscreenRowAlpha(t) == 0,
        isTrue,
        reason: 'both visible at t=$t',
      );
    }
    expect(sharedBarAlpha(0), 1);
    expect(sharedBarAlpha(0.5), 0);
    expect(fullscreenRowAlpha(0.5), 0);
    expect(fullscreenRowAlpha(1), 1);
    // v76 offsets: default stationary at any page.
    for (final page in [0.0, 0.5, 1.0, 1.5, 2.0]) {
      expect(
        sharedBarOffsetX(page: page, width: 412, fullscreenAnim: 0),
        0,
        reason: 'default shared bar stationary at page $page',
      );
    }
    // Fullscreen: shared attached to cover/queue, circles to lyric.
    expect(sharedBarOffsetX(page: 0, width: 412, fullscreenAnim: 1), 0);
    expect(sharedBarOffsetX(page: 0.5, width: 412, fullscreenAnim: 1), -206);
    expect(sharedBarOffsetX(page: 1, width: 412, fullscreenAnim: 1), -412);
    expect(sharedBarOffsetX(page: 1.5, width: 412, fullscreenAnim: 1), 206);
    expect(sharedBarOffsetX(page: 2, width: 412, fullscreenAnim: 1), 0);
    expect(fullscreenRowOffsetX(page: 0, width: 412), 412);
    expect(fullscreenRowOffsetX(page: 0.5, width: 412), 206);
    expect(fullscreenRowOffsetX(page: 1, width: 412), 0);
    expect(fullscreenRowOffsetX(page: 2, width: 412), -412);
  });

  var dragged = 0.0;
  testWidgets('fullscreen swipe: controls slide with pages, clipped halves', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final theme = ThemeController();
    final client = ApiClient();
    final api = MusicApi(client);
    final auth = AuthController(api, CacheService());
    final player = PlayerController(api, _AudioHandler());
    await player.settingsRestored;
    player.currentSong = const Song(
      id: 'song',
      title: '测试',
      artist: '歌手',
      hash: 'test',
    );
    player.duration = const Duration(minutes: 3);
    player.lyrics = List.generate(
      60,
      (i) => LyricLine(
        time: Duration(seconds: i * 3),
        text: 'Line $i',
      ),
    );
    addTearDown(() {
      player.dispose();
      auth.dispose();
      theme.dispose();
      client.close();
    });
    final oldOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed')) return;
      oldOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = oldOnError);
    var closeCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerPage(
          player: player,
          auth: auth,
          onClose: () => closeCount++,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Default lyric: shared bar is a single fixed layer. Drag
    // cover -> default lyric halfway and hold: skip-next must
    // not move at all while the pages slide under it.
    final settledSkip = tester.getCenter(
      find.byIcon(Icons.skip_next_rounded).first,
    );
    expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);
    final defaultGesture = await tester.startGesture(const Offset(360, 450));
    for (var i = 0; i < 10; i++) {
      await defaultGesture.moveBy(const Offset(-20.6, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final midDefaultSkip = tester.getCenter(
      find.byIcon(Icons.skip_next_rounded).first,
    );
    expect(
      midDefaultSkip.dx,
      closeTo(settledSkip.dx, 0.5),
      reason: 'shared bar stationary during default swipe',
    );
    expect(
      midDefaultSkip.dy,
      closeTo(settledSkip.dy, 0.5),
      reason: 'shared bar does not rise during default swipe',
    );
    await expectLater(
      find.byType(PlayerPage),
      matchesGoldenFile('goldens/default_controls_mid_swipe.png'),
    );
    // Continue past halfway so release settles on the lyric page.
    for (var i = 0; i < 5; i++) {
      await defaultGesture.moveBy(const Offset(-20.6, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await defaultGesture.up();
    await tester.pumpAndSettle();

    // v83 default lyric: softer edge fade, bottom expanded toward
    // controls (golden), browsing away shows return-to-current.
    await expectLater(
      find.byType(PlayerPage),
      matchesGoldenFile('goldens/default_lyric.png'),
    );
    expect(find.byTooltip('回到当前歌词'), findsNothing);
    final browseGesture = await tester.startGesture(const Offset(150, 500));
    for (var i = 0; i < 16; i++) {
      await browseGesture.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await browseGesture.up();
    await tester.pump();
    expect(
      find.byTooltip('回到当前歌词'),
      findsOneWidget,
      reason: 'return button while browsing away in default lyric',
    );
    await expectLater(
      find.byType(PlayerPage),
      matchesGoldenFile('goldens/default_lyric_browsing.png'),
    );
    await tester.tap(find.byTooltip('回到当前歌词'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('回到当前歌词'), findsNothing);

    // On lyric page (default), turn fullscreen on, back to cover.
    final fsButton0 = find.byTooltip('歌词全屏');
    if (fsButton0.evaluate().isNotEmpty) {
      await tester.tap(fsButton0.first);
      await tester.pumpAndSettle();
    }
    await tester.drag(find.byType(PageView).first, const Offset(340, 0));
    await tester.pumpAndSettle();

    // Drag toward fullscreen lyric in stages t=.25/.5/.75, hold each.
    final gesture = await tester.startGesture(const Offset(360, 450));
    Future<void> dragTo(double pageFraction) async {
      // total drag = pageFraction * 412 from start; move in steps
      final target = -pageFraction * 412;
      var moved = dragged;
      while (moved > target) {
        final step = (target - moved).clamp(-20.6, 0.0);
        await gesture.moveBy(Offset(step, 0));
        moved += step;
        await tester.pump(const Duration(milliseconds: 16));
      }
      dragged = moved;
    }

    // Mid-swipe (page ~.5): shared bar sliding left away with
    // the cover direction (left half, full opacity -- not
    // rising/fading), fullscreen circles entering from the
    // right with the lyric page (right half).
    await dragTo(0.5);
    final skipNext = find.byIcon(Icons.skip_next_rounded);
    final fsExit = find.byIcon(Icons.fullscreen_exit_rounded);
    expect(skipNext, findsOneWidget);
    expect(fsExit, findsOneWidget);
    final skipCenter = tester.getCenter(skipNext.first);
    final fsCenter = tester.getCenter(fsExit);
    expect(
      skipCenter.dx,
      lessThan(206),
      reason: 'shared bar in cover (left) half, dx=${skipCenter.dx}',
    );
    expect(
      fsCenter.dx,
      greaterThan(206),
      reason: 'circles in lyric (right) half, dx=${fsCenter.dx}',
    );
    // No fade/rise morph: no Opacity ancestor below 1 on either set.
    for (final icon in [
      Icons.skip_next_rounded,
      Icons.fullscreen_exit_rounded,
    ]) {
      final opacities = find.ancestor(
        of: find.byIcon(icon).first,
        matching: find.byType(Opacity),
      );
      for (final e in opacities.evaluate()) {
        expect(
          (e.widget as Opacity).opacity,
          1,
          reason: '$icon must not fade during swipe',
        );
      }
    }
    expect(find.text('测试'), findsOneWidget, reason: 'single title');
    // v78: title at absolute screen center (412 wide) even
    // mid-swipe toward fullscreen, unaffected by heart+more.
    expect(
      tester.getCenter(find.text('测试')).dx,
      closeTo(206, 1),
      reason: 'title absolute center',
    );
    await expectLater(
      find.byType(PlayerPage),
      matchesGoldenFile('goldens/page_controls_mid_swipe.png'),
    );

    await dragTo(0.9);
    await gesture.up();
    await tester.pumpAndSettle();
    // v83: shrink button exits fullscreen to default lyric,
    // without closing the player.
    expect(find.byIcon(Icons.fullscreen_exit_rounded), findsOneWidget);
    await tester.tap(find.byTooltip('缩小歌词'));
    await tester.pumpAndSettle();
    expect(closeCount, 0, reason: 'shrink does not close player');
    expect(find.byIcon(Icons.fullscreen_exit_rounded), findsNothing);
    // Re-enter fullscreen, then top-left back closes the player
    // directly (shrinks to mini bar) instead of exiting
    // fullscreen to default lyric.
    await tester.tap(find.byTooltip('歌词全屏').first);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.fullscreen_exit_rounded), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(closeCount, 1, reason: 'top-left back closes player');
    expect(
      find.byIcon(Icons.fullscreen_exit_rounded),
      findsOneWidget,
      reason: 'fullscreen preference unchanged by back',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

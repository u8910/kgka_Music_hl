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
import 'package:kgka_music_hl/ui/widgets/mini_player.dart';
import 'package:kgka_music_hl/ui/widgets/player_expand_transition.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _AudioHandler extends MusicAudioHandler {
  @override
  Future<void> seek(Duration position) async {}
}

/// v81: 其他界面（歌单页等）的统一播放栏手动上滑跟手展开，
/// 和主页一样；慢拖停住时展开进度停在手指位置，不自动播完。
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
                  ? {'id': 'mini-player-drag-test'}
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

  testWidgets('other-page mini bar: swipe up follows finger, holds', (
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

    // Playlist-detail-like page: scrollable list behind, mini bar
    // pinned at the bottom.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ListView.builder(
                itemCount: 50,
                itemBuilder: (_, i) => ListTile(title: Text('歌 $i')),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 10,
                child: MiniPlayer(player: player, auth: auth),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pill = find.byType(NetEaseMiniPill);
    expect(pill, findsOneWidget);
    final center = tester.getCenter(pill);

    // Slow drag up ~25% of the travel, then hold still.
    final gesture = await tester.startGesture(center);
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(PlayerPage), findsOneWidget);
    final animation = tester
        .widget<BarExpandTransition>(find.byType(BarExpandTransition))
        .animation;
    final held = animation.value;
    expect(held, greaterThan(0.05), reason: 'expand started, v=$held');
    expect(held, lessThan(0.9), reason: 'partial expand, v=$held');
    // Hold: progress must stay at the finger, not auto-complete.
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      animation.value,
      closeTo(held, 0.02),
      reason: 'holds at finger while dragging',
    );
    // Drag further and release past threshold: settles open.
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(animation.value, 1);
    expect(find.byType(PlayerPage), findsOneWidget);
  });

  testWidgets('other-page mini bar: small drag release cancels', (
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
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const SizedBox.expand(),
              Positioned(
                left: 0,
                right: 0,
                bottom: 10,
                child: MiniPlayer(player: player, auth: auth),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final center = tester.getCenter(find.byType(NetEaseMiniPill));
    final gesture = await tester.startGesture(center);
    for (var i = 0; i < 3; i++) {
      await gesture.moveBy(const Offset(0, -15));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(PlayerPage), findsNothing);
    expect(find.byType(NetEaseMiniPill), findsOneWidget);
  });

  testWidgets('back closes player overlay first, then playlist page', (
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
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        initialRoute: '/playlist',
        routes: {
          '/': (_) => const Scaffold(body: Text('上级页')),
          '/playlist': (_) => Scaffold(
            body: Stack(
              children: [
                const SizedBox.expand(),
                const Text('歌单页'),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 10,
                  child: MiniPlayer(player: player, auth: auth),
                ),
              ],
            ),
          ),
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('歌单页'), findsOneWidget);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(NetEaseMiniPill)) + const Offset(-100, 0),
    );
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(PlayerPage), findsOneWidget);
    // First back: only the player overlay closes, playlist stays.
    await navKey.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(PlayerPage), findsNothing);
    expect(find.text('歌单页'), findsOneWidget);
    // Second back: playlist page pops to the parent page.
    await navKey.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(find.text('歌单页'), findsNothing);
    expect(find.text('上级页'), findsOneWidget);
  });
}

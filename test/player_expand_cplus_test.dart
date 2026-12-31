import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kgka_music_hl/ui/widgets/player_expand_transition.dart';

/// v73 C+: real BarExpandTransition sequence. Fake player page has a
/// bright (light-album) background bound to the frame via
/// ExpandFrameScope, mirroring ArtworkBackground, plus bottom
/// controls at full opacity (no segmented fade).
void main() {
  test('v79 icon fade: hidden early, gradient late, full settled', () {
    expect(expandIconOpacity(0), 0);
    expect(expandIconOpacity(.25), 0);
    expect(expandIconOpacity(.45), 0);
    expect(expandIconOpacity(.75), inInclusiveRange(.5, .95));
    expect(expandIconOpacity(.92), 1);
    expect(expandIconOpacity(1), 1);
  });

  test('v80 frame color: pill at 0, continuous, dark by .5', () {
    final start = expandFrameColors(0, Brightness.light);
    expect(start.top, Colors.white);
    expect(start.bottom, Colors.white);
    // First pixels of a swipe: color barely moved, no snap.
    final early = expandFrameColors(.03, Brightness.light);
    expect((early.top.r - 1).abs(), lessThan(.05));
    // Monotonic darkening, settled dark by mid-expand.
    var prev = 1.0;
    for (final raw in [.1, .2, .3, .4, .5]) {
      final c = expandFrameColors(raw, Brightness.light).top;
      expect(c.r, lessThan(prev));
      prev = c.r;
    }
    expect(
      expandFrameColors(.5, Brightness.light).top,
      const Color(0xFF33261A),
    );
    expect(expandFrameColors(1, Brightness.light).bottom, Colors.black);
    expect(expandFrameColors(0, Brightness.dark).top, const Color(0xFF232328));
    // Veil: full pill color at start, barely moved on first
    // pixels, gone by .55, monotonic.
    expect(expandVeilOpacity(0), 1);
    expect(expandVeilOpacity(.03), greaterThan(.95));
    expect(expandVeilOpacity(.55), 0);
    expect(expandVeilOpacity(1), 0);
    var prevVeil = 1.0;
    for (final raw in [.1, .2, .3, .4, .5]) {
      final o = expandVeilOpacity(raw);
      expect(o, lessThan(prevVeil));
      prevVeil = o;
    }
  });

  testWidgets('expand sequence: content present, no empty bright field', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final coverKey = GlobalKey();
    for (final raw in [0.0, .06, .25, .5, .75, 1.0]) {
      final controller = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 440),
        value: raw,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            backgroundColor: const Color(0xFF101014),
            body: Stack(
              children: [
                const Positioned(
                  left: 16,
                  top: 60,
                  child: Text('发现', style: TextStyle(fontSize: 32)),
                ),
                BarExpandTransition(
                  animation: controller,
                  sourceRect: () => const Rect.fromLTWH(12, 714, 366, 54),
                  thumbRect: () => const Rect.fromLTWH(15, 717, 40, 40),
                  coverUrl: () => null,
                  coverKey: coverKey,
                  pageIndex: () => 0,
                  handoffTitle: () => '测试歌名',
                  handoffArtist: () => '歌手',
                  handoffPlaying: () => true,
                  child: Builder(
                    builder: (context) {
                      final scope = ExpandFrameScope.maybeOf(context);
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          if (scope != null)
                            ValueListenableBuilder<Rect?>(
                              valueListenable: scope.backgroundRect,
                              builder: (context, rect, _) => rect == null
                                  ? const ColoredBox(color: Color(0xFFD8D2C8))
                                  : Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        Positioned.fromRect(
                                          rect: rect,
                                          child: const ColoredBox(
                                            color: Color(0xFFD8D2C8),
                                          ),
                                        ),
                                      ],
                                    ),
                            ),
                          Positioned(
                            left: 28,
                            top: 180,
                            width: 334,
                            height: 334,
                            child: Container(
                              key: coverKey,
                              color: Colors.deepOrange,
                            ),
                          ),
                          const Positioned(
                            left: 28,
                            bottom: 120,
                            child: Text(
                              '歌词一句',
                              style: TextStyle(
                                color: Colors.black,
                                fontSize: 28,
                              ),
                            ),
                          ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 40,
                            child: Opacity(
                              opacity: expandIconOpacity(raw),
                              child: const Icon(
                                Icons.play_arrow,
                                color: Colors.black,
                                size: 48,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      if (raw == 0) {
        // Capsule handoff visible at takeover.
        expect(
          find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains('测试歌名'),
          ),
          findsOneWidget,
        );
      }
      if (raw >= .5) {
        expect(
          find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains('测试歌名'),
          ),
          findsNothing,
        );
      }
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/expand_cplus_${(raw * 100).round()}.png'),
      );
      controller.dispose();
    }
  });
}

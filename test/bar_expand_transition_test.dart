import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kgka_music_hl/ui/pages/app_shell.dart';

void main() {
  const screen = Size(390, 844);
  const source = Rect.fromLTWH(12, 714, 366, 54); // mini pill
  const thumb = Rect.fromLTWH(22.5, 713.5, 41, 41); // vinyl inner artwork
  const finalCover = Rect.fromLTWH(28, 180, 334, 334);

  test('bar expand geometry is one connected object', () {
    Rect? prevRect;
    Rect? prevMorph;
    for (var i = 0; i <= 20; i++) {
      final t = i / 20;
      final g = barExpandGeometry(
        source: source,
        screen: screen,
        t: t,
        thumb: thumb,
        finalCover: finalCover,
      );
      // Content fills the frame width exactly: no small card in a box.
      expect(g.contentScale * screen.width, closeTo(g.rect.width, .001));
      // Frame grows monotonically from pill to full screen.
      if (prevRect != null) {
        expect(g.rect.top, lessThanOrEqualTo(prevRect.top + .001));
        expect(g.rect.width, greaterThanOrEqualTo(prevRect.width - .001));
        expect(g.rect.bottom, greaterThanOrEqualTo(prevRect.bottom - .001));
      }
      // Morph cover never escapes its clip (frame + small initial
      // allowance for the vinyl overlapping the pill top).
      final m = g.morphRect!;
      // Morph cover fully inside the clip at every step: never cut
      // flat by the frame top, never floating outside the frame.
      expect(m.left, greaterThanOrEqualTo(g.morphClip.left - .001));
      expect(m.top, greaterThanOrEqualTo(g.morphClip.top - .001));
      expect(m.right, lessThanOrEqualTo(g.morphClip.right + .001));
      expect(m.bottom, lessThanOrEqualTo(g.morphClip.bottom + .001));
      // No jump: morph moves smoothly between steps.
      if (prevMorph != null) {
        expect((m.center - prevMorph.center).distance, lessThan(90));
        expect((m.width - prevMorph.width).abs(), lessThan(40));
      }
      prevRect = g.rect;
      prevMorph = m;
    }
    final start = barExpandGeometry(
      source: source,
      screen: screen,
      t: 0,
      thumb: thumb,
      finalCover: finalCover,
    );
    expect(start.rect, source);
    expect(start.morphRect, thumb);
    final end = barExpandGeometry(
      source: source,
      screen: screen,
      t: 1,
      thumb: thumb,
      finalCover: finalCover,
    );
    expect(end.rect, Offset.zero & screen);
    expect(end.contentScale, 1);
    // Morph lands exactly on the real cover: handoff has no jump/ghost.
    expect(end.morphRect!.left, closeTo(finalCover.left, .001));
    expect(end.morphRect!.top, closeTo(finalCover.top, .001));
    expect(end.morphRect!.width, closeTo(finalCover.width, .001));
    // Salt frame analysis: cover path is an arc, horizontal progress
    // ahead of vertical at mid-transition (not a straight line).
    final mid = barExpandGeometry(
      source: source, screen: screen, t: .5,
      thumb: thumb, finalCover: finalCover,
    ).morphRect!;
    final xProg = (mid.center.dx - thumb.center.dx) /
        (finalCover.center.dx - thumb.center.dx);
    final yProg = (thumb.center.dy - mid.center.dy) /
        (thumb.center.dy - finalCover.center.dy);
    expect(xProg, greaterThan(yProg + .15));
  });

  testWidgets('bar expand sequence screenshots', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    for (final t in [0.0, .25, .5, .75, 1.0]) {
      final g = barExpandGeometry(
        source: source,
        screen: screen,
        t: t,
        thumb: thumb,
        finalCover: finalCover,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: const Color(0xFFF2F2F5),
            body: Stack(
              children: [
                const Positioned(
                  left: 16,
                  top: 60,
                  child: Text('发现', style: TextStyle(fontSize: 32)),
                ),
                // Pill (crossfades out over first 15%).
                Positioned.fromRect(
                  rect: source,
                  child: Opacity(
                    opacity: (1 - t / .15).clamp(0.0, 1.0),
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(27),
                      ),
                    ),
                  ),
                ),
                // Expanding frame with width-filling content.
                Positioned.fromRect(
                  rect: g.rect,
                  child: Opacity(
                    opacity: (t / .15).clamp(0.0, 1.0),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(27 * (1 - t)),
                      child: Stack(
                        children: [
                          const Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [Color(0xFF33261A), Colors.black],
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            left:
                                g.rect.center.dx -
                                g.rect.left -
                                screen.width / 2,
                            top: g.rect.height - screen.height,
                            width: screen.width,
                            height: screen.height,
                            child: Transform.scale(
                              scale: g.contentScale,
                              alignment: Alignment.bottomCenter,
                              child: Stack(
                                children: [
                                  // Real cover hidden until t==1 in app.
                                  if (t >= 1)
                                    Positioned.fromRect(
                                      rect: finalCover,
                                      child: Container(color: Colors.orange),
                                    ),
                                  const Positioned(
                                    left: 28,
                                    bottom: 120,
                                    child: Text(
                                      '歌词一句',
                                      style: TextStyle(color: Colors.white),
                                    ),
                                  ),
                                  const Positioned(
                                    left: 0,
                                    right: 0,
                                    bottom: 40,
                                    child: Icon(
                                      Icons.play_arrow,
                                      color: Colors.white,
                                      size: 48,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Morph cover, clipped inside the frame.
                if (t < 1)
                  Positioned.fromRect(
                    rect: g.morphClip,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(27 * (1 - t)),
                      child: Stack(
                        children: [
                          Positioned(
                            left: g.morphRect!.left - g.morphClip.left,
                            top: g.morphRect!.top - g.morphClip.top,
                            width: g.morphRect!.width,
                            height: g.morphRect!.height,
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.deepOrange,
                                borderRadius: BorderRadius.circular(
                                  g.morphRect!.width / 2 * (1 - t) + 12 * t,
                                ),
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
        ),
      );
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/bar_expand_${(t * 100).round()}.png'),
      );
    }
  });
}

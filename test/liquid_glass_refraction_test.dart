import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kgka_music_hl/ui/widgets/liquid_glass_ui.dart';

void main() {
  testWidgets('liquid glass dock refracts backdrop at rim', (tester) async {
    tester.view.physicalSize = const Size(780, 1400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              // High-contrast backdrop: vertical stripes + text rows so
              // rim refraction (compression/bending) is unmistakable.
              Positioned.fill(child: CustomPaint(painter: _StripesPainter())),
              const Positioned(
                left: 16,
                top: 430,
                right: 16,
                child: Text(
                  '回心转意 黑龙\n她的睫毛 周杰伦\n爱笑的眼睛 林俊杰\n故乡 许巍',
                  style: TextStyle(
                    fontSize: 26,
                    height: 1.7,
                    color: Colors.black,
                  ),
                ),
              ),
              Positioned(
                left: 15,
                right: 15,
                bottom: 24,
                child: LiquidGlassShaderBackdrop(
                  child: Container(
                    height: 68,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(32),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.white.withValues(alpha: .14),
                          Colors.white.withValues(alpha: .24),
                        ],
                      ),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: .65),
                        width: .8,
                      ),
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        Icon(Icons.home_rounded, size: 26),
                        Icon(Icons.leaderboard_rounded, size: 26),
                        Icon(Icons.radio_rounded, size: 26),
                        Icon(Icons.library_music_rounded, size: 26),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    // Let the fragment program load (real async) and rect measure.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    debugPrint(
      'shaderFilterSupported=${ui.ImageFilter.isShaderFilterSupported}',
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/liquid_glass_dock.png'),
    );
  });
  testWidgets('liquid glass dock on song list', (tester) async {
    tester.view.physicalSize = const Size(780, 1400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          backgroundColor: const Color(0xFFF2F4F8),
          body: Stack(
            children: [
              ListView.builder(
                itemCount: 20,
                itemBuilder: (_, i) => ListTile(
                  leading: Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      gradient: LinearGradient(
                        colors: [
                          Colors.primaries[i % Colors.primaries.length],
                          Colors.primaries[(i + 5) % Colors.primaries.length],
                        ],
                      ),
                    ),
                  ),
                  title: Text(
                    'Song title number $i',
                    style: const TextStyle(fontSize: 18),
                  ),
                  subtitle: const Text('Artist name'),
                  trailing: const Icon(Icons.favorite_border),
                ),
              ),
              Positioned(
                left: 15,
                right: 15,
                bottom: 24,
                child: LiquidGlassShaderBackdrop(
                  child: Container(
                    height: 68,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(32),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.white.withValues(alpha: .14),
                          Colors.white.withValues(alpha: .24),
                        ],
                      ),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: .65),
                        width: .8,
                      ),
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        Icon(Icons.home_rounded, size: 26),
                        Icon(Icons.leaderboard_rounded, size: 26),
                        Icon(Icons.radio_rounded, size: 26),
                        Icon(Icons.library_music_rounded, size: 26),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/liquid_glass_songlist.png'),
    );
  });
}

class _StripesPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    const colors = [
      Color(0xFFFF3B30),
      Color(0xFFFF9500),
      Color(0xFFFFCC00),
      Color(0xFF34C759),
      Color(0xFF007AFF),
      Color(0xFFAF52DE),
    ];
    final w = size.width / colors.length;
    for (var i = 0; i < colors.length; i++) {
      canvas.drawRect(
        Rect.fromLTWH(i * w, 0, w, size.height),
        Paint()..color = colors[i],
      );
    }
    final line = Paint()
      ..color = Colors.black
      ..strokeWidth = 3;
    for (var y = 0.0; y < size.height; y += 28) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
    }
  }

  @override
  bool shouldRepaint(_StripesPainter old) => false;
}

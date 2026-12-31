import 'package:flutter/material.dart';
import 'package:flutter_lyric/core/lyric_model.dart' as flm;
import 'package:flutter_lyric/flutter_lyric.dart' as fl;
import 'package:flutter_lyric/render/lyric_painter.dart' show LyricPainter;
import 'package:flutter_test/flutter_test.dart';
import 'package:kgka_music_hl/ui/widgets/blurred_lyric_view.dart';

flm.LyricModel _model({int count = 20, bool translation = false}) {
  return flm.LyricModel(
    lines: List.generate(count, (i) {
      final start = Duration(seconds: i * 4);
      final text = i.isEven ? '第 $i 句歌词需要换行并且包含双语翻译' : '短句 $i';
      return flm.LyricLine(
        start: start,
        end: start + const Duration(seconds: 4),
        text: text,
        translation: translation && i % 3 == 0 ? 'Line $i' : null,
        words: [
          flm.LyricWord(
            text: text,
            start: start,
            end: start + const Duration(seconds: 4),
          ),
        ],
      );
    }),
  );
}

fl.LyricStyle _style() => fl.LyricStyles.default1.copyWith(
  textStyle: const TextStyle(fontSize: 19, color: Colors.white),
  activeStyle: const TextStyle(fontSize: 28, color: Colors.white),
);

Widget _host(
  fl.LyricController controller, {
  VoidCallback? onEmptyTap,
  fl.LyricStyle? style,
}) {
  return MaterialApp(
    home: Center(
      child: BlurredLyricView(
        controller: controller,
        width: 320,
        height: 560,
        playing: false,
        onEmptyTap: onEmptyTap,
        style: style ?? _style(),
      ),
    ),
  );
}

void main() {
  testWidgets('点歌词文字跳转、点右侧空白不误跳', (tester) async {
    final controller = fl.LyricController();
    addTearDown(controller.dispose);
    controller.loadLyricModel(_model());
    final tapped = <int>[];
    controller.registerEvent(fl.LyricEvent.tapLine, (index) {
      if (index is int) tapped.add(index);
    });
    var emptyTaps = 0;
    await tester.pumpWidget(_host(controller, onEmptyTap: () => emptyTaps++));
    await tester.pumpAndSettle();
    controller.setProgress(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    final rect = tester.getRect(find.byType(BlurredLyricView));
    // Right blank beside the short active area: no seek, empty tap.
    await tester.tapAt(Offset(rect.right - 12, rect.top + rect.height * 0.43));
    await tester.pumpAndSettle();
    expect(tapped, isEmpty);
    expect(emptyTaps, 1);

    // On the glyphs at the left: seeks to that line.
    await tester.tapAt(Offset(rect.left + 48, rect.top + rect.height * 0.43));
    await tester.pumpAndSettle();
    expect(tapped, hasLength(1));
    expect(emptyTaps, 1);
  });

  // v84 组件整份搬入（不带五条修复）：远处普通行与升级为完整行后
  // 行高不一致（106 -> 60），此为 v84 原行为，期望按此同步。
  testWidgets('普通行行高为 v84 行为（升级后变化）', (tester) async {
    final controller = fl.LyricController();
    addTearDown(controller.dispose);
    controller.loadLyricModel(_model(count: 360, translation: true));
    await tester.pumpWidget(_host(controller));
    await tester.pumpAndSettle();

    LyricPainter painter() => tester
        .widgetList<CustomPaint>(
          find.descendant(
            of: find.byType(BlurredLyricView),
            matching: find.byType(CustomPaint),
          ),
        )
        .map((w) => w.painter)
        .whereType<LyricPainter>()
        .single;

    final layout = painter().layout;
    final distantHeight = layout.getLineHeight(false, 348);
    expect(layout.metrics[348].translationHeight, greaterThan(0));
    expect(distantHeight, greaterThan(layout.metrics[348].height));

    controller.setProgress(const Duration(seconds: 348 * 4 + 1));
    await tester.pumpAndSettle();
    expect(controller.activeIndexNotifiter.value, 348);
    expect(
      painter().layout.getLineHeight(false, 348),
      lessThan(distantHeight),
    );
  });

  testWidgets('换句波浪动画期间动画行直绘、静止后走位图缓存', (tester) async {
    final controller = fl.LyricController();
    addTearDown(controller.dispose);
    controller.loadLyricModel(_model(translation: true));
    var hits = 0;
    var creates = 0;
    BlurredLyricView.debugOnBlurCacheHit = () => hits++;
    BlurredLyricView.debugOnBlurCacheCreate = () => creates++;
    addTearDown(() {
      BlurredLyricView.debugOnBlurCacheHit = null;
      BlurredLyricView.debugOnBlurCacheCreate = null;
    });
    final style = _style().copyWith(
      enableSwitchAnimation: true,
      scrollDuration: const Duration(milliseconds: 480),
    );
    await tester.pumpWidget(_host(controller, style: style));
    await tester.pumpAndSettle();
    controller.setProgress(const Duration(seconds: 17));
    await tester.pumpAndSettle();

    hits = 0;
    creates = 0;
    // Sequential switch: sigma interpolates during the wave and
    // animated lines draw directly, bypassing the bitmap cache so
    // the blur gradient stays smooth instead of stepping.
    controller.setProgress(const Duration(seconds: 21));
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 32));
    }
    expect(controller.activeIndexNotifiter.value, 5);
    expect(creates, 0);
    expect(hits, 0);
    // Once the wave settles, static lines use the cache again.
    await tester.pumpAndSettle();
    expect(creates, greaterThan(0));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

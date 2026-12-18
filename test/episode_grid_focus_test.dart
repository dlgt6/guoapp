import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/player/episode_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<Episode> _episodes(int count) => [
  for (var i = 0; i < count; i++) Episode(const {}, i + 1),
];

Widget _host({required bool initialFocus, required bool touch, int current = 3}) =>
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 600,
          height: 400,
          child: EpisodeGrid(
            episodes: _episodes(20),
            current: current,
            selecting: false,
            selected: const {},
            touch: touch,
            initialFocus: initialFocus,
            onSelectionChanged: () {},
            onPick: (_) {},
          ),
        ),
      ),
    );

void main() {
  testWidgets('initialFocus focuses the current episode cell when not touch', (
    tester,
  ) async {
    await tester.pumpWidget(_host(initialFocus: true, touch: false));
    // 网格懒加载 + 多次 post-frame 重试，需多泵几帧。
    for (var i = 0; i < 8; i++) {
      await tester.pump();
    }
    final focus = FocusManager.instance.primaryFocus;
    expect(focus, isNotNull, reason: '应有节点获得焦点');
    expect(
      focus!.debugLabel,
      'episode-current',
      reason: '焦点应落在当前集格子绑定的 _currentFocus',
    );
  });

  testWidgets('no autofocus for touch grid', (tester) async {
    await tester.pumpWidget(_host(initialFocus: true, touch: true));
    for (var i = 0; i < 8; i++) {
      await tester.pump();
    }
    final focus = FocusManager.instance.primaryFocus;
    expect(
      focus?.debugLabel,
      isNot('episode-current'),
      reason: '触摸模式不应抢焦点',
    );
  });

  testWidgets('no autofocus when initialFocus is false', (tester) async {
    await tester.pumpWidget(_host(initialFocus: false, touch: false));
    for (var i = 0; i < 8; i++) {
      await tester.pump();
    }
    final focus = FocusManager.instance.primaryFocus;
    expect(
      focus?.debugLabel,
      isNot('episode-current'),
      reason: '未开启 initialFocus 时不应抢焦点',
    );
  });
}

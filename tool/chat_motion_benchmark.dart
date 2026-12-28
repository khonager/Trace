// Run separately with flutter test tool/chat_motion_benchmark.dart.
// Real engine timestamps on the software-rendered Flutter test host.
// Never instantiate a Matrix client or read a personal room.
import 'dart:ui' show FrameTiming;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace/app/trace_app.dart';

void main() {
  final binding = LiveTestWidgetsFlutterBinding()
    ..framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('sample real list to room frames', (tester) async {
    await binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => binding.setSurfaceSize(null));
    await tester.pumpWidget(const TraceApp());
    await tester.pumpAndSettle();
    final frames = <FrameTiming>[];
    final warm = <FrameTiming>[];
    final first = <int>[];
    final row = find.byKey(const Key('conversation-row-1'));
    final title = find.byKey(const Key('conversation-title-kai'));
    final timeline = find.byKey(const ValueKey('messages-kai'));
    void collect(List<FrameTiming> batch) => frames.addAll(batch);
    binding.addTimingsCallback(collect);
    addTearDown(() => binding.removeTimingsCallback(collect));
    int percentile(List<int> values, double p) {
      values.sort();
      return values[(values.length * p).ceil() - 1];
    }

    void report(String phase, List<FrameTiming> data) {
      expect(data, isNotEmpty);
      final total = data.map((f) => f.totalSpan.inMicroseconds).toList();
      final build = data.map((f) => f.buildDuration.inMicroseconds).toList();
      final raster = data.map((f) => f.rasterDuration.inMicroseconds).toList();
      debugPrint(
        'CHAT_METRIC $phase frames=${data.length} total_p95_us=${percentile(total, .95)} max_us=${total.last} build_p95_us=${percentile(build, .95)} raster_p95_us=${percentile(raster, .95)}',
      );
    }

    for (var pass = 0; pass < 7; pass++) {
      await tester.pump(const Duration(milliseconds: 160));
      expect(
        tester.getSize(find.byKey(const Key('chat-workspace'))).width,
        390,
      );
      expect(row.hitTestable(), findsOneWidget);
      frames.clear();
      final watch = Stopwatch()..start();
      await tester.tap(row);
      for (var tick = 0; tick < 100; tick++) {
        await binding.endOfFrame;
        if (title.evaluate().isNotEmpty &&
            timeline.evaluate().isNotEmpty &&
            tester.getCenter(title).dx < 390) {
          break;
        }
      }
      expect(title, findsOneWidget);
      expect(tester.getCenter(title).dx, lessThan(390));
      first.add(watch.elapsedMicroseconds);
      await tester.pump(const Duration(milliseconds: 600));
      if (pass == 0) {
        report('cold', frames);
      } else {
        warm.addAll(frames);
      }
      await tester.drag(
        find.byKey(const Key('chat-workspace')),
        const Offset(320, 0),
      );
      await tester.pumpAndSettle();
      expect(row.hitTestable(), findsOneWidget);
    }
    report('warm', warm);
    debugPrint(
      'CHAT_METRIC first_visible_title_and_timeline_us cold=${first.first} warm_median=${percentile(first.skip(1).toList(), .5)}',
    );
  });
}

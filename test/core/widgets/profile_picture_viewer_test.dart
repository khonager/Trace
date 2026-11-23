import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace/core/widgets/profile_picture_viewer.dart';

Future<Uint8List> picture(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xff9bc1ba),
  );
  canvas.drawCircle(
    Offset(width * .5, height * .5),
    height * .35,
    Paint()..color = const Color(0xff334b60),
  );
  final recording = recorder.endRecording();
  final image = await recording.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  recording.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  for (final dimensions in [const Size(400, 200), const Size(200, 400)]) {
    for (final screen in [const Size(400, 800), const Size(1200, 900)]) {
      testWidgets(
        'fits $dimensions on $screen and zooms to screen-sized pixels',
        (tester) async {
          tester.view.devicePixelRatio = 2;
          tester.view.physicalSize = screen * 2;
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          final bytes = (await tester.runAsync(
            () => picture(dimensions.width.toInt(), dimensions.height.toInt()),
          ))!;
          await tester.pumpWidget(
            MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => ProfilePictureViewer(
                          name: 'Alex',
                          image: Future.value(bytes),
                          imageKey: const Key('picture'),
                          downloadAction: const IconButton(
                            onPressed: null,
                            icon: Icon(Icons.download_outlined),
                          ),
                        ),
                      ),
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          await tester.runAsync(
            () => precacheImage(
              MemoryImage(bytes),
              tester.element(find.byType(ProfilePictureViewer)),
            ),
          );
          await tester.pumpAndSettle();
          final imageSize = tester.getSize(find.byKey(const Key('picture')));
          expect(imageSize.aspectRatio, closeTo(dimensions.aspectRatio, .001));
          final viewer = tester.widget<InteractiveViewer>(
            find.byType(InteractiveViewer),
          );
          expect(tester.getSize(find.byType(InteractiveViewer)), screen);
          expect(
            imageSize.width * viewer.maxScale / dimensions.width,
            greaterThanOrEqualTo(screen.longestSide - .001),
          );
          // A pinch enlarges the picture beyond its original popup bounds.
          final center = tester.getCenter(find.byKey(const Key('picture')));
          final first = await tester.startGesture(
            center - const Offset(30, 0),
            pointer: 1,
          );
          final second = await tester.startGesture(
            center + const Offset(30, 0),
            pointer: 2,
          );
          await first.moveTo(center - const Offset(90, 0));
          await second.moveTo(center + const Offset(90, 0));
          await tester.pump();
          await first.up();
          await second.up();
          await tester.pumpAndSettle();
          expect(
            viewer.transformationController!.value.getMaxScaleOnAxis(),
            greaterThan(1.0),
          );
          // Continue panning from outside the original image, on the full canvas.
          final before = viewer.transformationController!.value.clone();
          await tester.dragFrom(const Offset(10, 100), const Offset(60, 40));
          await tester.pumpAndSettle();
          expect(viewer.transformationController!.value, isNot(before));
          expect(find.byType(ProfilePictureViewer), findsOneWidget);
          await tester.tap(find.byTooltip('Close'));
          await tester.pumpAndSettle();
          expect(find.byType(ProfilePictureViewer), findsNothing);
        },
      );
    }
  }

  testWidgets('capture profile picture popup and zoom', (tester) async {
    if (!const bool.fromEnvironment('CAPTURE_PROFILE_VIEWER')) return;
    await tester.runAsync(() async {
      final font = Platform.environment['TRACE_CAPTURE_FONT'];
      if (font != null) {
        await (FontLoader(
          'CaptureSans',
        )..addFont(File(font).readAsBytes().then(ByteData.sublistView))).load();
      }
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    });
    debugDisableShadows = false;
    addTearDown(() => debugDisableShadows = true);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final bytes = (await tester.runAsync(() => picture(400, 200)))!;
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(fontFamily: 'CaptureSans'),
          home: Scaffold(
            backgroundColor: const Color(0xff777773),
            body: ProfilePictureViewer(
              name: 'Alex',
              image: Future.value(bytes),
              downloadAction: const IconButton(
                onPressed: null,
                icon: Icon(Icons.download_outlined),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => precacheImage(
        MemoryImage(bytes),
        tester.element(find.byType(ProfilePictureViewer)),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> capture(String name) async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      await File(
        'docs/screenshots/$name.png',
      ).writeAsBytes(data!.buffer.asUint8List());
    }

    await tester.runAsync(() => capture('profile-picture-popup'));
    tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value = Matrix4.identity()
      ..translateByDouble(-400, -450, 0, 1)
      ..scaleByDouble(2, 2, 1, 1);
    await tester.pumpAndSettle();
    await tester.runAsync(() => capture('profile-picture-zoom'));
    debugDisableShadows = true;
  });
}

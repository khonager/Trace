import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:giphy_flutter_sdk/dto/giphy_content_request.dart';
import 'package:trace/features/chat/presentation/giphy_picker.dart';

class _Studio extends GiphyStudio {
  int requests = 0;

  @override
  bool get available => true;

  @override
  Future<void> initialize() async {}

  @override
  Widget grid(
    BuildContext context,
    GiphyContentRequest request,
    ValueChanged<StudioMedia> onPick,
  ) {
    requests++;
    return const Text('Results');
  }
}

void main() {
  testWidgets('manual GIF search opens directly without sending the draft', (
    tester,
  ) async {
    final studio = _Studio();
    var otherSources = false;
    await tester.pumpWidget(
      MaterialApp(
        home: StudioScope(
          studio: studio,
          child: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  await openStudio(
                    context,
                    'editable draft',
                    () => true,
                    true,
                    mode: StudioMode.gif,
                    onOtherSources: (query) =>
                        otherSources = query == 'edited search',
                  );
                },
                child: const Text('GIF'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('GIF'));
    await tester.pumpAndSettle();
    expect(find.text('Open GIPHY?'), findsNothing);
    expect(find.text('GIFs & stickers'), findsOneWidget);
    expect(find.text('Search GIFs or stickers.'), findsOneWidget);
    expect(studio.requests, 0);
    final field = tester.widget<TextField>(
      find.byKey(const Key('studio-query')),
    );
    expect(field.controller!.text, 'editable draft');
    await tester.enterText(
      find.byKey(const Key('studio-query')),
      'edited search',
    );
    await tester.pump();
    expect(studio.requests, 0);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.text('Results'), findsOneWidget);
    expect(studio.requests, greaterThan(0));
    await tester.tap(find.byTooltip('Other media sources'));
    await tester.pumpAndSettle();
    expect(otherSources, isTrue);
    expect(find.text('GIF'), findsOneWidget);
  });
}

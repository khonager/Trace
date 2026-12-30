import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trace/features/chat/application/configured_media_search_client.dart';
import '../../../tool/klipy_qa.dart';

void main() {
  test('documented search categories stay distinct from generation', () {
    expect(QaCategory.values.map((c) => c.path), [
      'gifs',
      'stickers',
      'static-memes',
      'clips',
      'emojis',
    ]);
    expect(QaCategory.clips.mime, 'video/mp4');
    expect(QaCategory.emoji.mime, 'image/png');
  });
  test('QA accepts only one matching mobile debug configuration', () {
    String? check(
      TargetPlatform p, {
      bool web = false,
      bool debug = true,
      String android = 'fixture',
      String ios = '',
    }) => qaKey(p, debug: debug, web: web, android: android, ios: ios);
    expect(check(TargetPlatform.android), 'fixture');
    expect(check(TargetPlatform.iOS), isNull);
    expect(check(TargetPlatform.iOS, android: '', ios: 'fixture'), 'fixture');
    expect(check(TargetPlatform.android, ios: 'otherFixture'), isNull);
    expect(check(TargetPlatform.android, debug: false), isNull);
    expect(check(TargetPlatform.android, web: true), isNull);
    expect(check(TargetPlatform.macOS), isNull);
  });
  testWidgets(
    'preview uses only two explicit KLIPY searches, no share or send',
    (tester) async {
      final kinds = <String>[];
      final search = KlipySearch(
        'fixture',
        client: MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.host, 'api.klipy.com');
          expect(request.url.queryParameters['q'], 'wave');
          expect(request.url.queryParameters['content_filter'], 'high');
          final kind = request.url.pathSegments[3];
          kinds.add(kind);
          if (kind == 'stickers') return http.Response('', 429);
          return http.Response(
            jsonEncode({
              'data': {'data': []},
            }),
            200,
          );
        }),
      );
      await tester.pumpWidget(MaterialApp(home: KlipyPreview(search: search)));
      expect(kinds, isEmpty);
      await tester.tap(find.text('Search KLIPY'));
      await tester.pumpAndSettle();
      expect(kinds, unorderedEquals(['gifs', 'stickers']));
      expect(find.text('Search unavailable'), findsOneWidget);
      expect(find.text('No results'), findsOneWidget);
      await tester.tap(find.text('Search KLIPY'));
      await tester.pumpAndSettle();
      expect(kinds, hasLength(2));
      expect(find.text('Send'), findsNothing);
    },
  );
}

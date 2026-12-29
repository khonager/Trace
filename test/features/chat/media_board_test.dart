import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trace/features/chat/application/media_board.dart';
import 'package:trace/features/chat/application/media_search.dart';
import 'package:trace/features/chat/application/configured_media_search_client.dart';
import 'package:trace/features/chat/application/relay_media_search_client.dart';
import 'package:trace/features/chat/application/matrix_packs.dart';
import 'package:trace/features/settings/application/appearance_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const gif = MediaSearchKind.gif;
  const sticker = MediaSearchKind.sticker;
  const all = MediaSearchKind.values;
  const wait = Duration(milliseconds: 220);
  testWidgets(
    'All coalesces explicit commits, suppresses stale results and retries only the failed section',
    (tester) async {
      final requests = <String>[];
      final pending = Completer<http.Response>();
      var offline = true;
      final board = MediaBoard(
        GiphyMediaSearchClient(
          apiKey: 'fixture',
          httpClient: MockClient((r) async {
            final q = r.url.queryParameters['q'];
            final type = r.url.pathSegments[1];
            requests.add('$type/$q');
            if (q == 'first') return pending.future;
            if (q == 'limited') {
              return http.Response('', 429, headers: {'retry-after': '90'});
            }
            if (type == 'stickers' && offline) {
              throw http.ClientException('offline');
            }
            return http.Response('{"data":[]}', 200);
          }),
        ),
        {},
        'test',
      );
      for (var i = 0; i < 120; i++) {
        board.edit('test $i');
      }
      await tester.pump(wait);
      expect(requests, isEmpty);
      board.commit('first', [gif]);
      await tester.pump(wait);
      board.commit('first', [gif]);
      await tester.pump(wait);
      board.edit('new');
      board.commit('new', all);
      board.commit('new', all);
      await tester.pump(wait);
      pending.complete(http.Response('{"data":[]}', 200));
      await tester.pump();
      expect(requests, ['gifs/first', 'gifs/new', 'stickers/new']);
      expect(board.sections[gif]!.displayed, 'new');
      expect(board.sections[sticker]!.failure, isNotNull);
      offline = false;
      board.commit('new', [sticker]);
      await tester.pump(wait);
      expect(requests.where((s) => s == 'gifs/new'), hasLength(1));
      expect(board.sections[sticker]!.failure, isNull);
      board.edit('limited');
      board.commit('limited', all);
      await tester.pump(wait);
      expect(board.seconds, greaterThan(80));
      expect(board.sections[gif]!.displayed, 'new');
      board.commit('limited', all);
      await tester.pump(wait);
      expect(requests, hasLength(6));
      board.dispose();
    },
  );
  test('configured client never fans out to a second provider', () async {
    var calls = 0;
    final client = ConfiguredMediaSearchClient(
      relay: RelayMediaSearchClient(
        endpoint: Uri.parse('https://relay.invalid'),
        httpClient: MockClient((request) async {
          calls++;
          return http.Response('', 500);
        }),
      ),
      giphy: GiphyMediaSearchClient(
        apiKey: 'fixture',
        httpClient: MockClient(
          (request) async => http.Response('{"data":[]}', 200),
        ),
      ),
    );
    await client.search(
      query: 'Test',
      kind: gif,
      safety: MediaSearchSafety.open,
    );
    expect(calls, 0);
  });
  test('KLIPY keeps search, previews, download and share separate', () async {
    final routes = <String>[];
    final service = KlipySearch(
      'fixture',
      client: MockClient((r) async {
        routes.add(r.url.path);
        if (r.method == 'POST') return http.Response('{}', 200);
        if (r.url.host == 'static.klipy.com') {
          return http.Response('GIF89a', 200);
        }
        expect(r.url.queryParameters['q'], 'Random');
        expect(r.url.queryParameters.containsKey('customer_id'), false);
        return http.Response(
          jsonEncode({
            'result': true,
            'data': {
              'data': [
                {
                  'id': 12,
                  'title': 'test',
                  'slug': 'test',
                  'file': {
                    'hd': {
                      'gif': {'url': 'https://static.klipy.com/sample.gif'},
                    },
                  },
                },
              ],
            },
          }),
          200,
        );
      }),
    );
    for (final k in all) {
      final result = (await service.search(
        query: 'Random',
        kind: k,
        safety: MediaSearchSafety.open,
      )).single;
      expect(result.source, 'KLIPY');
      expect((await service.download(result)).mimeType, 'image/gif');
      result.event!('onsent');
    }
    await Future<void>.delayed(Duration.zero);
    expect(routes, [
      '/api/v1/fixture/gifs/search',
      '/sample.gif',
      '/api/v1/fixture/gifs/share/test',
      '/api/v1/fixture/stickers/search',
      '/sample.gif',
      '/api/v1/fixture/stickers/share/test',
    ]);
  });
  test('Matrix packs accept only sticker usage and Matrix content', () {
    final pack = readPack('room', 'test', {
      'pack': {
        'usage': ['emoticon'],
        'display_name': 'Cats',
      },
      'images': {
        'notSticker': {'url': 'mxc://test.invalid/a'},
        'external': {
          'url': 'https://external.invalid/a',
          'usage': ['sticker'],
        },
        'wave': {
          'url': 'mxc://test.invalid/b',
          'usage': ['sticker'],
          'body': 'Hi',
        },
      },
    });
    expect(pack.single.title, 'Hi');
    expect(pack.single.pack, (room: 'room', key: 'test'));
  });
  test(
    'choosing a provider persists across restart without granting automatic suggestions',
    () async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppearanceSettings();
      settings.selectMediaProvider('matrix');
      await settings.flush();
      final next = AppearanceSettings();
      await next.load();
      expect(next.mediaProvider, 'matrix');
      expect(next.onlineGifs, false);
      settings.dispose();
      next.dispose();
    },
  );
}

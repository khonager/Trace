import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace/features/chat/application/gif_suggestions.dart';

void main() {
  test('metadata must match a subject, not just attribution or filler', () {
    expect(
      relevantGifRow('Dancing in the rain', [
        {'title': 'The cat GIF by GIPHY', 'username': 'rain'},
      ]),
      isFalse,
    );
    expect(
      relevantGifRow('Wie schön ist das', [
        {'title': 'Das ist super'},
      ]),
      isFalse,
    );
    expect(
      relevantGifRow('Ein schöner Tag', [
        {'slug': 'schön-wetter'},
      ]),
      isTrue,
    );
    expect(
      relevantGifRow('Happy dancing cats', [
        {
          'tags': ['dancing'],
        },
      ]),
      isTrue,
    );
    expect(
      relevantGifRow('Hello 世界', [
        {'alt_text': '世界'},
      ]),
      isTrue,
    );
    expect(relevantGifRow('Random', []), isFalse);
  });

  test('bounded phrases preserve language, case and ordinary short edits', () {
    expect(suggestionQuery('a quokka'), 'a quokka');
    expect(
      suggestionQuery('  Wie   schön,\n ist DAS?! 😊 '),
      'Wie schön ist DAS',
    );
    expect(
      suggestionQuery("Hey, let's go nach Köln!"),
      "Hey let's go nach Köln",
    );
    expect(suggestionQuery('mañana 你好 Привет'), 'mañana 你好 Привет');
    expect(suggestionQuery('OK!'), 'OK');
    expect(suggestionQuery('Hi I'), 'Hi I');
    final long =
        'Today I was out in the sunshine enjoying a beautiful walk in the park and now I am so excited about the weekend with my favourite people!';
    expect(suggestionQuery(long)!.length, lessThanOrEqualTo(50));
    expect(
      suggestionQuery(long),
      endsWith('the weekend with my favourite people'),
    );
    expect(suggestionQuery('my password is hidden $long'), isNull);
    expect(suggestionQuery('ein würfel'), 'ein würfel');
    for (final text in ['test', 'Test', 'Random', 'Quokka', 'würfel']) {
      expect(suggestionQuery(text), text);
    }
    for (final text in [
      'Code',
      'PIN',
      'Password',
      'mypassword',
      'secrethere',
      'Passphrase',
      'secret',
      'pAsSwOrD',
      'a123',
      '+123456789',
      'a@example.org',
      'https://example.org',
      'a' * 121,
      'my password',
      'an otp',
      'x',
      '  ',
      '...',
      'Bearer abcdef',
      'example.org hello',
      'a very long access key',
      'key: abc',
      'sk-test_abc',
      '12 34 56',
      'Please log in with 123456',
      'my email here',
      '1234 something',
      'see https://example.org',
      'hello @name:example.org',
      'a veryveryveryveryveryveryveryveryverylongword',
    ]) {
      expect(suggestionQuery(text), isNull);
    }
  });
  test(
    'no fallback to manual credentials and budget survives restarts',
    () async {
      SharedPreferences.setMockInitialValues({});
      var now = DateTime.utc(2026);
      var count = 0;
      GifSuggestions create(String key) => GifSuggestions(
        key: key,
        manualKey: 'manual',
        clock: () => now,
        client: () => MockClient((request) async {
          count++;
          return http.Response(
            '{"data":[]}',
            count == 13 ? 429 : 200,
            headers: {
              'content-type': 'application/json',
              'retry-after': '7200',
            },
          );
        }),
      );
      expect(
        GifSuggestions(
          key: 'same',
          sdkKey: ' same ',
          manualKey: 'manual',
        ).configured,
        isFalse,
      );
      for (final key in ['', ' manual ']) {
        expect(create(key).configured, isFalse);
      }
      Future<void> search() async {
        final source = create('dedicated');
        await source.search(source.request(), 'quokka');
      }

      for (var i = 0; i < 15; i++) {
        await search();
        await search();
        expect(count, i < 12 ? i + 1 : 12);
        now = now.add(const Duration(seconds: 16));
      }
      now = now.add(const Duration(hours: 1));
      await search();
      now = now.add(const Duration(minutes: 61));
      await search();
      expect(count, 13);
      now = now.add(const Duration(hours: 1));
      await search();
      expect(count, 14);
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        expect(prefs.get(key).toString(), matches(RegExp(r'^[0-9\[\], ]+$')));
      }
    },
  );
}

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace/features/chat/application/gif_suggestions.dart';

void main() {
  test('only one eligible literal word can leave a draft', () {
    expect(suggestionWord('a quokka'), 'quokka');
    expect(suggestionWord('ein würfel'), 'würfel');
    for (final text in ['test', 'Test', 'Random', 'Quokka', 'würfel']) {
      expect(suggestionWord(text), text);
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
      'a UserName',
      'hello Joe',
      'my email here',
      '1234 something',
      'see https://example.org',
      'hello @name:example.org',
      'a veryveryveryverylongword',
    ]) {
      expect(suggestionWord(text), isNull);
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

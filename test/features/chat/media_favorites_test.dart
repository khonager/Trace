import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace/features/chat/application/media_favorites.dart';
import 'package:trace/features/chat/application/media_search.dart';
import 'package:trace/features/chat/application/media_ideas.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('persists GIF and sticker favorites separately', () async {
    final store = SharedPreferencesMediaFavoriteStore();
    final gif = _result(id: 'gif-one', source: 'Brave');
    final sticker = _result(id: 'sticker-one', source: 'GIPHY');

    await store.save(MediaSearchKind.gif, [gif]);
    await store.save(MediaSearchKind.sticker, [sticker]);

    final gifs = await store.load(MediaSearchKind.gif);
    final stickers = await store.load(MediaSearchKind.sticker);
    expect(gifs.single.id, 'gif-one');
    expect(gifs.single.source, 'Brave');
    expect(stickers.single.id, 'sticker-one');
    expect(stickers.single.source, 'GIPHY');
  });

  test(
    'offline stickers rank matches but never require a recognized keyword',
    () {
      expect(mediaIdeasFor('Test').first, MediaIdea.lab);
      expect(mediaIdeasFor('Random').first, MediaIdea.dice);
      expect(mediaIdeasFor('haha').first, MediaIdea.laugh);
      expect(mediaIdeasFor('Alles Gute zum Geburtstag!').first, MediaIdea.cake);
      for (final draft in ['Zyxquorb', '猫', '🥑', '?', '6', 'a' * 8000]) {
        expect(mediaIdeasFor(draft).toSet(), hasLength(12));
      }
      expect(mediaIdeasFor('   '), isEmpty);
      expect(
        mediaIdeasFor('novel', recent: [MediaIdea.planet]).first,
        MediaIdea.planet,
      );
      expect(
        mediaIdeasFor('Random', recent: [MediaIdea.planet]).first,
        MediaIdea.dice,
      );
    },
  );

  test('ignores malformed stored favorites', () async {
    SharedPreferences.setMockInitialValues({
      'chat.media_favorites.v1.gif': ['not json', '{}'],
    });

    final favorites = await SharedPreferencesMediaFavoriteStore().load(
      MediaSearchKind.gif,
    );

    expect(favorites, isEmpty);
  });
}

MediaSearchResult _result({required String id, required String source}) =>
    MediaSearchResult(
      id: id,
      title: 'Favorite media',
      previewUri: Uri.parse('https://media.example/$id-preview.gif'),
      downloadUri: Uri.parse('https://media.example/$id.gif'),
      mimeType: 'image/gif',
      source: source,
      width: 200,
      height: 160,
    );

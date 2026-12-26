import 'dart:typed_data';

import 'media_favorites.dart';
import 'media_search.dart';

typedef MediaIdea = ({
  MediaSearchKind kind,
  MediaSearchResult? result,
  Uint8List? bytes,
  String term,
});

// Only these fixed labels may become search shortcuts. Never copy a word
// from a message into a provider query.
const _topics = {
  'hello': 'hello hi hey hallo moin servus wave waving winken 👋',
  'laugh': 'laugh laughing haha hahaha lol lmao lustig lachen witzig 😂 🤣',
  'love': 'love lieben liebe lieb herz heart kiss kuss ❤️ ❤ 😍 🥰',
  'thanks': 'thanks thank danke dank dankeschön dankeschon 🙏',
  'party': 'party feiern feier yay juhu hooray cheers prost 🎉 🥳',
  'birthday': 'birthday geburtstag geburtstagskind 🎂',
  'congrats': 'congrats congratulations glückwunsch glückwünsche bravo 👏',
  'good night': 'night goodnight nacht schlaf schlafen müde tired 😴',
  'good morning': 'morning morgen frühstück coffee kaffee ☕',
  'hug': 'hug hugs umarmung drück knuddel 🤗',
  'sad': 'sad traurig weinen crying cry 😭 😢',
  'sorry': 'sorry entschuldigung leid',
  'wow': 'wow omg surprised krass wahnsinn 🤯 😮',
  'yes': 'yes yeah okay klar genau super toll 👍',
  'bye': 'bye goodbye tschüss tschuss ciao',
  'cat': 'cat cats kitty kitten katze katzen kater 🐱',
  'dog': 'dog dogs puppy hund hunde 🐶',
};

final _topicByWord = {
  for (final topic in _topics.entries)
    for (final word in topic.value.split(' ')) word: topic.key,
};
final _words = RegExp(
  r'[\p{L}\p{N}]+|\p{Extended_Pictographic}',
  unicode: true,
);

Iterable<String> _tokens(String text) =>
    _words.allMatches(text.toLowerCase()).map((match) => match[0]!);

bool _safe(Uri url) =>
    url.scheme == 'https' && url.host.isNotEmpty && url.userInfo.isEmpty;

bool validMediaIdea(MediaSearchResult result) =>
    result.id.trim().isNotEmpty &&
    result.title.trim().isNotEmpty &&
    result.title.length <= 200 &&
    _safe(result.previewUri) &&
    _safe(result.downloadUri) &&
    const {'image/gif', 'image/webp', 'image/png'}.contains(result.mimeType);

/// Bounded metadata index. No controller, draft history or provider access.
class MediaIdeaIndex {
  final _items = <(MediaIdea, Set<String>)>[];

  MediaIdeaIndex(Iterable<MediaIdea> items) {
    final seen = <(MediaSearchKind, String)>{};
    for (final item in items) {
      final result = item.result;
      if (result == null ||
          !validMediaIdea(result) ||
          !seen.add((item.kind, mediaFavoriteId(result)))) {
        continue;
      }
      final words = _tokens(result.title).toSet();
      _items.add((
        item,
        {
          ...words,
          ...words.map((word) => _topicByWord[word]).whereType<String>(),
        },
      ));
    }
  }

  List<MediaIdea> match(String draft) {
    if (draft.isEmpty) return const [];
    final start = draft.length > 120 ? draft.length - 120 : 0;
    final tokens = _tokens(draft.substring(start)).toList();
    if (start > 0 && tokens.isNotEmpty) tokens.removeAt(0);
    for (final word in tokens.reversed.take(4)) {
      final topic = _topicByWord[word];
      if (topic == null && word.length < 3) continue;
      final ideas = <MediaIdea>[];
      final shortcuts = <MediaIdea>[];
      for (final kind in MediaSearchKind.values) {
        final hits = _items.where(
          (entry) =>
              entry.$1.kind == kind &&
              (entry.$2.contains(word) || entry.$2.contains(topic)),
        );
        ideas.addAll(hits.take(2).map((entry) => entry.$1));
        if (hits.isEmpty && topic != null) {
          shortcuts.add((kind: kind, result: null, bytes: null, term: topic));
        }
      }
      if (ideas.isNotEmpty || shortcuts.isNotEmpty) {
        return [...ideas, ...shortcuts];
      }
    }
    return const [];
  }
}

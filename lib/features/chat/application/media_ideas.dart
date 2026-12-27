/// Only app-owned assets are eligible. No provider IDs, search history or URLs.
enum MediaIdea {
  lab(
    'Experiment',
    'test testing tests check probe versuch experiment prüfen science chemistry labor lab 🧪',
  ),
  dice(
    'Roll the dice',
    'random zufall zufällig lucky glück würfel chance roulette chaos gamble 🎲',
  ),
  laugh(
    'Cracking up',
    'haha hahaha hehehe lol funny laugh lmao lachen lustig witzig 😂 🤣',
  ),
  heart(
    'All love',
    'love liebe hugs hug kiss kuss heart lieb herz drück lieben sweetheart ❤ 🥰 😍',
  ),
  coffee(
    'Coffee break',
    'coffee kaffee break work morgen morning tee tea early pause ☕',
  ),
  cat(
    'Hello kitty',
    'hello hi hallo hey moin cat kitten katze katzen kitty meow 👋 🐱',
  ),
  planet(
    'In orbit',
    'space saturn world welt planet stars alien universe crazy weird strange 🪐',
  ),
  cheers(
    'Cheers',
    'cheers party drinks drink prost feiern feier beer bier yay weekend wochenende 🍻 🥳',
  ),
  rain(
    'Rainy day',
    'rain regen sad traurig cry crying storm weather wetter sorry leid 😢 😭',
  ),
  toast(
    'Toasty',
    'toast bread brot hungry essen food hunger breakfast frühstück lecker yum 🍞',
  ),
  wow(
    'Whoa',
    'wow whoa omg what was echt really shocked surprise krass wahnsinn 😮 🤯',
  ),
  frog(
    'Little frog',
    'frog frosch green grün pond meme silly wild nature natur 🐸',
  ),
  ghost(
    'Boo',
    'ghost geist boo spooky halloween scared angst bye goodbye tschüss ciao 👻',
  ),
  flower(
    'For you',
    'flower blume flowers blumen danke thank thanks dankeschön pretty schön frühling spring 🌸 🙏',
  ),
  rocket(
    'Lift off',
    'go let start launch fast los schnell speed race travel reise ready rocket rakete 🚀',
  ),
  cake(
    'Happy birthday',
    'cake birthday kuchen geburtstag happy glückwunsch celebrate party torte 🎂',
  ),
  sleep(
    'Sleep tight',
    'sleep tired müde night goodnight nacht mond moon dreaming träume schlaf schlafen 😴 🌙',
  ),
  fire('On fire', 'fire feuer hot heiß cool lit amazing awesome stark geil 🔥'),
  dog(
    'Best friend',
    'dog puppy hund hunde freund freunde friends friend cute süß good 🐶',
  ),
  game(
    'Play time',
    'play game gamer gaming spiel spielen zocken win won controller 🎮',
  ),
  music(
    'Good vibes',
    'music musik song dance tanzen sing singen lied sound vibes 🎵 🎶',
  ),
  fish(
    'Splash',
    'fish fisch sea meer ocean swim schwimmen water wasser beach strand 🐟',
  ),
  gift(
    'Surprise',
    'gift present geschenk surprise überraschung christmas weihnachten birthday 🎁',
  ),
  star(
    'Shine',
    'star stern yes okay ok ja super toll bravo congrats congratulations gut great nice schön ⭐ 👍',
  );

  const MediaIdea(this.title, this.tags);
  final String title;
  final String tags;
  String get thumbnail => 'assets/sparks/$name.png';
  String get animation => 'assets/sparks/$name.gif';
}

final _words = RegExp(
  r'[\p{L}\p{N}]+|\p{Extended_Pictographic}',
  unicode: true,
);

final _index = {
  for (final idea in MediaIdea.values)
    idea: {idea.name, ...idea.tags.split(' ')},
};

/// Score the last few words, with partial matches while typing. Keep the
/// fallback order stable within a word. Nothing from the draft is saved.
List<MediaIdea> mediaIdeasFor(
  String draft, {
  List<MediaIdea> recent = const [],
}) {
  final tail = draft.length > 160 ? draft.substring(draft.length - 160) : draft;
  if (tail.trim().isEmpty && draft.trim().isEmpty) return const [];
  final words = _words
      .allMatches(tail.toLowerCase())
      .map((m) => m[0]!)
      .toList()
      .reversed
      .take(4);
  final scores = <MediaIdea, int>{};
  for (final entry in _index.entries) {
    var weight = 8;
    var score = 0;
    for (final word in words) {
      if (entry.value.contains(word)) {
        score += 16 * weight;
      } else if (word.length >= 3 &&
          entry.value.any((tag) => tag.startsWith(word))) {
        score += 6 * weight;
      }
      weight ~/= 2;
    }
    scores[entry.key] = score;
  }
  final catalog = MediaIdea.values;
  final offset = (words.firstOrNull ?? tail).runes.first % catalog.length;
  final results = <MediaIdea>{
    ...recent,
    ...catalog.skip(offset),
    ...catalog.take(offset),
  }.toList();
  final order = results.toList();
  results.sort((a, b) {
    final rank = scores[b]!.compareTo(scores[a]!);
    return rank != 0 ? rank : order.indexOf(a).compareTo(order.indexOf(b));
  });
  return results.take(12).toList(growable: false);
}

/// Only app-owned assets are eligible. No provider IDs, search history or URLs.
enum MediaIdea {
  lab('Experiment'),
  dice('Roll the dice'),
  laugh('Cracking up'),
  heart('All love'),
  coffee('Coffee break'),
  cat('Hello kitty'),
  planet('In orbit'),
  cheers('Cheers'),
  rain('Rainy day'),
  toast('Toasty'),
  wow('Whoa'),
  frog('Little frog'),
  ghost('Boo'),
  flower('For you'),
  rocket('Lift off'),
  cake('Happy birthday'),
  sleep('Sleep tight'),
  fire('On fire'),
  dog('Best friend'),
  game('Play time'),
  music('Good vibes'),
  fish('Splash'),
  gift('Surprise'),
  star('Shine');

  const MediaIdea(this.title);
  final String title;
  String get thumbnail => 'assets/sparks/$name.png';
  String get animation => 'assets/sparks/$name.gif';
}

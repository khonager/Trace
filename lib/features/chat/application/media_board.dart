import 'dart:async';
import 'package:flutter/foundation.dart';
import 'media_search.dart';

class MediaSection {
  String? displayed;
  String? requested;
  List<MediaSearchResult> results = const [];
  String? failure;
  bool busy = false;
  int generation = 0;
}

/// Only the current sheet holds visible results. Never replay a prior query.
class MediaBoard extends ChangeNotifier {
  MediaBoard(this.provider, this.cooldowns, this.source);
  final MediaSearchPort provider;
  final Map<String, DateTime> cooldowns;
  final String source;
  final sections = {
    for (final kind in MediaSearchKind.values) kind: MediaSection(),
  };
  final _pending =
      <(MediaSearchKind, String), Future<List<MediaSearchResult>>>{};
  bool _closed = false;
  Timer? _pause;
  Timer? _ticker;
  int get seconds {
    final until = cooldowns[source];
    if (until == null) return 0;
    return (until.difference(DateTime.now()).inMilliseconds / 1000)
        .ceil()
        .clamp(0, 86400);
  }

  void edit(String query) {
    _pause?.cancel();
    for (final section in sections.values) {
      if (query.trim() != section.requested) {
        section.generation++;
        section.busy = false;
        section.failure = null;
        section.requested = null;
      }
      if (query.trim().isEmpty) {
        section.results = const [];
        section.displayed = null;
      }
    }
    notifyListeners();
  }

  void commit(
    String input,
    Iterable<MediaSearchKind> kinds, {
    bool Function()? active,
    Duration delay = const Duration(milliseconds: 200),
  }) {
    final q = input.trim();
    if (q.isEmpty || _closed) return;
    _pause?.cancel();
    _pause = Timer(delay, () {
      if (_closed || active?.call() == false) return;
      for (final k in kinds) {
        unawaited(_load(k, q));
      }
    });
  }

  Future<void> _load(MediaSearchKind k, String q) async {
    final section = sections[k]!;
    if (_closed ||
        section.busy && section.requested == q ||
        section.displayed == q && section.failure == null) {
      return;
    }
    final generation = ++section.generation;
    section.requested = q;
    section.busy = true;
    section.failure = null;
    notifyListeners();
    try {
      if (seconds > 0) {
        throw const MediaSearchException('Search limit reached.');
      }
      final key = (k, q);
      final request = _pending.putIfAbsent(
        key,
        () => provider
            .search(query: q, kind: k, safety: MediaSearchSafety.open)
            .timeout(const Duration(seconds: 26))
            .whenComplete(() {
              _pending.remove(key);
            }),
      );
      final results = await request;
      if (!_closed && section.generation == generation) {
        section.results = results;
        section.displayed = q;
      }
    } catch (e) {
      if (e is MediaSearchException && e.retryAfter != null) {
        final until = DateTime.now().add(e.retryAfter!);
        if (cooldowns[source]?.isAfter(until) != true) {
          cooldowns[source] = until;
        }
      }
      if (!_closed && section.generation == generation) {
        section.failure = e is MediaSearchException
            ? e.message
            : 'Connection lost. Check your network.';
        if (seconds > 0) {
          _ticker ??= Timer.periodic(const Duration(seconds: 1), (timer) {
            if (seconds == 0) {
              timer.cancel();
              _ticker = null;
            }
            notifyListeners();
          });
        }
      }
    } finally {
      if (!_closed && section.generation == generation) {
        section.busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _closed = true;
    _pause?.cancel();
    _ticker?.cancel();
    super.dispose();
  }
}

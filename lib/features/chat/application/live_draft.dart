import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';

class DraftTarget {
  const DraftTarget(this.device, this.identity, this.verified);
  final String device, identity;
  final bool verified;
}

abstract interface class DraftContacts {
  String? get localDevice;
  List<DraftTarget> targets(String room, String peer);
  Future<void> verifyContact(String room, String peer, DraftTarget target);
}

abstract interface class DraftClient {
  DraftConnection prepareLiveDraft(
    String room,
    String peer, {
    DraftTarget? target,
  });
}

abstract interface class DraftConnection implements DraftLink {
  Future<void> open({required bool host});
}

bool safeDraft(String value) =>
    value.length <= 512 &&
    !RegExp(
      r'[\x00-\x08\x0b-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
    ).hasMatch(value);

/// One foreground DM and one authenticated device pair per channel.
/// A new connection MUST negotiate a fresh session id, never resume.
abstract interface class DraftLink {
  String get room;
  String get me;
  String get peer;
  String get session;
  bool get authorized;
  Stream<String> get frames;
  void transmit(String frame);
  void close();
}

/// In-memory only. A connected peer must actively ask to see drafts.
/// Neither joining nor accepting a connection sends the existing composer.
class LiveDraft extends ChangeNotifier {
  LiveDraft(this.link, {DateTime Function()? clock})
    : _now = clock ?? DateTime.now {
    _sub = link.frames.listen(
      _read,
      onDone: stop,
      onError: (Object _) => stop(),
    );
  }
  final DraftLink link;
  final DateTime Function() _now;
  late final StreamSubscription<String> _sub;
  bool sending = false, showing = false, requested = false, closed = false;
  String visible = '';
  int _seq = 0, _received = 0, _grant = 0, _remoteGrant = 0;
  Timer? _hide, _throttle;
  String? _latest;
  bool get ready => !closed && link.authorized;
  int get _ms => _now().millisecondsSinceEpoch;

  void _emit(String kind, {String? text}) {
    if (!ready) {
      stop();
      return;
    }
    try {
      link.transmit(
        jsonEncode({
          'v': 1,
          'room': link.room,
          'from': link.me,
          'to': link.peer,
          'session': link.session,
          'n': ++_seq,
          'until': _ms + 3000,
          'kind': kind,
          'grant': kind == 'watch' || kind == 'hide' ? _grant : _remoteGrant,
          'text': ?text,
        }),
      );
    } catch (_) {
      stop();
    }
  }

  void share(bool on) {
    if (!ready || on == sending) return;
    if (!on) clear();
    sending = on && ready;
    notifyListeners();
  }

  void watch(bool on) {
    if (!ready || on == showing) return;
    showing = on;
    _grant++;
    visible = '';
    _hide?.cancel();
    _emit(on ? 'watch' : 'hide');
    notifyListeners();
  }

  void edit(String value) {
    if (!ready) {
      stop();
      return;
    }
    if (!sending || !requested) return;
    if (value.trim().isEmpty || !safeDraft(value)) {
      clear();
      return;
    }
    _latest = value;
    _throttle ??= Timer(const Duration(milliseconds: 350), () {
      _throttle = null;
      final update = _latest;
      _latest = null;
      if (update != null && sending && requested) _emit('draft', text: update);
    });
  }

  void clear() {
    _throttle?.cancel();
    _throttle = null;
    _latest = null;
    if (sending && requested && ready) _emit('clear');
  }

  void _read(String wire) {
    if (!ready) {
      stop();
      return;
    }
    if (wire.length > 4096) return;
    final Object? f;
    try {
      f = jsonDecode(wire);
    } on FormatException {
      return;
    }
    if (f is! Map ||
        f['v'] != 1 ||
        f['room'] != link.room ||
        f['from'] != link.peer ||
        f['to'] != link.me ||
        f['session'] != link.session) {
      return;
    }
    final n = f['n'], expiry = f['until'], g = f['grant'], kind = f['kind'];
    if (n is! int || n <= _received || expiry is! int || g is! int || g < 1) {
      return;
    }
    final left = expiry - _ms;
    if (left <= 0 || left > 3500) return;
    if (kind == 'watch' || kind == 'hide') {
      if (g <= _remoteGrant) return;
      _remoteGrant = g;
      requested = kind == 'watch';
      _latest = null;
    } else {
      if (!showing || g != _grant) return;
      final body = f['text'];
      if (kind == 'clear') {
        visible = '';
      } else if (kind == 'draft' && body is String && safeDraft(body)) {
        visible = body;
      } else {
        return;
      }
      _hide?.cancel();
      _hide = Timer(Duration(milliseconds: left.clamp(1, 3000)), () {
        visible = '';
        notifyListeners();
      });
    }
    _received = n;
    notifyListeners();
  }

  void stop() {
    if (closed) return;
    closed = true;
    _latest = null;
    visible = '';
    showing = sending = requested = false;
    _throttle?.cancel();
    _hide?.cancel();
    unawaited(_sub.cancel());
    link.close();
    notifyListeners();
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

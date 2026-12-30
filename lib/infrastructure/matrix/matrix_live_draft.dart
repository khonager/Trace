import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:matrix/matrix.dart' as m;
import 'package:trace/features/chat/application/live_draft.dart';

/// One explicitly opened encrypted DM, one verified device on each side.
/// Only ephemeral connection descriptions travel through Olm. Matrix 10.2.2
/// queues failed to-device sends, so those MUST never contain draft data.
class MatrixDraftLink implements DraftConnection {
  MatrixDraftLink._(
    this.client,
    this.room,
    this.me,
    this.peer,
    this.device,
    this.key,
    this.localDevice,
  );
  static const signal = 'de.khonager.trace.live.v1';
  final m.Client client;
  @override
  final String room, me, peer;
  final String device, key, localDevice;
  @override
  String session = '';
  final _frames = StreamController<String>();
  @override
  Stream<String> get frames => _frames.stream;
  rtc.RTCPeerConnection? _pc;
  rtc.RTCDataChannel? _data;
  StreamSubscription<m.ToDeviceEvent>? _signals;
  StreamSubscription<m.SyncUpdate>? _sync;
  final _ready = Completer<void>();
  bool _ended = false;
  static List<m.DeviceKeys> devices(m.Client c, String id, String peer) {
    final r = c.getRoomById(id);
    if (c.deviceID == null ||
        c.userID == null ||
        !c.isLogged() ||
        !c.encryptionEnabled ||
        c.isUnknownSession ||
        r == null ||
        !r.encrypted ||
        r.membership != m.Membership.join ||
        r.directChatMatrixID != peer ||
        peer == c.userID ||
        c.ignoredUsers.contains(peer)) {
      return [];
    }
    final users = r.getParticipants();
    if (!r.participantListComplete ||
        users.length != 2 ||
        users.any((u) => u.membership != m.Membership.join) ||
        !users.any((u) => u.id == peer) ||
        !users.any((u) => u.id == c.userID)) {
      return [];
    }
    final keys = c.userDeviceKeys[peer];
    if (keys == null || keys.outdated) return [];
    return keys.deviceKeys.values
        .where(
          (d) =>
              d.userId == peer &&
              d.isValid &&
              !d.blocked &&
              d.curve25519Key != null &&
              d.deviceId != null &&
              d.encryptToDevice,
        )
        .toList();
  }

  static m.DeviceKeys? _eligible(
    m.Client c,
    String id,
    String peer,
    String? device,
  ) {
    final trusted = devices(
      c,
      id,
      peer,
    ).where((d) => d.verified && (device == null || device == d.deviceId));
    return trusted.length == 1 ? trusted.single : null;
  }

  m.DeviceKeys? get _current {
    if (_ended || client.userID != me || client.deviceID != localDevice) {
      return null;
    }
    final d = _eligible(client, room, peer, device);
    return d?.deviceId == device && d?.curve25519Key == key ? d : null;
  }

  @override
  bool get authorized =>
      _current != null &&
      _data?.state == rtc.RTCDataChannelState.RTCDataChannelOpen;
  factory MatrixDraftLink.prepare(
    m.Client client,
    String room,
    String peer, {
    DraftTarget? target,
  }) {
    final d = _eligible(client, room, peer, target?.device);
    if (d == null || (target != null && target.identity != d.curve25519Key)) {
      throw StateError('Requires one verified contact device');
    }
    return MatrixDraftLink._(
      client,
      room,
      client.userID!,
      peer,
      d.deviceId!,
      d.curve25519Key!,
      client.deviceID!,
    );
  }
  @override
  Future<void> open({required bool host}) async {
    try {
      await _open(host).timeout(const Duration(seconds: 45));
      if (!authorized) throw StateError('Connection closed');
    } catch (_) {
      close();
      rethrow;
    }
  }

  Future<void> _open(bool host) async {
    final received = Completer<Map<String, dynamic>>();
    _signals = client.onToDeviceEvent.stream.listen((e) {
      final body = e.content;
      final end = body['until'], id = body['session'], sdp = body['sdp'];
      if (e.type != signal ||
          e.senderId != peer ||
          received.isCompleted ||
          _current == null ||
          e.encryptedContent?['algorithm'] != 'm.olm.v1.curve25519-aes-sha2' ||
          e.encryptedContent?['sender_key'] != key ||
          body['room'] != room ||
          body['from'] != peer ||
          body['to'] != me ||
          body['device'] != device ||
          body['target'] != localDevice ||
          body['kind'] != (host ? 'answer' : 'offer') ||
          id is! String ||
          id.length != 32 ||
          (host && id != session) ||
          sdp is! String ||
          sdp.length > 16000 ||
          !_safe(sdp) ||
          end is! int) {
        return;
      }
      final remaining = end - DateTime.now().millisecondsSinceEpoch;
      if (remaining > 0 && remaining <= 30500) received.complete(body);
    });
    _sync = client.onSync.stream.listen((_) {
      if (_current == null) close();
    });
    final turn = await client.getTurnServer();
    final urls = turn.uris
        .where((u) => u.scheme == 'turn' || u.scheme == 'turns')
        .map((u) => u.toString())
        .toList();
    if (urls.isEmpty || _current == null) throw StateError('Relay unavailable');
    final pc = await rtc.createPeerConnection({
      'iceTransportPolicy': 'relay',
      'iceServers': [
        {'urls': urls, 'username': turn.username, 'credential': turn.password},
      ],
    });
    if (_ended) {
      await pc.close();
      await pc.dispose();
      return;
    }
    _pc = pc;
    pc.onConnectionState = (s) {
      if ([
        rtc.RTCPeerConnectionState.RTCPeerConnectionStateFailed,
        rtc.RTCPeerConnectionState.RTCPeerConnectionStateClosed,
        rtc.RTCPeerConnectionState.RTCPeerConnectionStateDisconnected,
      ].contains(s)) {
        close();
      }
    };
    final complete = Completer<void>();
    pc.onIceGatheringState = (s) {
      if (s == rtc.RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !complete.isCompleted) {
        complete.complete();
      }
    };
    final channel = await pc.createDataChannel(
      'trace.live.v1',
      rtc.RTCDataChannelInit()
        ..negotiated = true
        ..id = 2
        ..ordered = true
        ..maxRetransmits = 2,
    );
    if (_ended) {
      await channel.close();
      return;
    }
    _data = channel;
    channel.onMessage = (e) {
      if (authorized && !e.isBinary) _frames.add(e.text);
    };
    channel.onDataChannelState = (state) {
      if (state == rtc.RTCDataChannelState.RTCDataChannelOpen &&
          !_ready.isCompleted) {
        _ready.complete();
      }
      if (state == rtc.RTCDataChannelState.RTCDataChannelClosed) close();
    };
    Future<void> accept() async {
      final body = await received.future;
      if (_current == null ||
          body['until'] <= DateTime.now().millisecondsSinceEpoch) {
        throw StateError('Expired');
      }
      session = body['session'];
      await pc.setRemoteDescription(
        rtc.RTCSessionDescription(body['sdp'], body['kind']),
      );
    }

    if (host) {
      final random = Random.secure();
      session = base64Url.encode(List.generate(24, (_) => random.nextInt(256)));
    } else {
      await accept();
    }
    // flutter_webrtc asks for audio and video by default, even without tracks.
    const dataOnly = <String, dynamic>{
      'mandatory': {'OfferToReceiveAudio': false, 'OfferToReceiveVideo': false},
      'optional': <dynamic>[],
    };
    await pc.setLocalDescription(
      host ? await pc.createOffer(dataOnly) : await pc.createAnswer(dataOnly),
    );
    await complete.future.timeout(const Duration(seconds: 12));
    final sdp = (await pc.getLocalDescription())?.sdp;
    final remote = _current;
    if (remote == null || sdp == null || !_safe(sdp)) {
      throw StateError('No secure relay');
    }
    await client.sendToDeviceEncrypted(
      [remote],
      signal,
      {
        'room': room,
        'from': me,
        'to': peer,
        'device': localDevice,
        'target': device,
        'kind': host ? 'offer' : 'answer',
        'sdp': sdp,
        'session': session,
        'until': DateTime.now().millisecondsSinceEpoch + 30000,
      },
      onlyVerified: true,
    );
    if (host) await accept();
    await _ready.future;
    await _signals?.cancel();
  }

  static bool _safe(String sdp) {
    final lines = const LineSplitter().convert(sdp);
    final media = lines.where((l) => l.startsWith('m='));
    final ice = lines.where((l) => l.startsWith('a=candidate:'));
    return media.length == 1 &&
        media.single.startsWith('m=application ') &&
        media.single.contains('UDP/DTLS/SCTP') &&
        lines.any((l) => l.startsWith('a=fingerprint:sha-256 ')) &&
        ice.isNotEmpty &&
        ice.every(
          (l) =>
              l.split(' ').elementAtOrNull(6) == 'typ' &&
              l.split(' ').elementAtOrNull(7) == 'relay',
        );
  }

  @override
  void transmit(String frame) {
    final channel = _data;
    if (!authorized || channel == null || (channel.bufferedAmount ?? 0) > 0) {
      close();
      return;
    }
    unawaited(
      channel.send(rtc.RTCDataChannelMessage(frame)).catchError((_) {
        close();
      }),
    );
  }

  @override
  void close() {
    if (_ended) return;
    _ended = true;
    if (!_ready.isCompleted) _ready.complete();
    unawaited(_signals?.cancel());
    unawaited(_sync?.cancel());
    unawaited(_frames.close());
    unawaited(_release());
  }

  Future<void> _release() async {
    try {
      await _data?.close();
    } catch (_) {}
    try {
      await _pc?.close();
    } catch (_) {}
    try {
      await _pc?.dispose();
    } catch (_) {}
  }
}

import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';

abstract interface class SandboxBackend {
  Future<void> login(PasswordLoginRequest request, String room);
  Future<void> initialize();
  Future<void> restore(String secret);
  Future<List<MatrixMessage>> timeline();
  Future<String> send(String body);
  Future<Uint8List> media(String id);
  Future<void> close();
}

Object _invoke(String library, Map<String, Object> input) {
  final lib = DynamicLibrary.open(library);
  final call = lib
      .lookupFunction<
        Pointer<Utf8> Function(Pointer<Utf8>),
        Pointer<Utf8> Function(Pointer<Utf8>)
      >('trace_call');
  final release = lib
      .lookupFunction<
        Void Function(Pointer<Utf8>),
        void Function(Pointer<Utf8>)
      >('trace_release');
  final p = jsonEncode(input).toNativeUtf8();
  try {
    final reply = call(p);
    try {
      return jsonDecode(reply.toDartString()) ??
          (throw StateError('Sandbox unavailable or locked'));
    } finally {
      release(reply);
    }
  } finally {
    malloc.free(p);
  }
}

final class RustSandbox implements SandboxBackend {
  RustSandbox(this.library, this.readKeys, this.root);
  static const origin = 'https://matrix-client.matrix.org';
  Future<Uri> begin() async => Uri.parse(
    await _run({'op': 'begin', 'server': origin, ...await _keys()}) as String,
  );
  Future<void> finish(Uri uri) async {
    me =
        await _run({
              'op': 'finish',
              'server': origin,
              'callback': uri.toString(),
              ...await _keys(),
            })
            as String;
  }

  Future<void> cancel() async {
    await _run({'op': 'cancel'});
  }

  final String root;
  String me = '', selected = '';
  Future<List> rooms() async => await _run({'op': 'rooms'}) as List;
  Future<void> select(String id) async {
    await _run({'op': 'select', 'room': id});
    selected = id;
  }

  Future<void> verify(String secret) async {
    await _run({'op': 'verify', 'secret': secret});
  }

  final Future<({String database, List<int> vault})> Function() readKeys;
  Future<Map<String, Object>> _keys() async {
    final keys = await readKeys();
    if (keys.database.length < 40 || keys.vault.length != 32) {
      throw StateError('Device storage locked');
    }
    return {'db': keys.database, 'vault': keys.vault};
  }

  final String library;
  Future<Object> _run(Map<String, Object> request) {
    request['root'] = root;
    request.putIfAbsent('room', () => selected);
    final path = library;
    return Isolate.run(() => _invoke(path, request));
  }

  @override
  Future<void> login(PasswordLoginRequest request, String room) async {
    me =
        await _run({
              'op': 'open',
              'room': room,
              'user': request.user,
              'server': request.homeserver.toString(),
              'password': request.password,
              ...await _keys(),
            })
            as String;
  }

  @override
  Future<void> initialize() async {
    me = await _run({'op': 'resume', ...await _keys()}) as String;
  }

  @override
  Future<void> restore(String secret) async {
    await _run({'op': 'restore', 'secret': secret});
  }

  @override
  Future<void> close() async {
    await _run({'op': 'close'});
  }

  @override
  Future<String> send(String body) async =>
      await _run({'op': 'send', 'body': body}) as String;
  @override
  Future<Uint8List> media(String id) async => Uint8List.fromList(
    (await _run({'op': 'media', 'id': id}) as List).cast<int>(),
  );
  @override
  Future<List<MatrixMessage>> timeline() async {
    final rows = await _run({'op': 'timeline'}) as List;
    return List.unmodifiable([
      for (final row in rows)
        MatrixMessage(
          eventId: row['id'],
          senderId: row['sender'],
          senderName: row['sender'],
          body: row['body'],
          sentByMe: row['sender'] == me,
          delivery: row['sender'] == me
              ? MatrixMessageDelivery.sent
              : MatrixMessageDelivery.synced,
          timestamp: DateTime.fromMillisecondsSinceEpoch(row['time']),
          attachmentMimeType: row['mime'],
          kind: switch (row['type']) {
            'm.text' => MatrixMessageKind.text,
            'm.audio' => MatrixMessageKind.audio,
            'm.image' => MatrixMessageKind.image,
            _ => MatrixMessageKind.text,
          },
        ),
    ]);
  }
}

import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as m;
import 'package:trace/infrastructure/matrix/matrix_dart_client_adapter.dart';

class _Database implements m.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Client extends m.Client {
  _Client() : super('media-test', database: _Database());
  @override
  bool get encryptionEnabled => true;
  @override
  bool get fileEncryptionEnabled => false;
  late final room = _Room(this);
  @override
  m.Room? getRoomById(String id) => id == room.id ? room : null;
}

class _Room extends m.Room {
  _Room(m.Client c) : super(id: '!media:example.org', client: c);
  @override
  bool get encrypted => true;
}

void main() {
  test(
    'encrypted media never reaches upload without SDK file encryption',
    () async {
      final client = _Client();
      final adapter = MatrixDartClientAdapter(client);
      for (final name in ['fixture.gif', 'sticker-fixture.gif']) {
        await expectLater(
          adapter.sendFile(
            roomId: client.room.id,
            name: name,
            bytes: Uint8List(12),
            mimeType: 'image/gif',
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'reason',
              contains('Encryption is not ready'),
            ),
          ),
        );
      }
    },
  );
}

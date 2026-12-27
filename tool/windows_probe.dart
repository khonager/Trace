import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trace/app/trace_app.dart';
import 'package:trace/app/trace_composition.dart';
import 'package:trace/features/chat/application/clipboard_files_io.dart';
import 'package:trace/features/chat/application/configured_media_search_client.dart';
import 'package:trace/features/chat/application/media_search.dart';
import 'package:trace/features/chat/presentation/giphy_picker.dart';
import 'package:trace/infrastructure/matrix/matrix_crypto_bootstrap.dart';
import 'package:vodozemac/vodozemac.dart' as crypto;

void require(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final marker = File(Platform.environment['TRACE_WINDOWS_PROBE_RESULT']!);
  String stage = 'crypto library';
  try {
    await initializeMatrixCrypto();
    require(crypto.isInitialized(), 'Native crypto not initialized');

    stage = 'Olm';
    final alice = crypto.Account();
    final bob = crypto.Account()..generateOneTimeKeys(1);
    const message = 'synthetic Windows test message';
    final outgoing = alice.createOutboundSession(
      identityKey: bob.curve25519Key,
      oneTimeKey: bob.oneTimeKeys.values.single,
    );
    final encrypted = outgoing.encrypt(message);
    require(encrypted.ciphertext != message, 'Plaintext leaked');
    final incoming = bob.createInboundSession(
      theirIdentityKey: alice.curve25519Key,
      preKeyMessageBase64: encrypted.ciphertext,
    );
    require(incoming.plaintext == message, 'Olm roundtrip failed');

    stage = 'Megolm';
    final group = crypto.GroupSession();
    final receiver = crypto.InboundGroupSession(group.sessionKey);
    final ciphertext = group.encrypt(message);
    require(ciphertext != message, 'Plaintext leaked');
    require(receiver.decrypt(ciphertext).plaintext == message, 'Megolm failed');
    var tamperRejected = false;
    try {
      final wrongReceiver = crypto.GroupSession().toInbound();
      wrongReceiver.decrypt(ciphertext);
    } catch (_) {
      tamperRejected = true;
    }
    require(tamperRejected, 'Wrong crypto key accepted');

    stage = 'encrypted pickles';
    final random = Random.secure();
    final key = Uint8List.fromList(
      List.generate(32, (_) => random.nextInt(256)),
    );
    final restored = crypto.Account.fromPickleEncrypted(
      pickle: alice.toPickleEncrypted(key),
      pickleKey: key,
    );
    require(
      restored.curve25519Key.toBase64() == alice.curve25519Key.toBase64(),
      'Encrypted account restore mismatch',
    );

    stage = 'Windows secure storage';
    const storage = FlutterSecureStorage();
    const probeKey = 'trace_windows_probe_ephemeral';
    final value = base64Encode(key);
    try {
      await storage.write(key: probeKey, value: value);
      require(
        await const FlutterSecureStorage().read(key: probeKey) == value,
        'Secure storage roundtrip failed',
      );
    } finally {
      await storage.delete(key: probeKey);
    }
    require(await storage.read(key: probeKey) == null, 'Cleanup failed');

    stage = 'Windows clipboard absolute path';
    final temp = await Directory.systemTemp.createTemp('trace-probe');
    try {
      final file = File.fromUri(temp.uri.resolve('synthetic.txt'));
      await file.writeAsString(message);
      final attachments = await attachmentsFromPaths([file.path]);
      require(attachments.length == 1, 'Windows file path lost');
      require(
        utf8.decode(await attachments.single.readAsBytes()) == message,
        'Clipboard mock file mismatch',
      );
    } finally {
      await temp.delete(recursive: true);
    }

    stage = 'manual media search mock';
    require(!GiphyStudio.device.available, 'Mobile SDK offered on Windows');
    final giphy = GiphyMediaSearchClient(
      apiKey: 'not-a-real-key',
      httpClient: MockClient((request) async {
        require(request.url.scheme == 'https', 'Insecure transport');
        require(request.url.host == 'api.giphy.com', 'Unexpected destination');
        require(request.url.queryParameters['rating'] == 'g', 'Rating missing');
        require(request.url.queryParameters['q'] == 'sample', 'Wrong query');
        return http.Response('{"data":[]}', 200);
      }),
    );
    require(giphy.isConfigured, 'Manual API unavailable');
    await giphy.search(
      query: 'sample',
      kind: MediaSearchKind.gif,
      safety: MediaSearchSafety.strict,
    );

    stage = 'real Trace database and app composition';
    final controller = await createTraceSessionController();
    require(controller.snapshot.account == null, 'Unexpected account');
    runTraceApp(controller);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      marker.writeAsStringSync(
        'PASS: native crypto, Olm, Megolm, encrypted pickles, secure storage, manual media mock and app composition',
      );
    });
  } catch (error) {
    // All values in this isolated proof are synthetic. Only loader diagnostic
    // details are emitted; other stages retain type-only reporting.
    final detail = stage == 'crypto library' ? ': $error' : '';
    marker.writeAsStringSync('FAIL: $stage (${error.runtimeType})$detail');
    exit(1);
  }
}

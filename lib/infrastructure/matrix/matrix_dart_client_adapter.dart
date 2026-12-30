import 'package:trace/core/matrix/trusted_history.dart';
import 'package:trace/features/chat/application/live_draft.dart';
import 'matrix_live_draft.dart';
import 'dm_dispatch_client.dart';
import 'sent_images.dart';
import 'package:trace/core/matrix/original_attachment.dart';
import 'package:trace/features/notifications/matrix_alerts.dart';
import 'dart:async';
import 'package:trace/features/chat/application/matrix_packs.dart';
import 'package:trace/features/chat/application/media_search.dart';
import 'package:trace/app/matrix_registration.dart';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show compute;
import 'package:matrix/encryption.dart' as encryption;
import 'package:matrix/encryption/utils/crypto_setup_extension.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/features/calls/application/call_service.dart';
import 'package:trace/infrastructure/matrix/matrix_call_service.dart';
import 'package:trace/infrastructure/matrix/matrix_crypto_bootstrap.dart';

matrix.Client createMatrixDartClient({
  required matrix.DatabaseApi database,
  String clientName = 'Trace',
}) {
  return DmDispatchClient(
    clientName,
    database: database,
    importantStateEvents: {roomPack, oldRoomPack},
    supportedLoginTypes: const {
      matrix.AuthenticationTypes.password,
      matrix.AuthenticationTypes.sso,
      matrix.AuthenticationTypes.token,
    },
    verificationMethods: const {
      encryption.KeyVerificationMethod.emoji,
      encryption.KeyVerificationMethod.numbers,
    },
    nativeImplementations: matrix.NativeImplementationsIsolate(
      compute,
      vodozemacInit: initializeMatrixCrypto,
    ),
  );
}

final class MatrixDartClientAdapter
    implements
        MatrixClientPort,
        HistoryClient,
        OriginalAttachmentSender,
        MatrixPacks,
        MatrixAccountManagementPort,
        MatrixRecoveryPort,
        AlertClient,
        DraftClient,
        DraftContacts,
        CallingClientPort {
  MatrixDartClientAdapter(this._client);

  final matrix.Client _client;
  HistoryBatch? _history;
  @override
  HistoryBatch get history => _history ??= HistoryBatch(() => _publish());
  void _stopHistory() {
    _history?.close();
    _history = null;
  }

  SentImages? _images;
  SentImages get _sentImages {
    final account = _client.userID ?? '';
    if (_images?.account != account) {
      _images?.close();
      _images = SentImages(account);
    }
    return _images!;
  }

  @override
  late final alerts = MatrixAlerts(_client);
  MatrixDraftLink? _draftLink;
  @override
  String? get localDevice => _client.deviceID;
  @override
  List<DraftTarget> targets(String room, String peer) => [
    if (_connectionPhase == MatrixConnectionPhase.ready)
      for (final d in MatrixDraftLink.devices(_client, room, peer))
        DraftTarget(d.deviceId!, d.curve25519Key!, d.verified),
  ];
  @override
  Future<void> verifyContact(
    String room,
    String peer,
    DraftTarget target,
  ) async {
    if (_connectionPhase != MatrixConnectionPhase.ready ||
        _verifications.any((v) => !v._request.isDone)) {
      throw StateError('Unavailable');
    }
    final device = MatrixDraftLink.devices(_client, room, peer).singleWhere(
      (key) =>
          key.deviceId == target.device &&
          key.curve25519Key == target.identity &&
          !key.verified,
    );
    final request = await device.startVerification();
    if (_verificationRequests.isClosed) return;
    _verificationRequests.add(_wrapVerification(request));
  }

  @override
  DraftConnection prepareLiveDraft(
    String room,
    String peer, {
    DraftTarget? target,
  }) {
    _draftLink?.close();
    if (_connectionPhase != MatrixConnectionPhase.ready) {
      throw StateError('Sync unavailable');
    }
    return _draftLink = MatrixDraftLink.prepare(
      _client,
      room,
      peer,
      target: target,
    );
  }

  MatrixCallService? _calls;
  @override
  CallService get calls => _calls ??= MatrixCallService(
    _client,
    recover: (event) async {
      final room = event.room;
      if (_timelines.containsKey(room.id) ||
          _client.isUnknownSession ||
          event.messageType != matrix.MessageTypes.BadEncrypted) {
        return;
      }
      final sender = event.content['sender_key'];
      if (sender != null && sender is! String) return;
      await _client.encryption?.keyManager.request(
        room,
        event.content['session_id'] as String,
        sender as String?,
      );
    },
  );
  final StreamController<MatrixClientSnapshot> _snapshots =
      StreamController.broadcast();
  final StreamController<MatrixVerificationPort> _verificationRequests =
      StreamController.broadcast();
  final StreamController<MatrixRoomKeyRequestPort> _roomKeyRequests =
      StreamController.broadcast();
  final Map<String, _MatrixDartTimeline> _timelines = {};
  final Map<String, Future<Uint8List>> _mediaDownloads = {};
  final Set<_MatrixDartVerification> _verifications = {};
  final Map<String, Future<MatrixVerificationPort>> _verificationStarts = {};
  final List<StreamSubscription<Object?>> _subscriptions = [];
  MatrixClientSnapshot _current = const MatrixClientSnapshot.starting();
  MatrixConnectionPhase _connectionPhase = MatrixConnectionPhase.starting;
  MatrixAccount? _account;
  bool _initialized = false;
  static const _spaceOrderEventType = 'chat.trace.space_order';

  @override
  MatrixClientSnapshot get current => _current;

  @override
  Stream<MatrixClientSnapshot> get snapshots => _snapshots.stream;

  @override
  Stream<MatrixVerificationPort> get verificationRequests =>
      _verificationRequests.stream;

  @override
  Stream<MatrixRoomKeyRequestPort> get roomKeyRequests =>
      _roomKeyRequests.stream;

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    _subscriptions.addAll([
      _client.onTimelineEvent.stream.listen((event) {
        if (event.type == matrix.EventTypes.Redaction) {
          final target = event.redacts ?? event.content['redacts'];
          if (target is String) _sentImages.remove(event.room.id, target);
        }
      }),
      _client.onSync.stream.listen((_) => _publish()),
      _client.onSyncStatus.stream.listen(_handleSyncStatus),
      _client.onLoginStateChanged.stream.listen(_handleLoginState),
      _client.onKeyVerificationRequest.stream.listen((request) {
        final verification = _wrapVerification(request);
        if (!_verificationRequests.isClosed) {
          _verificationRequests.add(verification);
        }
      }),
      _client.onRoomKeyRequest.stream.listen((request) {
        final device = request.requestingDevice;
        // Foreign users must never gain room history through a generic app
        // prompt. The SDK already handles legitimate in-room sharing rules;
        // Trace only asks the account owner about their own unverified device.
        if (device.userId != _client.userID || _roomKeyRequests.isClosed) {
          return;
        }
        final client = _client;
        if (client is DmDispatchClient) {
          history.add(VerifiedTransfer(client, request));
        } else {
          _roomKeyRequests.add(_MatrixDartRoomKeyRequest(request));
        }
      }),
    ]);

    try {
      await _client.init(waitForFirstSync: false);
      if (_client.isLogged()) {
        _connectionPhase = MatrixConnectionPhase.syncing;
        await _refreshAccount();
      } else {
        _connectionPhase = MatrixConnectionPhase.signedOut;
      }
      _publish();
    } catch (error) {
      _publishError(error);
    }
  }

  @override
  Future<void> login(MatrixLoginRequest request) async {
    _connectionPhase = MatrixConnectionPhase.syncing;
    _publish();
    try {
      await _client.checkHomeserver(request.homeserver);
      if (_client.homeserver?.scheme != 'https' &&
          request.homeserver.host != 'localhost') {
        throw const FormatException('Insecure homeserver.');
      }
      switch (request) {
        case PasswordLoginRequest():
          await _client.login(
            matrix.AuthenticationTypes.password,
            identifier: matrix.AuthenticationUserIdentifier(user: request.user),
            password: request.password,
            initialDeviceDisplayName: 'Trace',
          );
        case SsoLoginRequest():
          await _client.login(
            matrix.AuthenticationTypes.token,
            token: request.loginToken,
            initialDeviceDisplayName: 'Trace',
          );
      }
      await _refreshAccount();
      _connectionPhase = MatrixConnectionPhase.syncing;
      _publish();
    } catch (error) {
      _connectionPhase = MatrixConnectionPhase.signedOut;
      if (request is SsoLoginRequest) {
        final failure = Exception(
          'Matrix browser sign-in failed. Start sign-in again.',
        );
        _publishError(failure);
        throw failure;
      }
      final failure = Exception(
        matrixAuthError(error is matrix.MatrixException ? error.errcode : ''),
      );
      _publishError(failure);
      throw failure;
    }
  }

  @override
  Future<Uri> createSsoLoginUrl({
    required Uri homeserver,
    required Uri callback,
  }) async {
    await _client.checkHomeserver(homeserver);
    final flows = await _client.getLoginFlows() ?? const <matrix.LoginFlow>[];
    final supportsSso = flows.any(
      (flow) => flow.type == matrix.AuthenticationTypes.sso,
    );
    if (!supportsSso) {
      throw Exception('This homeserver does not offer browser sign-in.');
    }
    final api = _client.homeserver!;
    if (api.scheme != 'https' && homeserver.host != 'localhost') {
      throw const FormatException('Insecure homeserver.');
    }
    return api.resolve(
      '_matrix/client/v3/login/sso/redirect?redirectUrl=${Uri.encodeQueryComponent(callback.toString())}',
    );
  }

  @override
  Future<void> logout() async {
    _draftLink?.close();
    await alerts.init();
    await alerts.disable();
    _calls?.setAvailability(foreground: false, roomAllowed: (_) => false);
    await _calls?.end();
    for (final timeline in _timelines.values.toList()) {
      await timeline.close();
    }
    _timelines.clear();
    _mediaDownloads.clear();
    _stopHistory();
    await _sentImages.purge();
    _images = null;
    await _client.logout();
    _account = null;
    _connectionPhase = MatrixConnectionPhase.signedOut;
    _publish();
  }

  @override
  Future<MatrixTimelinePort> openTimeline(String roomId) async {
    final existing = _timelines[roomId];
    if (existing != null) return existing;
    final room = _room(roomId);
    late final _MatrixDartTimeline timeline;
    final sdkTimeline = await room.getTimeline(
      onUpdate: () {
        timeline.refresh();
      },
    );
    timeline = _MatrixDartTimeline(
      timeline: sdkTimeline,
      images: _sentImages,
      ownUserId: _client.userID ?? '',
      onClose: () => _timelines.remove(roomId),
    );
    _timelines[roomId] = timeline;
    timeline.refresh();
    return timeline;
  }

  // The SDK filters devices when distributing Megolm keys, but it can
  // still publish the event when only the sender's devices remain.
  Future<void> _requireDmRecipient(matrix.Room room) async {
    if (!room.encrypted) return;
    if (!_client.encryptionEnabled) {
      throw StateError('Encryption is not ready. Try again after sync.');
    }
    final peer = room.directChatMatrixID;
    if (peer == null || peer == _client.userID) return;
    await _client.userDeviceKeysLoading;
    final known = _client.userDeviceKeys[peer];
    // The SDK fetches absent lists. Refresh once on an explicit send if
    // sync has not yet delivered the peer's new device or signature.
    bool eligible(matrix.DeviceKeys d) =>
        d.userId == peer && d.isValid && d.encryptToDevice;
    if (known != null &&
        (known.outdated || !known.deviceKeys.values.any(eligible))) {
      await _client.updateUserDeviceKeys(additionalUsers: {peer});
    }
    final devices = await room.getUserDeviceKeys();
    if (room.membership != matrix.Membership.join ||
        room.directChatMatrixID != peer ||
        _client.userDeviceKeys[peer]?.outdated != false ||
        !devices.any(eligible)) {
      throw Exception(
        'No eligible device for this encrypted chat. Check membership and device verification, then retry.',
      );
    }
    final client = _client;
    if (client is DmDispatchClient) {
      await client.prepareDm(room, devices);
    }
  }

  @override
  Future<void> sendText({
    required String roomId,
    required String body,
    String? replyToEventId,
  }) async {
    final room = _room(roomId);
    final replyTo = replyToEventId == null
        ? null
        : await room.getEventById(replyToEventId);
    await _requireDmRecipient(room);
    final sent = await room.sendTextEvent(
      body,
      txid: 'trace-${DateTime.now().microsecondsSinceEpoch}',
      inReplyTo: replyTo,
      displayPendingEvent: true,
    );
    // SDK commands can complete without producing a message event.
    if (sent == null && !body.startsWith('/')) {
      throw Exception(
        'Delivery was not confirmed. Check the chat before retrying.',
      );
    }
  }

  @override
  Future<void> editMessage({
    required String roomId,
    required String eventId,
    required String body,
  }) async {
    final room = _room(roomId);
    await _requireDmRecipient(room);
    await room.sendTextEvent(
      body,
      editEventId: eventId,
      txid: 'trace-edit-${DateTime.now().microsecondsSinceEpoch}',
      displayPendingEvent: true,
    );
  }

  @override
  Future<void> react({
    required String roomId,
    required String eventId,
    required String emoji,
  }) async {
    await _room(roomId).sendReaction(
      eventId,
      emoji,
      txid: 'trace-reaction-${DateTime.now().microsecondsSinceEpoch}',
    );
  }

  @override
  List<MediaSearchResult> stickers(String roomId) {
    final result = <MediaSearchResult>[];
    for (final room in _client.rooms.where(
      (r) => r.membership == matrix.Membership.join,
    )) {
      final seen = <String>{};
      for (final type in [roomPack, oldRoomPack]) {
        final states = room.states[type];
        if (states == null) continue;
        for (final entry in states.entries) {
          if (!seen.add(entry.key)) continue;
          if (room.id != roomId &&
              ![globalPacks, oldGlobalPacks].any((event) {
                final rooms = _client.accountData[event]?.content['rooms'];
                return rooms is Map &&
                    rooms[room.id] is Map &&
                    (rooms[room.id] as Map).containsKey(entry.key);
              })) {
            continue;
          }
          result.addAll(
            readPack(
              room.id,
              entry.key,
              entry.value.content,
              label: room.getLocalizedDisplayname(),
            ),
          );
        }
      }
    }
    final personal = _client.accountData['im.ponies.user_emotes'];
    if (personal != null) {
      result.addAll(readPack('', '', personal.content, label: 'Personal'));
    }
    return result;
  }

  @override
  bool canPublishPack(String roomId) {
    final room = _room(roomId);
    return room.membership == matrix.Membership.join &&
        room.canChangeStateEvent(roomPack);
  }

  @override
  Future<void> publishSticker(
    String roomId,
    String code,
    String mime,
    Uint8List bytes,
  ) async {
    if (!canPublishPack(roomId) ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,48}$').hasMatch(code) ||
        bytes.isEmpty ||
        bytes.length > 5 * 1024 * 1024) {
      throw StateError('Sticker not allowed');
    }
    final key = 'trace.${DateTime.now().microsecondsSinceEpoch}';
    final url = await _client.uploadContent(
      bytes,
      filename: code,
      contentType: mime,
    );
    await _client.setRoomStateWithKey(roomId, roomPack, key, {
      'pack': {
        'display_name': code,
        'usage': ['sticker'],
      },
      'images': {
        code: {
          'url': url.toString(),
          'body': code,
          'info': {'size': bytes.length, 'mimetype': mime},
        },
      },
    });
  }

  @override
  Future<void> enablePack(String room, String key) async {
    if (_room(room).membership != matrix.Membership.join) {
      throw StateError('Membership required');
    }
    final user = _client.userID!;
    Map<String, Object?> data;
    try {
      data = await _client.getAccountData(user, globalPacks);
    } on matrix.MatrixException catch (e) {
      if (e.errcode != 'M_NOT_FOUND') rethrow;
      data = {};
    }
    final rooms = Map<String, Object?>.from(data['rooms'] as Map? ?? {});
    final keys = Map<String, Object?>.from(rooms[room] as Map? ?? {});
    keys[key] = {};
    rooms[room] = keys;
    await _client.setAccountData(user, globalPacks, {...data, 'rooms': rooms});
  }

  @override
  Future<void> sendPackSticker(
    String room,
    MediaSearchResult result,
    DownloadedMedia media,
  ) async {
    final target = _room(room);
    if (target.encrypted || !target.canSendEvent(matrix.EventTypes.Sticker)) {
      // Re-upload through the existing encrypted file path, never send a
      // reference to a publicly readable pack image in an encrypted room.
      await sendFile(
        roomId: room,
        name: 'sticker-${result.id}.${media.mimeType.split('/').last}',
        bytes: media.bytes,
        mimeType: media.mimeType,
      );
      return;
    }
    final event = await target.sendEvent({
      'body': result.title,
      'url': result.downloadUri.toString(),
      'info': {'mimetype': media.mimeType, 'size': media.bytes.length},
    }, type: 'm.sticker');
    if (event == null) throw StateError('Sticker was not sent');
  }

  @override
  Future<void> sendFile({
    required String roomId,
    required String name,
    required Uint8List bytes,
    required String mimeType,
  }) => _sendFile(roomId, name, bytes, mimeType, false);
  @override
  Future<void> sendOriginal({
    required String roomId,
    required String name,
    required Uint8List bytes,
    required String mimeType,
  }) => _sendFile(roomId, name, bytes, mimeType, true);
  Future<void> _sendFile(
    String roomId,
    String name,
    Uint8List bytes,
    String mimeType,
    bool original,
  ) async {
    final target = _room(roomId);
    // The SDK otherwise uploads raw bytes if file encryption is unavailable.
    if (target.encrypted &&
        (!_client.fileEncryptionEnabled || !_client.encryptionEnabled)) {
      throw StateError('Encryption is not ready. Try again after sync.');
    }
    await _requireDmRecipient(target);
    final file = matrix.MatrixFile.fromMimeType(
      bytes: bytes,
      name: name,
      mimeType: mimeType,
    );
    final sent = await _sentImages.send(
      target,
      file,
      'trace-file-${DateTime.now().microsecondsSinceEpoch}',
      original: original,
    );
    if (sent == null) throw StateError('Media delivery was not confirmed.');
  }

  @override
  Future<void> setTyping(String roomId, bool typing) =>
      _room(roomId).setTyping(typing, timeout: typing ? 5000 : null);

  @override
  Future<void> markRead(String roomId) async {
    final room = _room(roomId);
    final eventId = room.lastEvent?.eventId;
    if (eventId != null && eventId.isNotEmpty) {
      await room.setReadMarker(eventId, mRead: eventId);
    }
  }

  @override
  Future<List<MatrixUser>> searchUsers(String query) async {
    final response = await _client.searchUserDirectory(query, limit: 30);
    return response.results
        .map(
          (profile) => MatrixUser(
            userId: profile.userId,
            displayName: profile.displayName,
            avatarUrl: _mediaUrl(profile.avatarUrl, width: 96, height: 96),
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<List<MatrixMessageSearchResult>> searchMessages(String query) async {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return const [];
    final results = <MatrixMessageSearchResult>[];
    for (final room in _client.rooms.where(
      (room) => room.membership == matrix.Membership.join,
    )) {
      var start = 0;
      const batchSize = 200;
      // Search the cached, already-processed timeline without creating a
      // second plaintext index on disk. Cap each room to keep type-ahead fast.
      while (start < 1000) {
        final events = await _client.database.getEventList(
          room,
          start: start,
          limit: batchSize,
        );
        for (final event in events) {
          if (event.type != matrix.EventTypes.Message) continue;
          final body = event.plaintextBody;
          if (!body.toLowerCase().contains(needle)) continue;
          results.add(
            MatrixMessageSearchResult(
              roomId: room.id,
              roomName: room.getLocalizedDisplayname(),
              eventId: event.eventId,
              senderName: event.senderFromMemoryOrFallback.calcDisplayname(),
              body: body,
              timestamp: event.originServerTs,
            ),
          );
        }
        if (events.length < batchSize) break;
        start += events.length;
      }
    }
    results.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return results.take(80).toList(growable: false);
  }

  @override
  Future<String> startDirectChat(String userId) =>
      _client.startDirectChat(userId, enableEncryption: true);

  @override
  Future<String> joinRoom(String roomIdOrAlias) =>
      _client.joinRoom(roomIdOrAlias.trim());

  @override
  Future<String> createSavedMessagesRoom() => _client.createGroupChat(
    groupName: 'Saved Messages',
    enableEncryption: true,
  );

  @override
  Future<String> createGroup({
    required String name,
    List<String> invitees = const [],
  }) => _client.createGroupChat(
    groupName: name,
    enableEncryption: true,
    invite: invitees,
  );

  @override
  Future<void> acceptInvite(String roomId) => _room(roomId).join();

  @override
  Future<void> declineInvite(String roomId) => _room(roomId).leave();

  @override
  Future<void> leaveRoom(String roomId) => _room(roomId).leave();

  @override
  Future<void> setRoomPinned(
    String roomId, {
    required bool pinned,
    double? order,
  }) => pinned
      ? _room(roomId).addTag(matrix.TagType.favourite, order: order)
      : _room(roomId).removeTag(matrix.TagType.favourite);

  @override
  Future<void> setSpaceOrder(List<String> spaceIds) async {
    final userId = _client.userID;
    if (userId == null) throw Exception('Sign in before ordering spaces.');
    await _client.setAccountData(userId, _spaceOrderEventType, {
      'room_ids': spaceIds,
    });
  }

  @override
  Future<Uint8List> downloadMediaThumbnail(
    Uri mxcUri, {
    int width = 96,
    int height = 96,
  }) => _cachedMedia('thumbnail:$width:$height:$mxcUri', () async {
    final mediaId = _matrixMediaId(mxcUri);
    final response = await _client.getContentThumbnail(
      mxcUri.host,
      mediaId,
      width,
      height,
      method: matrix.Method.scale,
      animated: true,
    );
    return response.data;
  });

  @override
  Future<Uint8List> downloadMedia(Uri mxcUri) =>
      _cachedMedia('original:$mxcUri', () async {
        final mediaId = _matrixMediaId(mxcUri);
        final response = await _client.getContent(mxcUri.host, mediaId);
        return response.data;
      });

  String _matrixMediaId(Uri mxcUri) {
    if (!mxcUri.isScheme('mxc') || mxcUri.host.isEmpty) {
      throw Exception('Invalid Matrix media URI.');
    }
    final mediaId = mxcUri.pathSegments.join('/');
    if (mediaId.isEmpty) throw Exception('Invalid Matrix media URI.');
    return mediaId;
  }

  Future<Uint8List> _cachedMedia(
    String key,
    Future<Uint8List> Function() load,
  ) {
    final cached = _mediaDownloads[key];
    if (cached != null) return cached;
    final download = load();
    _mediaDownloads[key] = download;
    unawaited(
      download.then<void>(
        (_) {
          while (_mediaDownloads.length > 128) {
            _mediaDownloads.remove(_mediaDownloads.keys.first);
          }
        },
        onError: (Object _, StackTrace _) {
          _mediaDownloads.remove(key);
        },
      ),
    );
    return download;
  }

  @override
  Future<String> initializeRecovery(String passphrase) =>
      _initializeRecoveryIfUnconfigured(passphrase);

  Future<String> _initializeRecoveryIfUnconfigured(String passphrase) async {
    final state = await getRecoveryState();
    if (!state.unconfigured) {
      throw StateError(
        'Encryption recovery already exists. Restore it instead of replacing it.',
      );
    }
    return _client.initCryptoIdentity(passphrase: passphrase);
  }

  @override
  Future<MatrixRecoveryState> getRecoveryState() async {
    final state = await _client.getCryptoIdentityState();
    await _refreshOwnDeviceKeys();
    return MatrixRecoveryState(
      keyBackupEnabled: state.keyBackupEnabled,
      crossSigningEnabled: state.crossSigningEnabled,
      connected: state.connected,
      secretStorageConfigured: _client.encryption?.ssss.defaultKeyId != null,
      deviceCrossSigned: _ownDeviceCrossSigned,
    );
  }

  @override
  Future<int> getLocalRoomKeyCount() async =>
      (await _client.database.getAllInboundGroupSessions()).length;

  @override
  Future<String> replaceRecovery(String passphrase) async {
    final state = await getRecoveryState();
    if (!state.initialized) {
      throw StateError('Recovery is not fully configured.');
    }
    if (await getLocalRoomKeyCount() == 0) {
      throw StateError(
        'This device has no local message keys to preserve. Use a device that can read your messages.',
      );
    }
    // The SDK creates a new backup, marks every local room key for upload,
    // and waits for that upload before returning the new recovery key.
    return _client.initCryptoIdentity(passphrase: passphrase);
  }

  @override
  Future<void> restoreRecovery(String passphraseOrRecoveryKey) async {
    final state = await _client.getCryptoIdentityState();
    if (state.connected && state.initialized) {
      // Cached secrets do not prove that our device signature was uploaded.
      // The SDK restore helper rejects connected identities, so explicitly
      // authenticate with the existing recovery secret and retry self-signing.
      await _client.encryption!.crossSigning.selfSign(
        keyOrPassphrase: passphraseOrRecoveryKey,
      );
    } else {
      await _client.restoreCryptoIdentity(passphraseOrRecoveryKey);
    }
    await _refreshOwnDeviceKeys();
    if (!_ownDeviceCrossSigned) {
      throw StateError(
        'Recovery keys were restored, but this session’s verification could not '
        'be confirmed. Retry Restore encryption keys before using it to verify '
        'another app.',
      );
    }
    await _requestMissingKeysForOpenTimelines(verified: true);
  }

  bool get _ownDeviceCrossSigned =>
      _client.userDeviceKeys[_client.userID]?.deviceKeys[_client.deviceID]
          ?.hasValidSignatureChain(
            verifiedOnly: false,
            verifiedByTheirMasterKey: true,
          ) ??
      false;

  Future<void> _refreshOwnDeviceKeys() async {
    final userId = _client.userID;
    if (userId != null) {
      await _client.updateUserDeviceKeys(additionalUsers: {userId});
    }
  }

  @override
  Future<Uri?> updateProfile({
    required String displayName,
    Uint8List? avatarBytes,
    String? avatarName,
    String? avatarMimeType,
    bool removeAvatar = false,
  }) async {
    final userId = _client.userID;
    if (userId == null) throw Exception('Sign in before editing your profile.');
    final normalizedName = displayName.trim();
    if (normalizedName.isEmpty) {
      throw Exception('Your display name cannot be empty.');
    }
    await _client.setProfileField(userId, 'displayname', {
      'displayname': normalizedName,
    });
    Uri? uploadedAvatarUri;
    if (removeAvatar) {
      await _client.setAvatar(null);
    } else if (avatarBytes != null) {
      uploadedAvatarUri = await _client.uploadContent(
        avatarBytes,
        filename: avatarName ?? 'profile-picture',
        contentType: avatarMimeType ?? 'application/octet-stream',
      );
      await _client.setProfileField(userId, 'avatar_url', {
        'avatar_url': uploadedAvatarUri.toString(),
      });
    }
    try {
      await _refreshAccount();
    } catch (_) {
      // Profile writes succeeded; a delayed profile read must not discard the
      // URI needed to retain the local source image.
    }
    final refreshed = _account;
    if (refreshed != null) {
      final avatarUri = removeAvatar
          ? null
          : uploadedAvatarUri ?? refreshed.avatarMediaUri;
      _account = MatrixAccount(
        userId: refreshed.userId,
        displayName: normalizedName,
        homeserver: refreshed.homeserver,
        deviceId: refreshed.deviceId,
        avatarUrl: _mediaUrl(avatarUri, width: 192, height: 192),
        avatarMediaUri: avatarUri,
      );
    }
    _publish();
    return uploadedAvatarUri;
  }

  @override
  Future<List<MatrixDevice>> getDevices() async {
    final devices = await _client.getDevices() ?? const <matrix.Device>[];
    await _refreshOwnDeviceKeys();
    final deviceKeys = _client.userDeviceKeys[_client.userID]?.deviceKeys;
    return devices
        .map(
          (device) => MatrixDevice(
            id: device.deviceId,
            name: device.displayName?.trim().isNotEmpty == true
                ? device.displayName!.trim()
                : device.deviceId,
            isCurrent: device.deviceId == _client.deviceID,
            verified: deviceKeys?[device.deviceId]?.verified ?? false,
            crossSigned:
                deviceKeys?[device.deviceId]?.hasValidSignatureChain(
                  verifiedOnly: false,
                  verifiedByTheirMasterKey: true,
                ) ??
                false,
            lastSeen: device.lastSeenTs == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(device.lastSeenTs!),
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<void> removeDevice(String deviceId, {String? password}) async {
    final userId = _client.userID;
    if (userId == null) throw Exception('Sign in before removing a session.');
    if (deviceId == _client.deviceID) {
      throw Exception('Use Sign out to remove the current session.');
    }
    try {
      await _client.deleteDevice(deviceId);
    } on matrix.MatrixException catch (error) {
      if (!error.requireAdditionalAuthentication) rethrow;
      if (password == null || password.isEmpty) {
        throw const MatrixReauthenticationRequiredException();
      }
      final supportsPassword =
          error.authenticationFlows?.any(
            (flow) => flow.stages.contains(matrix.AuthenticationTypes.password),
          ) ??
          false;
      if (!supportsPassword || error.session == null) {
        throw Exception(
          'This homeserver requires a sign-in method Trace cannot yet use to remove sessions.',
        );
      }
      await _client.deleteDevice(
        deviceId,
        auth: matrix.AuthenticationPassword(
          session: error.session,
          password: password,
          identifier: matrix.AuthenticationUserIdentifier(user: userId),
        ),
      );
    }
    await _client.updateUserDeviceKeys(additionalUsers: {userId});
    _publish();
  }

  @override
  Future<MatrixVerificationPort> startDeviceVerification(String deviceId) =>
      _verificationStarts.putIfAbsent(deviceId, () async {
        try {
          return await _startDeviceVerification(deviceId);
        } finally {
          _verificationStarts.remove(deviceId);
        }
      });

  Future<MatrixVerificationPort> _startDeviceVerification(
    String deviceId,
  ) async {
    final userId = _client.userID;
    if (userId == null) throw Exception('Sign in before verifying a device.');
    // A second transaction can cause the peer to cancel its open request.
    // Resume the existing exchange, including requests initiated by other apps.
    for (final verification in _verifications) {
      if (!verification._request.isDone &&
          verification._request.userId == userId &&
          verification._request.deviceId == deviceId) {
        return verification;
      }
    }
    var key = _client.userDeviceKeys[userId]?.deviceKeys[deviceId];
    if (key == null) {
      await _client.updateUserDeviceKeys(additionalUsers: {userId});
      key = _client.userDeviceKeys[userId]?.deviceKeys[deviceId];
    }
    if (key == null) {
      throw Exception('That Matrix device is no longer available.');
    }
    return _wrapVerification(await key.startVerification());
  }

  _MatrixDartVerification _wrapVerification(
    encryption.KeyVerification request,
  ) {
    for (final verification in _verifications) {
      if (identical(verification._request, request)) return verification;
    }
    final verification = _MatrixDartVerification(
      request,
      onClose: (verification) => _verifications.remove(verification),
      onVerified: () async {
        if (request.userId != _client.userID) return;
        try {
          await _refreshOwnDeviceKeys();
          unawaited(_history?.resume());
          await _requestMissingKeysForOpenTimelines(verified: true);
        } catch (_) {
          // The next completed sync also checks for a delayed signature.
        }
      },
    );
    _verifications.add(verification);
    return verification;
  }

  Future<void> _requestMissingKeysForOpenTimelines({
    bool verified = false,
  }) async {
    await Future.wait(
      _timelines.values.map(
        (timeline) => timeline.autoRequestMissingKeys(verified: verified),
      ),
    );
  }

  @override
  Future<void> setForeground(bool foreground) async {
    _client.backgroundSync = foreground;
    if (foreground && _client.isLogged()) {
      await _client.oneShotSync(timeout: Duration.zero);
      await _requestMissingKeysForOpenTimelines();
    }
  }

  matrix.Room _room(String roomId) {
    final room = _client.getRoomById(roomId);
    if (room == null) throw MatrixRoomNotFoundException(roomId);
    return room;
  }

  Future<void> _refreshAccount() async {
    final userId = _client.userID;
    final homeserver = _client.homeserver;
    if (userId == null || homeserver == null) return;
    final profile = await _client.getProfileFromUserId(userId);
    _account = MatrixAccount(
      userId: userId,
      displayName: profile.displayName?.trim().isNotEmpty == true
          ? profile.displayName!.trim()
          : userId,
      homeserver: homeserver,
      deviceId: _client.deviceID,
      avatarUrl: _mediaUrl(profile.avatarUrl, width: 192, height: 192),
      avatarMediaUri: profile.avatarUrl,
    );
  }

  void _handleLoginState(matrix.LoginState state) {
    switch (state) {
      case matrix.LoginState.loggedIn:
        _connectionPhase = MatrixConnectionPhase.syncing;
        unawaited(_refreshAccount().then((_) => _publish()));
      case matrix.LoginState.loggedOut:
        _stopHistory();
        unawaited(_images?.purge());
        _images = null;
        _account = null;
        _connectionPhase = MatrixConnectionPhase.signedOut;
        _publish();
      case matrix.LoginState.softLoggedOut:
        _stopHistory();
        _connectionPhase = MatrixConnectionPhase.softLoggedOut;
        _publish();
    }
  }

  void _handleSyncStatus(matrix.SyncStatusUpdate update) {
    switch (update.status) {
      case matrix.SyncStatus.error:
        _draftLink?.close();
        _connectionPhase = MatrixConnectionPhase.reconnecting;
      case matrix.SyncStatus.finished:
        if ((_history?.count ?? 0) > 0) {
          unawaited(history.resume());
        }
        if (_connectionPhase != MatrixConnectionPhase.ready) {
          unawaited(_requestMissingKeysForOpenTimelines());
        }
        _connectionPhase = MatrixConnectionPhase.ready;
      case matrix.SyncStatus.waitingForResponse:
      case matrix.SyncStatus.processing:
      case matrix.SyncStatus.cleaningUp:
        if (_connectionPhase != MatrixConnectionPhase.ready) {
          _connectionPhase = MatrixConnectionPhase.syncing;
        }
    }
    _publish(error: update.error?.toString());
  }

  void _publish({String? error}) {
    final snapshot = MatrixClientSnapshot(
      phase: _connectionPhase,
      account: _account,
      rooms: _client.isLogged() ? _mapRooms() : const [],
      spaceOrder: _spaceOrder,
      error: error,
    );
    _current = snapshot;
    if (!_snapshots.isClosed) _snapshots.add(snapshot);
  }

  void _publishError(Object error) {
    final snapshot = MatrixClientSnapshot(
      phase: _account == null
          ? MatrixConnectionPhase.signedOut
          : MatrixConnectionPhase.error,
      account: _account,
      rooms: _client.isLogged() ? _mapRooms() : const [],
      spaceOrder: _spaceOrder,
      error: _friendlyError(error),
    );
    _current = snapshot;
    if (!_snapshots.isClosed) _snapshots.add(snapshot);
  }

  List<MatrixRoom> _mapRooms() {
    final rooms = _client.rooms
        .where((room) => room.membership != matrix.Membership.leave)
        .map((room) {
          final lastEvent = room.lastEvent;
          return MatrixRoom(
            id: room.id,
            name: room.getLocalizedDisplayname(),
            preview: lastEvent == null ? '' : _eventPreview(lastEvent),
            timestamp: room.latestEventReceivedTime,
            membership: switch (room.membership) {
              matrix.Membership.invite => MatrixRoomMembership.invited,
              matrix.Membership.leave => MatrixRoomMembership.left,
              _ => MatrixRoomMembership.joined,
            },
            unreadCount: room.notificationCount,
            encrypted: room.encrypted,
            isDirect: room.isDirectChat,
            directUserId: room.directChatMatrixID,
            avatarUrl: _mediaUrl(room.avatar, width: 256, height: 256),
            avatarMediaUri: room.avatar,
            typingUsers: room.typingUsers
                .where((user) => user.id != _client.userID)
                .map((user) => user.calcDisplayname())
                .toList(growable: false),
            isSpace: room.isSpace,
            childRoomIds: room.isSpace
                ? room.spaceChildren
                      .map((child) => child.roomId)
                      .whereType<String>()
                      .toList(growable: false)
                : const [],
            isPinned: room.isFavourite,
            pinOrder: room.tags[matrix.TagType.favourite]?.order,
          );
        })
        .toList(growable: false);
    rooms.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return rooms;
  }

  List<String> get _spaceOrder {
    final ids = _client.accountData[_spaceOrderEventType]?.content['room_ids'];
    return ids is List
        ? ids.whereType<String>().toList(growable: false)
        : const [];
  }

  String _eventPreview(matrix.Event event) {
    final body = event.plaintextBody;
    return switch (event.messageType) {
      matrix.MessageTypes.Image => 'Photo · $body',
      matrix.MessageTypes.Video => 'Video · $body',
      matrix.MessageTypes.Audio => 'Audio · $body',
      matrix.MessageTypes.File => 'File · $body',
      _ => body,
    };
  }

  Uri? _mediaUrl(Uri? mxc, {required int width, required int height}) {
    if (mxc == null) return null;
    if (!mxc.isScheme('mxc')) return mxc;
    // Room snapshots are synchronous; the SDK's authenticated-media helper is
    // asynchronous. This fallback remains valid for homeservers exposing the
    // standard media endpoint and will be replaced by cached authenticated
    // media URLs when that SDK API becomes snapshot-friendly.
    // ignore: deprecated_member_use
    return mxc.getThumbnail(
      _client,
      width: width,
      height: height,
      method: matrix.ThumbnailMethod.crop,
      animated: true,
    );
  }

  String _friendlyError(Object error) {
    if (error is matrix.MatrixException) {
      return error.errorMessage;
    }
    return error.toString().replaceFirst('Exception: ', '');
  }

  @override
  Future<void> close() async {
    _draftLink?.close();
    _images?.close();
    _stopHistory();
    alerts.close();
    await _calls?.close();
    for (final timeline in _timelines.values.toList()) {
      await timeline.close();
    }
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    for (final verification in _verifications.toList()) {
      await verification.close();
    }
    await _client.dispose();
    await _snapshots.close();
    await _verificationRequests.close();
    await _roomKeyRequests.close();
  }
}

final class _MatrixDartRoomKeyRequest implements MatrixRoomKeyRequestPort {
  _MatrixDartRoomKeyRequest(this._request);

  final encryption.RoomKeyRequest _request;
  bool _resolved = false;

  @override
  String get userId => _request.requestingDevice.userId;

  @override
  String get deviceId => _request.requestingDevice.deviceId ?? 'Unknown';

  @override
  String get deviceName =>
      _request.requestingDevice.deviceDisplayName?.trim().isNotEmpty == true
      ? _request.requestingDevice.deviceDisplayName!.trim()
      : deviceId;

  @override
  String get roomName => _request.room.getLocalizedDisplayname();

  @override
  Future<void> share() async {
    if (_resolved) return;
    if (_request.request.canceled) {
      throw Exception('The requesting device cancelled this key request.');
    }
    await _request.forwardKey();
    _resolved = true;
  }

  @override
  Future<void> reject() async {
    if (_resolved) return;
    _request.request.canceled = true;
    _request.keyManager.incomingShareRequests.remove(
      _request.request.requestId,
    );
    _resolved = true;
  }
}

final class _MatrixDartVerification implements MatrixVerificationPort {
  _MatrixDartVerification(
    this._request, {
    required void Function(_MatrixDartVerification verification) onClose,
    required Future<void> Function() onVerified,
  }) : _onClose = onClose,
       _onVerified = onVerified {
    _request.onUpdate = _emit;
  }

  final encryption.KeyVerification _request;
  final void Function(_MatrixDartVerification verification) _onClose;
  final Future<void> Function() _onVerified;
  final StreamController<MatrixVerificationSnapshot> _updates =
      StreamController.broadcast();
  bool _closed = false;
  bool _requestedMissingKeys = false;

  @override
  MatrixVerificationSnapshot get current {
    final comparing = _request.state == encryption.KeyVerificationState.askSas;
    final sasTypes = comparing ? _request.sasTypes : const <String>[];
    final phase = switch (_request.state) {
      encryption.KeyVerificationState.askAccept =>
        MatrixVerificationPhase.requested,
      encryption.KeyVerificationState.askChoice =>
        MatrixVerificationPhase.chooseMethod,
      encryption.KeyVerificationState.askSas => MatrixVerificationPhase.compare,
      encryption.KeyVerificationState.askSSSS =>
        MatrixVerificationPhase.needsRecovery,
      encryption.KeyVerificationState.done => MatrixVerificationPhase.done,
      encryption.KeyVerificationState.error when _request.canceled =>
        MatrixVerificationPhase.cancelled,
      encryption.KeyVerificationState.error => MatrixVerificationPhase.error,
      encryption.KeyVerificationState.waitingAccept ||
      encryption.KeyVerificationState.waitingSas ||
      encryption.KeyVerificationState.showQRSuccess ||
      encryption.KeyVerificationState.confirmQRScan =>
        MatrixVerificationPhase.waiting,
    };
    return MatrixVerificationSnapshot(
      phase: phase,
      userId: _request.userId,
      deviceId: _request.deviceId,
      emojis: sasTypes.contains('emoji')
          ? _request.sasEmojis
                .map(
                  (emoji) => MatrixVerificationEmoji(
                    symbol: emoji.emoji,
                    name: emoji.name,
                  ),
                )
                .toList(growable: false)
          : const [],
      numbers: sasTypes.contains('decimal') ? _request.sasNumbers : const [],
      message: _request.canceledReason,
    );
  }

  @override
  Stream<MatrixVerificationSnapshot> get updates => _updates.stream;

  void _emit() {
    if (_closed) return;
    final snapshot = current;
    _updates.add(snapshot);
    if (snapshot.phase == MatrixVerificationPhase.done &&
        !_requestedMissingKeys) {
      _requestedMissingKeys = true;
      unawaited(_onVerified());
    }
  }

  @override
  Future<void> acceptRequest() => _request.acceptVerification();

  @override
  Future<void> startEmojiComparison() async {
    // The peer may already have started SAS while this button was visible.
    if (_request.state != encryption.KeyVerificationState.askChoice) return;
    // matrix 10.2.2 uses this flag to order SAS inputs, but only sets it for
    // the request initiator. SAS is ordered by the *start* sender instead.
    // The SDK still resolves simultaneous starts and resets it if we lose.
    // https://github.com/famedly/matrix-dart-sdk/issues/2292
    _request.startedVerification = true;
    await _request.continueVerification(matrix.EventTypes.Sas);
  }

  @override
  Future<void> confirmMatch() => _request.acceptSas();

  @override
  Future<void> reject({bool mismatch = false}) async {
    if (mismatch) {
      await _request.rejectSas();
    } else if (_request.state == encryption.KeyVerificationState.askAccept) {
      await _request.rejectVerification();
    } else if (!_request.isDone) {
      await _request.cancel('m.user');
    }
  }

  @override
  Future<void> continueWithRecovery(String recoveryKeyOrPassphrase) =>
      _request.openSSSS(keyOrPassphrase: recoveryKeyOrPassphrase);

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _request.onUpdate = null;
    _onClose(this);
    await _updates.close();
  }
}

final class _MatrixDartTimeline implements MatrixTimelinePort {
  _MatrixDartTimeline({
    required this.images,
    required matrix.Timeline timeline,
    required String ownUserId,
    required void Function() onClose,
  }) : _timeline = timeline,
       _ownUserId = ownUserId,
       _onClose = onClose {
    _sync = timeline.room.client.onSyncStatus.stream.listen((update) {
      if (update.status == matrix.SyncStatus.finished && _waiting && !_closed) {
        unawaited(autoRequestMissingKeys());
      }
    });
  }
  late final StreamSubscription<matrix.SyncStatusUpdate> _sync;
  bool _waiting = false,
      _cached = false,
      _busy = false,
      _again = false,
      _verifiedRetry = false;
  bool get _trusted {
    final c = _timeline.room.client;
    final list = c.userDeviceKeys[_ownUserId];
    final device = list?.deviceKeys[c.deviceID];
    return !_closed &&
        _ownUserId.isNotEmpty &&
        c.userID == _ownUserId &&
        c.encryptionEnabled &&
        list?.outdated == false &&
        device != null &&
        device.isValid &&
        !device.blocked &&
        !c.isUnknownSession &&
        device.hasValidSignatureChain(
          verifiedOnly: false,
          verifiedByTheirMasterKey: true,
        );
  }

  final SentImages images;
  final matrix.Timeline _timeline;
  final String _ownUserId;
  final void Function() _onClose;
  final Map<String, _TimelineSender> _senders = {};
  final Set<String> _senderLoads = {};
  final Map<String, _TimelineReply> _replies = {};
  final Set<String> _replyLoads = {};
  final StreamController<List<MatrixMessage>> _updates =
      StreamController.broadcast();
  List<MatrixMessage> _current = const [];
  bool _closed = false;

  @override
  List<MatrixMessage> get current => _current;

  @override
  Stream<List<MatrixMessage>> get updates => _updates.stream;

  @override
  bool get canLoadOlder => _timeline.canRequestHistory;

  void refresh() {
    if (_closed) return;
    _current = _timeline.events
        .where(_shouldShow)
        .map(_mapEvent)
        .toList(growable: false);
    _updates.add(_current);
    // New undecryptable events should start recovery without waiting for the
    // user to tap each placeholder. Coalesce per room and Megolm session.
    unawaited(autoRequestMissingKeys());
  }

  bool _shouldShow(matrix.Event event) =>
      event.type == matrix.EventTypes.Message ||
      event.type == matrix.EventTypes.Sticker ||
      event.type == matrix.EventTypes.Encrypted ||
      event.type == matrix.EventTypes.RoomName ||
      event.type == matrix.EventTypes.RoomTopic;

  MatrixMessage _mapEvent(matrix.Event event) {
    final undecryptable = event.type == matrix.EventTypes.Encrypted;
    final system =
        event.type != matrix.EventTypes.Message &&
        event.type != matrix.EventTypes.Sticker &&
        !undecryptable;
    final sender = event.senderFromMemoryOrFallback;
    final loadedSender = _senders[event.senderId];
    if (_senderLoads.add(event.senderId)) unawaited(_loadSender(event));
    final replyToEventId = undecryptable ? null : event.inReplyToEventId();
    final reply = replyToEventId == null ? null : _replyPreview(replyToEventId);
    if (replyToEventId != null &&
        reply == null &&
        _replyLoads.add(replyToEventId)) {
      unawaited(_loadReply(event, replyToEventId));
    }
    return MatrixMessage(
      eventId: event.eventId,
      senderId: event.senderId,
      senderName: loadedSender?.name ?? sender.calcDisplayname(),
      senderAvatarUrl: loadedSender?.avatarUrl ?? sender.avatarUrl,
      body: undecryptable
          ? 'Unable to decrypt this message.'
          : system
          ? event.calcLocalizedBodyFallback(
              const matrix.MatrixDefaultLocalizations(),
              plaintextBody: true,
            )
          : event.plaintextBody,
      timestamp: event.originServerTs,
      sentByMe: event.senderId == _ownUserId,
      delivery: switch (event.status) {
        matrix.EventStatus.sending => MatrixMessageDelivery.sending,
        matrix.EventStatus.sent => MatrixMessageDelivery.sent,
        matrix.EventStatus.error => MatrixMessageDelivery.failed,
        matrix.EventStatus.synced => MatrixMessageDelivery.synced,
      },
      kind: switch (event.messageType) {
        matrix.MessageTypes.Image ||
        matrix.MessageTypes.Sticker => MatrixMessageKind.image,
        matrix.MessageTypes.Video => MatrixMessageKind.video,
        matrix.MessageTypes.Audio => MatrixMessageKind.audio,
        matrix.MessageTypes.File => MatrixMessageKind.file,
        _ => MatrixMessageKind.text,
      },
      attachmentName: event.hasAttachment ? event.plaintextBody : null,
      attachmentMimeType: event.hasAttachment ? event.attachmentMimetype : null,
      attachmentSize: event.hasAttachment
          ? event.infoMap['size'] as int?
          : null,
      attachmentWidth: event.hasAttachment
          ? (event.infoMap['w'] as num?)?.toInt()
          : null,
      attachmentHeight: event.hasAttachment
          ? (event.infoMap['h'] as num?)?.toInt()
          : null,
      isSystem: system,
      isUndecryptable: undecryptable,
      canRequestKey:
          undecryptable && event.content['can_request_session'] == true,
      reactionByMe: _ownReaction(event),
      replyToEventId: replyToEventId,
      replyToSenderName: reply?.senderName,
      replyToBody: reply?.body,
    );
  }

  _TimelineReply? _replyPreview(String eventId) {
    for (final event in _timeline.events) {
      if (event.eventId == eventId) return _cacheReply(event);
    }
    return _replies[eventId];
  }

  _TimelineReply _cacheReply(matrix.Event event) {
    final displayEvent = event.getDisplayEvent(_timeline);
    final sender = displayEvent.senderFromMemoryOrFallback;
    final reply = _TimelineReply(
      senderName: sender.calcDisplayname(),
      body: displayEvent.type == matrix.EventTypes.Encrypted
          ? 'Encrypted message'
          : displayEvent.plaintextBody,
    );
    _replies[event.eventId] = reply;
    return reply;
  }

  Future<void> _loadReply(matrix.Event event, String replyToEventId) async {
    try {
      final replyEvent = await event.getReplyEvent(_timeline);
      if (replyEvent == null || _closed) return;
      _cacheReply(replyEvent);
      refresh();
    } catch (_) {
      // Keep the relation visible even when its target is outside available
      // history or cannot be decrypted yet.
    }
  }

  String? _ownReaction(matrix.Event event) {
    for (final reaction in event.aggregatedEvents(
      _timeline,
      matrix.RelationshipTypes.reaction,
    )) {
      if (reaction.senderId != _ownUserId || reaction.redacted) continue;
      final relatesTo = reaction.content['m.relates_to'];
      if (relatesTo is! Map) continue;
      final key = relatesTo['key'];
      if (key is String && key.isNotEmpty) return key;
    }
    return null;
  }

  Future<void> _loadSender(matrix.Event event) async {
    try {
      final sender = await event.fetchSenderUser();
      if (sender == null || _closed) return;
      _senders[event.senderId] = _TimelineSender(
        name: sender.calcDisplayname(),
        avatarUrl: sender.avatarUrl,
      );
      refresh();
    } catch (_) {
      // The synchronous room-member fallback remains usable when profile
      // lookup is unavailable or the sender has left the room.
    }
  }

  @override
  Future<MatrixAttachmentData> downloadAttachment(
    String eventId, {
    bool thumbnail = false,
  }) async {
    final event = _timeline.events.firstWhere(
      (event) => event.eventId == eventId,
    );
    final file = await images.load(event, thumbnail);
    return MatrixAttachmentData(
      bytes: file.bytes,
      name: file.name,
      mimeType: file.mimeType,
    );
  }

  @override
  Future<void> loadOlder() async {
    await _timeline.requestHistory(historyCount: 40);
    refresh();
  }

  @override
  Future<void> retry(String eventId) async {
    final event = _timeline.events.firstWhere(
      (event) => event.eventId == eventId,
    );
    await event.sendAgain();
  }

  @override
  Future<int> requestMissingKeys({String? eventId}) async {
    return _recover(eventId: eventId);
  }

  Future<int> _recover({String? eventId, bool automatic = false}) async {
    final room = _timeline.room;
    bool allowed() =>
        !_closed &&
        room.membership == matrix.Membership.join &&
        (!automatic || _trusted);
    if (!allowed()) return 0;
    final requestedSessions = <String>{};
    final events = <matrix.Event>[];
    for (final event in _timeline.events) {
      if (eventId != null && event.eventId != eventId) continue;
      if (event.type != matrix.EventTypes.Encrypted ||
          event.messageType != matrix.MessageTypes.BadEncrypted ||
          event.content['can_request_session'] != true) {
        continue;
      }
      final sessionId = event.content['session_id'];
      final senderKey = event.content['sender_key'];
      if (sessionId is! String ||
          sessionId.isEmpty ||
          (senderKey != null && senderKey is! String) ||
          (automatic && !_claim(sessionId)) ||
          !requestedSessions.add(sessionId)) {
        continue;
      }
      events.add(event);
    }
    if (events.isEmpty) return 0;
    Object? firstError;
    // Limit simultaneous to-device requests when a long history is loaded.
    for (var index = 0; index < events.length; index += 4) {
      if (!allowed()) return 0;
      try {
        await Future.wait(
          events.skip(index).take(4).map((event) async {
            await _timeline.room.client.encryption?.keyManager.request(
              _timeline.room,
              event.content['session_id'] as String,
              event.content['sender_key'] as String?,
              onlineKeyBackupOnly: true,
            );
          }),
        );
      } catch (error) {
        firstError ??= error;
      }
    }
    // A backup can contain only a later part of a session. The SDK stops
    // after loading that key, even when older messages still need a peer key.
    // Retry decryption before deciding which sessions still need peers.
    final crypto = _timeline.room.client.encryption;
    if (crypto != null) {
      for (final original in List<matrix.Event>.of(_timeline.events)) {
        if (original.type != matrix.EventTypes.Encrypted) continue;
        final sessionId = original.content['session_id'];
        if (!allowed()) return 0;
        if (!requestedSessions.contains(sessionId)) continue;
        try {
          final decrypted = await crypto.decryptRoomEvent(
            original,
            store: true,
          );
          final index = _timeline.events.indexWhere(
            (event) => event.eventId == original.eventId,
          );
          if (index >= 0 &&
              !_closed &&
              identical(_timeline.events[index], original) &&
              decrypted.type != matrix.EventTypes.Encrypted) {
            _timeline.events[index] = decrypted;
          }
        } catch (error) {
          firstError ??= error;
        }
      }
      final remaining = <String>{};
      for (final event in List<matrix.Event>.of(_timeline.events)) {
        if (event.type != matrix.EventTypes.Encrypted ||
            event.content['can_request_session'] != true) {
          continue;
        }
        final sessionId = event.content['session_id'];
        final senderKey = event.content['sender_key'];
        if (!allowed()) return 0;
        if (sessionId is! String ||
            (senderKey != null && senderKey is! String) ||
            !requestedSessions.contains(sessionId) ||
            !remaining.add(sessionId)) {
          continue;
        }
        try {
          await crypto.keyManager.request(
            _timeline.room,
            sessionId,
            senderKey as String?,
            tryOnlineBackup: false,
          );
        } catch (error) {
          firstError ??= error;
        }
      }
    }
    if (!_closed) refresh();
    if (firstError != null) throw firstError;
    return events.length;
  }

  @override
  Future<void> toggleReaction(String eventId, String emoji) async {
    final key = emoji.trim();
    if (key.isEmpty) throw ArgumentError.value(emoji, 'emoji', 'is empty');
    try {
      await _timeline.fetchAggregatedEvents(
        eventId,
        matrix.RelationshipTypes.reaction,
      );
    } catch (_) {
      // The synced aggregation is still enough to add or change a reaction
      // when an older homeserver cannot serve the relations endpoint.
    }
    final event = _timeline.events.firstWhere(
      (event) => event.eventId == eventId,
    );
    final ownReactions = event
        .aggregatedEvents(_timeline, matrix.RelationshipTypes.reaction)
        .where((reaction) => reaction.senderId == _ownUserId)
        .where((reaction) => !reaction.redacted)
        .toList(growable: false);
    final alreadySelected = ownReactions.any(
      (reaction) => _reactionKey(reaction) == key,
    );

    if (!alreadySelected) {
      await _timeline.room.sendReaction(
        eventId,
        key,
        txid: 'trace-reaction-${DateTime.now().microsecondsSinceEpoch}',
      );
    }
    for (final reaction in ownReactions) {
      await reaction.redactEvent();
    }
  }

  String? _reactionKey(matrix.Event reaction) {
    final relatesTo = reaction.content['m.relates_to'];
    if (relatesTo is! Map) return null;
    final key = relatesTo['key'];
    return key is String ? key : null;
  }

  // SDK 10.2.2 deduplicates maybeAutoRequest by room/session even if
  // the initial attempt only tried backup. Retry the local decrypt and
  // use the SDK's explicit peer request for sessions still missing.
  final _keyAttempts = <String, DateTime>{};
  bool _claim(String session) {
    final now = DateTime.now();
    _keyAttempts.removeWhere(
      (_, at) => now.difference(at) >= const Duration(minutes: 5),
    );
    if (_keyAttempts.length >= 4 || _keyAttempts.containsKey(session)) {
      return false;
    }
    _keyAttempts[session] = now;
    return true;
  }

  Future<void> autoRequestMissingKeys({bool verified = false}) async {
    if (_closed) return;
    _verifiedRetry |= verified;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        _waiting =
            _timeline.room.membership == matrix.Membership.join &&
            _current.any((m) => m.isUndecryptable && m.canRequestKey);
        if (!_waiting || !_trusted) return;
        // The SDK requests secrets from verified own devices after SAS.
        // The backup secret may arrive several syncs after verification.
        final cached = await _timeline.room.client.encryption!.keyManager
            .isCached();
        if (!_trusted) return;
        if (_verifiedRetry || (cached && !_cached)) {
          _keyAttempts.clear();
        }
        _verifiedRetry = false;
        _cached = cached;
        if (cached && _keyAttempts.isNotEmpty) {
          // Recovered sessions must not starve older visible history. Keep
          // unresolved requests on the existing cooldown and concurrency cap.
          final missing = _timeline.events
              .where((e) => e.type == matrix.EventTypes.Encrypted)
              .map((e) => e.content['session_id'])
              .toSet();
          _keyAttempts.removeWhere((session, _) => !missing.contains(session));
        }
        await _recover(automatic: true);
      } while (_again && !_closed);
    } catch (_) {
      // Manual retry stays available. Never replace an unavailable backup.
    } finally {
      _busy = false;
    }
  }

  @override
  Future<void> redact(String eventId, {String? reason}) async {
    final event = _timeline.events.firstWhere(
      (event) => event.eventId == eventId,
    );
    await event.redactEvent(reason: reason);
    images.remove(event.room.id, eventId);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _sync.cancel();
    _timeline.cancelSubscriptions();
    _onClose();
    await _updates.close();
  }
}

final class _TimelineSender {
  const _TimelineSender({required this.name, this.avatarUrl});

  final String name;
  final Uri? avatarUrl;
}

final class _TimelineReply {
  const _TimelineReply({required this.senderName, required this.body});

  final String senderName;
  final String body;
}

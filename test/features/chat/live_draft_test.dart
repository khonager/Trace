import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/features/chat/presentation/chats_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace/features/chat/application/live_draft.dart';

/// Isolated synthetic test bench. Cannot access the Matrix client, device
/// storage or network. A frame delivered here is not a network receipt.
class _Wire implements DraftConnection {
  _Wire(this.me, this.peer);
  @override
  final String me, peer;
  @override
  final String session = 'fixture-1', room = 'room-1';
  @override
  bool authorized = true;
  final input = StreamController<String>();
  bool? host;
  @override
  Future<void> open({required bool host}) async {
    this.host = host;
  }

  @override
  Stream<String> get frames => input.stream;
  late _Wire other;
  final sent = <String>[];
  @override
  void transmit(String frame) {
    sent.add(frame);
    other.input.add(frame);
  }

  @override
  void close() {
    authorized = false;
    unawaited(input.close());
  }
}

void main() {
  late _Wire a, b;
  late LiveDraft sender, receiver;
  const pause = Duration(milliseconds: 360);
  void start(WidgetTester tester) {
    a = _Wire('@a:example.org', '@b:example.org');
    b = _Wire(a.peer, a.me);
    a.other = b;
    b.other = a;
    sender = LiveDraft(a, clock: tester.binding.clock.now);
    receiver = LiveDraft(b, clock: tester.binding.clock.now);
  }

  testWidgets(
    'per-contact opt in, independent hide and coalesced unsent edits',
    (tester) async {
      start(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([sender, receiver]),
              builder: (context, _) => Column(
                children: [
                  SwitchListTile(
                    title: Text('Share edits with ${a.peer}'),
                    value: sender.sending,
                    onChanged: sender.share,
                  ),
                  TextField(
                    onChanged: sender.edit,
                    onSubmitted: (_) => sender.clear(),
                  ),
                  SwitchListTile(
                    title: Text('Show drafts from ${b.peer}'),
                    value: receiver.showing,
                    onChanged: receiver.watch,
                  ),
                  if (receiver.visible.isNotEmpty)
                    Text('Unsent · ${receiver.visible}'),
                ],
              ),
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      await tester.enterText(field, 'private fixture');
      await tester.pump(pause);
      expect(a.sent, isEmpty);
      await tester.enterText(field, '');
      await tester.tap(find.text('Share edits with @b:example.org'));
      await tester.pumpAndSettle();
      await tester.enterText(field, 'unsupported');
      await tester.pump(pause);
      expect(a.sent, isEmpty);
      await tester.tap(find.text('Show drafts from @a:example.org'));
      await tester.pumpAndSettle();
      expect(a.sent, isEmpty);
      for (final text in ['T', 'Te', 'Tes', 'Test']) {
        await tester.enterText(field, text);
      }
      await tester.pump(pause);
      await tester.pump();
      expect(a.sent, hasLength(1));
      expect(find.text('Unsent · Test'), findsOneWidget);
      await tester.tap(find.text('Show drafts from @a:example.org'));
      await tester.pumpAndSettle();
      expect(receiver.visible, isEmpty);
      await tester.enterText(field, 'hidden');
      await tester.pump(pause);
      expect(a.sent, hasLength(1));
      await tester.pumpWidget(const SizedBox());
      sender.dispose();
      receiver.dispose();
    },
  );
  testWidgets(
    'reject wrong binding, replay, stale frames and changes after revocation',
    (tester) async {
      start(tester);
      sender.share(true);
      receiver.watch(true);
      await tester.pump();
      sender.edit('Random');
      await tester.pump(pause);
      expect(receiver.visible, 'Random');
      final wire = a.sent.single;
      sender.clear();
      await tester.pump();
      expect(receiver.visible, isEmpty);
      b.input.add(wire);
      for (final k in ['room', 'from', 'to', 'session']) {
        b.input.add(
          jsonEncode({...jsonDecode(wire) as Map, 'n': 3, k: 'wrong'}),
        );
      }
      await tester.pump();
      expect(receiver.visible, isEmpty);
      sender.edit('new');
      await tester.pump(pause);
      expect(receiver.visible, 'new');
      await tester.pump(const Duration(seconds: 4));
      b.input.add(jsonEncode({...jsonDecode(wire) as Map, 'n': 4}));
      await tester.pump();
      expect(receiver.visible, isEmpty);
      sender.edit('revoked');
      a.authorized = false;
      await tester.pump(pause);
      expect(sender.closed, isTrue);
      expect(a.sent, hasLength(3));
      sender.dispose();
      receiver.dispose();
    },
  );
  testWidgets(
    'unsafe text, queued consent changes and stale generations fail closed',
    (tester) async {
      start(tester);
      sender.share(true);
      sender.edit('before');
      receiver.watch(true);
      await tester.pump(pause);
      expect(a.sent, isEmpty);
      sender.edit('pending');
      receiver.watch(false);
      receiver.watch(true);
      await tester.pump(pause);
      expect(a.sent, isEmpty);
      sender.edit('hello\u202E');
      sender.edit('x' * 513);
      await tester.pump(pause);
      expect(a.sent.every((s) => !s.contains('"text"')), isTrue);
      sender.edit('allowed');
      await tester.pump(pause);
      expect(receiver.visible, 'allowed');
      final frame = jsonDecode(a.sent.last) as Map;
      receiver.watch(false);
      receiver.watch(true);
      b.input.add(jsonEncode({...frame, 'n': 200}));
      await tester.pump();
      expect(receiver.visible, isEmpty);
      sender.dispose();
      receiver.dispose();
    },
  );

  testWidgets('disconnect and navigation discard pending edits', (
    tester,
  ) async {
    start(tester);
    sender.share(true);
    receiver.watch(true);
    await tester.pump();
    sender.edit('gone');
    sender.stop();
    await tester.pump(pause);
    expect(a.sent, isEmpty);
    expect(receiver.visible, isEmpty);
    sender.dispose();
    receiver.dispose();
  });

  testWidgets(
    'two chat menus, bilateral consent, live preview, confirmation and background revoke',
    (tester) async {
      tester.view.physicalSize = const Size(800, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final left = _Wire('@a:example.org', '@b:example.org');
      final right = _Wire(left.peer, left.me);
      left.other = right;
      right.other = left;
      final first = _TestClient(left), second = _TestClient(right);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                for (final c in [first, second])
                  Expanded(child: ChatsPage(client: c)),
              ],
            ),
          ),
        ),
      );
      Finder item(int i, String key) => find.descendant(
        of: find.byType(ChatsPage).at(i),
        matching: find.byKey(Key(key)),
      );
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      Future<void> menu(int i) async {
        await tap(item(i, 'room-actions-room-1'));
        await tap(find.text('Live typing'));
      }

      await tap(item(0, 'conversation-row-0'));
      await tap(item(1, 'conversation-row-0'));
      final field = item(0, 'message-composer-room-1');
      await tester.enterText(field, 'private before grant');
      await menu(0);
      expect(left.sent, isEmpty);
      expect(find.text('Wait'), findsNothing);
      await tester.enterText(field, '');
      first.trusted = false;
      await menu(0);
      await tap(find.text('Verify device peer'));
      expect(first.checks, 1);
      expect(left.host, isNull);
      expect(left.sent, isEmpty);
      first.trusted = true;
      await menu(0);
      await tap(find.text('Cancel'));
      expect(left.host, isNull);
      await menu(0);
      await tap(find.text('Wait'));
      expect(left.host, isFalse);
      expect(left.sent.where((v) => v.contains('private')), isEmpty);
      expect(right.sent, isEmpty);
      await menu(1);
      await tap(find.text('Connect'));
      expect(right.host, isTrue);
      expect(find.text('Live typing · sharing edits'), findsNWidgets(2));
      await tester.enterText(field, 'H');
      await tester.enterText(field, 'Hallo');
      await tester.pump(pause);
      await tester.pump();
      expect(find.text('Unsent · Hallo'), findsOneWidget);
      expect(first.sent, isEmpty);
      await tap(item(0, 'send-message-room-1'));
      expect(first.sent.single.$1, 'Hallo');
      expect(find.text('Unsent · Hallo'), findsNothing);
      await tester.enterText(item(1, 'message-composer-room-1'), 'Hi there');
      await tester.pump(pause);
      await tester.pump();
      expect(find.text('Unsent · Hi there'), findsOneWidget);
      await tester.enterText(field, 'pending');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(pause);
      expect(find.text('Unsent · Hi there'), findsNothing);
      expect(left.sent.where((v) => v.contains('pending')), isEmpty);
      expect(left.authorized || right.authorized, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

class _TestClient implements MatrixClientPort, DraftClient, DraftContacts {
  _TestClient(this.wire);
  bool trusted = true;
  int checks = 0;
  @override
  String get localDevice => 'local';
  @override
  List<DraftTarget> targets(String room, String peer) => [
    DraftTarget('peer', 'fixture', trusted),
  ];
  @override
  Future<void> verifyContact(
    String room,
    String peer,
    DraftTarget target,
  ) async {
    expect(peer, wire.peer);
    expect(target.verified, isFalse);
    checks++;
  }

  final _Wire wire;
  @override
  DraftConnection prepareLiveDraft(
    String room,
    String peer, {
    DraftTarget? target,
  }) {
    expect(target?.verified, isTrue);
    expect(room, wire.room);
    expect(peer, wire.peer);
    return wire;
  }

  final List<(String, String?)> sent = [];

  @override
  MatrixClientSnapshot get current => MatrixClientSnapshot(
    phase: MatrixConnectionPhase.ready,
    rooms: [
      MatrixRoom(
        id: 'room-1',
        name: 'Alice',
        preview: 'This is a reply',
        timestamp: DateTime.utc(2026, 8, 31),
        membership: MatrixRoomMembership.joined,
        unreadCount: 0,
        encrypted: true,
        isDirect: true,
        directUserId: wire.peer,
      ),
    ],
  );

  @override
  Stream<MatrixClientSnapshot> get snapshots => const Stream.empty();

  @override
  Stream<MatrixVerificationPort> get verificationRequests =>
      const Stream.empty();

  @override
  Future<MatrixTimelinePort> openTimeline(String roomId) async =>
      _TestTimeline();

  @override
  Future<void> markRead(String roomId) async {}

  @override
  Future<void> setTyping(String roomId, bool typing) async {}

  @override
  Future<void> sendText({
    required String roomId,
    required String body,
    String? replyToEventId,
  }) async {
    sent.add((body, replyToEventId));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _TestTimeline implements MatrixTimelinePort {
  @override
  List<MatrixMessage> get current => const [];

  @override
  Stream<List<MatrixMessage>> get updates => const Stream.empty();

  @override
  bool get canLoadOlder => false;

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

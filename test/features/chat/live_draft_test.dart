import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace/features/chat/application/live_draft.dart';

/// Isolated synthetic test bench. Cannot access the Matrix client, device
/// storage or network. A frame delivered here is not a network receipt.
class _Wire implements DraftLink {
  _Wire(this.me, this.peer);
  @override
  final String me, peer;
  @override
  final String session = 'fixture-1', room = '!fixture:example.org';
  @override
  bool authorized = true;
  final input = StreamController<String>.broadcast();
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
}

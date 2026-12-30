import 'dart:async';
import 'package:flutter/material.dart';
import '../application/live_draft.dart';

/// A temporary two-way grant, scoped to this foreground conversation.
class LiveTyping extends ChangeNotifier with WidgetsBindingObserver {
  LiveTyping(this.composer, this.current) {
    WidgetsBinding.instance.addObserver(this);
  }
  final TextEditingController composer;
  final bool Function(String) current;
  DraftConnection? _link;
  LiveDraft? _draft;
  Timer? _watchdog;
  int _generation = 0;
  String? get room => _link?.room;
  bool get active => _link != null;
  bool get connected => _draft?.requested == true && _draft?.ready == true;
  String get visible => connected ? _draft!.visible : '';
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) stop();
  }

  Future<void> choose(
    BuildContext context,
    DraftClient client,
    String id,
    String peer,
  ) async {
    if (active) {
      stop();
      return;
    }
    final generation = ++_generation;
    void explain(String text) {
      if (context.mounted && current(id)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(text)));
      }
    }

    if (composer.text.isNotEmpty) {
      explain('Start live typing with an empty message.');
      return;
    }
    DraftTarget? target;
    String deviceNote = '';
    if (client is DraftContacts) {
      final directory = client as DraftContacts;
      final devices = directory.targets(id, peer);
      if (devices.isEmpty) {
        explain(
          'Check your device verification, connection and room membership. No eligible contact device yet.',
        );
        return;
      }
      target = devices.length == 1 && devices.single.verified
          ? devices.single
          : await showDialog<DraftTarget>(
              context: context,
              builder: (ctx) => SimpleDialog(
                title: const Text('Choose a contact device'),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(
                      '$peer\nYour device: ${directory.localDevice}\n\nVerify together in person or on a trusted call. Compare every emoji or number. Verification does not enable sharing.',
                    ),
                  ),
                  for (final device in devices)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(ctx, device),
                      child: Text(
                        '${device.verified ? "Use" : "Verify"} device ${device.device}',
                      ),
                    ),
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            );
      if (target == null ||
          generation != _generation ||
          !context.mounted ||
          !current(id)) {
        return;
      }
      if (!target.verified) {
        try {
          await directory.verifyContact(id, peer, target);
        } catch (_) {
          explain(
            'Could not start contact verification. Finish any other verification first.',
          );
        }
        return;
      }
      deviceNote =
          '\nYour device: ${directory.localDevice} · Contact: ${target.device}\n';
    }
    if (!context.mounted) return;
    final host = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Live typing'),
        content: SingleChildScrollView(
          child: Text(
            'You and $peer will see each other’s unsent text as you type, including edits. They can copy what they see. Only for this open chat.$deviceNote\n\nBoth devices must be verified. One person taps Wait first. The other taps Connect within 45 seconds.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Wait'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Connect'),
          ),
        ],
      ),
    );
    if (host == null ||
        generation != _generation ||
        !context.mounted ||
        !current(id) ||
        composer.text.isNotEmpty) {
      return;
    }
    try {
      final link = client.prepareLiveDraft(id, peer, target: target);
      _link = link;
      notifyListeners();
      await link.open(host: host);
      if (generation != _generation) return;
      if (!current(id) || composer.text.isNotEmpty || !link.authorized) {
        stop();
        return;
      }
      final draft = _draft = LiveDraft(link);
      draft.addListener(_change);
      draft.share(true);
      draft.watch(true);
      if (generation != _generation) return;
      _watchdog = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!current(id) || !draft.ready || (!connected && timer.tick >= 8)) {
          stop();
        }
      });
    } catch (_) {
      if (generation != _generation) return;
      stop();
      explain(
        'Could not connect. Check that both people joined, the selected devices are verified, and the homeserver offers TURN.',
      );
    }
  }

  void _change() {
    if (_draft?.closed == true ||
        (_draft?.showing == true && _wasConnected && !connected)) {
      stop();
      return;
    }
    if (connected) _wasConnected = true;
    notifyListeners();
  }

  bool _wasConnected = false;
  void edit(String id, String text) {
    if (!active) return;
    if (id != room || !current(id) || !connected) {
      stop();
      return;
    }
    _draft!.edit(text);
  }

  void clear() => _draft?.clear();
  void stop() {
    ++_generation;
    if (!active) return;
    final draft = _draft, link = _link;
    _link = null;
    _draft = null;
    _watchdog?.cancel();
    _wasConnected = false;
    draft?.removeListener(_change);
    draft?.clear();
    draft?.watch(false);
    draft?.stop();
    if (draft != null) scheduleMicrotask(draft.dispose);
    if (draft == null) link?.close();
    notifyListeners();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    stop();
    super.dispose();
  }
}

class LiveTypingBar extends StatelessWidget {
  const LiveTypingBar({super.key, required this.live, required this.room});
  final LiveTyping live;
  final String room;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      if (live.room != room) return const SizedBox.shrink();
      final text = live.visible;
      return Material(
        color: Theme.of(context).colorScheme.secondaryContainer,
        child: Row(
          children: [
            const SizedBox(width: 12),
            const Icon(Icons.lock_outline, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    live.connected
                        ? 'Live typing · sharing edits'
                        : 'Live typing · waiting for contact…',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  if (text.isNotEmpty)
                    Text(
                      'Unsent · $text',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            TextButton(onPressed: live.stop, child: const Text('Stop')),
          ],
        ),
      );
    },
  );
}

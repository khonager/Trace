import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/features/calls/application/call_service.dart';
import 'package:trace/features/lock/lock_widgets.dart';

class CallsPage extends StatelessWidget {
  const CallsPage({super.key, this.client, this.calls});
  final MatrixClientPort? client;
  final CallService? calls;

  @override
  Widget build(BuildContext context) {
    final service = calls;
    if (service == null || client == null) {
      return const Center(
        key: Key('calls-page'),
        child: Text('Sign in to make voice calls.'),
      );
    }
    final locks = LockScope.of(context);
    return StreamBuilder<MatrixClientSnapshot>(
      stream: client!.snapshots,
      initialData: client!.current,
      builder: (context, snapshot) {
        final rooms =
            (snapshot.data?.rooms ?? const <MatrixRoom>[])
                .where(
                  (room) =>
                      canCallRoom(room) &&
                      locks?.hidden(room.id) != true &&
                      locks?.locked(room.id) != true,
                )
                .toList()
              ..sort((a, b) => a.name.compareTo(b.name));
        return ListenableBuilder(
          listenable: service,
          builder: (context, _) => ListView(
            key: const Key('calls-page'),
            padding: const EdgeInsets.all(24),
            children: [
              Text('Calls', style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 8),
              const Text('Choose a chat. Both people need Trace open.'),
              const SizedBox(height: 20),
              if (rooms.isEmpty)
                const Text(
                  'No available direct chats. Start a chat from Chats, or unlock a protected chat first.',
                ),
              for (final room in rooms)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: _CallerAvatar(client: client!, room: room),
                  title: Text(room.name),
                  trailing: IconButton(
                    tooltip: 'Call ${room.name}',
                    onPressed: service.busy || service.current != null
                        ? null
                        : () => service.start(room),
                    icon: const Icon(Icons.call_outlined),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Kept above navigation so an incoming call can be answered from any tab.
class CallControls extends StatelessWidget {
  const CallControls({super.key, required this.calls, required this.client});
  final CallService calls;
  final MatrixClientPort client;
  @override
  Widget build(BuildContext context) {
    final locks = LockScope.of(context);
    return ListenableBuilder(
      listenable: calls,
      builder: (context, _) {
        final call = calls.current;
        if (call == null && calls.error == null) return const SizedBox.shrink();
        if (call != null &&
            (locks?.hidden(call.roomId) == true ||
                locks?.locked(call.roomId) == true)) {
          return const SizedBox.shrink();
        }
        final rooms = client.current.rooms.where(
          (room) => room.id == call?.roomId,
        );
        final name = rooms.isEmpty ? 'Voice call' : rooms.first.name;
        final status = call == null
            ? ''
            : switch (call.phase) {
                CallPhase.preparing => 'Preparing call…',
                CallPhase.ringing =>
                  call.incoming ? 'Incoming voice call' : 'Calling…',
                CallPhase.connecting => 'Connecting…',
                CallPhase.connected =>
                  call.muted ? 'Connected · Microphone muted' : 'Connected',
                CallPhase.ending => 'Ending call…',
              };
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .42,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (call != null) ...[
                    if (rooms.isNotEmpty)
                      _CallerAvatar(client: client, room: rooms.first),
                    const SizedBox(height: 6),
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    Semantics(liveRegion: true, child: Text(status)),
                    if (call.phase == CallPhase.connected)
                      _Elapsed(key: ValueKey(call.roomId)),
                    const SizedBox(height: 8),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      children: [
                        if (call.canAnswer)
                          FilledButton.icon(
                            onPressed: calls.busy ? null : calls.answer,
                            icon: const Icon(Icons.call),
                            label: const Text('Answer'),
                          ),
                        if (call.phase == CallPhase.connected)
                          OutlinedButton.icon(
                            onPressed: calls.busy ? null : calls.toggleMute,
                            icon: Icon(call.muted ? Icons.mic_off : Icons.mic),
                            label: Text(call.muted ? 'Unmute' : 'Mute'),
                          ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: Theme.of(
                              context,
                            ).colorScheme.error,
                            foregroundColor: Theme.of(
                              context,
                            ).colorScheme.onError,
                          ),
                          onPressed: calls.end,
                          icon: const Icon(Icons.call_end),
                          label: Text(call.canAnswer ? 'Decline' : 'Hang up'),
                        ),
                      ],
                    ),
                  ],
                  if (calls.error != null)
                    Row(
                      children: [
                        Expanded(child: Text(calls.error!)),
                        IconButton(
                          tooltip: 'Dismiss call error',
                          onPressed: calls.clearError,
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CallerAvatar extends StatefulWidget {
  const _CallerAvatar({required this.client, required this.room});
  final MatrixClientPort client;
  final MatrixRoom room;
  @override
  State<_CallerAvatar> createState() => _CallerAvatarState();
}

class _CallerAvatarState extends State<_CallerAvatar> {
  Future<Uint8List>? _photo;
  void _load() {
    final uri = widget.room.avatarMediaUri;
    _photo = uri == null || uri.scheme != 'mxc'
        ? null
        : Future.sync(() => widget.client.downloadMediaThumbnail(uri));
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_CallerAvatar old) {
    super.didUpdateWidget(old);
    if (old.client != widget.client ||
        old.room.avatarMediaUri != widget.room.avatarMediaUri) {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.room.name.trim();
    final fallback = CircleAvatar(
      radius: 26,
      child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase()),
    );
    return FutureBuilder<Uint8List>(
      key: ObjectKey(_photo),
      future: _photo,
      builder: (context, snapshot) => snapshot.hasData
          ? ClipOval(
              child: Image.memory(
                snapshot.data!,
                width: 52,
                height: 52,
                cacheWidth: 156,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback,
              ),
            )
          : fallback,
    );
  }
}

class _Elapsed extends StatefulWidget {
  const _Elapsed({super.key});
  @override
  State<_Elapsed> createState() => _ElapsedState();
}

class _ElapsedState extends State<_Elapsed> {
  late final Timer _timer;
  int _seconds = 0;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (timer) => setState(() => _seconds = timer.tick),
    );
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(
    '${(_seconds ~/ 60).toString().padLeft(2, '0')}:${(_seconds % 60).toString().padLeft(2, '0')}',
    style: Theme.of(context).textTheme.titleMedium,
  );
}

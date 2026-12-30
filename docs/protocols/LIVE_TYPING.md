# Live typing extension

Status: isolated prototype only. Android dev.94 and iOS 24.2 do not transmit
live draft text. No production composer is connected on this branch.

The synthetic two-client widget bench in test/features/chat/live_draft_test.dart
models sender opt-in, a separate receiver switch and a 350 ms throttle. It
keeps a full snapshot of at most 512 UTF-16 units for at most three seconds.
Frames bind the room, users, channel session, consent generation and sequence.

Matrix SDK 10.2.2 persists failed to-device sends and stores its last Olm
payload. The experimental adapter uses Olm only for connection descriptions.
It requires one verified contact device in a joined encrypted two-person DM.
It proposes a relay-only WebRTC data channel for the text. Setup metadata
may be queued and is rejected after 30 seconds. Draft frames never go
through Matrix sendToDevice or room messages.

Before integration, test authenticated signaling on two disposable devices,
including relay-only ICE, authorization changes, disconnects, app lifecycle,
navigation, locked chats, clearing after send, and stale frames. Confirm no
pre-existing composer contents can be disclosed when opting in. No transport
or real device qualification is implied by the synthetic fixture.

## Behavior

- Configuration belongs to the sender and selects recipients by Matrix user ID.
- Updates are encrypted separately for authorized recipient devices.
- Updates are visible only while a compose session is active.
- Empty or expired updates clear the displayed draft.
- Unsupported clients ignore the extension.

## Transport requirements

The transport must not place draft text in the persistent room event graph.
Before selecting Matrix to-device messages or an RTC data channel, prototype and
measure fan-out, device-list changes, offline queues, rate limits, and metadata
leakage. Any queued update must expire before display and must not replay when a
recipient returns online.

Each update contains:

- compose-session identifier;
- monotonically increasing sequence number;
- full text or a defined delta;
- expiry time;
- room and sender binding inside authenticated encrypted content.

The initial implementation should send at most a few updates per second and
immediately end the session when sending, navigating away, disabling the
feature, losing authorization, or blocking a recipient.

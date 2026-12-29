# Live typing extension

Status: design draft. No live draft text is transmitted in Android dev.94
or iOS 0.1.0 (24.2). No event type is registered or implemented.

After first-message recovery, test two synthetic clients before any physical
opt-in trial. Require per-recipient consent controls, recipient hiding, device
authorization, room and sender binding, monotonic updates, short expiry and
a few updates per second at most. Never replay offline drafts. Clear on send,
cancel, navigation, disable or block. Do not store drafts as room history.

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

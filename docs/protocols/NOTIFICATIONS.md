# Android alert delivery

Settings → Background notifications is off by default. Use only a trusted
existing UnifiedPush distributor with an HTTPS Matrix gateway on the same
origin. There is no default endpoint or public fallback. Select a distributor,
allow Android notifications, and check the gateway host before enabling.
Approve only a service you control or are authorized to use.

The client checks the origin's /_matrix/push/v1/notify discovery document
without forwarding the topic, registering only on a positive Matrix response.
Matrix pushers use event_id_only and a dedicated app ID. The homeserver sees
the distributor endpoint. The gateway sees routing data, timing, counts,
room and event IDs. Message text, keys and sender names are never requested.
This assumes a compliant homeserver and trustworthy gateway. An event-only
wake signal is not proof of a message, permission to decrypt, or a call.
The notification is generic and silent about content and contact identity.

A native Android service can process callbacks without a running Flutter
engine. It checks the instance and last synchronized room allowlist, excludes
muted, hidden and protected rooms, suppresses duplicates and replaces the
single generic notification. Android channels and DND apply. A valid tap
is resolved locally against the current joined account after unlock.
Changes to mute or membership on other devices require synchronization.
An app lock suppresses all alerts. Do not expect delivery while force-stopped.

Disable before changing providers. Disabling, switching profiles or logging
out unregisters locally and attempts Matrix pusher deletion. Retry failed
removal while online. Endpoint rotation disables the old local registration
and requires reconnection. No background polling, microphone wake or call
answering is implemented. There is no iOS or FCM gateway configured.

## Qualification

Use a disposable account pair. Test grant and deny, foreground suppression,
background, process death, repeated events, muted and locked rooms, read
cleanup, account switching, offline revoke and logout. Verify a tap cannot
navigate to another account. CI uses synthetic payloads only. Its emulator
fixture bypasses live distributor/server delivery and is excluded from the
release. Do not report live delivery without physical checks.

## iOS prerequisites

Enable Push Notifications for de.khonager.trace and issue a matching
distribution profile containing production aps-environment. Configure an
approved Matrix gateway with APNs authorization held only at the gateway.
The native client will also need notification permission, APNs token
registration and rotation, generic OS alerts, local tap handling and
revocation. No silent-notification guarantee or background ringing is assumed.

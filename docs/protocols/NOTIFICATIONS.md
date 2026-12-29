# Notification delivery

Planned after first-message recovery and live typing, before caller audio,
AI and P2P. As of Android dev.94 and iOS 24.2, unread counters and foreground
sync do not provide background delivery. No device push test has passed yet.

## Smallest deployment

1. Ask for notifications in context. Support decline, later enablement,
   per-account settings, room mutes, Matrix push rules, notification channels
   and OS Focus / Do Not Disturb. Use a generic "New message" by default
   even on the lock screen. Never forward plaintext, keys, draft content,
   access tokens, avatars, room names or sender names.
2. Use Matrix Dart 10.2.2 postPusher with a unique app ID per platform
   and environment, kind http and PusherData(format: 'event_id_only', url:
   approved HTTPS gateway ending /_matrix/push/v1/notify). Keep registrations
   distinct for each signed-in account. Use append where appropriate for a
   shared device. Replace rotated endpoints, reconcile via getPushers and call
   deletePusher on opt-out and before logout. Revoke the account-specific
   gateway mapping even if the homeserver is unavailable. Suppress stale taps.
3. An approved gateway must enforce the field allowlist even when a homeserver
   sends more. Event and room IDs, counts, app identifiers, timing and a push
   routing key can still be visible to this service. Keep provider credentials
   solely on the gateway. Use opaque installation and tap handles where
   feasible. Do not log payloads, identifiers or tokens. Limit abusive traffic,
   reject invalid endpoints and expire mappings. Never decrypt Matrix events
   on a server.
4. Android requires notification permission on Android 13+, notification
   channels and an approved FCM app and gateway, or a compatible UnifiedPush
   distributor and Matrix gateway. UnifiedPush requires an installed distributor.
   iOS requires the Push Notifications capability, a matching profile with
   aps-environment and APNs authorization for de.khonager.trace. Use an
   OS-presented generic alert for terminated delivery. Silent background
   fetch is best effort. Do not rely on keeping a socket alive.
5. While running, desktop clients can consume SDK onNotification and use
   the platform notification service. Suppress the active visible room and
   backfilled history. Deduplicate all paths by account, room and event,
   including reconnect. Reconcile unread markers and dismiss read notifications
   on sync. Resolve taps only after unlock and account and membership checks.
   Never take a room or URL from an unauthenticated payload as authorization.

## Release gate

Use disposable encrypted DMs on two phones. Record Android and iOS versions,
permission state, background and OS-terminated delivery latency, lock-screen
content, duplicate count, tap destination, dismissal after reading elsewhere,
offline recovery, muted and blocked senders, DND, token rotation, account switch,
opt-out and logout. Test Android Settings force-stop and iOS user force-quit
separately. Background work and delivery can be restricted until manual launch.
Verify desktop notifications while running. No claims about terminated desktop
delivery. Require explicit approval before new infrastructure, accounts,
provider credentials, billing or signing changes.

References: [Matrix push notifications](https://spec.matrix.org/latest/client-server-api/#push-notifications)
and [Push Gateway API](https://spec.matrix.org/latest/push-gateway-api/).

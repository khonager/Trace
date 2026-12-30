# Live typing in direct chats

Development feature. Off by default, with no saved grant. Each participant
opens the same joined encrypted one-to-one conversation with an empty composer.
In the three-dot menu, choose **Live typing**. Select the correct contact
device if prompted. If unverified, one person taps **Verify device** and both
compare every emoji or number in person or over a trusted call. Never send
the codes in chat. Return to **Live typing** after verification. One person selects **Wait**,
then the other selects **Connect** within 45 seconds. Wait for **Live typing ·
sharing edits** on both devices before typing. Edits can be seen and copied
even if you delete them later. **Stop** ends both sharing and receiving.
A new session always requires another opt-in.

The separate **Unsent** line is never inserted into the timeline or a search.
Press Send to send an ordinary encrypted Matrix message. Automatic media
suggestions pause while the link is open. Ordinary typing indicators are
unchanged. Navigation, leaving the foreground, sync loss, ending a session,
locking the conversation, switching accounts or losing trust end the link.
The local composer keeps its normal draft handling.

## Security boundary

Both sides require a current device list with one selected eligible verified
device for the other contact, an exact two-member joined DM and a homeserver
TURN service. Unknown sessions, unverified contacts,
blocks and missing relays fail closed. There is no public fallback.
The SDK may queue failed Olm messages. Only short-lived data-channel setup
descriptions go over verified Olm to-device signalling. They expire after
30 seconds. Devices check the originating device key, identities, room, target,
fresh session and relay-only, data-only SDP. No microphone or camera is used.

Text travels only over that live DTLS/SCTP channel. The relay can observe
connection metadata. Each snapshot is limited to 512 UTF-16 units with
control and directional override filtering, coalesced over 350 ms, and
expires within three seconds of display. The room, sender, recipient, channel
session, consent generation and increasing sequence must match. A clear
event removes the preview early. There is no persistent draft queue, receipt,
notification or automatic reconnection.

## Qualification

The two-client widget test drives the chat menus, composer, preview, send
and lifecycle using synthetic identities. Before relying on it with real
contacts, verify fresh Olm setup, TURN reachability and reconnection behavior
with two disposable verified Matrix accounts. Check both directions, send,
Stop, switch rooms, revoke a device, lock and background the app. Confirm
that only explicitly sent messages appear on other devices or after restart.

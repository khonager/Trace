# KLIPY testing only

GIPHY remains the normal default. The standalone tool is independent of
Matrix and cannot send, upload, share, read drafts or connect to a room.
Public CI runs synthetic fixtures only. No release workflow consumes these
names. Reserve TRACE_KLIPY_TEST_ANDROID_KEY and TRACE_KLIPY_TEST_IOS_KEY
for the matching non-monetized testing apps in a private QA environment.

After authorization, on a trusted private developer machine create a
permissions-0600 JSON file outside the repository containing just the
matching name and its string value via a secure local secret manager.
Never put a value in shell arguments. Use a dedicated debug device and
a private build directory. Run from a fresh disposable checkout with
network inspection, verbose logs, telemetry and artifact collection off.

    flutter run --debug -t tool/klipy_qa.dart --dart-define-from-file=/private/path/qa.json

Debug builds and generated files contain the test credential. Keep them
private and delete the disposable checkout, test installation and JSON
after testing. Never upload a debug binary or logs. The only search action
submits the literal word wave once to each category and displays direct
provider previews. Do not restart to bypass limits. Never use CI as a
search proxy.

Production use and Matrix attachments require written provider clearance
covering download, encrypted upload, homeserver storage, recipient delivery,
attribution and event reporting. No such approval is assumed here.

## Written approval before enabling attachment delivery

Ask developers@klipy.com for written authorization for an ad-free mobile
client to download original media, encrypt bytes on-device and upload
ciphertext to a Matrix homeserver. Specify federation, retention, optional
backups, removals, recipient-side decryption, offline viewing, attribution,
moderation and reporting without disclosing rooms or identities. Ask whether
one All grid may interleave independently ranked endpoint results or needs
a provider-ranked endpoint. See https://docs.klipy.com/integration-requirements.md.

The documented additional search paths are static-memes, clips and emojis.
Do not assume authorization or commercial access from their documentation.
No AI generation or clip audio is enabled. Only the GIF and sticker views
are wired in the preview. Record after authorization on a disposable device:
show attribution, neutral search, category filters, original result order,
one selection, recipient rendering and correct share reporting. Do not
record credentials, private conversations, debugging or network views.

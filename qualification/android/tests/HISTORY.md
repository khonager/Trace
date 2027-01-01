# Rust encrypted history qualification

Base Android dev111 (994f99d6). This is an isolated Linux test of Trace's Rust request handler and locked matrix-sdk 0.21.0. It does not install an APK or use a real account.

With Rust 1.101, Python in a clean virtualenv with matrix-synapse==1.167.1, ffmpeg with libopus and a C toolchain, run from qualification/android

    cargo test --locked --lib
    python tests/launch.py

The launcher starts temporary loopback-only Synapse, generates two throwaway accounts, and removes its directory on completion. The ignored integration test includes the shipping Rust source. Each synthetic phone has its own encrypted SQLite and separate generated session secrets. Room creation, trust bootstrap, attachment creation and revocation are fixture operations. The normal handler does login, room selection, key recovery, timeline, encrypted text sends, media download, close and resume. The lab supplies vault bytes instead of Android Keystore.

## Result

On the baseline a new device successfully recovered secrets but all four previous events remained locked. A manual SDK room backup download recovered them. The candidate needs only the existing recovery key once. After successful sync and room, device and backup checks, the timeline schedules a targeted SDK backup read for a missing Megolm session. One active read per session owner, 12 second deadline, three attempts per continuously visible ID per room selection. Backoff thresholds are measured from attempt start. No room key forwarding or backup replacement. Switching rooms or closing the session drops the job. Subsequent timeline reads determine actual decryption. This is foreground, visible-page recovery, not an account-wide history scan. Without an existing backup the current verification gate remains closed. Keep trusted devices and recovery material.

Linux run passed missing backup, wrong recovery key, unknown device blocked, verified new session with empty local store, both historical text directions, both sibling echoes and peer fresh messages, close/reopen with same device identity, and server logout blocking further reads and sends. This does not prove remote erasure, revocation during an in-flight download, mobile process death, or interactive device-to-device approval. No live Matrix.org login or phone test. Automatic forwarding remains outside scope.

Both originals were compared byte for byte after restore and reopen. Also checked encrypted file reference, MIME type, size, image dimensions and audio duration. SHA-256 of synthetic originals in this run

    PNG 96x96 27817 bytes cad07b938d657a148129b31997e3a600c28560d5d05e7706e1e46dea776ba9db
    Ogg Opus 250 ms 200 bytes 5c8d228df5715f8d54564080d0bbcc7b59e584dc1040d4e9de8f2783282c265d

The UI is text-only. The current media handler has a 65536-byte output cap. These fixtures cannot qualify real camera or long voice attachments, gallery, capture, rendering, or streaming.

## Independent retention experiment

The local test seals recovered timeline records, attachment bytes and metadata with XChaCha20-Poly1305 using a fresh independent random key and nonce. After dropping all clients it opens the file without SDK calls and checks exact equality and rejection of a changed byte or wrong key. Key and nonce are temporary. This is a same-process integrity test, not a portable archive.

A future optional user-controlled export must store nonces with a versioned authenticated manifest, account and room binding, event IDs, sender, timestamps, MIME, dimensions, duration, byte sizes and original file hashes. Independently authenticate bounded chunks with file identity and index, verify completeness before atomic publication, and flag unavailable originals explicitly. Never include login secrets or the session database. Keep the independent recovery key separately. Require a clean offline restore comparison before calling a copy verified. Maintain redundant user-controlled encrypted copies and periodically retest readability and format migration. Server key backup alone preserves neither event availability nor originals. No retention period is guaranteed.

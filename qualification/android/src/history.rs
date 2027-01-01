// One read at a time, scoped to the selected encrypted room. The timeline,
// never the download result, determines whether an event became readable.
use matrix_sdk::{Client, Room, RoomState, encryption::VerificationState};
use std::{collections::HashMap, time::Duration};
use tokio::{task::JoinHandle, time::Instant};

#[derive(Default)]
pub struct Repair {
    attempts: HashMap<String, (u8, Instant)>,
    active: Option<JoinHandle<()>>,
}

impl Drop for Repair {
    fn drop(&mut self) {
        if let Some(job) = self.active.take() {
            job.abort();
        }
    }
}

impl Repair {
    pub fn poll(&mut self, client: &Client, room: &Room, missing: &[String]) -> bool {
        self.attempts.retain(|id, _| missing.contains(id));
        if self.active.as_ref().is_some_and(|j| !j.is_finished()) {
            return !missing.is_empty();
        }
        let now = Instant::now();
        let mut waiting = false;
        for id in missing {
            if id.len() != 43
                || !id
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'+' || b == b'/')
            {
                continue;
            }
            let (count, next) = self.attempts.entry(id.clone()).or_insert((0, now));
            if *count >= 3 {
                continue;
            }
            if now < *next {
                waiting = true;
                continue;
            }
            *count += 1;
            *next = now + Duration::from_secs(if *count == 1 { 2 } else { 8 });
            let (c, r, key) = (client.clone(), room.clone(), id.clone());
            self.active = Some(tokio::spawn(async move {
                let _ = tokio::time::timeout(Duration::from_secs(12), async {
                    if c.encryption().backups().are_enabled().await
                        && r.latest_encryption_state()
                            .await
                            .is_ok_and(|s| s.is_encrypted())
                        && r.state() == RoomState::Joined
                        && matches!(
                            c.encryption().verification_state().get(),
                            VerificationState::Verified
                        )
                    {
                        let _ = c
                            .encryption()
                            .backups()
                            .download_room_key(r.room_id(), &key)
                            .await;
                    }
                })
                .await;
            }));
            return true;
        }
        waiting
    }
}

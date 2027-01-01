// Compile the shipping request handler directly. All setup below is test-only.
include!("../src/lib.rs");
use matrix_sdk::{
    attachment::{AttachmentConfig, AttachmentInfo, BaseAudioInfo, BaseImageInfo},
    ruma::api::client::uiaa,
};
use std::path::PathBuf;
fn origin() -> String {
    format!(
        "http://127.0.0.1:{}",
        std::env::var("TRACE_LAB_PORT")
            .unwrap()
            .parse::<u16>()
            .unwrap()
    )
}
fn pass() -> String {
    std::env::var("TRACE_LAB_PASS").unwrap()
}
fn root() -> PathBuf {
    PathBuf::from(std::env::var("TRACE_LAB_DIR").unwrap())
}
fn credentials(who: &str) -> uiaa::Password {
    uiaa::Password::new(
        uiaa::UserIdentifier::Matrix(uiaa::MatrixUserIdentifier::new(who.to_owned())),
        pass(),
    )
}
fn large() -> bool {
    std::env::var("TRACE_LAB_LARGE").as_deref() == Ok("1")
}
fn side() -> u32 {
    if large() { 800 } else { 96 }
}
fn millis() -> u64 {
    if large() { 15000 } else { 250 }
}
struct Phone {
    slot: Option<Session>,
    args: Value,
}
impl Phone {
    fn new(who: &str, label: &str) -> Self {
        let mut entropy = [0u8; 64];
        std::fs::File::open("/dev/urandom")
            .unwrap()
            .read_exact(&mut entropy)
            .unwrap();
        let args = json!({"root":root().join(label),"user":who,"server":origin(),"vault":&entropy[..32],"db":entropy[32..].iter().map(|b|format!("{b:02x}")).collect::<String>()});
        Self { slot: None, args }
    }
    fn c(&self) -> Client {
        self.slot.as_ref().unwrap().client.clone()
    }
    fn r(&self) -> Room {
        self.slot.as_ref().unwrap().room.clone().unwrap()
    }
    async fn run(&mut self, op: &str, mut v: Value) -> Result<Value> {
        v["op"] = json!(op);
        if op == "open" || op == "resume" {
            for (k, a) in self.args.as_object().unwrap() {
                v[k] = a.clone()
            }
            if op == "open" {
                v["password"] = json!(pass())
            }
        } else if op != "select" {
            v["room"] = self.args["room"].clone()
        }
        handle(&mut self.slot, v).await
    }
    async fn open(&mut self) -> Result<()> {
        self.run("open", json!({})).await?;
        self.run("rooms", json!({})).await?;
        Ok(())
    }
    async fn bootstrap(&self) -> Result<String> {
        let c = self.c();
        let enc = c.encryption();
        assert!(!enc.backups().fetch_exists_on_server().await?);
        if let Err(e) = enc.bootstrap_cross_signing(None).await {
            let Some(auth) = e.as_uiaa_response() else {
                return Err(e.into());
            };
            let mut pw = credentials(self.args["user"].as_str().unwrap());
            pw.session = auth.session.clone();
            enc.bootstrap_cross_signing(Some(uiaa::AuthData::Password(pw)))
                .await?;
        }
        let key = enc.recovery().enable().await?;
        sync(&c).await?;
        assert!(matches!(
            enc.verification_state().get(),
            VerificationState::Verified
        ));
        Ok(key)
    }
    async fn select(&mut self, id: &str) -> Result<()> {
        let rooms = self.run("rooms", json!({})).await?;
        assert!(rooms.as_array().unwrap().iter().any(|r| r["id"] == id));
        self.run("select", json!({"room":id})).await?;
        self.args["room"] = json!(id);
        Ok(())
    }
    async fn restart(&mut self) -> Result<()> {
        let prev = self.c().device_id().unwrap().to_owned();
        let id = self.args["room"].as_str().unwrap().to_owned();
        self.run("close", json!({})).await?;
        self.run("resume", json!({})).await?;
        assert!(self.c().device_id() == Some(&prev));
        self.select(&id).await
    }
    async fn post(&self, path: &str, v: Value) -> Result<Value> {
        let reply = matrix_sdk::reqwest::Client::new()
            .post(format!("{}/_matrix/client/v3/{path}", origin()))
            .bearer_auth(self.c().access_token().unwrap())
            .header("Content-Type", "application/json")
            .body(v.to_string())
            .send()
            .await?
            .error_for_status()?;
        Ok(serde_json::from_slice(&reply.bytes().await?)?)
    }
    async fn send(&mut self, body: &str) -> Result<Value> {
        let id = self.run("send", json!({"body":body})).await?;
        self.encrypted(&id).await?;
        Ok(id)
    }
    async fn encrypted(&self, id: &Value) -> Result<()> {
        let raw: Value = serde_json::from_slice(
            &matrix_sdk::reqwest::Client::new()
                .get(format!(
                    "{}/_matrix/client/v3/rooms/{}/event/{}",
                    origin(),
                    self.r().room_id(),
                    id.as_str().unwrap()
                ))
                .bearer_auth(self.c().access_token().unwrap())
                .send()
                .await?
                .error_for_status()?
                .bytes()
                .await?,
        )?;
        assert!(raw["type"] == "m.room.encrypted" && raw["content"]["body"].is_null());
        Ok(())
    }
    async fn rows(&mut self) -> Result<Value> {
        self.run("timeline", json!({})).await
    }
    async fn text(&mut self, id: &Value, body: &str) -> Result<()> {
        for _ in 0..14 {
            let rows = self.rows().await?;
            let selected: Vec<_> = rows
                .as_array()
                .unwrap()
                .iter()
                .filter(|x| x["id"] == *id)
                .collect();
            if selected.len() == 1 && selected[0]["body"] == body {
                return Ok(());
            }
            tokio::time::sleep(Duration::from_millis(400)).await;
        }
        Err("echo missing".into())
    }
    async fn upload(&self, name: &str, mime: &str) -> Result<Value> {
        let data = std::fs::read(root().join(name))?;
        let size = Some(u32::try_from(data.len())?.into());
        let info = if mime == "image/png" {
            AttachmentInfo::Image(BaseImageInfo {
                height: Some(side().into()),
                width: Some(side().into()),
                size,
                ..Default::default()
            })
        } else {
            AttachmentInfo::Voice(BaseAudioInfo {
                duration: Some(Duration::from_millis(millis())),
                size,
                ..Default::default()
            })
        };
        let sent = self
            .r()
            .send_attachment(
                name,
                &mime.parse()?,
                data,
                AttachmentConfig::new().info(info),
            )
            .await?;
        let id = json!(sent.event_id);
        self.encrypted(&id).await?;
        Ok(id)
    }
    async fn original(&mut self, id: &Value) -> Result<Value> {
        let result = self.run("media", json!({"id":id})).await;
        if !large() {
            return result;
        }
        assert!(matches!(result,Err(ref err) if err.to_string()=="fixture only"));
        let event = self
            .r()
            .event(&EventId::parse(id.as_str().unwrap())?, None)
            .await?;
        let event: Value = serde_json::from_str(event.raw().json().get())?;
        let q = MediaRequestParameters {
            source: MediaSource::Encrypted(Box::new(serde_json::from_value(
                event["content"]["file"].clone(),
            )?)),
            format: MediaFormat::File,
        };
        let data = self.c().media().get_media_content(&q, false).await?;
        assert!(data.len() > 65536 && data.len() < 2_000_000);
        Ok(json!(data))
    }
    async fn media(&mut self, id: &Value, name: &str, mime: &str) -> Result<()> {
        let data = self.original(id).await?;
        let bytes: Vec<u8> = serde_json::from_value(data)?;
        assert!(bytes == std::fs::read(root().join(name))?);
        let event = self
            .r()
            .event(&EventId::parse(id.as_str().unwrap())?, None)
            .await?;
        let v: Value = serde_json::from_str(event.raw().json().get())?;
        let info = &v["content"]["info"];
        assert!(v["content"]["file"].is_object() && v["content"]["url"].is_null());
        assert!(info["mimetype"] == mime && info["size"] == bytes.len());
        if mime == "image/png" {
            assert!(info["h"] == side() && info["w"] == side())
        } else {
            assert!(info["duration"] == millis())
        }
        Ok(())
    }
}
async fn scenario() -> Result<()> {
    let mut a = Phone::new("alpha", "phone-a");
    let mut b = Phone::new("bravo", "phone-b");
    println!("LAB clean stores and logins");
    a.open().await?;
    b.open().await?;
    let created=a.post("createRoom",json!({"name":"HistoryLab","is_direct":true,"preset":"private_chat","invite":["@bravo:localhost"],"initial_state":[{"type":"m.room.encryption","state_key":"","content":{"algorithm":"m.megolm.v1.aes-sha2"}}]})).await?;
    let id = created["room_id"].as_str().unwrap();
    sync(&b.c()).await?;
    b.post(&format!("join/{id}"), json!({})).await?;
    a.select(id).await?;
    b.select(id).await?;
    println!("LAB encrypted DM joined");
    assert!(a.run("verify", json!({"secret":"invalid"})).await.is_err());
    assert!(STAGE.with(|s| s.get()) == "backup-missing");
    assert!(
        !a.c()
            .encryption()
            .backups()
            .fetch_exists_on_server()
            .await?
    );
    println!("LAB missing backup reported without creating a replacement");
    let recovery = a.bootstrap().await?;
    let _other = b.bootstrap().await?;
    println!("LAB bootstrap verified");
    let sent = a.send("outbound").await?;
    b.text(&sent, "outbound").await?;
    a.text(&sent, "outbound").await?;
    let recv = b.send("inbound").await?;
    a.text(&recv, "inbound").await?;
    b.text(&recv, "inbound").await?;
    println!("LAB both directions and own echo passed");
    let image = a.upload("fixture.png", "image/png").await?;
    let audio = b.upload("fixture.ogg", "audio/ogg").await?;
    sync(&a.c()).await?;
    sync(&b.c()).await?;
    a.media(&audio, "fixture.ogg", "audio/ogg").await?;
    b.media(&image, "fixture.png", "image/png").await?;
    println!("LAB encrypted original attachment bytes and metadata matched");
    for p in [&a, &b] {
        let c = p.c();
        tokio::time::timeout(Duration::from_secs(30), async {
            c.encryption().backups().wait_for_steady_state().await
        })
        .await??;
    }
    println!("LAB encrypted backup steady");
    if std::env::var_os("TRACE_LAB_EMULATOR").is_some() {
        let mut f = std::fs::OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(root().join("approval"))?;
        f.write_all(recovery.as_bytes())?;
        return Ok(());
    }
    let mut sister = Phone::new("alpha", "fresh");
    sister.open().await?;
    sister.select(id).await?;
    assert!(sister.rows().await.is_err());
    assert!(
        sister
            .run("send", json!({"body":"forbidden"}))
            .await
            .is_err()
    );
    assert!(
        sister
            .run("verify", json!({"secret":"invalid"}))
            .await
            .is_err()
    );
    assert!(sister.rows().await.is_err());
    println!("LAB new device locked before trust and after wrong secret");
    sister.run("verify", json!({"secret":recovery})).await?;
    println!("LAB one trusted recovery completed");
    let rows = sister.rows().await?;
    let locked = rows
        .as_array()
        .unwrap()
        .iter()
        .filter(|x| x["type"] == "locked")
        .count();
    println!("LAB locked after first timeline {locked}");
    sister.text(&sent, "outbound").await?;
    sister.text(&recv, "inbound").await?;
    sister.media(&image, "fixture.png", "image/png").await?;
    sister.media(&audio, "fixture.ogg", "audio/ogg").await?;
    println!("LAB fresh empty store history and original bytes recovered");
    sync(&a.c()).await?;
    sync(&b.c()).await?;
    let new = b.send("new").await?;
    sister.text(&new, "new").await?;
    a.text(&new, "new").await?;
    let echo = sister.send("sibling").await?;
    a.text(&echo, "sibling").await?;
    b.text(&echo, "sibling").await?;
    let echo2 = a.send("sibling2").await?;
    sister.text(&echo2, "sibling2").await?;
    b.text(&echo2, "sibling2").await?;
    println!("LAB three-session sibling and peer fresh decrypt passed");
    sister.restart().await?;
    sister.text(&recv, "inbound").await?;
    sister.text(&echo, "sibling").await?;
    sister.media(&audio, "fixture.ogg", "audio/ogg").await?;
    sister.media(&image, "fixture.png", "image/png").await?;
    println!("LAB close and resume same session and media passed");
    // Test-only independent capsule, no Matrix session credentials or attachment keys.
    let mut originals = vec![];
    for event_id in [&image, &audio] {
        let event = sister
            .r()
            .event(&EventId::parse(event_id.as_str().unwrap())?, None)
            .await?;
        let event: Value = serde_json::from_str(event.raw().json().get())?;
        let bytes = sister.original(event_id).await?;
        originals.push(json!({"id":event_id,"info":event["content"]["info"],"bytes":bytes}));
    }
    let sample = json!({"schema":1,"room":id,"timeline":sister.rows().await?,"media":originals});
    let mut random = [0u8; 56];
    std::fs::File::open("/dev/urandom")?.read_exact(&mut random)?;
    let independent = XChaCha20Poly1305::new_from_slice(&random[..32]).unwrap();
    let nonce = XNonce::try_from(&random[32..]).unwrap();
    let sealed = independent
        .encrypt(&nonce, serde_json::to_vec(&sample)?.as_slice())
        .map_err(|_| "archive")?;
    std::fs::write(root().join("sample.sealed"), &sealed)?;
    sister.post("logout", json!({})).await?;
    assert!(sister.rows().await.is_err());
    assert!(sister.run("send", json!({"body":"revoked"})).await.is_err());
    println!("LAB revoked synthetic session blocked");
    drop((a, b, sister));
    // Only the sealed container enters the clean working directory. Key goes by pipe.
    let clean = root().join("offline");
    std::fs::create_dir(&clean)?;
    let mut container = nonce.to_vec();
    container.extend_from_slice(&sealed);
    std::fs::write(clean.join("archive"), container)?;
    let mut child = std::process::Command::new(std::env::current_exe()?)
        .args(["--ignored", "--exact", "offline_restore"])
        .current_dir(&clean)
        .env_clear()
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::null())
        .spawn()?;
    child.stdin.take().unwrap().write_all(&random[..32])?;
    assert!(child.wait()?.success());
    let restored: Value = serde_json::from_slice(&std::fs::read(clean.join("restored"))?)?;
    assert!(restored == sample);
    drop(restored);
    println!(
        "LAB fresh process restored timeline, metadata and original bytes from independent container"
    );
    let mut copy = std::fs::read(root().join("sample.sealed"))?;
    let decoded: Value = serde_json::from_slice(
        &independent
            .decrypt(&nonce, copy.as_slice())
            .map_err(|_| "restore")?,
    )?;
    assert!(sample == decoded);
    for (i, name) in ["fixture.png", "fixture.ogg"].iter().enumerate() {
        let bytes: Vec<u8> = serde_json::from_value(decoded["media"][i]["bytes"].clone())?;
        assert!(bytes == std::fs::read(root().join(name))?);
    }
    assert!(
        XChaCha20Poly1305::new_from_slice(&[0; 32])
            .unwrap()
            .decrypt(&nonce, copy.as_slice())
            .is_err()
    );
    copy[0] ^= 1;
    assert!(independent.decrypt(&nonce, copy.as_slice()).is_err());
    println!(
        "LAB independent capsule restored without SDK calls, wrong key and altered copy rejected"
    );
    Ok(())
}
#[test]
#[ignore = "use tests/launch.py to provision local fixtures"]
fn local_history() {
    let rt = tokio::runtime::Runtime::new().unwrap();
    let result = rt.block_on(scenario());
    if result.is_err() {
        println!("LAB stopped at sanitized stage {}", STAGE.with(|s| s.get()));
        panic!("fixture failed")
    }
}

#[test]
#[ignore = "only invoked with synthetic capsule over isolated stdin"]
fn offline_restore() {
    let mut key = [0u8; 32];
    std::io::stdin().read_exact(&mut key).unwrap();
    let archive = std::fs::read("archive").unwrap();
    let (nonce, body) = archive.split_at(24);
    let decoded = XChaCha20Poly1305::new_from_slice(&key)
        .unwrap()
        .decrypt(&XNonce::try_from(nonce).unwrap(), body)
        .unwrap();
    let value: Value = serde_json::from_slice(&decoded).unwrap();
    assert!(value["schema"] == 1 && value["media"].as_array().unwrap().len() == 2);
    std::fs::OpenOptions::new()
        .create_new(true)
        .mode(0o600)
        .write(true)
        .open("restored")
        .unwrap()
        .write_all(&decoded)
        .unwrap();
}

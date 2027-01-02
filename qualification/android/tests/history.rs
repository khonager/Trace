// Compile the shipping request handler directly. All setup below is test-only.
include!("../src/lib.rs");
async fn sync(c:&Client)->Result<()> {
 for _ in 0..2{c.sync_once(SyncSettings::default().timeout(Duration::from_millis(150))).await?;}
 Ok(())
}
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
        Box::pin(handle(&mut self.slot, v)).await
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
        for attempt in 0..6 {
            let rooms=self.run("rooms",json!({})).await?;
            if rooms.as_array().unwrap().iter().any(|r|r["id"]==id){break}
            if attempt==5{return Err("membership not synchronized".into())}
            tokio::time::sleep(Duration::from_millis(250)).await;
        }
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
    if std::env::var("TRACE_REAUTH_PEER").is_ok(){
        let mut peer=Phone::new("bravo","replacement-peer");
        peer.open().await?;
        let room=std::fs::read_to_string(root().join("peerroom"))?;
        peer.select(&room).await?;
        for _ in 0..100{
            let rows=peer.rows().await?;
            if let Some(row)=rows.as_array().unwrap().iter().find(|v|v["body"]=="freshagain"){
                peer.encrypted(&row["id"]).await?;
                peer.send("receivedagain").await?;
                return Ok(())
            }
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
        return Err("reauth peer timeout".into())
    }
    let (bounded,limited)=merge(vec![],(0..4100).map(|i|json!({"id":i.to_string(),"time":i})).collect(),false);
    assert!(limited && bounded.len()==4096);
    let (bounded,limited)=merge(vec![],(0..100).map(|i|json!({"id":i.to_string(),"time":i,"body":"x".repeat(32000)})).collect(),false);
    assert!(limited && bounded.len()<100 && serde_json::to_vec(&bounded)?.len()<=MAX_BYTES);
    println!("LAB room count and byte bounds passed");
    let mut a = Phone::new("alpha", "phone-a");
    let mut b = Phone::new("bravo", "phone-b");
    println!("LAB clean stores and logins");
    a.open().await?;
    if std::env::var("TRACE_BEFORE").is_ok(){
        assert!(a.run("resume",json!({"direct":true,"room":""})).await.is_err());
        assert_eq!(STAGE.with(|s|s.get()),"room-access");
        println!("LAB dev120 second resume reproduced room-access");
        return Ok(())
    }
    let mut other=a.args.clone();
    other["op"]=json!("resume");
    other["root"]=json!(root().join("other"));
    assert!(handle(&mut a.slot,other).await.is_err());
    let mut wrong=a.args.clone();
    wrong["op"]=json!("resume");
    wrong["vault"]=json!(vec![0u8;32]);
    assert!(handle(&mut a.slot,wrong).await.is_err());
    let device=a.c().device_id().unwrap().to_owned();
    a.run("resume",json!({"direct":true,"room":""})).await?;
    assert!(a.c().device_id()==Some(&device));
    assert!(a.run("select",json!({"room":"!missing:localhost"})).await.is_err());
    println!("LAB second resume retained device, wrong root/vault and nonmember blocked");
    b.open().await?;
    println!("LAB peer ready");
    let created=a.post("createRoom",json!({"name":"HistoryLab","is_direct":true,"preset":"private_chat","invite":["@bravo:localhost"],"initial_state":[{"type":"m.room.encryption","state_key":"","content":{"algorithm":"m.megolm.v1.aes-sha2"}}]})).await?;
    let id = created["room_id"].as_str().unwrap();
    std::fs::write(root().join("peerroom"),id)?;
    sync(&b.c()).await?;
    b.post(&format!("join/{id}"), json!({})).await?;
    println!("LAB join accepted");
    a.select(id).await?;
    println!("LAB creator membership synchronized");
    b.select(id).await?;
    println!("LAB encrypted DM joined");

    assert!(!a.c().encryption().backups().fetch_exists_on_server().await?);
    let sent = a.send("outbound").await?;
    b.text(&sent, "outbound").await?;
    a.text(&sent, "outbound").await?;
    let recv = b.send("inbound").await?;
    a.text(&recv, "inbound").await?;
    b.text(&recv, "inbound").await?;
    let wrong=XChaCha20Poly1305::new((&[7u8;32]).into());
    assert!(read_room(&a.c(),&a.r(),&wrong).await.is_err());
    let before=a.run("cached",json!({})).await?;
    assert!(before[0].as_array().unwrap().iter().filter(|v|v["id"]==sent).count()==1);
    let edit=b.r().send_raw("m.room.message",json!({"msgtype":"m.text","body":"* revised","m.new_content":{"msgtype":"m.text","body":"revised"},"m.relates_to":{"rel_type":"m.replace","event_id":recv}})).await?;
    b.encrypted(&json!(edit.response.event_id)).await?;
    a.text(&recv,"revised").await?;
    b.r().redact(&EventId::parse(recv.as_str().unwrap())?,None,None).await?;
    a.run("rooms",json!({})).await?;
    let after=a.run("cached",json!({})).await?;
    assert!(!after[0].as_array().unwrap().iter().any(|v|v["id"]==recv));
    println!("LAB encrypted edit, redaction, duplicate suppression and wrong key passed");
    println!("LAB no backup, encrypted wire and both directions passed");
    a.restart().await?;
    a.text(&sent,"outbound").await?;
    if std::env::var("TRACE_LAB_EMULATOR").is_ok(){
        a.post("createRoom",json!({"name":"ThirdLab","preset":"private_chat","initial_state":[{"type":"m.room.encryption","state_key":"","content":{"algorithm":"m.megolm.v1.aes-sha2"}}]})).await?;
        let second=a.post("createRoom",json!({"name":"SecondLab","preset":"private_chat","initial_state":[{"type":"m.room.encryption","state_key":"","content":{"algorithm":"m.megolm.v1.aes-sha2"}}]})).await?;
        println!("LAB uploading synthetic profile images");
        let sun=a.c().media().upload(&"image/png".parse()?,std::fs::read(root().join("sun.png"))?,None).await?.content_uri;
        let sea=a.c().media().upload(&"image/png".parse()?,std::fs::read(root().join("sea.png"))?,None).await?.content_uri;
        a.r().set_avatar_url(&sun,None).await?;
        a.c().account().set_avatar_url(Some(&sea)).await?;
        sync(&a.c()).await?;
        println!("LAB avatar state synchronized");
        assert!(a.run("cached",json!({"avatar":"room","owner":"@bravo:localhost"})).await.is_err());
        let image=a.run("cached",json!({"avatar":"room","owner":"@alpha:localhost","online":true})).await?;
        assert!(!image.as_array().unwrap().is_empty());
        assert_eq!(image,a.run("cached",json!({"avatar":"room","owner":"@alpha:localhost"})).await?);
        a.select(second["room_id"].as_str().unwrap()).await?;
        a.r().set_avatar_url(&sea,None).await?;
        sync(&a.c()).await?;
        assert_eq!(a.run("cached",json!({"avatar":"room","owner":"@alpha:localhost"})).await?,json!([]));
        let other=a.run("cached",json!({"avatar":"room","owner":"@alpha:localhost","online":true})).await?;
        assert_ne!(image,other);
        assert!(!other.as_array().unwrap().is_empty());
        a.r().set_avatar_url(&sun,None).await?;
        sync(&a.c()).await?;
        assert_eq!(a.run("cached",json!({"avatar":"room","owner":"@alpha:localhost"})).await?,json!([]));
        a.r().remove_avatar().await?;
        sync(&a.c()).await?;
        assert_eq!(a.run("cached",json!({"avatar":"room","owner":"@alpha:localhost","online":true})).await?,json!([]));
        a.r().set_avatar_url(&sea,None).await?;
        println!("LAB authenticated avatar upload, replacement, removal, cache isolation passed");
        std::fs::write(root().join("ready"),b"ok")?;
        for _ in 0..135 {
            let rows=b.rows().await?;
            if let Some(row)=rows.as_array().unwrap().iter().find(|row|row["body"]=="freshandroid"){
                b.encrypted(&row["id"]).await?;
                b.send("freshpeer").await?;
                a.select(second["room_id"].as_str().unwrap()).await?;
                for i in 0..8{
                    a.r().send(RoomMessageEventContent::text_plain(format!("grocery{i}"))).await?;
                }
                println!("LAB peer decrypted Android ciphertext and replied encrypted");
                for _ in 0..105 {
                    if root().join("away").exists(){break}
                    tokio::time::sleep(Duration::from_secs(1)).await;
                }
                if !root().join("away").exists(){return Err("navigation".into())}
                for i in 8..20{
                    a.r().send(RoomMessageEventContent::text_plain(format!("grocery{i}"))).await?;
                }
                b.send("whileaway").await?;
                std::fs::write(root().join("sent"),b"ok")?;
                return Ok(())
            }
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
        return Err("peer timeout".into())
    }
    let mut sister=Phone::new("alpha","new-a");
    sister.open().await?;
    sister.select(id).await?;
    assert!(sister.rows().await?.as_array().unwrap().iter().any(|r|r["type"]=="locked"));
    let echo=sister.send("sibling").await?;
    a.text(&echo,"sibling").await?;
    b.text(&echo,"sibling").await?;
    let reply=b.send("peer").await?;
    sister.text(&reply,"peer").await?;
    sister.restart().await?;
    sister.text(&reply,"peer").await?;
    println!("LAB existing encrypted room locked history, new session, sibling, restart passed");
    sister.post("logout",json!({})).await?;
    assert!(sister.rows().await.is_err());
    assert!(sister.run("send",json!({"body":"revoked"})).await.is_err());
    println!("LAB revoked synthetic session blocked");
    Ok(())
}
#[test]
#[ignore = "use tests/launch.py to provision local fixtures"]
fn local_history() {
    let rt = tokio::runtime::Runtime::new().unwrap();
    let result = rt.block_on(Box::pin(scenario()));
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

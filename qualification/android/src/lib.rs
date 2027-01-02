#![recursion_limit = "256"]
fn persist(c:&Client,server:&str,dir:&std::path::Path,cipher:&XChaCha20Poly1305,identity:&str)->Result<()>{
 let file=dir.join("auth.v1");
 let data=serde_json::to_vec(&(server,c.user_id().ok_or("identity")?,saved(&c)?,identity))?;
 let mut nonce=[0u8;24];std::fs::File::open("/dev/urandom")?.read_exact(&mut nonce)?;
 let blob=cipher.encrypt(&XNonce::from(nonce),data.as_slice()).map_err(|_|"seal")?;
 let tmp=dir.join(format!("auth-{:x}.tmp",u64::from_le_bytes(nonce[..8].try_into()?)));
 let mut out=std::fs::OpenOptions::new().create_new(true).write(true).mode(0o600).open(&tmp)?;
 out.write_all(&nonce)?;out.write_all(&blob)?;out.sync_all()?;
 std::fs::rename(tmp,file)?;
 std::fs::File::open(&dir)?.sync_all()?;
 Ok(())
 }

fn install(c:&Client,server:String,dir:std::path::PathBuf,cipher:XChaCha20Poly1305,identity:String)->Result<()>{
 c.set_session_callbacks(Box::new(|client|client.session_tokens().ok_or("no session".into())),Box::new(move|client|persist(&client,&server,&dir,&cipher,&identity).map_err(|_|"secure storage failed".into())))?;
 Ok(())
}
use matrix_sdk::{authentication::{AuthSession,oauth::{OAuthSession,registration::ClientMetadata}},ruma::serde::Raw,reqwest::Url};
const API:&str="https://matrix-client.matrix.org";
// Native OAuth private-use scheme: reverse-DNS of the registered client URI, no authority.
const CALLBACK:&str="com.github.khonager.trace:/login";
static PENDING:Mutex<Option<(Client,String,std::time::Instant,std::path::PathBuf)>>=Mutex::new(None);
fn callback(raw:&str,state:&str)->Result<Url>{
 stage("return-route");
 if raw.split('?').next()!=Some(CALLBACK)||raw.len()>8192||raw.chars().any(char::is_control){return Err("callback".into())}
 let mut u=Url::parse(raw)?;
 // MAS appends an empty fragment to prevent browser fragment inheritance.
 // Never consume data from a fragment or accept non-empty fragments.
 if u.fragment().is_some_and(|v|!v.is_empty()){return Err("fragment".into())}
 u.set_fragment(None);
 let values=|key:&str|u.query_pairs().filter(|(k,_)|k==key).map(|(_,v)|v.into_owned()).collect::<Vec<_>>();
 stage("return-state");
 if state.is_empty()||values("state")!=[state]{return Err("state".into())}
 stage("return-issuer");
 let iss=values("iss");
 if !iss.is_empty()&&iss!=["https://account.matrix.org/"]{return Err("issuer".into())}
 stage("return-provider");
 if !values("error").is_empty(){return Err("provider".into())}
 stage("return-code");
 let code=values("code");
 if code.len()!=1||code[0].trim().is_empty(){return Err("code".into())}
 Ok(u)
}
fn saved(c:&Client)->Result<Value>{
 if let Some(o)=c.oauth().full_session(){Ok(json!({"oauth":o}))}else{Ok(serde_json::to_value(c.matrix_auth().session().ok_or("auth")?)?)}
}
use chacha20poly1305::{XChaCha20Poly1305,XNonce,aead::{Aead,KeyInit}};
use std::{io::{Read,Write},os::unix::fs::OpenOptionsExt};
use matrix_sdk::{authentication::matrix::MatrixSession,Client,Room,config::SyncSettings,encryption::{EncryptionSettings,VerificationState},media::{MediaFormat,MediaRequestParameters},ruma::{RoomId,EventId,events::room::{message::RoomMessageEventContent,MediaSource}}};
use serde_json::{Value,json};
use std::{ffi::{c_char,CStr,CString},sync::{Mutex,OnceLock},time::Duration};
type Result<T> = std::result::Result<T,Box<dyn std::error::Error>>;
struct Session { root:std::path::PathBuf,client:Client,room:Option<Room>,offline:bool,cipher:XChaCha20Poly1305 }
const DENIED:&[u8]=b"trace.session.denied";
const LAST:&[u8]=b"trace.last-room.v1";
fn transient(reason:&str)->bool{matches!(reason,"sync-network"|"sync-timeout"|"sync-server"|"sync-rate")}
async fn owner_check(c:&Client)->Result<()> {
 stage("sync-timeout");
 let owner=tokio::time::timeout(Duration::from_secs(5),c.whoami()).await?
 .map_err(|e|{let err=matrix_sdk::Error::from(e);stage(sync_failure(&err));err})?;
 stage("identity");
 if Some(owner.user_id.as_ref())!=c.user_id()||owner.device_id.as_deref()!=c.device_id(){return Err("mismatch".into())}
 Ok(())
}
async fn deny(c:&Client)->Result<()>{
 c.state_store().set_custom_value(DENIED,vec![1]).await?;
 c.state_store().set_custom_value(LAST,vec![]).await?;
 Ok(())
}
fn scope(c:&Client,r:&Room)->String{format!("trace.last.v1|{}|{:?}|{:?}|{}",c.homeserver(),c.user_id(),c.device_id(),r.room_id())}
fn now()->u64{std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs()}
// Each saved conversation is sealed separately inside the SDK state store.
// No access token, attachment key, provider URL or media bytes enter this record.
const MAX_BYTES:usize=2*1024*1024;
const MAX_ROWS:usize=4096;
fn room_key(r:&Room)->Vec<u8>{format!("trace.timeline.v2/{}",r.room_id()).into_bytes()}
fn event(v:&Value,decrypted:bool)->Option<Value>{
 let id=v["event_id"].as_str()?;
 let time=v["origin_server_ts"].as_u64()?;
 let sender=v["sender"].as_str()?;
 let content=&v["content"];
 if v["unsigned"]["redacted_because"].is_object(){
 return Some(json!({"id":id,"time":time,"removed":true}))
 }
 if v["type"]=="m.room.redaction" && !decrypted{
 let target=content["redacts"].as_str().or_else(||v["redacts"].as_str())?;
 return Some(json!({"id":target,"time":time,"removed":true}))
 }
 if v["type"]=="m.room.encrypted"{
 return Some(json!({"id":id,"time":time,"sender":sender,"type":"locked","body":"Message unavailable"}))
 }
 if !decrypted||v["type"]!="m.room.message"{return None}
 let rel=&content["m.relates_to"];
 if rel["rel_type"]=="m.replace"{
 let new=&content["m.new_content"];
 if new["msgtype"]!="m.text"{return None}
 return Some(json!({"id":id,"time":time,"sender":sender,"edit":rel["event_id"].as_str()?,"body":new["body"].as_str()?}))
 }
 Some(json!({"id":id,"sender":sender,"time":time,"body":content["body"].as_str()?,"type":content["msgtype"],"mime":content["info"]["mimetype"].as_str()}))
}
fn merge(old:Vec<Value>,updates:Vec<Value>,mut limited:bool)->(Vec<Value>,bool){
 let mut map=std::collections::BTreeMap::<String,Value>::new();
 for row in old.into_iter().chain(updates){
 let Some(id)=row["id"].as_str() else{continue};
 if let Some(prev)=map.get(id){
 if prev["removed"]==true || row["type"]=="locked"{continue}
 }
 map.insert(id.to_owned(),row);
 }
 let mut rows:Vec<_>=map.into_values().collect();
 rows.sort_by_key(|row|row["time"].as_u64().unwrap_or_default());
 let mut size=0;
 let mut keep=0;
 for row in rows.iter().rev().take(MAX_ROWS){
 size+=serde_json::to_vec(row).map_or(MAX_BYTES,|v|v.len()+1);
 if size>MAX_BYTES{break}
 keep+=1;
 }
 if keep<rows.len(){limited=true;rows.drain(..rows.len()-keep);}
 (rows,limited)
}
fn visible(rows:&[Value])->Vec<Value>{
 let mut result=vec![];
 let mut index=std::collections::HashMap::new();
 for row in rows{
 if row["removed"]==true||row["edit"].is_string(){continue}
 index.insert(row["id"].as_str().unwrap_or_default(),result.len());
 result.push(row.clone());
 }
 for row in rows{
 if let Some(i)=row["edit"].as_str().and_then(|id|index.get(id)){
 let original=&mut result[*i];
 if original["type"]=="m.text"&&original["sender"]==row["sender"]&&original["time"].as_u64()<=row["time"].as_u64(){
 original["body"]=row["body"].clone();
 }
 }
 }
 result
}
async fn read_room(c:&Client,r:&Room,cipher:&XChaCha20Poly1305)->Result<(Vec<Value>,bool)>{
 let Some(data)=c.state_store().get_custom_value(&room_key(r)).await? else{
 // Keep the previous build's last conversation readable on upgrade.
 let legacy=cached(c,r,cipher).await.ok().and_then(|v|v.as_array().cloned()).unwrap_or_default();
 return Ok((legacy,false))
 };
 if !(40..=MAX_BYTES+8192).contains(&data.len()){return Err("size".into())}
 let bytes=cipher.decrypt(XNonce::from_slice(&data[..24]),&data[24..]).map_err(|_|"seal")?;
 let (binding,_saved_at,rows,limited):(String,u64,Vec<Value>,bool)=serde_json::from_slice(&bytes)?;
 if binding!=format!("timeline:{}",scope(c,r)){return Err("scope".into())}
 Ok((rows,limited))
}
async fn save_room(c:&Client,r:&Room,cipher:&XChaCha20Poly1305,updates:Vec<Value>)->Result<(Vec<Value>,bool)>{
 let (old,limited)=read_room(c,r,cipher).await?;
 if !old.is_empty()&&updates.iter().all(|ev|old.iter().rev().any(|o|o==ev)){
 return Ok((visible(&old),limited))
 }
 let (rows,limited)=merge(old,updates,limited);
 let mut nonce=[0u8;24];std::fs::File::open("/dev/urandom")?.read_exact(&mut nonce)?;
 let plain=serde_json::to_vec(&(format!("timeline:{}",scope(c,r)),now(),&rows,limited))?;
 let mut sealed=nonce.to_vec();
 sealed.extend(cipher.encrypt(&XNonce::from(nonce),plain.as_slice()).map_err(|_|"seal")?);
 c.state_store().set_custom_value(&room_key(r),sealed).await?;
 Ok((visible(&rows),limited))
}
// Bounded direct-mapped sealed thumbnail cache. No URL comes from Flutter.
async fn avatar(c:&Client,cipher:&XChaCha20Poly1305,room:Option<&Room>,online:bool)->Result<Value>{
 use std::hash::{Hash,Hasher,DefaultHasher};
 let uri=match room{
  Some(r)=>r.avatar_url().map(|u|u.to_owned()),
  None if online=>c.account().get_avatar_url().await?,
  None=>c.account().get_cached_avatar_url().await?,
 };
 let Some(uri)=uri.filter(|u|u.is_valid()) else{return Ok(json!([]))};
 let owner=match room{Some(r)=>scope(c,r),None=>format!("self|{}|{:?}|{:?}",c.homeserver(),c.user_id(),c.device_id())};
 let mut hash=DefaultHasher::new();owner.hash(&mut hash);
 let key=format!("trace.avatar.v1/{}",hash.finish()%128).into_bytes();
 let binding=format!("avatar:v1|{owner}|{uri}").into_bytes();
 let mut bytes=None;
 if let Some(blob)=c.state_store().get_custom_value(&key).await?{
  if (25..=135168).contains(&blob.len()){
   if let Ok(data)=cipher.decrypt(XNonce::from_slice(&blob[..24]),&blob[24..]){
    bytes=data.strip_prefix(binding.as_slice()).and_then(|b|b.strip_prefix(&[0u8])).map(|b|b.to_vec());
   }
  }
 }
 let missing=bytes.is_none();
 let data=match bytes{
  Some(data)=>data,
  None if !online=>return Ok(json!([])),
  None=>{
   let q=MediaRequestParameters{source:MediaSource::Plain(uri.clone()),format:MediaFormat::Thumbnail(matrix_sdk::media::MediaThumbnailSettings::new(96u32.into(),96u32.into()))};
   c.media().get_media_content(&q,false).await?
  }
 };
 if data.is_empty()||data.len()>131072||binding.len()>4000{return Ok(json!([]))}
 if let Some(r)=room{
  if room_denied(c,r).await?||r.state()!=matrix_sdk::RoomState::Joined||!r.encryption_state().is_encrypted()||r.avatar_url().as_deref()!=Some(uri.as_ref()){return Err("membership".into())}
 }else if c.account().get_cached_avatar_url().await?.as_deref()!=Some(uri.as_ref()){return Ok(json!([]))}
 if missing{
  let mut plain=binding;plain.push(0);plain.extend_from_slice(&data);
  let mut nonce=[0u8;24];std::fs::File::open("/dev/urandom")?.read_exact(&mut nonce)?;
  let mut sealed=nonce.to_vec();
  sealed.extend(cipher.encrypt(&XNonce::from(nonce),plain.as_slice()).map_err(|_|"seal")?);
  c.state_store().set_custom_value(&key,sealed).await?;
 }
 Ok(json!(data))
}
async fn apply_updates(c:&Client,cipher:&XChaCha20Poly1305,response:matrix_sdk::sync::SyncResponse)->Result<()>{
 for (id,update) in response.rooms.joined{
 if update.timeline.events.is_empty(){continue}
 let Some(r)=c.get_room(&id) else{continue};
 if r.state()!=matrix_sdk::RoomState::Joined||!r.encryption_state().is_encrypted(){continue}
 if c.state_store().get_custom_value(&room_key(&r)).await?.is_none(){continue}
 let changes=update.timeline.events.iter().filter_map(|e|{
 let v=serde_json::from_str::<Value>(e.raw().json().get()).ok()?;
 event(&v,e.encryption_info().is_some())
 }).collect::<Vec<_>>();
 if !changes.is_empty(){save_room(c,&r,cipher,changes).await?;}
 }
 Ok(())
}
async fn cached(c:&Client,r:&Room,cipher:&XChaCha20Poly1305)->Result<Value>{
 let data=c.state_store().get_custom_value(LAST).await?.ok_or("empty")?;
 if !(40..=262184).contains(&data.len()){return Err("size".into())}
 let bytes=cipher.decrypt(XNonce::from_slice(&data[..24]),&data[24..]).map_err(|_|"seal")?;
 let (binding,at,rows):(String,u64,Vec<Value>)=serde_json::from_slice(&bytes)?;
 if binding!=scope(c,r)||now().checked_sub(at).is_none_or(|age|age>86400){return Err("scope".into())}
 Ok(Value::Array(rows))
}
// Read-only clones share the authenticated SDK state, never the network command lock.
type Reader=std::sync::Arc<(Client,XChaCha20Poly1305)>;
static READER:Mutex<Option<Reader>>=Mutex::new(None);
static SESSION:Mutex<Option<Session>>=Mutex::new(None);
static RT:OnceLock<tokio::runtime::Runtime>=OnceLock::new();
thread_local! {static DETAIL:std::cell::Cell<&'static str>=const{std::cell::Cell::new("session")};}
fn rejected(label:&'static str)->&'static str{DETAIL.with(|v|v.set(label));"sync-auth"}
fn refresh_failure(err:&matrix_sdk::RefreshTokenError)->&'static str{
 use matrix_sdk::{RefreshTokenError as R,authentication::oauth::OAuthError as O};
 use oauth2::{RequestTokenError as T,basic::BasicErrorResponseType as B};
 match err{
 R::RefreshTokenRequired=>return rejected("no-refresh-token"),
 R::MatrixAuth(h)=>{
 if let Some(api)=h.as_client_api_error(){
 return match api.status_code.as_u16(){401=>rejected("refresh-401"),403=>rejected("refresh-403"),429=>"sync-rate",500..=599=>"sync-server",_=>"sync-refresh"}
 }
 },
 R::OAuth(o)=>match o.as_ref(){
 O::SessionMismatch=>return "identity",
 O::RefreshToken(T::ServerResponse(response))=>return match response.error(){
 B::InvalidGrant=>rejected("oauth-invalid-grant"),
 B::Extension(code) if matches!(code.as_str(),"temporarily_unavailable"|"server_error")=>"sync-server",
 _=>"sync-refresh"
 },
 O::RefreshToken(T::Request(_))=>return "sync-network",
 O::RefreshToken(T::Parse(..))=>return "sync-server",
 _=>{}
 },
 _=>{}
 }
 let mut cause=std::error::Error::source(err);
 while let Some(source)=cause{
 if let Some(e)=source.downcast_ref::<matrix_sdk::reqwest::Error>(){
 if e.is_timeout()||e.is_connect(){return "sync-network"}
 if e.status().is_some_and(|s|s.is_server_error()){return "sync-server"}
 }
 cause=source.source();
 }
 "sync-refresh"
}
fn sync_failure(e:&matrix_sdk::Error)->&'static str{
 use matrix_sdk::{Error as E,HttpError as H};
 if let Some(api)=e.as_client_api_error(){
 return match api.status_code.as_u16(){401=>rejected("api-401"),403=>"sync-scope",429=>"sync-rate",500..=599=>"sync-server",_=>"sync-http"}
 }
 match e{
 E::Http(h)=>match h.as_ref(){
 H::RefreshToken(err)=>refresh_failure(err),
 H::Reqwest(err) if err.is_timeout()=>"sync-timeout",
 H::Reqwest(_)=>"sync-network",
 H::Api(_)=>"sync-response",
 _=>"sync-http"},
 E::AuthenticationRequired=>rejected("sdk-auth-required"),
 E::StateStore(_)|E::Io(_)|E::EventCacheStore(_)=>"sync-store",
 E::CryptoStoreError(_)|E::NoOlmMachine|E::BadCryptoStoreState|E::OlmError(_)|E::MegolmError(_)=>"sync-crypto",
 E::SerdeJson(_)=>"sync-response",
 _=>"sync-process"}
}
// Only a denial from an account-wide request can invalidate the whole reader.
fn room_failure(e:&matrix_sdk::Error)->&'static str{
 match sync_failure(e){
 "sync-scope"=>"room-access",
 other=>other
 }
}
fn room_denied_key(r:&Room)->Vec<u8>{format!("trace.denied.room.v1/{}",r.room_id()).into_bytes()}
async fn room_denied(c:&Client,r:&Room)->Result<bool>{
 Ok(c.state_store().get_custom_value(&room_denied_key(r)).await?.is_some_and(|v|!v.is_empty()))
}
async fn history(c:&Client,r:&Room)->Result<matrix_sdk::room::Messages>{
 stage("sync-network");
 match r.messages(matrix_sdk::room::MessagesOptions::backward()).await{
 Ok(page)=>{
 stage("sync-store");
 if room_denied(c,r).await?{c.state_store().set_custom_value(&room_denied_key(r),vec![]).await?;}
 Ok(page)
 },
 Err(e)=>{
 let reason=room_failure(&e);
 if reason=="room-access"{
 // Preserve sealed history, but require a successful read before exposing it again.
 stage("sync-store");
 c.state_store().set_custom_value(&room_denied_key(r),vec![1]).await?;
 }
 stage(reason);Err(e.into())
 }
 }
}
async fn sync_saved(c:&Client,cipher:&XChaCha20Poly1305)->Result<()>{
 for _ in 0..2{ stage("sync-network");let response=c.sync_once(SyncSettings::default().timeout(Duration::from_millis(150))).await.map_err(|e|{stage(sync_failure(&e));e})?;stage("sync-store");apply_updates(c,cipher,response).await?; }
 Ok(())
}
thread_local! {static STAGE:std::cell::Cell<&'static str>=const{std::cell::Cell::new("native")};}
fn stage(name:&'static str){STAGE.with(|s|s.set(name))}
async fn handle(slot:&mut Option<Session>,req:Value)->Result<Value>{
 let op=req["op"].as_str().ok_or("operation")?;
 if op=="cancel"{PENDING.lock().unwrap().take();return Ok(json!(true))}
 if op=="close"{PENDING.lock().unwrap().take();slot.take();return Ok(json!(true))}
 if matches!(op,"binding"|"open"|"resume"|"begin"|"finish"){
 stage("storage");
 if slot.is_some() && op!="resume"{return Err("active".into())}
 stage("storage");let root=std::path::PathBuf::from(req["root"].as_str().ok_or("storage")?);
 if !root.is_absolute(){return Err("storage".into())}
 let dir=root.join("trace-rust-v3");
 let file=dir.join("auth.v1");
 let key:[u8;32]=serde_json::from_value(req["vault"].clone())?;
 let cipher=XChaCha20Poly1305::new((&key).into());
 let db=req["db"].as_str().filter(|v|v.len()>=40).ok_or("locked")?;
 let (server,restore)=if op=="resume"||op=="binding"{
 for path in ["matrix-sdk-state.sqlite3","matrix-sdk-crypto.sqlite3","auth.v1"]{
 let meta=dir.join(path).symlink_metadata()?;
 if !meta.is_file() || meta.len()<40{return Err("missing".into())}
 }
 let bytes=std::fs::read(&file)?;
 let nonce:[u8;24]=bytes[..24].try_into()?;
 let data=cipher.decrypt(&XNonce::from(nonce),&bytes[24..]).map_err(|_|"locked")?;
 let (origin,account,raw,identity):(String,String,Value,String)=serde_json::from_slice(&data)?;
 let sess=if let Some(o)=raw.get("oauth"){
 if origin!=API{return Err("origin".into())}
 AuthSession::OAuth(Box::new(serde_json::from_value::<OAuthSession>(o.clone())?))
 }else{AuthSession::Matrix(serde_json::from_value::<MatrixSession>(raw)?)};
 stage("identity");
 if sess.meta().user_id.as_str()!=account{return Err("identity".into())}
 if let Some(active)=slot.as_ref(){
 stage("profile");
 if active.root!=root || active.client.user_id()!=Some(sess.meta().user_id.as_ref())
 || active.client.device_id()!=Some(sess.meta().device_id.as_ref())
 || active.client.homeserver()!=Url::parse(&origin)?
 || active.client.encryption().ed25519_key().await.as_ref()!=Some(&identity)
 || active.cipher.decrypt(&XNonce::from(nonce),&bytes[24..]).is_err(){
 return Err("profile".into())
 }
 // Reopen the same authenticated store using the normal database, owner and denial gates.
 slot.take();
 }
 if op=="binding"{return Ok(json!([origin,account]))}
 (origin,Some((sess,identity)))
 }else{
 if dir.join("auth.v1").exists(){return Err("exists".into())}
 std::fs::create_dir_all(&dir)?;
 (req["server"].as_str().ok_or("server")?.to_owned(),None)
 };
 let url=matrix_sdk::reqwest::Url::parse(&server)?;
 if url.scheme()!="https" && !(cfg!(all(debug_assertions,target_os="linux")) && url.scheme()=="http" && url.host_str()==Some("127.0.0.1")){return Err("https".into())}
 if url.path()!="/"||url.query().is_some()||url.fragment().is_some()||!url.username().is_empty()||url.password().is_some(){return Err("origin".into())}
 let c=if op=="finish"{
 stage("return-session");let (client,state,start,path)=PENDING.lock().unwrap().take().ok_or("expired")?;
 if server!=API||path!=dir{return Err("binding".into())}
 stage("return-expired");if start.elapsed().as_secs()>300{return Err("expired".into())}
 let u=callback(req["callback"].as_str().ok_or("callback")?,&state)?;
 stage("exchange");client.oauth().finish_login(u.into()).await?;
 client
 }else{
 PENDING.lock().unwrap().take();
 stage("client");let c=Client::builder().handle_refresh_tokens().homeserver_url(&server)
 .with_room_key_recipient_strategy(matrix_sdk_crypto::CollectStrategy::ErrorOnVerifiedUserProblem).sqlite_store(&dir,Some(db))
 .with_encryption_settings(EncryptionSettings{auto_enable_cross_signing:false,auto_enable_backups:false,..Default::default()}).build().await?;
 if let Some((session,identity))=restore{
 let expected=session.meta().clone();
 c.restore_session(session).await?;
 stage("identity");
 if c.user_id()!=Some(expected.user_id.as_ref())||c.device_id()!=Some(expected.device_id.as_ref()){return Err("identity".into())}
 if c.encryption().ed25519_key().await.as_ref()!=Some(&identity){return Err("identity".into())}
 }else{
 if op=="begin"{
 if server!=API{return Err("origin".into())}
 stage("discovery");let issuer=c.oauth().server_metadata().await?;stage("issuer");if issuer.registration_endpoint.as_ref().map(|url|url.origin().ascii_serialization()).as_deref()!=Some("https://account.matrix.org")||issuer.issuer.as_str()!="https://account.matrix.org/"||issuer.authorization_endpoint.origin().ascii_serialization()!="https://account.matrix.org"||issuer.token_endpoint.origin().ascii_serialization()!="https://account.matrix.org"{return Err("issuer".into())}
 stage("registration");let meta:Raw<ClientMetadata>=serde_json::from_value(json!({"application_type":"native","client_name":"Trace","client_uri":"https://github.com/khonager/Trace","redirect_uris":[CALLBACK],"grant_types":["authorization_code","refresh_token"],"response_types":["code"],"token_endpoint_auth_method":"none"}))?;
 let a=c.oauth().login(Url::parse(CALLBACK)?,None,Some(meta.into()),None).build().await?;
 stage("authorize");if a.url.origin().ascii_serialization()!="https://account.matrix.org"||!a.url.query_pairs().any(|(k,v)|k=="code_challenge_method"&&v=="S256"){return Err("issuer".into())}
 let url=a.url.to_string();
 *PENDING.lock().unwrap()=Some((c,a.state.secret().to_owned(),std::time::Instant::now(),dir));
 return Ok(json!(url))
 }
 stage("password");if server==API{return Err("Matrix.org requires browser sign-in".into())}c.matrix_auth().login_username(req["user"].as_str().ok_or("user")?,req["password"].as_str().ok_or("password")?).send().await?;
 }
 c};
 stage("identity");let identity=c.encryption().ed25519_key().await.ok_or("identity")?;
 // Install token persistence before any refresh on an existing session.
 if op=="resume" && c.session_tokens().is_some_and(|t|t.refresh_token.is_some()){install(&c,server.clone(),dir.clone(),cipher.clone(),identity.clone())?;}
 let blocked=c.state_store().get_custom_value(DENIED).await?.is_some_and(|v|!v.is_empty());
 let mut offline=false;
 if let Err(e)=owner_check(&c).await{
 let reason=STAGE.with(|s|s.get());
 if matches!(reason,"identity"|"sync-auth"|"sync-scope"){deny(&c).await?;}
 if op!="resume"||!transient(reason)||blocked{
 if blocked && transient(reason){stage("recheck");}
 return Err(e)
 }
 offline=true;
 }else if blocked{c.state_store().set_custom_value(DENIED,vec![]).await?;}
 // Save the validated session before loading rooms. Encryption verification and
 // backup verification applies only to explicit history recovery and media.
 if op=="open"||op=="finish"{
 if let Some(expected)=req.get("expected"){
 stage("different");
 if expected[0]!=server||expected[1]!=c.user_id().ok_or("identity")?.as_str(){return Err("different".into())}
 }
 stage("save");persist(&c,&server,&dir,&cipher,&identity)?;
 }
 if op!="resume" && c.session_tokens().is_some_and(|t|t.refresh_token.is_some()){stage("save");install(&c,server.clone(),dir.clone(),cipher.clone(),identity.clone())?;}
 let id=c.user_id().ok_or("identity")?.to_string();
 *slot=Some(Session{root,client:c,room:None,offline,cipher});
 return Ok(json!(id))
 }
 let Session{client:c,room,offline,cipher,..}=slot.as_mut().ok_or("closed")?;
 if op=="local"{
 let mut list=vec![];
 for r in c.joined_rooms(){
 if r.encryption_state().is_encrypted(){
 list.push(json!({"id":r.room_id(),"name":r.display_name().await.map(|v|v.to_string()).unwrap_or_else(|_|"Chat".to_owned())}));
 }}
 return Ok(json!([list,*offline]))
 }
 if op=="cached"{
 if req.get("avatar").is_some() && req["owner"].as_str()!=Some(c.user_id().ok_or("identity")?.as_str()){return Err("identity".into())}
 if req["avatar"]=="self"{return Box::pin(avatar(c,cipher,None,req["online"]==true)).await}
 stage("room-access");
 let id=RoomId::parse(req["room"].as_str().ok_or("room")?)?;
 let r=c.get_room(&id).ok_or("membership")?;
 if r.state()!=matrix_sdk::RoomState::Joined||!r.encryption_state().is_encrypted()||room_denied(c,&r).await?{return Err("membership".into())}
 stage("sync-store");
 if req["avatar"]=="room"{return Box::pin(avatar(c,cipher,Some(&r),req["online"]==true)).await}
 // The SDK persists sync chunks. Room::messages pages are not inserted
 // into that cache, so merge the separately sealed pages for this room.
 let mut changes=vec![];
 if let Some(cache)=c.event_cache(){
 if let Ok((view,_guard))=cache.room(r.room_id()).await{
 if let Ok(events)=view.events().await{
 for e in events.iter().rev().take(MAX_ROWS){
 if let Ok(v)=serde_json::from_str::<Value>(e.raw().json().get()){
 if let Some(row)=event(&v,e.encryption_info().is_some()){changes.push(row)}
 }
 }
 }
 }
 }
 let (saved,limited)=read_room(c,&r,cipher).await?;
 let (merged,limited)=merge(saved,changes,limited);
 if r.state()!=matrix_sdk::RoomState::Joined||!r.encryption_state().is_encrypted()||room_denied(c,&r).await?{stage("room-access");return Err("membership".into())}
 let mut displayed=visible(&merged);
 // Preview uses the same membership, denial, account, edit and redaction checks.
 if req["preview"]==true{
   return Ok(json!([displayed.pop().into_iter().collect::<Vec<_>>(),limited]))
 }
 return Ok(json!([displayed,limited]))
 }
 if *offline{owner_check(c).await?;*offline=false;}
 
 if op=="rooms"{
 stage("sync-init");c.encryption().wait_for_e2ee_initialization_tasks().await;
 // Use one classic sync. The SDK reuses its stored cursor on refresh.
 stage("sync-process");
 let filter=matrix_sdk::ruma::api::client::sync::sync_events::v3::Filter::FilterDefinition(serde_json::from_value(json!({"room":{"timeline":{"limit":10}}}))?);
 stage("sync");
 for attempt in 0..2{
 let settings=SyncSettings::default().filter(filter.clone()).timeout(Duration::ZERO);
 match c.sync_once(settings).await{
 Ok(response)=>{stage("sync-store");apply_updates(c,cipher,response).await?;break},
 Err(e)=>{
 let reason=sync_failure(&e);
 if attempt==0 && matches!(reason,"sync-network"|"sync-server"|"sync-timeout"){
 tokio::time::sleep(Duration::from_millis(700)).await;
 continue
 }
 stage(reason);return Err(e.into())
 }
 }
 }
 stage("rooms");
 let mut list=vec![];
 for r in c.joined_rooms(){
 if r.encryption_state().is_encrypted(){
 list.push(json!({"id":r.room_id(),"name":r.display_name().await.map(|name|name.to_string()).unwrap_or_else(|_|"Encrypted chat".to_owned())}));
 }}
 return Ok(json!(list))
 }
 if op=="select"{
 stage("room-access");
 let id=RoomId::parse(req["room"].as_str().ok_or("room")?)?;
 let r=c.joined_rooms().into_iter().find(|r|r.room_id()==id).ok_or("membership")?;
 if !r.latest_encryption_state().await.map_err(|e|{stage(room_failure(&e));e})?.is_encrypted(){return Err("encryption".into())}
 *room=Some(r);return Ok(json!(true))
 }
 // Resolve against this client's in-memory room registry on every request.
 // Never let another navigation change the target of an in-flight command.
 stage("room-access");
 let current;
 let r=if req["direct"]==true {
 let id=RoomId::parse(req["room"].as_str().ok_or("room")?)?;
 current=c.get_room(&id).ok_or("membership")?;
 &current
 }else{room.as_ref().ok_or("room")?};
 if r.room_id().as_str()!=req["room"].as_str().ok_or("room")? || r.state()!=matrix_sdk::RoomState::Joined{return Err("membership".into())}
 let recovery=matches!(op,"verify"|"restore");
 if recovery {
 stage("backup-check");
 if !c.encryption().backups().fetch_exists_on_server().await?{stage("backup-missing");return Err("missing".into())}
 stage("verify");
 c.encryption().recovery().recover(req["secret"].as_str().ok_or("secret")?).await?;
 }
 stage("sync-network");
 if op=="timeline"{tokio::time::timeout(Duration::from_secs(15),sync_saved(c,cipher)).await??;}else{sync_saved(c,cipher).await?;}
 stage("room-access");
 if r.state()!=matrix_sdk::RoomState::Joined || !r.latest_encryption_state().await.map_err(|e|{stage(room_failure(&e));e})?.is_encrypted(){return Err("membership".into())}
 // Recovery authorizes historical key import. Fresh Olm/Megolm exchange
 // uses the SDK's recipient policy independently of backup availability.
 if recovery || op=="media" {
 stage("locked");
 if !matches!(c.encryption().verification_state().get(),VerificationState::Verified)||!c.encryption().backups().are_enabled().await{return Err("locked".into())}
 if op=="restore"{c.encryption().backups().download_room_keys_for_room(r.room_id()).await?;}
 }
 stage("native");
 match op{
 "restore"|"verify"=>Ok(json!(true)),
 "send"=>{
 let body=req["body"].as_str().ok_or("text")?;
 if body.is_empty()||body.len()>512{return Err("length".into())}
 stage("send-encrypted");
 let sent=r.send(RoomMessageEventContent::text_plain(body)).await?;
 Ok(json!(sent.response.event_id))
 },
 "timeline"=>{
 let mut rows=vec![];
 for e in history(c,r).await?.chunk{
 let v:Value=serde_json::from_str(e.raw().json().get())?;
 if let Some(row)=event(&v,e.encryption_info().is_some()){rows.push(row)}
 }
 rows.reverse();
 stage("sync-store");
 let (rows,limited)=save_room(c,r,cipher,rows).await?;
 if let Some(ids)=req["recent"].as_array(){
 let allowed:Vec<_>=ids.iter().take(8).filter_map(|v|{
 let id=RoomId::parse(v.as_str()?).ok()?;
 let room=c.get_room(&id)?;
 (room.state()==matrix_sdk::RoomState::Joined && room.encryption_state().is_encrypted()).then_some(id)
 }).collect();
 return Ok(json!([rows,allowed,limited]))
 }
 Ok(json!(rows))
 },
 "media"=>{
 let id=EventId::parse(req["id"].as_str().ok_or("id")?)?;
 let e=r.event(&id,None).await?;
 let v:Value=serde_json::from_str(e.raw().json().get())?;
 if v["type"]!="m.room.message" || v["event_id"]!=id.as_str() || !matches!(v["content"]["msgtype"].as_str(),Some("m.image"|"m.audio")){return Err("type".into())}
 let q=MediaRequestParameters{source:MediaSource::Encrypted(Box::new(serde_json::from_value(v["content"]["file"].clone())?)),format:MediaFormat::File};
 let bytes=c.media().get_media_content(&q,false).await?;
 if bytes.len()>65536{return Err("fixture only".into())}
 Ok(json!(bytes))
 },
 _=>Err("operation".into())
 }
}
/// Safety: caller owns a NUL-terminated UTF8 request until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn trace_call(p:*const c_char)->*mut c_char{
 let bytes=unsafe{CStr::from_ptr(p)}.to_bytes().to_vec();
 let output=std::thread::Builder::new().stack_size(16*1024*1024).spawn(move||std::panic::catch_unwind(||->Result<Value>{
 let request:Value=serde_json::from_slice(&bytes)?;
 let opening=matches!(request["op"].as_str(),Some("open"|"finish"|"resume"));
 if request["op"]=="cached"{
 let Some(reader)=READER.lock().map_err(|_|"lock")?.clone() else{return Ok(json!({"failure":"room-access"}))};
 let mut view=Some(Session{root:Default::default(),client:reader.0.clone(),room:None,offline:true,cipher:reader.1.clone()});
 let answer=RT.get_or_init(||tokio::runtime::Runtime::new().unwrap()).block_on(async{
 tokio::time::timeout(Duration::from_secs(3),handle(&mut view,request)).await
 });
 if !READER.lock().map_err(|_|"lock")?.as_ref().is_some_and(|active|std::sync::Arc::ptr_eq(active,&reader)){
 return Ok(json!({"failure":"room-access"}))
 }
 return Ok(match answer{Ok(Ok(v))=>v,Ok(Err(_)) if STAGE.with(|s|s.get())=="room-access"=>json!({"failure":"room-access"}),_=>json!({"failure":"sync-store"})})
 }
 let closing=request["op"]=="close";
 let mut slot=SESSION.lock().map_err(|_|"lock")?;
 let had_slot=slot.is_some();
 let had_reader=READER.lock().map_err(|_|"lock")?.is_some();
 if closing||opening{READER.lock().map_err(|_|"lock")?.take();}
 let auth=matches!(request["op"].as_str(),Some("begin"|"open"|"finish"|"resume"|"rooms"|"timeline"|"send"|"verify"|"restore"));
 RT.get_or_init(||tokio::runtime::Runtime::new().unwrap()).block_on(async{
 let result=if auth{match tokio::time::timeout(Duration::from_secs(60),handle(&mut slot,request)).await{Ok(r)=>r,Err(_)=>return Ok(json!({"failure":match STAGE.with(|s|s.get()){ "sync-init"=>"sync-init","sync"=>"sync-timeout","rooms"=>"rooms-timeout","exchange"=>"exchange-timeout","send-encrypted"=>"send-encrypted","sync-network"=>"sync-timeout",_=>"timeout" }}))}}else{handle(&mut slot,request).await};
 if opening && result.is_ok(){
 if let Some(s)=slot.as_ref(){
 *READER.lock().map_err(|_|"lock")?=Some(std::sync::Arc::new((s.client.clone(),s.cipher.clone())));
 }
 }
 if result.is_err() && matches!(STAGE.with(|s|s.get()),"sync-auth"|"sync-scope"|"identity"){
 READER.lock().map_err(|_|"lock")?.take();
 if let Some(session)=slot.take(){deny(&session.client).await?;}
 }
 Ok(result.unwrap_or_else(|_|json!({"failure":STAGE.with(|s|s.get()),"detail":DETAIL.with(|v|v.get()),"active":had_slot,"reader":had_reader})))
 })
 }).ok().and_then(|v|v.ok())).ok().and_then(|t|t.join().ok()).flatten().unwrap_or(Value::Null);
 CString::new(output.to_string()).unwrap().into_raw()
}
/// Safety: release each response exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn trace_release(p:*mut c_char){drop(unsafe{CString::from_raw(p)})}

#[cfg(target_os="android")]
mod verifier {
 use jni::{jni_mangle,EnvUnowned,objects::{JClass,JObject},errors::ThrowRuntimeExAndDefault};
 #[jni_mangle("chat.trace.client.TraceRustProbe")]
 pub fn initialize<'caller>(mut unowned_env: EnvUnowned<'caller>,_class:JClass<'caller>,context:JObject<'caller>){
 unowned_env.with_env(|env| rustls_platform_verifier::android::init_with_env(env,context)).resolve::<ThrowRuntimeExAndDefault>();
 }
}

#[test]
fn unavailable_history_does_not_replace_decrypted_content(){
 let encrypted=json!({"event_id":"$older","sender":"@demo:localhost","origin_server_ts":42,"type":"m.room.encrypted"});
 let locked=event(&encrypted,false).unwrap();
 assert_eq!(locked["type"],"locked");
 let readable=json!({"id":"$older","time":42,"type":"m.text","body":"fixture"});
 let (rows,_)=merge(vec![locked.clone()],vec![readable.clone()],false);
 let (rows,_)=merge(rows,vec![locked],false);
 assert_eq!(visible(&rows),vec![readable]);
 let (rows,_)=merge(rows,vec![json!({"id":"$older","time":42,"removed":true})],false);
 assert!(visible(&rows).is_empty());
}

#[test]fn callback_checks(){
 let normalized=callback("com.github.khonager.trace:/login?code=c&state=s%2Bt&iss=https%3A%2F%2Faccount.matrix.org%2F#","s+t").unwrap();
 assert!(normalized.fragment().is_none());
 for (query,reason) in [("state=s#","return-code"),("state=s&error=invalid_request#","return-provider"),("state=x&code=c#","return-state"),("state=s&code=c#x","return-route"),("state=s&code=c&iss=bad#","return-issuer")]{
 assert!(callback(&format!("{CALLBACK}?{query}"),"s").is_err());
 assert_eq!(STAGE.with(|s|s.get()),reason);
 }
 assert!(callback("com.github.khonager.trace:/login?code=c&state=s","s").is_ok());
 for v in ["https://login?code=c&state=s","trace://login?code=c&state=s","com.github.khonager.trace://login?code=c&state=s","com.github.khonager.trace:/other?code=c&state=s","com.github.khonager.trace:/login?code=c&state=x","com.github.khonager.trace:/login?code=c&state=s&state=s","com.github.khonager.trace:/login?code=c&state=s&iss=bad","com.github.khonager.trace:/login?code=c&state=s#error","com.github.khonager.trace:/login?code=c&code=y&state=s"]{assert!(callback(v,"s").is_err())}
}
#[test]
fn sdk_pkce(){
 let listener=std::net::TcpListener::bind("127.0.0.1:0").unwrap();
 let origin=format!("http://{}",listener.local_addr().unwrap());
 let mode=std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
 let control=mode.clone();
 use std::sync::atomic::Ordering::SeqCst;
 let base=origin.clone();
 let mut echo=None;
 std::thread::spawn(move||for stream in listener.incoming(){
 let mut s=stream.unwrap();
 // A loopback POST or encrypted PUT may split the body across multiple reads.
 let mut b=[0;65536];
 let mut n=0;
 while n<b.len(){
 let read=s.read(&mut b[n..]).unwrap_or_default();
 if read==0{break}
 n+=read;
 let Some(end)=b[..n].windows(4).position(|w|w==b"\r\n\r\n") else{continue};
 let headers=String::from_utf8_lossy(&b[..end]);
 let len=headers.lines().filter_map(|line|line.split_once(':'))
 .find(|(k,_)|k.eq_ignore_ascii_case("content-length"))
 .and_then(|(_,v)|v.trim().parse::<usize>().ok()).unwrap_or_default();
 if n-end-4>=len{break}
 }
 let request=String::from_utf8_lossy(&b[..n]);
 let mut status=200;
 let data=if request.starts_with("GET /_matrix/client/v3/sync?"){
 if mode.load(SeqCst)!=0{assert!(request.contains("filter="));}
 match mode.load(SeqCst){
 0=>json!({"next_batch":"empty"}),
 1=>{status=403;json!({"errcode":"M_FORBIDDEN","error":"denied"})},
 2=>{
 let mut joined=json!({});
 for i in 0..120{
 let rid=format!("!room{i}:localhost");
 joined[rid]=json!({"state":{"events":[
 {"type":"m.room.member","state_key":"@demo:localhost","sender":"@demo:localhost","origin_server_ts":42,"event_id":format!("$m{i}"),"content":{"membership":"join"}},
 {"type":"m.room.encryption","state_key":"","sender":"@demo:localhost","origin_server_ts":42,"event_id":format!("$k{i}"),"content":{"algorithm":"m.megolm.v1.aes-sha2"}}]},
 "timeline":{"events":[],"limited":false}});
 }
 json!({"next_batch":"joined","rooms":{"join":joined}})
 },
 3=>{status=401;json!({"errcode":"M_UNKNOWN_TOKEN","error":"revoked"})},
 _=>{mode.store(0,SeqCst);continue}
 }
 }else if request.starts_with("PUT ")&&request.contains("/send/m.room.encrypted/"){
 let content:Value=serde_json::from_str(request.split_once("\r\n\r\n").unwrap().1).unwrap();
 assert_eq!(content["algorithm"],"m.megolm.v1.aes-sha2");
 assert!(content["ciphertext"].is_string()&&!request.contains("fixture round trip"));
 echo=Some(json!({"event_id":"$echo","type":"m.room.encrypted","sender":"@demo:localhost","origin_server_ts":123,"content":content}));
 json!({"event_id":"$echo"})
 }else if request.contains("/members"){
 json!({"chunk":[{"type":"m.room.member","state_key":"@demo:localhost","sender":"@demo:localhost","origin_server_ts":42,"event_id":"$member","content":{"membership":"join"}}]})
 }else if request.contains("/keys/query"){
 json!({"device_keys":{},"failures":{}})
 }else if request.contains("/keys/upload"){
 json!({"one_time_key_counts":{"signed_curve25519":50}})
 }else if request.contains("/messages?"){
 if let Some(event)=echo.take(){json!({"start":"echo","chunk":[event]})}
 else if mode.load(SeqCst)==8{status=403;json!({"errcode":"M_FORBIDDEN","error":"denied"})}
 else{json!({"start":"page","chunk":[]})}
 }else if request.starts_with("POST /token "){
 if request.contains("grant_type=refresh_token")&&request.contains("refresh_token=renew2")&&mode.load(SeqCst)==7{json!({"access_token":"access3","refresh_token":"renew3","token_type":"Bearer","expires_in":3600})}
 else if request.contains("grant_type=refresh_token")&&mode.load(SeqCst)==6{status=400;json!({"error":"invalid_grant"})}
 else if request.contains("grant_type=refresh_token")&&mode.load(SeqCst)==5{status=503;json!({"error":"temporarily_unavailable"})}
 else if request.contains("grant_type=refresh_token")&&request.contains("refresh_token=renew1"){json!({"access_token":"access2","refresh_token":"renew2","token_type":"Bearer","expires_in":3600})}
 else if request.contains("code_verifier="){json!({"access_token":"access1","refresh_token":"renew1","token_type":"Bearer","expires_in":3600})}else{json!({})}
 }else if request.contains("/whoami")&&mode.load(SeqCst)==9{status=503;json!({"errcode":"M_UNKNOWN","error":"unavailable"})}
 else if request.contains("/whoami"){json!({"user_id":"@demo:localhost","device_id":"SYNTH"})}
 else if request.contains("versions"){json!({"versions":["v1.15"]})}else if !request.contains("auth_metadata"){json!({})}else{json!({"issuer":"https://example.org/","authorization_endpoint":"https://example.org/auth","token_endpoint":format!("{base}/token"),"revocation_endpoint":"https://example.org/revoke","response_types_supported":["code"],"grant_types_supported":["authorization_code","refresh_token"],"token_endpoint_auth_methods_supported":["none"],"code_challenge_methods_supported":["S256"]})}.to_string();
 let _=write!(s,"HTTP/1.1 {status} Fixture\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",data.len(),data);
 });
 tokio::runtime::Runtime::new().unwrap().block_on(async{
 let c=Client::builder().handle_refresh_tokens().homeserver_url(&origin).build().await.unwrap();
 let oauth=c.oauth();oauth.restore_registered_client(serde_json::from_value(json!("synthetic")).unwrap());
 let a=oauth.login(Url::parse(CALLBACK).unwrap(),Some("SYNTH".into()),None,None).build().await.unwrap();
 for (key,value) in [("code_challenge_method","S256"),("redirect_uri",CALLBACK),("state",a.state.secret().as_str())]{assert!(a.url.query_pairs().any(|(k,v)|k==key&&v==value));}
 assert!(a.url.query_pairs().any(|(k,v)|k=="code_challenge"&&v.len()==43));
 assert!(oauth.finish_login(Url::parse("com.github.khonager.trace:/login?state=wrong&code=fake").unwrap().into()).await.is_err());
 let redirect=Url::parse_with_params(CALLBACK,[("code","mock"),("state",a.state.secret().as_str())]).unwrap();
 let redirect=callback(&format!("{redirect}#"),a.state.secret()).unwrap();
 oauth.finish_login(redirect.clone().into()).await.unwrap();
 assert!(oauth.finish_login(redirect.into()).await.is_err());
 let dir=std::env::temp_dir().join(format!("trace-exchange-{}-{:?}",std::process::id(),std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
 std::fs::create_dir(&dir).unwrap();
 let cipher=XChaCha20Poly1305::new((&[3u8;32]).into());
 install(&c,origin.clone(),dir.clone(),cipher.clone(),"synthetic".into()).unwrap();
 control.store(5,SeqCst);
 let failure=c.refresh_access_token().await.unwrap_err();
 assert!(transient(refresh_failure(&failure)));
 println!("LAB OAuth temporary refresh failure handled");
 control.store(0,SeqCst);
 c.refresh_access_token().await.unwrap();
 let blob=std::fs::read(dir.join("auth.v1")).unwrap();
 let plain=cipher.decrypt(XNonce::from_slice(&blob[..24]),&blob[24..]).unwrap();
 let v:Value=serde_json::from_slice(&plain).unwrap();
 let restored:OAuthSession=serde_json::from_value(v[2]["oauth"].clone()).unwrap();
 let next=Client::builder().homeserver_url(&origin.clone()).build().await.unwrap();
 next.restore_session(AuthSession::OAuth(Box::new(restored))).await.unwrap();
 assert!(next.access_token().as_deref()==Some("access2")&&next.session_tokens().unwrap().refresh_token.as_deref()==Some("renew2"));
 install(&next,origin.clone(),dir.clone(),cipher.clone(),"synthetic".into()).unwrap();
 control.store(7,SeqCst);
 next.refresh_access_token().await.unwrap();
 let blob=std::fs::read(dir.join("auth.v1")).unwrap();
 let plain=cipher.decrypt(XNonce::from_slice(&blob[..24]),&blob[24..]).unwrap();
 let v:Value=serde_json::from_slice(&plain).unwrap();
 let restored:OAuthSession=serde_json::from_value(v[2]["oauth"].clone()).unwrap();
 let reopened=Client::builder().homeserver_url(&origin).build().await.unwrap();
 reopened.restore_session(AuthSession::OAuth(Box::new(restored))).await.unwrap();
 assert!(reopened.session_tokens().unwrap().refresh_token.as_deref()==Some("renew3"));
 println!("LAB two consecutive OAuth rotations and secure reopens passed");
 control.store(6,SeqCst);
 assert_eq!(refresh_failure(&next.refresh_access_token().await.unwrap_err()),"sync-auth");
 println!("LAB OAuth invalid grant rejected");
 let mut slot=Some(Session{root:Default::default(),client:next,room:None,offline:false,cipher});
 let req=json!({"op":"rooms"});
 control.store(4,SeqCst);
 assert_eq!(handle(&mut slot,req.clone()).await.unwrap().as_array().unwrap().len(),0);
 control.store(1,SeqCst);
 assert!(handle(&mut slot,req.clone()).await.is_err());
 assert_eq!(STAGE.with(|s|s.get()),"sync-scope");
 control.store(2,SeqCst);
 assert_eq!(handle(&mut slot,req.clone()).await.unwrap().as_array().unwrap().len(),120);
 assert!(handle(&mut slot,json!({"op":"select","room":"!room0:localhost"})).await.is_ok());
 let s=slot.as_ref().unwrap();
 let r=s.room.as_ref().unwrap();
 let cached=json!({"op":"cached","room":"!room0:localhost"});
 let other=json!({"op":"cached","room":"!room1:localhost"});
 control.store(8,SeqCst);
 assert!(history(&s.client,r).await.is_err());
 assert_eq!(STAGE.with(|s|s.get()),"room-access");
 assert!(handle(&mut slot,cached.clone()).await.is_err());
 let mut denied_preview=cached.clone();
 denied_preview["preview"]=json!(true);
 assert!(handle(&mut slot,denied_preview).await.is_err());
 assert!(handle(&mut slot,other).await.is_ok());
 control.store(0,SeqCst);
 let s=slot.as_ref().unwrap();
 history(&s.client,s.room.as_ref().unwrap()).await.unwrap();
 assert!(handle(&mut slot,cached).await.is_ok());
 assert!(handle(&mut slot,json!({"op":"media","room":"!room0:localhost"})).await.is_err());
 assert_eq!(STAGE.with(|s|s.get()),"locked");
 control.store(3,SeqCst);
 assert!(handle(&mut slot,req).await.is_err());
 assert_eq!(STAGE.with(|s|s.get()),"sync-auth");
 control.store(0,SeqCst);
 repeated_resume(&origin,&dir,&control).await;
 std::fs::remove_dir_all(dir).unwrap();
 });
}

#[cfg(test)]
async fn repeated_resume(origin:&str,root:&std::path::Path,control:&std::sync::atomic::AtomicUsize){
 use std::sync::atomic::Ordering::SeqCst;
 let dir=root.join("trace-rust-v3");
 let db="synthetic store passphrase for repeated resume testing";
 let key=[4u8;32];
 let cipher=XChaCha20Poly1305::new((&key).into());
 let c=Client::builder().homeserver_url(origin).sqlite_store(&dir,Some(db)).build().await.unwrap();
 let session:MatrixSession=serde_json::from_value(json!({
 "user_id":"@demo:localhost","device_id":"SYNTH","access_token":"synthetic"
 })).unwrap();
 c.restore_session(session).await.unwrap();
 let identity=c.encryption().ed25519_key().await.unwrap();
 persist(&c,origin,&dir,&cipher,&identity).unwrap();
 drop(c);
 let mut slot=None;
 let resume=json!({"op":"resume","root":root,"vault":key,"db":db});
 handle(&mut slot,resume.clone()).await.unwrap();
 control.store(2,SeqCst);
 handle(&mut slot,json!({"op":"rooms"})).await.unwrap();
 let s=slot.as_ref().unwrap();
 let room=s.client.joined_rooms().into_iter().next().unwrap();
 let cached=json!({"op":"cached","room":room.room_id()});
 let row=json!({"id":"$test","sender":"@demo:localhost","type":"m.text","body":"fixture","time":42});
 save_room(&s.client,&room,&cipher,vec![row.clone()]).await.unwrap();
 drop(room);
 // A second Flutter engine can resume while the native slot is still occupied.
 control.store(9,SeqCst);
 handle(&mut slot,resume.clone()).await.unwrap();
 let local=handle(&mut slot,json!({"op":"local"})).await.unwrap();
 assert_eq!(local[1],true);
 assert_eq!(handle(&mut slot,cached.clone()).await.unwrap()[0][0],row);
 let s=slot.as_ref().unwrap();
 assert!(s.room.is_none());
 assert_eq!(s.client.encryption().ed25519_key().await.unwrap(),identity);
 control.store(0,SeqCst);
 handle(&mut slot,json!({"op":"rooms"})).await.unwrap();
 assert!(!slot.as_ref().unwrap().offline);
 assert_eq!(handle(&mut slot,cached.clone()).await.unwrap()[0][0],row);
 // A fresh device with no recovery secret can decrypt its own encrypted echo.
 let send=json!({"op":"send","direct":true,"room":cached["room"],"body":"fixture round trip"});
 assert_eq!(handle(&mut slot,send).await.unwrap(),"$echo");
 let timeline=json!({"op":"timeline","direct":true,"room":cached["room"]});
 let rows=handle(&mut slot,timeline).await.unwrap();
 assert_eq!(rows[1]["body"],"fixture round trip");
 let mut preview=cached.clone();
 preview["preview"]=json!(true);
 let recent=handle(&mut slot,preview).await.unwrap();
 assert_eq!(recent[0].as_array().unwrap().len(),1);
 assert_eq!(recent[0][0]["body"],"fixture round trip");
}

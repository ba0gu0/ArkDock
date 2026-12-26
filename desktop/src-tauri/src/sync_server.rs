use std::collections::HashMap;
use std::convert::Infallible;
use std::net::{SocketAddr, TcpListener, UdpSocket};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use bytes::Bytes;
use http_body_util::{BodyExt, Full, Limited};
use hyper::body::Incoming;
use hyper::header::CONTENT_TYPE;
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper::{Method, Request, Response, StatusCode};
use hyper_util::rt::TokioIo;

use crate::hdc;
use crate::lan_net::{detect_lan_entries, LanIfaceEntry};
use crate::storage;
pub use crate::sync_ack::{LanPeerInfo, LanQrBeaconEvent, LanSyncStatus, SyncAckPayload};
use tauri::Emitter;

pub const LAN_DISCOVERY_PORT: u16 = 18995;
pub const LAN_HTTP_PREFERRED_PORT: u16 = 18996;
const LAN_PEER_TTL_SECS: u64 = 20;
const LAN_NET_CACHE_TTL_SECS: u64 = 3;
const MAX_HTTP_BODY_BYTES: usize = 512 * 1024;

type NetCache = Arc<Mutex<(Instant, Vec<LanIfaceEntry>)>>;

struct LanSyncHub {
    net_cache: NetCache,
    lan_port: u16,
    acks: Arc<Mutex<HashMap<String, SyncAckPayload>>>,
    peers: Arc<Mutex<HashMap<String, LanPeerInfo>>>,
}

static LAN_HUB: OnceLock<LanSyncHub> = OnceLock::new();
static APP_HANDLE: OnceLock<tauri::AppHandle> = OnceLock::new();

pub fn set_app_handle(handle: tauri::AppHandle) {
    let _ = APP_HANDLE.set(handle);
}

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn current_lan_snapshot(cache: &NetCache, force: bool) -> (String, Vec<String>, Vec<String>) {
    let entries = if let Ok(mut guard) = cache.lock() {
        if force
            || guard.1.is_empty()
            || guard.0.elapsed() >= Duration::from_secs(LAN_NET_CACHE_TTL_SECS)
        {
            let fresh = detect_lan_entries();
            *guard = (Instant::now(), fresh.clone());
            fresh
        } else {
            guard.1.clone()
        }
    } else {
        detect_lan_entries()
    };
    let ips: Vec<String> = entries.iter().map(|e| e.ip.clone()).collect();
    let primary = ips
        .first()
        .cloned()
        .unwrap_or_else(|| "127.0.0.1".to_string());
    let mut broadcasts: Vec<String> = Vec::new();
    for e in &entries {
        if let Some(b) = &e.broadcast {
            if !broadcasts.iter().any(|x| x == b) {
                broadcasts.push(b.clone());
            }
        }
    }
    (primary, ips, broadcasts)
}

fn json_response(status: u16, body: String) -> Response<crate::hap_transfer::LanHttpBody> {
    let code = StatusCode::from_u16(status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    Response::builder().status(code).header(CONTENT_TYPE, "application/json; charset=utf-8")
        .body(Full::new(Bytes::from(body)).boxed())
        .unwrap_or_else(|_| Response::new(Full::new(Bytes::from_static(b"{}")).boxed()))
}

fn dispatch_api_route(
    method: Method, path: String, body: String, remote_ip: String, lan_port: u16,
    net_cache: NetCache, acks: Arc<Mutex<HashMap<String, SyncAckPayload>>>, peers: Arc<Mutex<HashMap<String, LanPeerInfo>>>,
) -> (u16, String) {
    let (lan_ip, lan_ips, _) = current_lan_snapshot(&net_cache, false);
    match (method, path.as_str()) {
        (Method::GET, "/api/info") => {
            let resp = serde_json::json!({
                "service": "arkdock-desktop",
                "schemaVersion": 3,
                "lanIp": lan_ip,
                "lanIps": lan_ips,
                "lanPort": lan_port
            })
            .to_string();
            (200, resp)
        }
        (Method::POST, "/api/ack") => match serde_json::from_str::<SyncAckPayload>(&body) {
            Ok(ack) => {
                if let Ok(mut map) = acks.lock() {
                    map.insert(ack.task_id.clone(), ack);
                }
                (200, r#"{"ok":true}"#.to_string())
            }
            Err(e) => (
                400,
                serde_json::json!({ "ok": false, "error": e.to_string() }).to_string(),
            ),
        },
        (Method::POST, "/api/heartbeat") => {
            let resp = crate::sync_pull::handle_heartbeat_request(
                &body, remote_ip, &lan_ip, lan_port, &peers,
            );
            (200, resp)
        }
        (Method::POST, "/api/sync/pull") => {
            crate::sync_pull::handle_sync_pull_request(&body, &lan_ip, lan_port)
        }
        (Method::POST, "/api/hap/ack") => crate::hap_transfer::handle_hap_ack(&body),
        (Method::POST, "/api/pair/offer") => crate::lan_pair::handle_phone_pair_offer(&body),
        (Method::POST, "/api/pair/confirm-ack") => crate::lan_pair::handle_phone_pair_confirm_ack(&body),
        (Method::POST, "/api/beacon") => handle_beacon_route(&body, remote_ip, &lan_ip, lan_port, &peers),
        _ => (404, r#"{"ok":false,"error":"not found"}"#.to_string()),
    }
}

fn handle_beacon_route(
    body: &str,
    remote_ip: String,
    lan_ip: &str,
    lan_port: u16,
    peers: &Arc<Mutex<HashMap<String, LanPeerInfo>>>,
) -> (u16, String) {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(body) else {
        return (200, r#"{"ok":true}"#.to_string());
    };
    let source = val.get("source").and_then(|v| v.as_str()).unwrap_or("");
    let qr_token = val.get("qrToken").and_then(|v| v.as_str()).unwrap_or("").trim();
    let is_qr = source == "qr" || !qr_token.is_empty();
    if is_qr && !crate::lan_pair::consume_qr_token(qr_token) {
        return (
            401,
            r#"{"ok":false,"error":"一次性扫码令牌已失效或已使用，请在电脑端刷新二维码"}"#.to_string(),
        );
    }
    let udid = val.get("deviceUdid").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let model = val.get("model").and_then(|v| v.as_str()).unwrap_or("HarmonyOS Device").to_string();
    let clean_remote = remote_ip.strip_prefix("::ffff:").unwrap_or(&remote_ip).to_string();
    let ip = val.get("ip").and_then(|v| v.as_str()).map(String::from).unwrap_or(clean_remote);
    let port = val.get("port").and_then(|v| v.as_u64()).unwrap_or(18997) as u16;
    let app_version = val.get("appVersion").and_then(|v| v.as_str()).map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
    let app_version_code = val.get("appVersionCode").and_then(|v| v.as_u64()).filter(|&c| c > 0);
    let mobile_has_key = val.get("hasLanPairKey").and_then(|v| v.as_bool()).unwrap_or(false);
    let pair_proof_hex = val.get("pairProofHex").and_then(|v| v.as_str()).unwrap_or("").trim();
    let mut already_paired = false;
    let mut pc_proof_hex: Option<String> = None;
    if !udid.is_empty() && !ip.is_empty() {
        let mut has_lan_pair_key = crate::lan_pair::get_device_lan_pair_key(&udid).is_some();
        if is_qr {
            let verdict = crate::sync_pull::verify_qr_reconnect_proof(&udid, &model, qr_token, mobile_has_key, pair_proof_hex);
            already_paired = verdict.already_paired;
            pc_proof_hex = verdict.pc_proof_hex;
            if !already_paired && has_lan_pair_key {
                crate::lan_pair::clear_device_lan_pair_key(&udid);
            }
            has_lan_pair_key = already_paired;
        }
        let paired = already_paired || storage::load_known_devices().iter().any(|k| k.udid.eq_ignore_ascii_case(&udid) && k.bootstrapped);
        let ch = if ip == "127.0.0.1" { "usb_rport" } else { "lan" }.to_string();
        if let Ok(mut map) = peers.lock() {
            map.insert(udid.to_uppercase(), LanPeerInfo {
                short_udid: hdc::shorten_udid(&udid),
                device_udid: udid.clone(), model: model.clone(), ip: ip.clone(), port,
                paired, has_lan_pair_key, app_version, app_version_code, channel: Some(ch), last_seen_at: now_unix_secs(),
            });
        }
        if is_qr {
            if let Some(app) = APP_HANDLE.get() {
                let _ = app.emit("lan-qr-beacon", LanQrBeaconEvent {
                    device_udid: udid, model, ip, port, already_paired, has_lan_pair_key,
                });
            }
        }
    }
    let resp = serde_json::json!({
        "ok": true, "alreadyPaired": already_paired, "pcProofHex": pc_proof_hex,
        "pcIp": lan_ip, "pcPort": lan_port
    }).to_string();
    (200, resp)
}

async fn handle_hyper_request(
    req: Request<Incoming>,
    peer_addr: SocketAddr,
    lan_port: u16,
    net_cache: NetCache,
    acks: Arc<Mutex<HashMap<String, SyncAckPayload>>>,
    peers: Arc<Mutex<HashMap<String, LanPeerInfo>>>,
) -> Result<Response<crate::hap_transfer::LanHttpBody>, Infallible> {
    let method = req.method().clone();
    let path = req.uri().path().to_string();
    let collected = match Limited::new(req.into_body(), MAX_HTTP_BODY_BYTES).collect().await {
        Ok(c) => c,
        Err(_) => return Ok(json_response(413, r#"{"ok":false,"error":"request body too large"}"#.to_string())),
    };
    let body = String::from_utf8_lossy(&collected.to_bytes()).trim().to_string();
    let remote_ip = peer_addr.ip().to_string();
    if method == Method::POST && path == "/api/hap/pull" {
        let res = tokio::task::spawn_blocking(move || crate::hap_transfer::handle_hap_pull_stream(&body))
            .await
            .unwrap_or_else(|_| Err((500, r#"{"ok":false,"error":"internal server error"}"#.to_string())));
        return Ok(match res {
            Ok((stream, sha)) => Response::builder()
                .status(StatusCode::OK)
                .header(CONTENT_TYPE, "application/octet-stream")
                .header("X-ArkDock-Sha256", sha)
                .body(stream)
                .unwrap_or_else(|_| Response::new(Full::new(Bytes::new()).boxed())),
            Err((code, err_body)) => json_response(code, err_body),
        });
    }
    let (status, resp_body) = tokio::task::spawn_blocking(move || {
        dispatch_api_route(method, path, body, remote_ip, lan_port, net_cache, acks, peers)
    })
    .await
    .unwrap_or_else(|_| (500, r#"{"ok":false,"error":"internal server error"}"#.to_string()));
    Ok(json_response(status, resp_body))
}

fn spawn_hyper_http_server(
    std_listener: TcpListener,
    lan_port: u16,
    net_cache: NetCache,
    acks: Arc<Mutex<HashMap<String, SyncAckPayload>>>,
    peers: Arc<Mutex<HashMap<String, LanPeerInfo>>>,
) {
    thread::spawn(move || {
        if std_listener.set_nonblocking(true).is_err() {
            return;
        }
        let Ok(rt) = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
        else {
            return;
        };
        rt.block_on(async move {
            let Ok(listener) = tokio::net::TcpListener::from_std(std_listener) else {
                return;
            };
            loop {
                let Ok((stream, peer_addr)) = listener.accept().await else {
                    continue;
                };
                let net_c = Arc::clone(&net_cache);
                let acks_c = Arc::clone(&acks);
                let peers_c = Arc::clone(&peers);
                tokio::spawn(async move {
                    let io = TokioIo::new(stream);
                    let service = service_fn(move |req| {
                        handle_hyper_request(
                            req,
                            peer_addr,
                            lan_port,
                            Arc::clone(&net_c),
                            Arc::clone(&acks_c),
                            Arc::clone(&peers_c),
                        )
                    });
                    let _ = http1::Builder::new().serve_connection(io, service).await;
                });
            }
        });
    });
}

fn ensure_lan_hub() -> &'static LanSyncHub {
    LAN_HUB.get_or_init(|| {
        let initial_entries = detect_lan_entries();
        let net_cache: NetCache = Arc::new(Mutex::new((Instant::now(), initial_entries)));
        let listener = TcpListener::bind(("0.0.0.0", LAN_HTTP_PREFERRED_PORT)).or_else(|_| TcpListener::bind("0.0.0.0:0"));
        let acks: Arc<Mutex<HashMap<String, SyncAckPayload>>> = Arc::new(Mutex::new(HashMap::new()));
        let peers: Arc<Mutex<HashMap<String, LanPeerInfo>>> = Arc::new(Mutex::new(HashMap::new()));
        let lan_port = match listener {
            Ok(tcp) => {
                let port = tcp.local_addr().map(|a| a.port()).unwrap_or(0);
                spawn_hyper_http_server(tcp, port, Arc::clone(&net_cache), Arc::clone(&acks), Arc::clone(&peers));
                port
            }
            Err(_) => 0,
        };

        // UDP 局域网发现监听线程（仅负责回复 PC 地址，不直接标记 App 在线；App 在线一律以主动 POST /api/heartbeat 为准）
        let net_udp = Arc::clone(&net_cache);
        thread::spawn(move || {
            if let Ok(sock) = UdpSocket::bind(("0.0.0.0", LAN_DISCOVERY_PORT)) {
                let _ = sock.set_broadcast(true);
                let _ = sock.set_read_timeout(Some(Duration::from_secs(2)));
                let mut buf = [0u8; 2048];
                loop {
                    if let Ok((n, src)) = sock.recv_from(&mut buf) {
                        if let Ok(val) = serde_json::from_slice::<serde_json::Value>(&buf[..n]) {
                            let kind = val.get("type").and_then(|v| v.as_str()).unwrap_or("");
                            if kind == "arkdock_discover_pc" && lan_port > 0 {
                                let (lan_ip_udp, lan_ips_udp, _) = current_lan_snapshot(&net_udp, false);
                                let reply = serde_json::json!({
                                    "type": "arkdock_pc_announce",
                                    "service": "_arkdock._tcp",
                                    "lanIp": lan_ip_udp,
                                    "lanIps": lan_ips_udp,
                                    "port": lan_port,
                                    "schemaVersion": 3
                                })
                                .to_string();
                                let _ = sock.send_to(reply.as_bytes(), src);
                            }
                        }
                    }
                }
            }
        });

        LanSyncHub {
            net_cache,
            lan_port,
            acks,
            peers,
        }
    })
}

fn build_lan_sync_status(force_refresh_net: bool) -> LanSyncStatus {
    let hub = ensure_lan_hub();
    let (lan_ip, lan_ips, _) = current_lan_snapshot(&hub.net_cache, force_refresh_net);
    let now = now_unix_secs();
    let peers = hub
        .peers
        .lock()
        .map(|mut map| {
            map.retain(|_, p| now.saturating_sub(p.last_seen_at) <= LAN_PEER_TTL_SECS);
            for p in map.values_mut() {
                p.has_lan_pair_key = crate::lan_pair::get_device_lan_pair_key(&p.device_udid).is_some();
            }
            map.values().cloned().collect::<Vec<_>>()
        })
        .unwrap_or_default();
    LanSyncStatus {
        running: hub.lan_port > 0,
        lan_ip,
        lan_ips,
        lan_port: hub.lan_port,
        discovery_port: LAN_DISCOVERY_PORT,
        peers,
    }
}

pub fn get_lan_sync_status() -> LanSyncStatus {
    build_lan_sync_status(false)
}

pub fn active_lan_port() -> u16 {
    ensure_lan_hub().lan_port
}

pub fn refresh_lan_sync_status() -> LanSyncStatus {
    build_lan_sync_status(true)
}

pub fn scan_lan_peers() -> LanSyncStatus {
    let hub = ensure_lan_hub();
    let (lan_ip, lan_ips, broadcasts) = current_lan_snapshot(&hub.net_cache, true);
    if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
        let _ = sock.set_broadcast(true);
        let probe = serde_json::json!({
            "type": "arkdock_discover_phone",
            "service": "_arkdock._tcp",
            "lanIp": lan_ip,
            "lanIps": lan_ips,
            "port": hub.lan_port,
            "schemaVersion": 3
        })
        .to_string();
        let _ = sock.send_to(probe.as_bytes(), ("255.255.255.255", LAN_DISCOVERY_PORT));
        for bcast in &broadcasts { let _ = sock.send_to(probe.as_bytes(), (bcast.as_str(), LAN_DISCOVERY_PORT)); }
    }
    build_lan_sync_status(false)
}

pub fn lan_ack_callback_url() -> Option<String> {
    let hub = ensure_lan_hub();
    let (lan_ip, _, _) = current_lan_snapshot(&hub.net_cache, false);
    if hub.lan_port > 0 && !lan_ip.starts_with("127.") { Some(format!("http://{}:{}/api/ack", lan_ip, hub.lan_port)) } else { None }
}

pub fn wait_for_sync_ack(
    task_id: &str, connect_key: Option<&str>, remote_ack_path: Option<&str>, timeout: Duration,
) -> Result<SyncAckPayload, String> {
    let hub = ensure_lan_hub();
    crate::sync_ack::poll_sync_ack(&hub.acks, task_id, connect_key, remote_ack_path, timeout)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpStream;

    #[test]
    fn hyper_server_handles_split_post_chunked_and_keep_alive() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let net_cache: NetCache = Arc::new(Mutex::new((
            Instant::now(),
            vec![LanIfaceEntry {
                iface: "en0".to_string(),
                ip: "172.16.10.4".to_string(),
                broadcast: Some("172.16.11.255".to_string()),
                priority: 0,
            }],
        )));
        let acks = Arc::new(Mutex::new(HashMap::new()));
        let peers = Arc::new(Mutex::new(HashMap::new()));
        spawn_hyper_http_server(listener, port, net_cache, Arc::clone(&acks), Arc::clone(&peers));
        thread::sleep(Duration::from_millis(60));

        // 1. 分帧发送 POST /api/heartbeat + Keep-Alive 紧接 GET /api/info
        let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
        let body = r#"{"deviceUdid":"TEST_HYPER_UDID","model":"Pura X","channel":"usb_rport"}"#;
        let hdr = format!(
            "POST /api/heartbeat HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n",
            body.len()
        );
        s.write_all(hdr.as_bytes()).unwrap();
        s.flush().unwrap();
        thread::sleep(Duration::from_millis(25));
        s.write_all(&body.as_bytes()[..20]).unwrap();
        s.flush().unwrap();
        thread::sleep(Duration::from_millis(15));
        s.write_all(&body.as_bytes()[20..]).unwrap();
        s.flush().unwrap();

        let mut buf = [0u8; 4096];
        let n1 = s.read(&mut buf).unwrap();
        let resp1 = String::from_utf8_lossy(&buf[..n1]);
        assert!(resp1.starts_with("HTTP/1.1 200 OK"), "unexpected resp1: {resp1}");
        assert!(resp1.contains(r#""ok":true"#), "heartbeat should succeed: {resp1}");
        assert!(resp1.contains(r#""pcIp":"172.16.10.4""#), "missing pcIp: {resp1}");

        // 同一连接复用 Keep-Alive 发 GET /api/info
        let req2 = format!("GET /api/info HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n");
        s.write_all(req2.as_bytes()).unwrap();
        s.flush().unwrap();
        let mut all2 = Vec::new();
        let _ = s.read_to_end(&mut all2);
        let resp2 = String::from_utf8_lossy(&all2);
        assert!(resp2.starts_with("HTTP/1.1 200 OK"), "unexpected resp2: {resp2}");
        assert!(resp2.contains("arkdock-desktop"), "missing service info: {resp2}");
        assert!(peers.lock().unwrap().contains_key("TEST_HYPER_UDID"));

        // 2. Transfer-Encoding: chunked 发送 POST /api/ack
        let mut s2 = TcpStream::connect(("127.0.0.1", port)).unwrap();
        s2.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
        let p1 = r#"{"taskId":"t_chunk","#;
        let p2 = r#""status":"confirmed"}"#;
        let chunked = format!(
            "POST /api/ack HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n{:x}\r\n{}\r\n{:x}\r\n{}\r\n0\r\n\r\n",
            p1.len(), p1, p2.len(), p2
        );
        s2.write_all(chunked.as_bytes()).unwrap();
        s2.flush().unwrap();
        let mut all3 = Vec::new();
        let _ = s2.read_to_end(&mut all3);
        let resp3 = String::from_utf8_lossy(&all3);
        assert!(resp3.starts_with("HTTP/1.1 200 OK"), "chunked ack failed: {resp3}");
        assert!(acks.lock().unwrap().contains_key("t_chunk"));
    }
}

use bytes::Bytes;
use crate::sync_ack::LanPeerInfo;
use crate::{hdc, lan_pair, storage};
use http_body_util::BodyExt;
use hyper::body::{Body, Frame, SizeHint};
use serde::Serialize;
use std::collections::HashMap;
use std::convert::Infallible;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::task::{Context, Poll};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const HAP_TRANSFER_TTL_SECS: u64 = 300;
const HAP_DOWNLOAD_REANNOUNCE_SECS: u64 = 90;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PendingHapNotice {
    pub transfer_id: String,
    pub display_name: String,
    pub bundle_name: String,
    pub version_name: String,
    pub size_bytes: u64,
    pub sha256: String,
    pub is_self_update: bool,
    pub keep_original_bundle: bool,
}

#[derive(Debug, Clone)]
pub struct HapTransferAck {
    pub ok: bool,
    pub message: String,
}

#[derive(Debug, Clone)]
pub struct HapTransferProgress {
    pub percent: u8,
    pub speed_label: String,
    pub size_label: String,
    pub verifying: bool,
}

#[derive(Debug, Clone)]
struct StagedHapTransfer {
    device_udid: String,
    notice: PendingHapNotice,
    file_path: PathBuf,
    created_at: u64,
    downloading_since: Option<u64>,
    sent_bytes: Arc<AtomicU64>,
    ack: Option<HapTransferAck>,
}

pub struct TrackedFileBody {
    file: std::fs::File,
    remaining: u64,
    sent_bytes: Arc<AtomicU64>,
}

impl Body for TrackedFileBody {
    type Data = Bytes;
    type Error = Infallible;

    fn poll_frame(
        mut self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
    ) -> Poll<Option<Result<Frame<Self::Data>, Self::Error>>> {
        if self.remaining == 0 {
            return Poll::Ready(None);
        }
        let to_read = self.remaining.min(131_072) as usize;
        let mut buf = vec![0u8; to_read];
        match self.file.read(&mut buf) {
            Ok(0) => {
                self.remaining = 0;
                Poll::Ready(None)
            }
            Ok(n) => {
                buf.truncate(n);
                self.remaining = self.remaining.saturating_sub(n as u64);
                self.sent_bytes.fetch_add(n as u64, Ordering::Relaxed);
                Poll::Ready(Some(Ok(Frame::data(Bytes::from(buf)))))
            }
            Err(_) => {
                self.remaining = 0;
                Poll::Ready(None)
            }
        }
    }

    fn size_hint(&self) -> SizeHint {
        SizeHint::with_exact(self.remaining)
    }
}

pub type LanHttpBody = http_body_util::combinators::BoxBody<Bytes, Infallible>;

pub fn format_transfer_speed(bytes_per_sec: f64) -> String {
    if bytes_per_sec <= 0.0 {
        return "0 KB/s".to_string();
    }
    if bytes_per_sec < 1024.0 {
        return format!("{} B/s", bytes_per_sec.round() as u64);
    }
    if bytes_per_sec < 1024.0 * 1024.0 {
        return format!("{} KB/s", (bytes_per_sec / 1024.0).round() as u64);
    }
    format!("{:.1} MB/s", bytes_per_sec / (1024.0 * 1024.0))
}

pub fn format_transfer_size(sent: u64, total: u64) -> String {
    let sent_mb = sent as f64 / (1024.0 * 1024.0);
    if total > 0 {
        format!("{sent_mb:.1} / {:.1} MB", total as f64 / (1024.0 * 1024.0))
    } else {
        format!("{sent_mb:.1} MB")
    }
}

static STAGED_HAPS: OnceLock<Mutex<HashMap<String, StagedHapTransfer>>> = OnceLock::new();

fn staged_store() -> &'static Mutex<HashMap<String, StagedHapTransfer>> {
    STAGED_HAPS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn run_core_cli(args: &[&str]) -> Result<String, String> {
    let cli = storage::resolve_core_cli()
        .ok_or_else(|| "未找到 arkdock-core-cli 密码组件".to_string())?;
    let out = hdc::run_cmd_with_timeout(&cli, args, Duration::from_secs(15))?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).trim().to_string());
    }
    String::from_utf8(out.stdout).map_err(|e| e.to_string())
}

pub fn compute_hap_sha256(path: &Path) -> Result<String, String> {
    crate::updater::compute_file_sha256_native(path)
}

pub fn select_lan_fallback_peer<'a>(
    peers: &'a [LanPeerInfo],
    requested_udid: Option<&str>,
) -> Result<&'a LanPeerInfo, String> {
    let req = requested_udid.map(str::trim).filter(|s| !s.is_empty());
    if let Some(target) = req {
        if let Some(peer) = peers.iter().find(|p| p.device_udid.eq_ignore_ascii_case(target)) {
            if peer.has_lan_pair_key {
                return Ok(peer);
            }
            return Err("检测到手机端局域网在线，但尚未完成 6 位码安全配对，请先在「设备同步」完成配对后再推送".to_string());
        }
    }
    if let Some(peer) = peers.iter().find(|p| p.has_lan_pair_key) {
        return Ok(peer);
    }
    if !peers.is_empty() {
        return Err("检测到手机端局域网在线，但尚未完成 6 位码安全配对，请先在「设备同步」完成配对后再推送".to_string());
    }
    Err("未检测到在线设备，请先通过 USB/无线调试连接手机，或在手机端打开方舟坞保持局域网在线".to_string())
}

#[allow(clippy::too_many_arguments)]
pub fn stage_hap_transfer(
    device_udid: &str,
    hap_path: &Path,
    display_name: &str,
    bundle_name: &str,
    version_name: &str,
    is_self_update: bool,
    keep_original_bundle: bool,
) -> Result<PendingHapNotice, String> {
    let meta = std::fs::metadata(hap_path).map_err(|e| format!("读取待推送安装包失败: {e}"))?;
    let size_bytes = meta.len();
    if size_bytes < 4 {
        return Err("待推送安装包为空或已损坏".to_string());
    }
    let sha256 = compute_hap_sha256(hap_path)?;
    let transfer_id = lan_pair::generate_random_hex_32()
        .map(|h| h.chars().take(24).collect::<String>())
        .unwrap_or_else(|_| format!("hap{:x}", now_unix_secs()));
    let notice = PendingHapNotice {
        transfer_id: transfer_id.clone(),
        display_name: display_name.to_string(),
        bundle_name: bundle_name.to_string(),
        version_name: version_name.to_string(),
        size_bytes,
        sha256,
        is_self_update,
        keep_original_bundle,
    };
    let key = device_udid.trim().to_uppercase();
    if let Ok(mut map) = staged_store().lock() {
        let now = now_unix_secs();
        map.retain(|_, v| now.saturating_sub(v.created_at) <= HAP_TRANSFER_TTL_SECS);
        map.insert(
            key,
            StagedHapTransfer {
                device_udid: device_udid.trim().to_string(),
                notice: notice.clone(),
                file_path: hap_path.to_path_buf(),
                created_at: now,
                downloading_since: None,
                sent_bytes: Arc::new(AtomicU64::new(0)),
                ack: None,
            },
        );
    }
    Ok(notice)
}

pub fn peek_pending_hap_for_device(udid: &str) -> Option<PendingHapNotice> {
    let key = udid.trim().to_uppercase();
    if key.is_empty() {
        return None;
    }
    let now = now_unix_secs();
    let mut map = staged_store().lock().ok()?;
    map.retain(|_, v| now.saturating_sub(v.created_at) <= HAP_TRANSFER_TTL_SECS);
    let item = map.get(&key)?;
    if item.ack.is_some() {
        return None;
    }
    if let Some(dl_at) = item.downloading_since {
        if now.saturating_sub(dl_at) < HAP_DOWNLOAD_REANNOUNCE_SECS {
            return None;
        }
    }
    Some(item.notice.clone())
}

pub fn clear_staged_transfer(udid: &str, transfer_id: &str) {
    let key = udid.trim().to_uppercase();
    if let Ok(mut map) = staged_store().lock() {
        if map.get(&key).map(|v| v.notice.transfer_id == transfer_id).unwrap_or(false) {
            map.remove(&key);
        }
    }
}

pub fn verify_hap_hmac(pair_key: &str, message: &str, got_hex: &str) -> bool {
    if pair_key.len() != 64 || got_hex.len() != 64 {
        return false;
    }
    run_core_cli(&["lan-hmac", pair_key, message])
        .map(|h| h.trim().eq_ignore_ascii_case(got_hex))
        .unwrap_or(false)
}

pub fn handle_hap_pull_stream(body: &str) -> Result<(LanHttpBody, String), (u16, String)> {
    let val: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| (400, r#"{"ok":false,"error":"invalid hap pull json"}"#.to_string()))?;
    let udid = val.get("deviceUdid").and_then(|v| v.as_str()).unwrap_or("").trim();
    let tid = val.get("transferId").and_then(|v| v.as_str()).unwrap_or("").trim();
    let nonce = val.get("nonce").and_then(|v| v.as_str()).unwrap_or("").trim();
    let hmac = val.get("hmacHex").and_then(|v| v.as_str()).unwrap_or("").trim();
    if udid.is_empty() || tid.is_empty() || nonce.len() < 16 || hmac.len() != 64 {
        return Err((400, r#"{"ok":false,"error":"拉取参数不完整"}"#.to_string()));
    }
    let Some(pair_key) = lan_pair::get_device_lan_pair_key(udid) else {
        return Err((403, r#"{"ok":false,"error":"设备未完成安全配对"}"#.to_string()));
    };
    let msg = format!("ARKDOCK_HAP_PULL:{udid}:{tid}:{nonce}");
    if !verify_hap_hmac(&pair_key, &msg, hmac) {
        return Err((403, r#"{"ok":false,"error":"安装包拉取验签失败"}"#.to_string()));
    }
    let (file_path, sha256, total_size, sent_counter) = {
        let mut map = staged_store()
            .lock()
            .map_err(|_| (500, r#"{"ok":false,"error":"lock failed"}"#.to_string()))?;
        let key = udid.to_uppercase();
        let entry = map
            .get_mut(&key)
            .filter(|e| e.notice.transfer_id == tid && e.device_udid.eq_ignore_ascii_case(udid))
            .ok_or_else(|| (404, r#"{"ok":false,"error":"推送任务已失效或已完成"}"#.to_string()))?;
        entry.downloading_since = Some(now_unix_secs());
        entry.sent_bytes.store(0, Ordering::Relaxed);
        (
            entry.file_path.clone(),
            entry.notice.sha256.clone(),
            entry.notice.size_bytes,
            Arc::clone(&entry.sent_bytes),
        )
    };
    let file = std::fs::File::open(&file_path)
        .map_err(|e| (500, serde_json::json!({"ok": false, "error": format!("打开安装包失败: {e}")}).to_string()))?;
    let remaining = file.metadata().map(|m| m.len()).unwrap_or(total_size);
    let stream = TrackedFileBody { file, remaining, sent_bytes: sent_counter }.boxed();
    Ok((stream, sha256))
}

pub fn handle_hap_ack(body: &str) -> (u16, String) {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(body) else {
        return (400, r#"{"ok":false,"error":"invalid hap ack json"}"#.to_string());
    };
    let udid = val.get("deviceUdid").and_then(|v| v.as_str()).unwrap_or("").trim();
    let tid = val.get("transferId").and_then(|v| v.as_str()).unwrap_or("").trim();
    let nonce = val.get("nonce").and_then(|v| v.as_str()).unwrap_or("").trim();
    let hmac = val.get("hmacHex").and_then(|v| v.as_str()).unwrap_or("").trim();
    let status = val.get("status").and_then(|v| v.as_str()).unwrap_or("").trim();
    let message = val.get("message").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    if udid.is_empty() || tid.is_empty() || nonce.len() < 16 || hmac.len() != 64 || status.is_empty() {
        return (400, r#"{"ok":false,"error":"回执参数不完整"}"#.to_string());
    }
    let Some(pair_key) = lan_pair::get_device_lan_pair_key(udid) else {
        return (403, r#"{"ok":false,"error":"设备未完成安全配对"}"#.to_string());
    };
    let msg = format!("ARKDOCK_HAP_ACK:{udid}:{tid}:{nonce}:{status}");
    if !verify_hap_hmac(&pair_key, &msg, hmac) {
        return (403, r#"{"ok":false,"error":"回执验签失败"}"#.to_string());
    }
    if let Ok(mut map) = staged_store().lock() {
        let key = udid.to_uppercase();
        if let Some(entry) = map.get_mut(&key) {
            if entry.notice.transfer_id == tid {
                entry.ack = Some(HapTransferAck {
                    ok: status == "received",
                    message,
                });
            }
        }
    }
    (200, r#"{"ok":true}"#.to_string())
}

pub fn wait_for_hap_transfer_ack<F: FnMut(HapTransferProgress)>(
    udid: &str,
    transfer_id: &str,
    timeout: Duration,
    mut on_progress: F,
) -> Result<HapTransferAck, String> {
    let key = udid.trim().to_uppercase();
    let deadline = Instant::now() + timeout;
    let mut last_sent: u64 = 0;
    let mut last_tick = Instant::now();
    let mut smoothed_speed: f64 = 0.0;
    let mut started_emit = false;
    let mut last_emitted_pct: u8 = 255;
    let mut last_verifying = false;

    while Instant::now() < deadline {
        let snap = staged_store().lock().ok().and_then(|mut map| {
            let entry = map.get(&key)?;
            if entry.notice.transfer_id != transfer_id {
                return None;
            }
            if let Some(ack) = entry.ack.clone() {
                map.remove(&key);
                return Some((None, Some(ack)));
            }
            let downloading = entry.downloading_since.is_some();
            let sent = entry.sent_bytes.load(Ordering::Relaxed);
            let total = entry.notice.size_bytes;
            Some((Some((downloading, sent, total)), None))
        });

        if let Some((progress_opt, ack_opt)) = snap {
            if let Some(ack) = ack_opt {
                return Ok(ack);
            }
            if let Some((downloading, sent, total)) = progress_opt {
                if downloading {
                    let now = Instant::now();
                    let dt = now.duration_since(last_tick).as_secs_f64();
                    if dt >= 0.15 && sent >= last_sent {
                        let inst = (sent - last_sent) as f64 / dt;
                        smoothed_speed = if smoothed_speed > 0.0 {
                            smoothed_speed * 0.65 + inst * 0.35
                        } else {
                            inst
                        };
                        last_sent = sent;
                        last_tick = now;
                    }
                    let pct = if total > 0 {
                        ((sent.saturating_mul(100)) / total).min(100) as u8
                    } else {
                        0
                    };
                    let verifying = total > 0 && sent >= total;
                    if !started_emit || pct != last_emitted_pct || verifying != last_verifying || sent > 0 {
                        started_emit = true;
                        last_emitted_pct = pct;
                        last_verifying = verifying;
                        on_progress(HapTransferProgress {
                            percent: pct,
                            speed_label: format_transfer_speed(smoothed_speed),
                            size_label: format_transfer_size(sent, total),
                            verifying,
                        });
                    }
                }
            }
        }
        thread::sleep(Duration::from_millis(200));
    }
    clear_staged_transfer(udid, transfer_id);
    Err("等待手机端接收安装包超时（请确认手机端方舟坞保持前台在线）".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn peer(udid: &str, paired_key: bool) -> LanPeerInfo {
        LanPeerInfo {
            device_udid: udid.to_string(),
            short_udid: udid[..8.min(udid.len())].to_string(),
            model: "HUAWEI Phone".to_string(),
            ip: "192.168.1.55".to_string(),
            port: 18997,
            paired: paired_key,
            has_lan_pair_key: paired_key,
            app_version: Some("2.0.0".to_string()),
            app_version_code: Some(2000003),
            channel: Some("lan".to_string()),
            last_seen_at: now_unix_secs(),
        }
    }

    #[test]
    fn select_lan_fallback_peer_checks_online_and_paired_state() {
        assert!(select_lan_fallback_peer(&[], None).is_err());
        let unpaired = vec![peer("UDID_A", false)];
        assert!(select_lan_fallback_peer(&unpaired, None).unwrap_err().contains("安全配对"));
        let paired = vec![peer("UDID_B", true)];
        let picked = select_lan_fallback_peer(&paired, None).expect("should pick paired LAN peer");
        assert_eq!(picked.device_udid, "UDID_B");
    }

    #[test]
    fn stage_and_peek_hap_transfer_and_hmac_verification() {
        let tmp = std::env::temp_dir().join("arkdock_hap_transfer_unit.hap");
        std::fs::write(&tmp, b"PK\x03\x04fake_hap_payload").unwrap();
        let udid = "UNIT_TEST_HAP_TRANSFER_UDID";
        let notice = stage_hap_transfer(udid, &tmp, "DemoApp", "com.demo.app", "1.2.3", false, true).unwrap();
        assert_eq!(notice.sha256.len(), 64);
        let peeked = peek_pending_hap_for_device(udid).expect("pending notice should be visible");
        assert_eq!(peeked.transfer_id, notice.transfer_id);
        clear_staged_transfer(udid, &notice.transfer_id);
        assert!(peek_pending_hap_for_device(udid).is_none());
        let _ = std::fs::remove_file(&tmp);

        if storage::resolve_core_cli().is_some() {
            let key = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
            let msg = format!("ARKDOCK_HAP_PULL:{udid}:{}:nonce1234567890abcd", notice.transfer_id);
            let mac = run_core_cli(&["lan-hmac", key, &msg]).unwrap().trim().to_string();
            assert!(verify_hap_hmac(key, &msg, &mac));
            assert!(!verify_hap_hmac(key, "tampered", &mac));
        }
    }
}

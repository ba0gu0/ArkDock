use crate::commands::sync_envelope::build_sync_repos_and_apps;
use crate::sync_ack::LanPeerInfo;
use crate::{hdc, lan_pair, storage};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone)]
pub struct PendingPullTask {
    pub task_id: String,
    pub require_confirm: bool,
    pub created_at: u64,
}

static PENDING_PULLS: OnceLock<Mutex<HashMap<String, PendingPullTask>>> = OnceLock::new();

fn pending_store() -> &'static Mutex<HashMap<String, PendingPullTask>> {
    PENDING_PULLS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub fn enqueue_pending_sync(udid: &str, task_id: String, require_confirm: bool) {
    let key = udid.trim().to_uppercase();
    if key.is_empty() {
        return;
    }
    if let Ok(mut map) = pending_store().lock() {
        let now = now_unix_secs();
        map.retain(|_, t| now.saturating_sub(t.created_at) <= 120);
        map.insert(
            key,
            PendingPullTask {
                task_id,
                require_confirm,
                created_at: now,
            },
        );
    }
}

pub fn peek_pending_sync(udid: &str) -> Option<PendingPullTask> {
    let key = udid.trim().to_uppercase();
    if key.is_empty() {
        return None;
    }
    if let Ok(mut map) = pending_store().lock() {
        let now = now_unix_secs();
        map.retain(|_, t| now.saturating_sub(t.created_at) <= 120);
        return map.get(&key).cloned();
    }
    None
}

pub fn take_pending_sync(udid: &str, task_id: Option<&str>) -> Option<PendingPullTask> {
    let key = udid.trim().to_uppercase();
    if key.is_empty() {
        return None;
    }
    if let Ok(mut map) = pending_store().lock() {
        let should_take = match (map.get(&key), task_id) {
            (Some(t), Some(want)) if !want.is_empty() => t.task_id == want,
            (Some(_), _) => true,
            _ => false,
        };
        if should_take {
            return map.remove(&key);
        }
    }
    None
}

pub fn clear_pending_sync(udid: &str, task_id: &str) {
    let key = udid.trim().to_uppercase();
    if let Ok(mut map) = pending_store().lock() {
        if map.get(&key).map(|t| t.task_id == task_id).unwrap_or(false) {
            map.remove(&key);
        }
    }
}

fn fnv1a_64_hex(parts: &[String]) -> String {
    let mut hash: u64 = 0xcbf29ce484222325;
    for part in parts {
        for b in part.as_bytes() {
            hash ^= *b as u64;
            hash = hash.wrapping_mul(0x100000001b3);
        }
        hash ^= 0x1f;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    format!("{hash:016x}")
}

/// 计算 PC 侧软件源 + 目标设备托管清单的纯本地 SQLite 轻量数据修订号（<1ms，绝不触发网络或 hdc 子进程）
pub fn compute_pc_data_rev(device_udid: &str) -> String {
    let repos = storage::load_repos();
    let managed = storage::load_managed_apps_for_device(Some(device_udid));
    let mut parts: Vec<String> = Vec::with_capacity(repos.len() + managed.len());
    for r in &repos {
        parts.push(format!("R:{}|{}|{}", r.name, r.url, r.apps));
    }
    for m in &managed {
        parts.push(format!(
            "M:{}|{}|{}|{}|{}",
            m.bundle_name, m.version_name, m.days_left, m.status, m.auto_renew
        ));
    }
    parts.sort();
    fnv1a_64_hex(&parts)
}

pub fn decide_sync_needed(
    paired: bool,
    has_pair_key: bool,
    last_synced_pc_rev: &str,
    current_pc_rev: &str,
    has_pending_task: bool,
) -> bool {
    if has_pending_task {
        return true;
    }
    if !paired || !has_pair_key {
        return false;
    }
    let prev = last_synced_pc_rev.trim();
    !prev.is_empty() && prev != current_pc_rev
}

pub fn handle_heartbeat_request(
    body: &str,
    remote_ip: String,
    lan_ip: &str,
    lan_port: u16,
    peers: &Arc<Mutex<HashMap<String, LanPeerInfo>>>,
) -> String {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(body) else {
        return r#"{"ok":false,"error":"invalid heartbeat json"}"#.to_string();
    };
    let udid = val
        .get("deviceUdid")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    if udid.is_empty() {
        return r#"{"ok":false,"error":"missing deviceUdid"}"#.to_string();
    }
    let model = val
        .get("model")
        .and_then(|v| v.as_str())
        .unwrap_or("HarmonyOS Device")
        .trim()
        .to_string();
    let app_version = val
        .get("appVersion")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let app_version_code = val.get("appVersionCode").and_then(|v| v.as_u64()).filter(|&c| c > 0);
    let channel = val
        .get("channel")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| {
            if remote_ip == "127.0.0.1" {
                "usb_rport".to_string()
            } else {
                "lan".to_string()
            }
        });
    let last_synced_pc_rev = val
        .get("lastSyncedPcRev")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let mobile_has_key = val
        .get("hasLanPairKey")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);

    let known = storage::load_known_devices();
    let paired = known
        .iter()
        .any(|k| k.udid.eq_ignore_ascii_case(&udid) && k.bootstrapped);
    let pc_has_key = lan_pair::get_device_lan_pair_key(&udid).is_some();

    if let Ok(mut map) = peers.lock() {
        let peer_key = udid.to_uppercase();
        let prev_ip = map
            .get(&peer_key)
            .or_else(|| map.get(&udid))
            .map(|p| p.ip.clone())
            .filter(|ip| !ip.is_empty() && ip != "127.0.0.1");
        let recorded_ip = if remote_ip != "127.0.0.1" && !remote_ip.is_empty() {
            remote_ip
        } else {
            prev_ip.unwrap_or_else(|| "127.0.0.1".to_string())
        };
        map.insert(
            peer_key,
            LanPeerInfo {
                short_udid: hdc::shorten_udid(&udid),
                device_udid: udid.clone(),
                model: if model.is_empty() {
                    "HarmonyOS Device".to_string()
                } else {
                    model
                },
                ip: recorded_ip,
                port: 18997,
                paired,
                has_lan_pair_key: pc_has_key,
                app_version,
                app_version_code,
                channel: Some(channel),
                last_seen_at: now_unix_secs(),
            },
        );
    }

    let pc_rev = compute_pc_data_rev(&udid);
    let pending = peek_pending_sync(&udid);
    let sync_needed = decide_sync_needed(
        paired,
        pc_has_key && mobile_has_key,
        &last_synced_pc_rev,
        &pc_rev,
        pending.is_some(),
    );

    let pending_hap = if pc_has_key && mobile_has_key {
        crate::hap_transfer::peek_pending_hap_for_device(&udid)
    } else {
        None
    };
    let (pending_pin_pair, pending_pin_confirm) = lan_pair::peek_pending_pair_for_heartbeat(&udid);

    serde_json::json!({
        "ok": true,
        "pcIp": lan_ip,
        "pcPort": lan_port,
        "pcRev": pc_rev,
        "paired": paired,
        "hasLanPairKey": pc_has_key,
        "syncNeeded": sync_needed,
        "pendingTaskId": pending.as_ref().map(|t| t.task_id.clone()),
        "requireConfirm": pending.as_ref().map(|t| t.require_confirm).unwrap_or(false),
        "pendingHap": pending_hap,
        "pendingPinPair": pending_pin_pair,
        "pendingPinConfirm": pending_pin_confirm
    })
    .to_string()
}

fn run_core_cli(args: &[&str]) -> Result<String, String> {
    let cli = storage::resolve_core_cli()
        .ok_or_else(|| "未找到 arkdock-core-cli 密码组件".to_string())?;
    let out = hdc::run_cmd_with_timeout(&cli, args, Duration::from_secs(10))?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).trim().to_string());
    }
    String::from_utf8(out.stdout).map_err(|e| e.to_string())
}

pub struct QrReconnectVerdict {
    pub already_paired: bool,
    pub pc_proof_hex: Option<String>,
}

pub fn verify_qr_reconnect_with_key(
    pair_key: &str, udid: &str, qr_token: &str, pair_proof_hex: &str,
) -> Option<String> {
    if pair_key.len() != 64 || pair_proof_hex.len() != 64 || udid.is_empty() || qr_token.is_empty() {
        return None;
    }
    let msg = format!("ARKDOCK_QR_RECONNECT:{udid}:{qr_token}");
    let expected = run_core_cli(&["lan-hmac", pair_key, &msg]).ok()?.trim().to_string();
    if !expected.eq_ignore_ascii_case(pair_proof_hex) {
        return None;
    }
    let pc_msg = format!("ARKDOCK_QR_PC_OK:{udid}:{qr_token}");
    run_core_cli(&["lan-hmac", pair_key, &pc_msg]).ok().map(|s| s.trim().to_string()).filter(|s| s.len() == 64)
}

pub fn verify_qr_reconnect_proof(
    udid: &str, model: &str, qr_token: &str, mobile_has_key: bool, pair_proof_hex: &str,
) -> QrReconnectVerdict {
    let (clean_udid, clean_proof) = (udid.trim(), pair_proof_hex.trim());
    if !mobile_has_key || clean_proof.len() != 64 || qr_token.trim().is_empty() || clean_udid.is_empty() {
        return QrReconnectVerdict { already_paired: false, pc_proof_hex: None };
    }
    if let Some(direct_key) = lan_pair::get_device_lan_pair_key(clean_udid) {
        if let Some(pc_proof) = verify_qr_reconnect_with_key(&direct_key, clean_udid, qr_token, clean_proof) {
            let _ = lan_pair::set_device_lan_pair_key(clean_udid, model, &direct_key);
            return QrReconnectVerdict { already_paired: true, pc_proof_hex: Some(pc_proof) };
        }
    }
    for (_, candidate_key) in lan_pair::list_all_device_lan_pair_keys() {
        if let Some(pc_proof) = verify_qr_reconnect_with_key(&candidate_key, clean_udid, qr_token, clean_proof) {
            let _ = lan_pair::set_device_lan_pair_key(clean_udid, model, &candidate_key);
            return QrReconnectVerdict { already_paired: true, pc_proof_hex: Some(pc_proof) };
        }
    }
    QrReconnectVerdict { already_paired: false, pc_proof_hex: None }
}

pub fn handle_sync_pull_request(body: &str, lan_ip: &str, lan_port: u16) -> (u16, String) {
    let Ok(val) = serde_json::from_str::<serde_json::Value>(body) else {
        return (400, r#"{"ok":false,"error":"invalid sync pull json"}"#.to_string());
    };
    let udid = val
        .get("deviceUdid")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let phone_nonce = val
        .get("nonce")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let hmac_hex = val
        .get("hmacHex")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let req_task_id = val
        .get("taskId")
        .and_then(|v| v.as_str())
        .map(|s| s.trim())
        .filter(|s| !s.is_empty());

    if udid.is_empty() || phone_nonce.len() < 16 || hmac_hex.len() != 64 {
        return (400, r#"{"ok":false,"error":"拉取参数不完整"}"#.to_string());
    }
    let Some(pair_key) = lan_pair::get_device_lan_pair_key(&udid) else {
        return (
            403,
            r#"{"ok":false,"error":"设备尚未配对 lanPairKey，拒绝增量拉取"}"#.to_string(),
        );
    };

    let expected_msg = format!("ARKDOCK_PULL:{udid}:{phone_nonce}");
    let Ok(expected_hmac) = run_core_cli(&["lan-hmac", &pair_key, &expected_msg]) else {
        return (500, r#"{"ok":false,"error":"服务端 HMAC 计算失败"}"#.to_string());
    };
    if !expected_hmac.trim().eq_ignore_ascii_case(&hmac_hex) {
        return (403, r#"{"ok":false,"error":"拉取签名验签失败"}"#.to_string());
    }

    let pending = take_pending_sync(&udid, req_task_id);
    let task_id = pending
        .as_ref()
        .map(|t| t.task_id.clone())
        .unwrap_or_else(|| format!("auto_{:x}", now_unix_secs()));
    let require_confirm = pending.as_ref().map(|t| t.require_confirm).unwrap_or(false);
    let pc_rev = compute_pc_data_rev(&udid);
    let (repos, store_apps) = build_sync_repos_and_apps(Some(&udid));
    let managed = storage::load_managed_apps_for_device(Some(&udid));
    let lan_ack_url = if lan_port > 0 && !lan_ip.starts_with("127.") {
        Some(format!("http://{lan_ip}:{lan_port}/api/ack"))
    } else {
        None
    };

    let envelope = serde_json::json!({
        "schemaVersion": 3,
        "taskId": task_id,
        "channel": "client_pull",
        "deviceUdid": udid,
        "transport": "lan_wifi",
        "syncMode": "bidirectional_sync",
        "requireConfirm": require_confirm,
        "syncCredentials": false,
        "lanIp": lan_ip,
        "lanPort": lan_port,
        "lanAckUrl": lan_ack_url,
        "repos": repos,
        "storeApps": store_apps,
        "managedApps": managed,
        "sentAt": now_unix_secs()
    })
    .to_string();

    let Ok(pc_nonce) = lan_pair::generate_random_hex_32() else {
        return (500, r#"{"ok":false,"error":"生成会话随机数失败"}"#.to_string());
    };
    let session_nonce = format!("{}:{phone_nonce}", &pc_nonce[..32.min(pc_nonce.len())]);
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let tmp_pt = std::env::temp_dir().join(format!("arkdock_pull_{stamp}.json"));
    if std::fs::write(&tmp_pt, &envelope).is_err() {
        return (500, r#"{"ok":false,"error":"写入加密临时文件失败"}"#.to_string());
    }
    let sealed_res = run_core_cli(&[
        "lan-seal",
        &pair_key,
        &session_nonce,
        tmp_pt.to_str().unwrap_or(""),
    ]);
    let _ = std::fs::remove_file(&tmp_pt);
    let Ok(sealed_raw) = sealed_res else {
        return (500, r#"{"ok":false,"error":"加密增量同步包失败"}"#.to_string());
    };
    let Ok(sealed) = serde_json::from_str::<serde_json::Value>(sealed_raw.trim()) else {
        return (500, r#"{"ok":false,"error":"加密输出解析失败"}"#.to_string());
    };

    let resp = serde_json::json!({
        "ok": true,
        "encrypted": true,
        "taskId": task_id,
        "pcRev": pc_rev,
        "requireConfirm": require_confirm,
        "nonce": session_nonce,
        "ivB64": sealed.get("ivB64").and_then(|v| v.as_str()).unwrap_or(""),
        "ctB64": sealed.get("ctB64").and_then(|v| v.as_str()).unwrap_or(""),
        "tagB64": sealed.get("tagB64").and_then(|v| v.as_str()).unwrap_or("")
    })
    .to_string();
    (200, resp)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decide_sync_needed_only_triggers_on_revision_change_or_pending_task() {
        // 首次建立基线（last_synced_pc_rev 为空）不主动触发冗余全量同步
        assert!(!decide_sync_needed(true, true, "", "a1b2c3", false));
        // 数据指纹未变化 → 只做存活探测，不同步
        assert!(!decide_sync_needed(true, true, "a1b2c3", "a1b2c3", false));
        // 数据指纹变化且已配对 → 触发静默增量同步
        assert!(decide_sync_needed(true, true, "a1b2c3", "d4e5f6", false));
        // 未配对密钥 → 不触发自动同步
        assert!(!decide_sync_needed(true, false, "a1b2c3", "d4e5f6", false));
        // PC 用户手动发起的排队同步任务 → 立即通知拉取
        assert!(decide_sync_needed(true, true, "a1b2c3", "a1b2c3", true));
    }

    #[test]
    fn pending_sync_queue_enqueue_peek_and_take_roundtrip() {
        let udid = "TEST_UDID_PENDING_ROUNDTRIP_0001";
        enqueue_pending_sync(udid, "lan_task_99".to_string(), false);
        let peeked = peek_pending_sync(udid).expect("pending task should exist");
        assert_eq!(peeked.task_id, "lan_task_99");
        assert!(!peeked.require_confirm);
        let taken = take_pending_sync(udid, Some("lan_task_99")).expect("should take exact task");
        assert_eq!(taken.task_id, "lan_task_99");
        assert!(peek_pending_sync(udid).is_none());
    }

    #[test]
    fn qr_reconnect_hmac_verifies_paired_key_and_rejects_mismatch() {
        if storage::resolve_core_cli().is_none() { return; }
        let key = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        let wrong = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";
        let (udid, token) = ("TEST_DEVICE_UDID_RECONNECT", "abcdef0123456789abcdef0123456789");
        let phone_proof = run_core_cli(&["lan-hmac", key, &format!("ARKDOCK_QR_RECONNECT:{udid}:{token}")]).unwrap().trim().to_string();
        let expected_pc = run_core_cli(&["lan-hmac", key, &format!("ARKDOCK_QR_PC_OK:{udid}:{token}")]).unwrap().trim().to_string();
        assert_eq!(verify_qr_reconnect_with_key(key, udid, token, &phone_proof).as_deref(), Some(expected_pc.as_str()));
        assert!(verify_qr_reconnect_with_key(wrong, udid, token, &phone_proof).is_none());
        assert!(verify_qr_reconnect_with_key(key, udid, "other_token", &phone_proof).is_none());
    }
}

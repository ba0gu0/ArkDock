use crate::lan_pair::{
    run_core_cli, set_device_lan_pair_key, LanPinPairConfirmResult, LanPinPairInitResult,
};
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone)]
struct PollPinPairSession {
    request_id: String,
    created_at: Instant,
    session_id: Option<String>,
    phone_pub_hex: Option<String>,
    salt_hex: Option<String>,
    expires_at: u64,
    confirm_seq: u64,
    pc_pub_hex: Option<String>,
    pin_proof_hex: Option<String>,
    ack_seq: u64,
    ack_ok: Option<bool>,
    ack_phone_proof: Option<String>,
    ack_error: Option<String>,
}

static POLL_PAIR_SESSIONS: OnceLock<Mutex<HashMap<String, PollPinPairSession>>> = OnceLock::new();

fn poll_pair_store() -> &'static Mutex<HashMap<String, PollPinPairSession>> {
    POLL_PAIR_SESSIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn next_request_id() -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("pair_{nanos:x}")
}

/// 心跳回包查询：通知在线手机端有待生成的 6 位配对码请求或待校验的配对确认包（全程 App -> PC :18996 单向轮询）
pub fn peek_pending_pair_for_heartbeat(
    udid: &str,
) -> (Option<serde_json::Value>, Option<serde_json::Value>) {
    let key = udid.trim().to_uppercase();
    if key.is_empty() {
        return (None, None);
    }
    let Ok(mut map) = poll_pair_store().lock() else {
        return (None, None);
    };
    map.retain(|_, s| s.created_at.elapsed() <= Duration::from_secs(90));
    let Some(sess) = map.get(&key) else {
        return (None, None);
    };
    if sess.session_id.is_none() {
        return (
            Some(serde_json::json!({ "requestId": sess.request_id })),
            None,
        );
    }
    if sess.confirm_seq > sess.ack_seq {
        if let (Some(sid), Some(pub_hex), Some(proof_hex)) = (
            sess.session_id.as_ref(),
            sess.pc_pub_hex.as_ref(),
            sess.pin_proof_hex.as_ref(),
        ) {
            return (
                None,
                Some(serde_json::json!({
                    "sessionId": sid,
                    "confirmSeq": sess.confirm_seq,
                    "pcPubHex": pub_hex,
                    "pinProofHex": proof_hex
                })),
            );
        }
    }
    (None, None)
}

/// 手机端主动 POST /api/pair/offer 上传 6 位码会话的公钥与盐值
pub fn handle_phone_pair_offer(body: &str) -> (u16, String) {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(body) else {
        return (400, r#"{"ok":false,"error":"invalid pair offer json"}"#.to_string());
    };
    let udid = v.get("deviceUdid").and_then(|x| x.as_str()).unwrap_or("").trim().to_uppercase();
    let req_id = v.get("requestId").and_then(|x| x.as_str()).unwrap_or("").trim();
    let session_id = v.get("sessionId").and_then(|x| x.as_str()).unwrap_or("").trim().to_string();
    let phone_pub = v.get("phonePubHex").and_then(|x| x.as_str()).unwrap_or("").trim().to_string();
    let salt_hex = v.get("saltHex").and_then(|x| x.as_str()).unwrap_or("").trim().to_string();
    let expires_at = v.get("expiresAt").and_then(|x| x.as_u64()).unwrap_or(0);
    if udid.is_empty() || session_id.is_empty() || phone_pub.is_empty() || salt_hex.is_empty() {
        return (400, r#"{"ok":false,"error":"missing pair offer fields"}"#.to_string());
    }
    if let Ok(mut map) = poll_pair_store().lock() {
        if let Some(sess) = map.get_mut(&udid) {
            if req_id.is_empty() || sess.request_id == req_id {
                sess.session_id = Some(session_id);
                sess.phone_pub_hex = Some(phone_pub);
                sess.salt_hex = Some(salt_hex);
                sess.expires_at = expires_at;
                sess.created_at = Instant::now();
                return (200, r#"{"ok":true}"#.to_string());
            }
        }
    }
    (404, r#"{"ok":false,"error":"no matching pending pair request"}"#.to_string())
}

/// 手机端主动 POST /api/pair/confirm-ack 回传 6 位码校验结果与手机端 ECDH 互证签名
pub fn handle_phone_pair_confirm_ack(body: &str) -> (u16, String) {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(body) else {
        return (400, r#"{"ok":false,"error":"invalid pair confirm ack json"}"#.to_string());
    };
    let udid = v.get("deviceUdid").and_then(|x| x.as_str()).unwrap_or("").trim().to_uppercase();
    let session_id = v.get("sessionId").and_then(|x| x.as_str()).unwrap_or("").trim();
    let confirm_seq = v.get("confirmSeq").and_then(|x| x.as_u64()).unwrap_or(0);
    let ok = v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false);
    let phone_proof = v.get("phoneProofHex").and_then(|x| x.as_str()).unwrap_or("").trim().to_string();
    let err_msg = v.get("error").and_then(|x| x.as_str()).unwrap_or("").trim().to_string();
    if udid.is_empty() || session_id.is_empty() {
        return (400, r#"{"ok":false,"error":"missing ack fields"}"#.to_string());
    }
    if let Ok(mut map) = poll_pair_store().lock() {
        if let Some(sess) = map.get_mut(&udid) {
            if sess.session_id.as_deref() == Some(session_id) {
                sess.ack_seq = if confirm_seq > 0 { confirm_seq } else { sess.confirm_seq };
                sess.ack_ok = Some(ok);
                sess.ack_phone_proof = if phone_proof.is_empty() { None } else { Some(phone_proof) };
                sess.ack_error = if err_msg.is_empty() { None } else { Some(err_msg) };
                return (200, r#"{"ok":true}"#.to_string());
            }
        }
    }
    (404, r#"{"ok":false,"error":"no matching pair session"}"#.to_string())
}

pub fn start_lan_pin_pair(
    _peer_ip: &str,
    _peer_port: u16,
    device_udid: &str,
) -> Result<LanPinPairInitResult, String> {
    let key = device_udid.trim().to_uppercase();
    if key.is_empty() {
        return Err("缺少目标设备 UDID".to_string());
    }
    let req_id = next_request_id();
    {
        let mut map = poll_pair_store()
            .lock()
            .map_err(|_| "配对状态锁异常".to_string())?;
        map.retain(|_, s| s.created_at.elapsed() <= Duration::from_secs(90));
        map.insert(
            key.clone(),
            PollPinPairSession {
                request_id: req_id.clone(),
                created_at: Instant::now(),
                session_id: None,
                phone_pub_hex: None,
                salt_hex: None,
                expires_at: 0,
                confirm_seq: 0,
                pc_pub_hex: None,
                pin_proof_hex: None,
                ack_seq: 0,
                ack_ok: None,
                ack_phone_proof: None,
                ack_error: None,
            },
        );
    }

    let deadline = Instant::now() + Duration::from_secs(12);
    loop {
        if let Ok(map) = poll_pair_store().lock() {
            if let Some(sess) = map.get(&key) {
                if sess.request_id == req_id {
                    if let (Some(sid), Some(pub_hex), Some(salt_hex)) = (
                        sess.session_id.clone(),
                        sess.phone_pub_hex.clone(),
                        sess.salt_hex.clone(),
                    ) {
                        return Ok(LanPinPairInitResult {
                            session_id: sid,
                            phone_pub_hex: pub_hex,
                            salt_hex,
                            expires_at: sess.expires_at,
                        });
                    }
                }
            }
        }
        if Instant::now() >= deadline {
            if let Ok(mut map) = poll_pair_store().lock() {
                if map.get(&key).map(|s| s.request_id.as_str()) == Some(req_id.as_str()) {
                    map.remove(&key);
                }
            }
            return Err("等待手机端心跳拉取配对请求超时（请保持手机端方舟坞在前台且与电脑处于同一 Wi-Fi 后重试）".to_string());
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}

#[allow(clippy::too_many_arguments)]
pub fn confirm_lan_pin_pair(
    _peer_ip: &str,
    _peer_port: u16,
    device_udid: &str,
    model: &str,
    session_id: &str,
    phone_pub_hex: &str,
    salt_hex: &str,
    pin6: &str,
) -> Result<LanPinPairConfirmResult, String> {
    let clean_pin = pin6.trim();
    if clean_pin.len() != 6 || !clean_pin.chars().all(|c| c.is_ascii_digit()) {
        return Err("请输入手机屏幕上显示的 6 位数字配对码".to_string());
    }
    let kp_raw = run_core_cli(&["lan-ecdh-gen"])?;
    let kp: serde_json::Value = serde_json::from_str(kp_raw.trim()).map_err(|e| e.to_string())?;
    let pc_priv = kp.get("privHex").and_then(|x| x.as_str()).unwrap_or("");
    let pc_pub = kp.get("pubHex").and_then(|x| x.as_str()).unwrap_or("");

    let drv_raw = run_core_cli(&["lan-ecdh-derive", pc_priv, phone_pub_hex, clean_pin, salt_hex])?;
    let drv: serde_json::Value = serde_json::from_str(drv_raw.trim()).map_err(|e| e.to_string())?;
    let pin_proof = drv.get("pinProofHex").and_then(|x| x.as_str()).unwrap_or("");
    let expected_phone_proof = drv.get("phoneProofHex").and_then(|x| x.as_str()).unwrap_or("");
    let lan_pair_key = drv.get("lanPairKeyHex").and_then(|x| x.as_str()).unwrap_or("");

    let key = device_udid.trim().to_uppercase();
    let target_seq = {
        let mut map = poll_pair_store()
            .lock()
            .map_err(|_| "配对状态锁异常".to_string())?;
        let sess = map
            .get_mut(&key)
            .filter(|s| s.session_id.as_deref() == Some(session_id))
            .ok_or_else(|| "配对会话已过期或不存在，请重新点击「配对码连接」".to_string())?;
        sess.confirm_seq += 1;
        sess.pc_pub_hex = Some(pc_pub.to_string());
        sess.pin_proof_hex = Some(pin_proof.to_string());
        sess.ack_ok = None;
        sess.ack_phone_proof = None;
        sess.ack_error = None;
        sess.created_at = Instant::now();
        sess.confirm_seq
    };

    let deadline = Instant::now() + Duration::from_secs(15);
    loop {
        if let Ok(mut map) = poll_pair_store().lock() {
            if let Some(sess) = map.get(&key) {
                if sess.session_id.as_deref() == Some(session_id) && sess.ack_seq == target_seq {
                    let ok = sess.ack_ok.unwrap_or(false);
                    let got_proof = sess.ack_phone_proof.clone().unwrap_or_default();
                    let err_msg = sess
                        .ack_error
                        .clone()
                        .unwrap_or_else(|| "6 位配对码校验失败或已过期".to_string());
                    if ok {
                        map.remove(&key);
                        if !got_proof.eq_ignore_ascii_case(expected_phone_proof) {
                            return Err("手机端 ECDH 回包验签失败，疑似中间人伪造节点，已中断配对".to_string());
                        }
                        set_device_lan_pair_key(device_udid, model, lan_pair_key)?;
                        return Ok(LanPinPairConfirmResult {
                            ok: true,
                            device_udid: device_udid.to_string(),
                            message: "已完成 ECDH + 6 位码双向认证并持久化 lanPairKey".to_string(),
                        });
                    }
                    if err_msg.contains("锁定") || err_msg.contains("过期") || err_msg.contains("不存在") {
                        map.remove(&key);
                    }
                    return Err(err_msg);
                }
            }
        }
        if Instant::now() >= deadline {
            return Err("等待手机端回传 6 位码校验结果超时，请确认手机端仍在前台后重试".to_string());
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unidirectional_poll_pair_offer_roundtrip() {
        let udid = "TEST_UNIDIR_PAIR_UDID_001";
        let handle = std::thread::spawn(move || start_lan_pin_pair("", 0, udid));
        let mut req_id = String::new();
        for _ in 0..30 {
            if let (Some(pending), _) = peek_pending_pair_for_heartbeat(udid) {
                req_id = pending["requestId"].as_str().unwrap_or("").to_string();
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(!req_id.is_empty());
        let offer = serde_json::json!({
            "requestId": req_id,
            "deviceUdid": udid,
            "sessionId": "sess_1",
            "phonePubHex": "04aabb",
            "saltHex": "0123456789abcdef",
            "expiresAt": 9999999999u64
        })
        .to_string();
        assert_eq!(handle_phone_pair_offer(&offer).0, 200);
        let init = handle.join().unwrap().expect("start_lan_pin_pair should receive phone offer");
        assert_eq!(init.session_id, "sess_1");
        assert_eq!(init.phone_pub_hex, "04aabb");
    }
}

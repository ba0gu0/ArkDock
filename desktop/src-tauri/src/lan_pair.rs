use crate::db::SqlParam;
use crate::{hdc, storage};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LanPinPairInitResult {
    pub session_id: String,
    pub phone_pub_hex: String,
    pub salt_hex: String,
    pub expires_at: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LanPinPairConfirmResult {
    pub ok: bool,
    pub device_udid: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct QrPairTokenInfo {
    pub token: String,
    pub expires_at: u64,
    pub ttl_secs: u64,
    pub ips: Vec<String>,
    pub port: u16,
}

static QR_PAIR_TOKENS: OnceLock<Mutex<HashMap<String, u64>>> = OnceLock::new();

fn qr_token_store() -> &'static Mutex<HashMap<String, u64>> {
    QR_PAIR_TOKENS.get_or_init(|| Mutex::new(HashMap::new()))
}

pub fn create_qr_pair_token(ips: Vec<String>, port: u16) -> Result<QrPairTokenInfo, String> {
    let token = generate_random_hex_32()
        .map(|h| h.chars().take(32).collect::<String>())
        .unwrap_or_else(|_| {
            let nanos = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0);
            format!("{:032x}", nanos ^ ((std::process::id() as u128) << 64))
        });
    let ttl_secs: u64 = 180;
    let now = storage::now_unix_secs();
    let expires_at = now + ttl_secs;
    if let Ok(mut map) = qr_token_store().lock() {
        map.retain(|_, exp| *exp > now);
        map.insert(token.clone(), expires_at);
    }
    Ok(QrPairTokenInfo { token, expires_at, ttl_secs, ips, port })
}

pub fn consume_qr_token(token: &str) -> bool {
    let clean = token.trim();
    if clean.is_empty() {
        return false;
    }
    let now = storage::now_unix_secs();
    if let Ok(mut map) = qr_token_store().lock() {
        map.retain(|_, exp| *exp > now);
        if let Some(exp) = map.remove(clean) {
            return exp > now;
        }
    }
    false
}

pub fn get_device_lan_pair_key(udid: &str) -> Option<String> {
    let target = udid.trim();
    if target.is_empty() {
        return None;
    }
    crate::db::with_db(|conn| {
        let rows = conn.query_map(
            "SELECT lan_pair_key FROM known_devices WHERE LOWER(udid) = LOWER(?1) LIMIT 1",
            &[SqlParam::Text(target)],
            |r| r.get_opt_text(0),
        )?;
        Ok(rows.into_iter().flatten().next())
    })
    .ok()
    .flatten()
    .filter(|k| k.len() == 64)
}

pub fn clear_device_lan_pair_key(udid: &str) {
    let target = udid.trim();
    if target.is_empty() { return; }
    let _ = crate::db::with_db(|conn| {
        conn.execute(
            "UPDATE known_devices SET lan_pair_key = NULL WHERE LOWER(udid) = LOWER(?1)",
            &[SqlParam::Text(target)],
        )?;
        Ok(())
    });
}

pub fn list_all_device_lan_pair_keys() -> Vec<(String, String)> {
    crate::db::with_db(|conn| {
        conn.query_map(
            "SELECT udid, lan_pair_key FROM known_devices WHERE lan_pair_key IS NOT NULL AND LENGTH(lan_pair_key) = 64",
            &[],
            |r| (r.get_text(0), r.get_text(1)),
        )
    })
    .unwrap_or_default()
}

pub fn set_device_lan_pair_key(udid: &str, model: &str, key_hex: &str) -> Result<(), String> {
    let target = udid.trim();
    if target.is_empty() || key_hex.len() != 64 {
        return Err("无效的设备 UDID 或 lanPairKey".to_string());
    }
    let short_udid = hdc::shorten_udid(target);
    let now = storage::now_unix_secs() as i64;
    let model_name = if model.trim().is_empty() { "HarmonyOS Device" } else { model.trim() };
    crate::db::with_db(|conn| {
        let exists = !conn
            .query_map(
                "SELECT 1 FROM known_devices WHERE LOWER(udid) = LOWER(?1) LIMIT 1",
                &[SqlParam::Text(target)],
                |r| r.get_i64(0),
            )?
            .is_empty();
        if exists {
            conn.execute(
                "UPDATE known_devices SET lan_pair_key = ?1, bootstrapped = 1, last_seen_at = ?2 WHERE LOWER(udid) = LOWER(?3)",
                &[SqlParam::Text(key_hex), SqlParam::Int(now), SqlParam::Text(target)],
            )?;
        } else {
            conn.execute(
                "INSERT INTO known_devices (udid, short_udid, model, api_version, bootstrapped, first_transport, last_transport, last_wireless_addr, last_synced_at, last_seen_at, lan_pair_key)
                 VALUES (?1, ?2, ?3, '', 1, 'lan_wifi', 'lan_wifi', NULL, NULL, ?4, ?5)",
                &[
                    SqlParam::Text(target),
                    SqlParam::Text(&short_udid),
                    SqlParam::Text(model_name),
                    SqlParam::Int(now),
                    SqlParam::Text(key_hex),
                ],
            )?;
        }
        Ok(())
    })
}

fn run_core_cli(args: &[&str]) -> Result<String, String> {
    let cli = storage::resolve_core_cli()
        .ok_or_else(|| "未找到 arkdock-core-cli 密码组件".to_string())?;
    let out = hdc::run_cmd_with_timeout(&cli, args, Duration::from_secs(10))?;
    if !out.status.success() {
        let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
        return Err(if stderr.is_empty() {
            format!("arkdock-core-cli {} 执行失败", args.first().copied().unwrap_or(""))
        } else {
            stderr
        });
    }
    String::from_utf8(out.stdout).map_err(|e| format!("CLI 输出非 UTF-8: {e}"))
}

pub fn generate_random_hex_32() -> Result<String, String> {
    let raw = run_core_cli(&["lan-ecdh-gen"])?;
    let v: serde_json::Value = serde_json::from_str(raw.trim()).map_err(|e| e.to_string())?;
    v.get("privHex")
        .and_then(|x| x.as_str())
        .map(String::from)
        .filter(|s| s.len() == 64)
        .ok_or_else(|| "生成 32 字节随机密钥失败".to_string())
}

pub fn ensure_device_lan_pair_key(udid: &str, model: &str) -> Option<String> {
    if let Some(existing) = get_device_lan_pair_key(udid) {
        return Some(existing);
    }
    let key = generate_random_hex_32().ok()?;
    let _ = set_device_lan_pair_key(udid, model, &key);
    Some(key)
}

fn post_lan_json(peer_ip: &str, peer_port: u16, path: &str, body_json: &str) -> Result<(u16, String), String> {
    let addr: SocketAddr = format!("{peer_ip}:{peer_port}")
        .parse()
        .map_err(|e| format!("无效局域网地址 {peer_ip}:{peer_port}: {e}"))?;
    let mut stream = TcpStream::connect_timeout(&addr, Duration::from_secs(5))
        .map_err(|e| format!("连接手机端 {peer_ip}:{peer_port} 失败: {e}"))?;
    let _ = stream.set_read_timeout(Some(Duration::from_secs(8)));
    let req = format!(
        "POST {path} HTTP/1.1\r\nHost: {peer_ip}:{peer_port}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
        body_json.len(),
        body_json
    );
    stream
        .write_all(req.as_bytes())
        .map_err(|e| format!("发送请求 {path} 失败: {e}"))?;

    let mut resp_bytes = Vec::new();
    let mut chunk = [0u8; 4096];
    loop {
        match stream.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => {
                resp_bytes.extend_from_slice(&chunk[..n]);
                if resp_bytes.len() > 262_144 {
                    break;
                }
            }
            Err(_) => break,
        }
    }
    let resp_str = String::from_utf8_lossy(&resp_bytes);
    let status_code = resp_str
        .lines()
        .next()
        .and_then(|l| l.split_whitespace().nth(1))
        .and_then(|c| c.parse::<u16>().ok())
        .unwrap_or(0);
    let body = resp_str
        .find("\r\n\r\n")
        .map(|i| resp_str[i + 4..].trim().to_string())
        .or_else(|| resp_str.find("\n\n").map(|i| resp_str[i + 2..].trim().to_string()))
        .unwrap_or_default();
    Ok((status_code, body))
}

pub fn start_lan_pin_pair(peer_ip: &str, peer_port: u16, device_udid: &str) -> Result<LanPinPairInitResult, String> {
    let req = serde_json::json!({ "deviceUdid": device_udid }).to_string();
    let (status, body) = post_lan_json(peer_ip, peer_port, "/api/pair/init", &req)?;
    let v: serde_json::Value = serde_json::from_str(&body)
        .map_err(|_| format!("手机端配对初始化返回无效响应 (HTTP {status})"))?;
    if status != 200 || !v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) {
        let msg = v.get("error").and_then(|x| x.as_str()).unwrap_or("手机端拒绝配对初始化");
        return Err(msg.to_string());
    }
    Ok(LanPinPairInitResult {
        session_id: v.get("sessionId").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        phone_pub_hex: v.get("phonePubHex").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        salt_hex: v.get("saltHex").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        expires_at: v.get("expiresAt").and_then(|x| x.as_u64()).unwrap_or(0),
    })
}

pub fn confirm_lan_pin_pair(
    peer_ip: &str,
    peer_port: u16,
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

    let req = serde_json::json!({
        "sessionId": session_id,
        "deviceUdid": device_udid,
        "pcPubHex": pc_pub,
        "pinProofHex": pin_proof
    })
    .to_string();
    let (status, body) = post_lan_json(peer_ip, peer_port, "/api/pair/confirm", &req)?;
    let v: serde_json::Value = serde_json::from_str(&body)
        .map_err(|_| format!("手机端配对确认返回无效响应 (HTTP {status})"))?;
    if status != 200 || !v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) {
        let msg = v.get("error").and_then(|x| x.as_str()).unwrap_or("6 位配对码校验失败或已过期");
        return Err(msg.to_string());
    }
    let got_phone_proof = v.get("phoneProofHex").and_then(|x| x.as_str()).unwrap_or("");
    if !got_phone_proof.eq_ignore_ascii_case(expected_phone_proof) {
        return Err("手机端 ECDH 回包验签失败，疑似中间人伪造节点，已中断配对".to_string());
    }

    set_device_lan_pair_key(device_udid, model, lan_pair_key)?;
    Ok(LanPinPairConfirmResult {
        ok: true,
        device_udid: device_udid.to_string(),
        message: "已完成 ECDH + 6 位码双向认证并持久化 lanPairKey".to_string(),
    })
}

#[allow(dead_code)]
pub fn verify_peer_handshake(
    peer_ip: &str,
    peer_port: u16,
    device_udid: &str,
    pair_key_hex: &str,
) -> Result<String, String> {
    let pc_nonce = generate_random_hex_32()?;
    let req = serde_json::json!({
        "deviceUdid": device_udid,
        "pcNonce": pc_nonce
    })
    .to_string();
    let (status, body) = post_lan_json(peer_ip, peer_port, "/api/handshake", &req)?;
    let v: serde_json::Value = serde_json::from_str(&body)
        .map_err(|_| format!("局域网设备握手响应异常 (HTTP {status})"))?;
    if status != 200 || !v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) {
        let msg = v
            .get("error")
            .and_then(|x| x.as_str())
            .unwrap_or("手机端未完成安全配对或拒绝握手");
        return Err(format!("安全握手失败: {msg}"));
    }
    let phone_nonce = v.get("phoneNonce").and_then(|x| x.as_str()).unwrap_or("");
    let got_hmac = v.get("hmacHex").and_then(|x| x.as_str()).unwrap_or("");
    if phone_nonce.len() < 16 || got_hmac.len() != 64 {
        return Err("手机端握手返回缺少有效 nonce 或签名".to_string());
    }
    let msg = format!("ARKDOCK_HANDSHAKE:{pc_nonce}:{device_udid}:{phone_nonce}");
    let expected = run_core_cli(&["lan-hmac", pair_key_hex, &msg])?.trim().to_string();
    if !got_hmac.eq_ignore_ascii_case(&expected) {
        return Err("挑战验签失败：目标设备未持有合法 lanPairKey，疑似伪造节点，已阻断 OAuth 与数据推送".to_string());
    }
    Ok(format!("{pc_nonce}:{phone_nonce}"))
}

#[allow(dead_code)]
pub fn push_encrypted_envelope_via_lan(
    peer_ip: &str,
    peer_port: u16,
    device_udid: &str,
    pair_key_hex: &str,
    envelope_json: &str,
) -> Result<(), String> {
    let session_nonce = verify_peer_handshake(peer_ip, peer_port, device_udid, pair_key_hex)?;
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let tmp_pt = std::env::temp_dir().join(format!("arkdock_lan_pt_{stamp}.json"));
    std::fs::write(&tmp_pt, envelope_json).map_err(|e| format!("写入加密临时文件失败: {e}"))?;
    let sealed_raw = run_core_cli(&["lan-seal", pair_key_hex, &session_nonce, tmp_pt.to_str().unwrap_or("")]);
    let _ = std::fs::remove_file(&tmp_pt);
    let sealed: serde_json::Value = serde_json::from_str(sealed_raw?.trim()).map_err(|e| e.to_string())?;

    let wire = serde_json::json!({
        "encrypted": true,
        "version": 1,
        "deviceUdid": device_udid,
        "nonce": session_nonce,
        "ivB64": sealed.get("ivB64").and_then(|x| x.as_str()).unwrap_or(""),
        "ctB64": sealed.get("ctB64").and_then(|x| x.as_str()).unwrap_or(""),
        "tagB64": sealed.get("tagB64").and_then(|x| x.as_str()).unwrap_or("")
    })
    .to_string();

    let (status, body) = post_lan_json(peer_ip, peer_port, "/api/sync", &wire)?;
    if status == 200 {
        Ok(())
    } else {
        Err(format!("加密同步推送被手机端拒绝 (HTTP {status}): {body}"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lan_pair_cli_ecdh_and_aes_gcm_roundtrip() {
        if storage::resolve_core_cli().is_none() {
            return;
        }
        let pc_kp: serde_json::Value =
            serde_json::from_str(run_core_cli(&["lan-ecdh-gen"]).unwrap().trim()).unwrap();
        let phone_kp: serde_json::Value =
            serde_json::from_str(run_core_cli(&["lan-ecdh-gen"]).unwrap().trim()).unwrap();

        let pc_priv = pc_kp["privHex"].as_str().unwrap();
        let pc_pub = pc_kp["pubHex"].as_str().unwrap();
        let phone_priv = phone_kp["privHex"].as_str().unwrap();
        let phone_pub = phone_kp["pubHex"].as_str().unwrap();

        let pin = "482913";
        let salt = "0123456789abcdef0123456789abcdef";
        let pc_der: serde_json::Value = serde_json::from_str(
            run_core_cli(&["lan-ecdh-derive", pc_priv, phone_pub, pin, salt])
                .unwrap()
                .trim(),
        )
        .unwrap();
        let phone_der: serde_json::Value = serde_json::from_str(
            run_core_cli(&["lan-ecdh-derive", phone_priv, pc_pub, pin, salt])
                .unwrap()
                .trim(),
        )
        .unwrap();

        assert_eq!(pc_der["pinProofHex"], phone_der["pinProofHex"]);
        assert_eq!(pc_der["phoneProofHex"], phone_der["phoneProofHex"]);
        assert_eq!(pc_der["lanPairKeyHex"], phone_der["lanPairKeyHex"]);

        let pair_key = pc_der["lanPairKeyHex"].as_str().unwrap();
        let nonce = "pcnonce1234:phonenonce5678";
        let tmp_pt = std::env::temp_dir().join("arkdock_rust_lan_test_pt.json");
        let sample = r#"{"devecoSessionJson":"{\"access_token\":\"secret_oauth_token\"}"}"#;
        std::fs::write(&tmp_pt, sample).unwrap();
        let sealed: serde_json::Value = serde_json::from_str(
            run_core_cli(&["lan-seal", pair_key, nonce, tmp_pt.to_str().unwrap()])
                .unwrap()
                .trim(),
        )
        .unwrap();
        let _ = std::fs::remove_file(&tmp_pt);

        let opened = run_core_cli(&[
            "lan-open",
            pair_key,
            nonce,
            sealed["ivB64"].as_str().unwrap(),
            sealed["ctB64"].as_str().unwrap(),
            sealed["tagB64"].as_str().unwrap(),
        ])
        .unwrap();
        assert_eq!(opened, sample);
    }

    #[test]
    fn qr_pair_token_is_strictly_one_time() {
        let info = create_qr_pair_token(vec!["192.168.1.10".to_string()], 18996).unwrap();
        assert_eq!(info.token.len(), 32);
        assert!(consume_qr_token(&info.token));
        assert!(!consume_qr_token(&info.token));
        assert!(!consume_qr_token(""));
    }
}

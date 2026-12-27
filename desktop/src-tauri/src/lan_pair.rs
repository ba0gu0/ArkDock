use crate::db::SqlParam;
use crate::{hdc, storage};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

pub use crate::lan_pair_poll::{
    confirm_lan_pin_pair, handle_phone_pair_confirm_ack, handle_phone_pair_offer,
    peek_pending_pair_for_heartbeat, start_lan_pin_pair,
};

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

pub(crate) fn run_core_cli(args: &[&str]) -> Result<String, String> {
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

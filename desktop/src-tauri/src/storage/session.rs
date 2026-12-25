use super::arkdock_data_dir;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

pub fn resolve_user_home_dir() -> Option<PathBuf> {
    if let Some(h) = std::env::var_os("HOME").filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(h));
    }
    if let Some(u) = std::env::var_os("USERPROFILE").filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(u));
    }
    if let (Some(d), Some(p)) = (std::env::var_os("HOMEDRIVE"), std::env::var_os("HOMEPATH")) {
        if !d.is_empty() && !p.is_empty() {
            let mut joined = d;
            joined.push(p);
            return Some(PathBuf::from(joined));
        }
    }
    None
}

pub fn resolve_core_cli() -> Option<PathBuf> {
    let exe_suffix = if cfg!(target_os = "windows") { ".exe" } else { "" };
    let bin_name = format!("arkdock-core-cli{exe_suffix}");
    let target_triple = env!("ARKDOCK_TARGET_TRIPLE");
    let sidecar_name = format!("arkdock-core-cli-{target_triple}{exe_suffix}");

    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Some(res_dir) = crate::hdc::RESOURCE_DIR.get() {
        candidates.push(res_dir.join(&bin_name));
        candidates.push(res_dir.join("resources/toolchains").join(&bin_name));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            candidates.push(dir.join(&bin_name));
            candidates.push(dir.join(&sidecar_name));
            candidates.push(dir.join("resources/toolchains").join(&bin_name));
            candidates.push(dir.join("../Resources/resources/toolchains").join(&bin_name));
        }
    }
    #[cfg(debug_assertions)]
    {
        let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
        candidates.push(manifest_dir.join("binaries").join(&sidecar_name));
        candidates.push(
            manifest_dir
                .join("..")
                .join("..")
                .join("core")
                .join("build-mac")
                .join("arkdock_core_cli"),
        );
    }
    candidates.into_iter().find(|p| p.is_file())
}

pub fn export_arksync_with_pin(payload_json: &str, pin6: &str) -> Result<String, String> {
    let cli = resolve_core_cli()
        .ok_or_else(|| "未找到 arkdock_core_cli，请先编译 core/".to_string())?;
    let dir = arkdock_data_dir();
    let tmp_in = dir.join("sync_payload.tmp.json");
    let out_file = dir.join("arkdock-export.arksync");
    std::fs::write(&tmp_in, payload_json).map_err(|e| e.to_string())?;

    let out = crate::hdc::run_cmd_with_timeout(
        &cli,
        &[
            "encrypt-arksync",
            tmp_in.to_str().unwrap_or(""),
            pin6,
            out_file.to_str().unwrap_or(""),
        ],
        std::time::Duration::from_secs(15),
    );

    let _ = std::fs::remove_file(&tmp_in);
    let out = out?;
    if !out.status.success() {
        return Err("encrypt-arksync 加密失败".to_string());
    }
    Ok(out_file.to_string_lossy().to_string())
}

pub fn decrypt_arksync_with_pin(file_path: &str, pin6: &str) -> Result<String, String> {
    let cli = resolve_core_cli()
        .ok_or_else(|| "未找到 arkdock_core_cli，请先编译 core/".to_string())?;
    let out = crate::hdc::run_cmd_with_timeout(
        &cli,
        &["decrypt-arksync", file_path, pin6],
        std::time::Duration::from_secs(15),
    )?;
    if !out.status.success() {
        return Err("PIN 码错误或 .arksync 容器已损坏".to_string());
    }
    String::from_utf8(out.stdout).map_err(|e| format!("解密内容非 UTF-8: {e}"))
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalSessionSummary {
    pub logged_in: bool,
    pub user_id: String,
    pub team_id: String,
    pub user_name: String,
    pub avatar_url: String,
    pub real_name: bool,
    pub country_code: String,
    pub cert_sha256: String,
    pub cert_valid_days: i32,
    pub has_p12: bool,
    pub session_path: String,
}

pub fn repo_local_dir() -> Option<PathBuf> {
    #[cfg(debug_assertions)]
    {
        let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("..")
            .join(".arkdock-local");
        if dir.exists() {
            return Some(dir);
        }
    }
    None
}

pub fn active_session_and_autosign_dir() -> (PathBuf, PathBuf) {
    let user_dir = arkdock_data_dir();
    let user_session = user_dir.join("deveco_session.json");
    if user_session.exists() {
        return (user_session, user_dir.join("autosign"));
    }
    if let Some(repo_dir) = repo_local_dir() {
        let dev_session = repo_dir.join("deveco_session.json");
        if dev_session.exists() {
            return (dev_session, repo_dir.join("autosign"));
        }
    }
    (user_session, user_dir.join("autosign"))
}

/// 解析随包内置与在线缓存中版本最新的 ArkDock 移动端未签名安装包（离线自动回退随包版本）
pub fn resolve_bundled_mobile_hap() -> Option<PathBuf> {
    crate::updater::mobile_hap::resolve_best_mobile_hap_path()
}

pub fn load_local_session() -> LocalSessionSummary {
    let (session_path, autosign_dir) = active_session_and_autosign_dir();
    let cer_path = autosign_dir.join("arkdock_debug.cer");
    let p12_path = autosign_dir.join("arkdock_debug.p12");

    let mut summary = LocalSessionSummary {
        logged_in: false,
        user_id: String::new(),
        team_id: String::new(),
        user_name: "未登录".to_string(),
        avatar_url: String::new(),
        real_name: false,
        country_code: "CN".to_string(),
        cert_sha256: String::new(),
        cert_valid_days: 0,
        has_p12: p12_path.exists(),
        session_path: session_path.to_string_lossy().to_string(),
    };

    if let Ok(raw) = std::fs::read_to_string(&session_path) {
        if let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) {
            summary.logged_in = v
                .get("accessToken")
                .and_then(|x| x.as_str())
                .map(|s| !s.trim().is_empty())
                .unwrap_or(false);
            if let Some(uid) = v.get("userId").and_then(|x| x.as_str()) {
                summary.user_id = uid.to_string();
            }
            if let Some(tid) = v.get("teamId").and_then(|x| x.as_str()) {
                summary.team_id = tid.to_string();
            }
            if let Some(u) = v.get("userName").and_then(|x| x.as_str()) {
                if !u.trim().is_empty() {
                    summary.user_name = u.to_string();
                } else if !summary.user_id.is_empty() {
                    summary.user_name = summary.user_id.clone();
                }
            }
            if let Some(pic) = v
                .get("avatarUrl")
                .and_then(|x| x.as_str())
                .or_else(|| v.get("headPicUrl").and_then(|x| x.as_str()))
                .or_else(|| v.get("headPictureURL").and_then(|x| x.as_str()))
            {
                let trimmed = pic.trim();
                if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
                    summary.avatar_url = trimmed.to_string();
                }
            }
            if let Some(rn) = v.get("realName") {
                summary.real_name = rn.as_bool().unwrap_or_else(|| {
                    rn.as_str()
                        .map(|s| s.eq_ignore_ascii_case("true") || s == "1")
                        .unwrap_or(false)
                });
            }
            if let Some(cc) = v.get("countryCode").and_then(|x| x.as_str()) {
                if !cc.trim().is_empty() {
                    summary.country_code = cc.to_string();
                }
            }
        }
    }

    if cer_path.exists() {
        let inspect_target: PathBuf = std::fs::read_to_string(&cer_path)
            .ok()
            .and_then(|pem| {
                let marker = "-----BEGIN CERTIFICATE-----";
                let pos = pem.rfind(marker)?;
                let leaf = pem[pos..].trim();
                if !leaf.contains("-----END CERTIFICATE-----") {
                    return None;
                }
                let leaf_dir = arkdock_data_dir().join("sign_work");
                let _ = std::fs::create_dir_all(&leaf_dir);
                let leaf_path = leaf_dir.join("active_leaf_cert.pem");
                std::fs::write(&leaf_path, leaf).ok()?;
                Some(leaf_path)
            })
            .unwrap_or_else(|| cer_path.clone());

        if let Some(cli) = resolve_core_cli() {
            if let Ok(out) = crate::hdc::run_cmd_with_timeout(
                &cli,
                &["inspect-cert", inspect_target.to_str().unwrap_or("")],
                std::time::Duration::from_secs(5),
            ) {
                if out.status.success() {
                    if let Ok(info) = serde_json::from_slice::<serde_json::Value>(&out.stdout) {
                        if let Some(fp) = info.get("certDerSha256").and_then(|x| x.as_str()) {
                            summary.cert_sha256 = fp.to_string();
                        }
                        if let Some(days) = info.get("validDays").and_then(|x| x.as_i64()) {
                            summary.cert_valid_days = days.clamp(0, 3660) as i32;
                        }
                    }
                }
            }
        }
    }

    summary
}

pub fn sign_out_local_session(wipe_keys: bool) -> Result<LocalSessionSummary, String> {
    let mut roots: Vec<PathBuf> = vec![arkdock_data_dir()];
    if let Some(repo_dir) = repo_local_dir() {
        roots.push(repo_dir);
    }
    for root in roots {
        let sp = root.join("deveco_session.json");
        if sp.exists() {
            let _ = std::fs::remove_file(&sp);
        }
        if wipe_keys {
            let autosign = root.join("autosign");
            for name in ["arkdock_debug.p12", "arkdock_debug.cer", "paired_debug.cer"] {
                let p = autosign.join(name);
                if p.exists() {
                    let _ = std::fs::remove_file(&p);
                }
            }
            let vault = autosign.join("deveco_vault");
            if vault.exists() {
                let _ = std::fs::remove_dir_all(&vault);
            }
        }
    }
    Ok(load_local_session())
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppPreferences {
    pub dual_transport_pref: String,
    pub auto_reconnect_wireless: bool,
    pub local_keep_original_bundle: bool,
    pub use_install_cache: bool,
}

impl Default for AppPreferences {
    fn default() -> Self {
        Self {
            dual_transport_pref: "usb_first".to_string(),
            auto_reconnect_wireless: true,
            local_keep_original_bundle: true,
            use_install_cache: true,
        }
    }
}

pub fn load_app_preferences() -> AppPreferences {
    let mut prefs = AppPreferences::default();
    if let Ok(rows) = crate::db::with_db(|conn| {
        conn.query_map("SELECT key, value FROM app_preferences", &[], |r| {
            (r.get_text(0), r.get_text(1))
        })
    }) {
        for (k, v) in rows {
            match k.as_str() {
                "dual_transport_pref" => prefs.dual_transport_pref = v,
                "auto_reconnect_wireless" => prefs.auto_reconnect_wireless = v == "true",
                "local_keep_original_bundle" => prefs.local_keep_original_bundle = v == "true",
                "use_install_cache" => prefs.use_install_cache = v == "true",
                _ => {}
            }
        }
    }
    prefs
}

pub fn save_app_preferences(prefs: &AppPreferences) -> Result<AppPreferences, String> {
    use crate::db::SqlParam;
    crate::db::with_db(|conn| {
        let pairs = [
            ("dual_transport_pref", prefs.dual_transport_pref.clone()),
            ("auto_reconnect_wireless", prefs.auto_reconnect_wireless.to_string()),
            ("local_keep_original_bundle", prefs.local_keep_original_bundle.to_string()),
            ("use_install_cache", prefs.use_install_cache.to_string()),
        ];
        for (k, v) in pairs {
            conn.execute(
                "INSERT OR REPLACE INTO app_preferences (key, value) VALUES (?1, ?2)",
                &[SqlParam::Text(k), SqlParam::Text(&v)],
            )?;
        }
        Ok(())
    })?;
    Ok(prefs.clone())
}

pub fn local_p12_path() -> PathBuf {
    let (_, autosign_dir) = active_session_and_autosign_dir();
    autosign_dir.join("arkdock_debug.p12")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn arksync_encrypt_decrypt_roundtrip_and_wrong_pin() {
        let Some(cli) = resolve_core_cli() else {
            return;
        };
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let tmp_in = std::env::temp_dir().join(format!("arkdock_test_in_{stamp}.json"));
        let tmp_out = std::env::temp_dir().join(format!("arkdock_test_out_{stamp}.arksync"));
        let payload = r#"{"schemaVersion":3,"deviceUdid":"TEST_UDID","repos":[]}"#;
        std::fs::write(&tmp_in, payload).unwrap();

        let enc = crate::hdc::run_cmd_with_timeout(
            &cli,
            &["encrypt-arksync", tmp_in.to_str().unwrap(), "246810", tmp_out.to_str().unwrap()],
            std::time::Duration::from_secs(10),
        )
        .unwrap();
        assert!(enc.status.success(), "encrypt-arksync should succeed");

        let decrypted = decrypt_arksync_with_pin(tmp_out.to_str().unwrap(), "246810").unwrap();
        assert_eq!(decrypted.trim(), payload);

        let wrong = decrypt_arksync_with_pin(tmp_out.to_str().unwrap(), "000000");
        assert!(wrong.is_err(), "wrong PIN must fail decryption");

        let _ = std::fs::remove_file(&tmp_in);
        let _ = std::fs::remove_file(&tmp_out);
    }

    #[test]
    fn resolve_core_cli_finds_executable_sidecar() {
        let cli = resolve_core_cli().expect("arkdock-core-cli sidecar or dev build must exist");
        assert!(cli.is_file(), "resolved CLI path must be a regular file");
    }

    #[test]
    fn sqlite_temp_db_schema_and_crud_roundtrip() {
        use crate::db::{DbConn, SqlParam};
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let db_path = std::env::temp_dir().join(format!("arkdock_unit_{stamp}.db"));
        let conn = DbConn::open(db_path.clone()).expect("open temp sqlite db");
        conn.exec_batch(
            "CREATE TABLE IF NOT EXISTS app_preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL);",
        )
        .expect("create table");
        conn.execute(
            "INSERT OR REPLACE INTO app_preferences (key, value) VALUES (?1, ?2)",
            &[SqlParam::Text("dual_transport_pref"), SqlParam::Text("wifi_first")],
        )
        .expect("insert preference");
        let rows = conn
            .query_map("SELECT key, value FROM app_preferences", &[], |r| {
                (r.get_text(0), r.get_text(1))
            })
            .expect("query preferences");
        assert_eq!(rows, vec![("dual_transport_pref".to_string(), "wifi_first".to_string())]);
        drop(conn);
        let _ = std::fs::remove_file(&db_path);
    }

    #[test]
    fn huawei_market_name_and_preferences_defaults() {
        assert_eq!(
            crate::hdc::resolve_huawei_market_name("HUAWEI Pura X 典藏版", "VDE-AL10", "VDE-AL10"),
            "HUAWEI Pura X 典藏版"
        );
        assert_eq!(
            crate::hdc::resolve_huawei_market_name("", "", "emulator"),
            "emulator"
        );
        let prefs = AppPreferences::default();
        assert_eq!(prefs.dual_transport_pref, "usb_first");
        assert!(prefs.auto_reconnect_wireless);
        assert!(prefs.local_keep_original_bundle);
        assert!(prefs.use_install_cache);
    }
}

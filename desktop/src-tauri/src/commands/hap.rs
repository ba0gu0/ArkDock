use crate::{hdc, storage};
use serde::Serialize;
use std::path::{Path, PathBuf};

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CollisionCheckResult {
    pub action: String,
    pub existing_version: Option<String>,
    pub existing_provision_type: Option<String>,
    pub existing_distribution_type: Option<String>,
    pub same_account_cert: bool,
    pub suggested_coexist_bundle: String,
    pub reason: String,
}

/// 生成与原包名等长的共存包名（与移动端 core/src/signer/hap_inspector.cpp 及 POC2 .abc 等长原地替换严格一致）
pub fn suggest_coexist_bundle_name(orig: &str) -> String {
    let trimmed = orig.trim();
    if trimmed.is_empty() {
        return "dev.arkdock.apq".to_string();
    }
    let mut bytes = trimmed.as_bytes().to_vec();
    for i in (0..bytes.len()).rev() {
        let c = bytes[i];
        if c.is_ascii_lowercase() {
            bytes[i] = if c == b'z' { b'a' } else { c + 1 };
            return String::from_utf8(bytes).unwrap_or_else(|_| format!("{trimmed}.ak"));
        }
        if c.is_ascii_digit() {
            bytes[i] = if c == b'9' { b'1' } else { c + 1 };
            return String::from_utf8(bytes).unwrap_or_else(|_| format!("{trimmed}.ak"));
        }
    }
    format!("{trimmed}.ak")
}

pub fn classify_ohos_permission(name: &str) -> &'static str {
    const AUTO_ACL: &[&str] = &[
        "ohos.permission.FILE_ACCESS_PERSIST",
        "ohos.permission.READ_IMAGEVIDEO",
        "ohos.permission.WRITE_IMAGEVIDEO",
        "ohos.permission.READ_AUDIO",
        "ohos.permission.WRITE_AUDIO",
        "ohos.permission.READ_CONTACTS",
        "ohos.permission.WRITE_CONTACTS",
        "ohos.permission.SYSTEM_FLOAT_WINDOW",
        "ohos.permission.READ_PASTEBOARD",
    ];
    const MANUAL_ACL: &[&str] = &[
        "ohos.permission.INSTALL_BUNDLE",
        "ohos.permission.UNINSTALL_BUNDLE",
        "ohos.permission.MANAGE_MISSIONS",
        "ohos.permission.START_ABILITIES_FROM_BACKGROUND",
        "ohos.permission.GET_BUNDLE_INFO_PRIVILEGED",
        "ohos.permission.CAPTURE_SCREEN",
        "ohos.permission.READ_WHOLE_CALENDAR",
        "ohos.permission.WRITE_WHOLE_CALENDAR",
        "ohos.permission.INTERCEPT_INPUT_EVENT",
        "ohos.permission.INPUT_MONITORING",
        "ohos.permission.READ_MEDIA",
        "ohos.permission.WRITE_MEDIA",
        "ohos.permission.SHORT_TERM_WRITE_IMAGEVIDEO",
    ];
    if AUTO_ACL.iter().any(|p| p.eq_ignore_ascii_case(name)) {
        "auto_acl"
    } else if MANUAL_ACL.iter().any(|p| p.eq_ignore_ascii_case(name))
        || name.starts_with("ohos.permission.ENTERPRISE_")
        || name.starts_with("ohos.permission.MANAGE_ENTERPRISE_")
    {
        "manual_acl"
    } else {
        "normal"
    }
}

fn inspect_hap_via_core_cli(hap: &Path) -> Option<serde_json::Value> {
    let cli = storage::resolve_core_cli()?;
    let hap_s = hap.to_string_lossy().to_string();
    let out = hdc::run_cmd_with_timeout(
        &cli,
        &["inspect-hap", &hap_s],
        std::time::Duration::from_secs(15),
    )
    .ok()?;
    if !out.status.success() {
        return None;
    }
    serde_json::from_slice::<serde_json::Value>(&out.stdout).ok()
}

#[cfg(unix)]
fn read_module_json_via_unzip(hap: &Path) -> Option<serde_json::Value> {
    let unzip = if Path::new("/usr/bin/unzip").exists() {
        PathBuf::from("/usr/bin/unzip")
    } else {
        PathBuf::from("unzip")
    };
    let hap_s = hap.to_string_lossy().to_string();
    let out = hdc::run_cmd_with_timeout(
        &unzip,
        &["-p", &hap_s, "module.json"],
        std::time::Duration::from_secs(10),
    )
    .ok()?;
    if !out.status.success() {
        return None;
    }
    serde_json::from_slice::<serde_json::Value>(&out.stdout).ok()
}

#[cfg(not(unix))]
fn read_module_json_via_unzip(_hap: &Path) -> Option<serde_json::Value> {
    None
}

pub fn extract_auto_acls_from_hap(hap: &Path) -> Vec<String> {
    if let Some(meta) = inspect_hap_via_core_cli(hap) {
        if let Some(arr) = meta.get("autoAclPermissions").and_then(|v| v.as_array()) {
            let from_core: Vec<String> = arr
                .iter()
                .filter_map(|x| x.as_str().map(str::trim))
                .filter(|s| !s.is_empty())
                .map(str::to_string)
                .collect();
            if !from_core.is_empty() || meta.get("requestPermissions").is_some() {
                return from_core;
            }
        }
    }
    let Some(mod_json) = read_module_json_via_unzip(hap) else {
        return Vec::new();
    };
    let mut auto_acls = Vec::new();
    if let Some(req_perms) = mod_json
        .get("module")
        .and_then(|m| m.get("requestPermissions"))
        .and_then(|p| p.as_array())
    {
        for perm in req_perms {
            if let Some(name) = perm.get("name").and_then(|n| n.as_str()) {
                if classify_ohos_permission(name) == "auto_acl" {
                    auto_acls.push(name.to_string());
                }
            }
        }
    }
    auto_acls
}

pub fn inspect_hap_bundle_and_version(hap: &Path) -> Option<(String, String)> {
    if let Some(meta) = inspect_hap_via_core_cli(hap) {
        let bn = meta
            .get("bundleName")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        let vn = meta
            .get("versionName")
            .and_then(|v| v.as_str())
            .unwrap_or("1.0.0")
            .trim()
            .to_string();
        if !bn.is_empty() {
            return Some((bn, if vn.is_empty() { "1.0.0".to_string() } else { vn }));
        }
    }
    let val = read_module_json_via_unzip(hap)?;
    let app_obj = val.get("app")?;
    let bn = app_obj.get("bundleName")?.as_str()?.trim().to_string();
    let vn = app_obj
        .get("versionName")
        .and_then(|v| v.as_str())
        .unwrap_or("1.0.0")
        .trim()
        .to_string();
    if bn.is_empty() {
        None
    } else {
        Some((bn, vn))
    }
}

pub fn inspect_local_hap_sync(hap_path: &str) -> Result<serde_json::Value, String> {
    let trimmed = hap_path.trim();
    if trimmed.is_empty() {
        return Err("HAP 路径不能为空".to_string());
    }
    let path = PathBuf::from(trimmed);
    if !path.exists() {
        return Err(format!("文件不存在: {trimmed}"));
    }

    let file_size_mb = std::fs::metadata(&path)
        .map(|m| (m.len() as f64 / (1024.0 * 1024.0) * 100.0).round() / 100.0)
        .unwrap_or(0.0);

    let mut meta = inspect_hap_via_core_cli(&path).unwrap_or_else(|| serde_json::json!({}));
    let mut permissions: Vec<serde_json::Value> = Vec::new();
    let mut auto_acl_list: Vec<String> = Vec::new();
    let mut manual_acl_list: Vec<String> = Vec::new();

    if let Some(req_arr) = meta.get("requestPermissions").and_then(|v| v.as_array()) {
        for item in req_arr {
            if let Some(name) = item.as_str() {
                let level = classify_ohos_permission(name);
                if level == "auto_acl" {
                    auto_acl_list.push(name.to_string());
                } else if level == "manual_acl" {
                    manual_acl_list.push(name.to_string());
                }
                permissions.push(serde_json::json!({ "name": name, "level": level }));
            }
        }
        if meta.get("minCompatibleVersionCode").is_none() {
            if let Some(api) = meta.get("minApiVersion").and_then(|v| v.as_i64()) {
                meta["minCompatibleVersionCode"] = serde_json::json!(api);
            }
        }
    } else if let Some(mod_json) = read_module_json_via_unzip(&path) {
        if let Some(app_obj) = mod_json.get("app") {
            if meta.get("bundleName").and_then(|v| v.as_str()).unwrap_or("").is_empty() {
                if let Some(bn) = app_obj.get("bundleName").and_then(|v| v.as_str()) {
                    meta["bundleName"] = serde_json::Value::String(bn.to_string());
                }
            }
            if meta.get("versionName").and_then(|v| v.as_str()).unwrap_or("").is_empty() {
                if let Some(vn) = app_obj.get("versionName").and_then(|v| v.as_str()) {
                    meta["versionName"] = serde_json::Value::String(vn.to_string());
                }
            }
            if meta.get("versionCode").is_none() {
                if let Some(vc) = app_obj.get("versionCode").and_then(|v| v.as_i64()) {
                    meta["versionCode"] = serde_json::json!(vc);
                }
            }
            if meta.get("minCompatibleVersionCode").is_none() {
                if let Some(mc) = app_obj.get("minAPIVersion").and_then(|v| v.as_i64()) {
                    meta["minCompatibleVersionCode"] = serde_json::json!(mc);
                }
            }
        }
        if let Some(req_perms) = mod_json
            .get("module")
            .and_then(|m| m.get("requestPermissions"))
            .and_then(|p| p.as_array())
        {
            for perm in req_perms {
                if let Some(name) = perm.get("name").and_then(|n| n.as_str()) {
                    let level = classify_ohos_permission(name);
                    if level == "auto_acl" {
                        auto_acl_list.push(name.to_string());
                    } else if level == "manual_acl" {
                        manual_acl_list.push(name.to_string());
                    }
                    permissions.push(serde_json::json!({ "name": name, "level": level }));
                }
            }
        }
    }

    if meta.get("bundleName").and_then(|v| v.as_str()).unwrap_or("").is_empty() {
        return Err("未能从安装包中解析出 bundleName，请确认是有效的 .hap 文件".to_string());
    }

    #[cfg(unix)]
    if meta.get("hasNativeSo").is_none() {
        let unzip = if Path::new("/usr/bin/unzip").exists() {
            PathBuf::from("/usr/bin/unzip")
        } else {
            PathBuf::from("unzip")
        };
        if let Ok(out) = hdc::run_cmd_with_timeout(
            &unzip,
            &["-l", trimmed],
            std::time::Duration::from_secs(8),
        ) {
            let listing = String::from_utf8_lossy(&out.stdout);
            let has_so = listing.lines().any(|l| l.trim_end().ends_with(".so"));
            meta["hasNativeSo"] = serde_json::json!(has_so);
        }
    }

    meta["fileSizeMb"] = serde_json::json!(file_size_mb);
    meta["permissions"] = serde_json::json!(permissions);
    meta["autoAclList"] = serde_json::json!(auto_acl_list);
    meta["manualAclList"] = serde_json::json!(manual_acl_list);
    Ok(meta)
}

#[tauri::command]
pub async fn inspect_local_hap(hap_path: String) -> Result<serde_json::Value, String> {
    tauri::async_runtime::spawn_blocking(move || inspect_local_hap_sync(&hap_path))
        .await
        .map_err(|e| format!("解析 HAP 后台线程异常: {e}"))?
}

fn normalize_fp_hex(raw: &str) -> String {
    raw.chars()
        .filter(|c| c.is_ascii_hexdigit())
        .map(|c| c.to_ascii_uppercase())
        .collect()
}

fn fp_matches(a: &str, b: &str) -> bool {
    let na = normalize_fp_hex(a);
    let nb = normalize_fp_hex(b);
    !na.is_empty() && !nb.is_empty() && (na == nb || na.starts_with(&nb) || nb.starts_with(&na))
}

fn classify_collision(
    bundle_name: &str,
    cert_der_sha256: &str,
    account_fingerprints: &[String],
    existing: Option<hdc::BmDumpInfo>,
) -> CollisionCheckResult {
    let suggested = suggest_coexist_bundle_name(bundle_name);
    let Some(info) = existing else {
        return CollisionCheckResult {
            action: "direct_install".to_string(),
            existing_version: None,
            existing_provision_type: None,
            existing_distribution_type: None,
            same_account_cert: false,
            suggested_coexist_bundle: suggested,
            reason: "设备上未安装同包名应用，可直接按原包名签名安装。".to_string(),
        };
    };

    let is_release = info.app_provision_type.eq_ignore_ascii_case("release");
    let is_app_gallery = info.app_distribution_type.eq_ignore_ascii_case("app_gallery");
    let dist_opt = (!info.app_distribution_type.trim().is_empty())
        .then(|| info.app_distribution_type.clone());

    if !is_release && fp_matches(cert_der_sha256, &info.fingerprint) {
        return CollisionCheckResult {
            action: "same_cert_upgrade".to_string(),
            existing_version: Some(info.version_name),
            existing_provision_type: Some(info.app_provision_type),
            existing_distribution_type: dist_opt,
            same_account_cert: true,
            suggested_coexist_bundle: suggested,
            reason: "签名证书指纹一致，可直接保留数据无损覆盖升级。".to_string(),
        };
    }

    let matched_account_pool = account_fingerprints
        .iter()
        .any(|fp| fp_matches(fp, &info.fingerprint));

    if is_release {
        let reason = if is_app_gallery {
            "已安装应用来自华为应用市场（release 发布签名），ArkDock 当前个人调试签名（debug）无法直接覆盖。"
        } else {
            "已安装应用为 release 发布签名（含企业签名或发布证书自签），ArkDock 当前个人调试签名（debug）无法直接覆盖。"
        };
        return CollisionCheckResult {
            action: "conflict_require_gate".to_string(),
            existing_version: Some(info.version_name),
            existing_provision_type: Some(info.app_provision_type),
            existing_distribution_type: dist_opt,
            same_account_cert: matched_account_pool,
            suggested_coexist_bundle: suggested,
            reason: reason.to_string(),
        };
    }

    if matched_account_pool {
        return CollisionCheckResult {
            action: "conflict_require_gate".to_string(),
            existing_version: Some(info.version_name),
            existing_provision_type: Some(info.app_provision_type),
            existing_distribution_type: dist_opt,
            same_account_cert: true,
            suggested_coexist_bundle: suggested,
            reason: "检测到为同一华为账号名下的另一张调试证书：API 26 真机实测直接覆盖会保留应用数据，仅更新签名指纹与 appId。".to_string(),
        };
    }

    CollisionCheckResult {
        action: "conflict_require_gate".to_string(),
        existing_version: Some(info.version_name),
        existing_provision_type: Some(info.app_provision_type),
        existing_distribution_type: dist_opt,
        same_account_cert: false,
        suggested_coexist_bundle: suggested,
        reason: "签名指纹未在当前账号现存证书池中匹配到（可能是本账号已删旧证，或来自其他华为账号）。".to_string(),
    }
}

#[tauri::command]
pub async fn check_collision(
    bundle_name: String,
    cert_der_sha256: String,
    udid: Option<String>,
    account_cert_sha256s: Option<Vec<String>>,
) -> Result<CollisionCheckResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let mut pool = account_cert_sha256s.unwrap_or_default();
        for m in storage::load_local_cert_mappings() {
            if !m.cert_sha256.trim().is_empty() {
                pool.push(m.cert_sha256);
            }
        }
        let existing = hdc::bm_dump_bundle(udid.as_deref(), &bundle_name);
        classify_collision(&bundle_name, &cert_der_sha256, &pool, existing)
    })
    .await
    .map_err(|e| format!("包名碰撞检查后台线程异常: {e}"))
}

#[cfg(test)]
mod collision_tests {
    use super::classify_collision;
    use crate::hdc::{is_valid_hardware_udid, BmDumpInfo};

    #[test]
    fn hardware_udid_rejects_usb_serial_and_wireless_addr() {
        assert!(!is_valid_hardware_udid("DEMO123456789012"));
        assert!(!is_valid_hardware_udid("192.168.0.104:43209"));
        assert!(is_valid_hardware_udid(
            "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF"
        ));
    }

    #[test]
    fn classifies_same_account_debug_unmatched_debug_and_release() {
        let same_acct = classify_collision(
            "ccchimneyyy.dsh.go",
            "AAAA1111",
            &["BBBB2222".to_string()],
            Some(BmDumpInfo {
                bundle_name: "ccchimneyyy.dsh.go".into(),
                version_name: "1.0.0".into(),
                fingerprint: "BBBB2222".into(),
                app_provision_type: "debug".into(),
                app_distribution_type: "none".into(),
            }),
        );
        assert_eq!(same_acct.action, "conflict_require_gate");
        assert!(same_acct.same_account_cert);

        let unmatched = classify_collision(
            "ccchimneyyy.dsh.go",
            "AAAA1111",
            &["BBBB2222".to_string()],
            Some(BmDumpInfo {
                bundle_name: "ccchimneyyy.dsh.go".into(),
                version_name: "1.0.0".into(),
                fingerprint: "CCCC3333".into(),
                app_provision_type: "debug".into(),
                app_distribution_type: "none".into(),
            }),
        );
        assert!(!unmatched.same_account_cert);
        assert!(!unmatched.reason.contains("清空数据"));

        let ent_rel = classify_collision(
            "com.example.rel",
            "AAAA1111",
            &[],
            Some(BmDumpInfo {
                bundle_name: "com.example.rel".into(),
                version_name: "2.0.0".into(),
                fingerprint: "DDDD4444".into(),
                app_provision_type: "release".into(),
                app_distribution_type: "enterprise".into(),
            }),
        );
        assert_eq!(ent_rel.existing_distribution_type.as_deref(), Some("enterprise"));
        assert!(!ent_rel.reason.contains("应用市场"));
    }
}

#[tauri::command]
pub async fn list_local_sign_history(
    device_udid: Option<String>,
) -> Result<Vec<storage::LocalSignHistoryView>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        storage::list_local_sign_history(device_udid.as_deref())
    })
    .await
    .map_err(|e| format!("读取本地自签历史失败: {e}"))
}

#[tauri::command]
pub async fn remove_local_sign_history(
    signed_bundle_name: String,
    device_udid: Option<String>,
) -> Result<Vec<storage::LocalSignHistoryView>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        storage::remove_local_sign_history(&signed_bundle_name)?;
        Ok(storage::list_local_sign_history(device_udid.as_deref()))
    })
    .await
    .map_err(|e| format!("删除本地自签历史失败: {e}"))?
}

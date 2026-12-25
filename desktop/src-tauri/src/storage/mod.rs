pub mod history;
pub mod session;

pub use history::{
    delete_local_cert_mapping, list_local_sign_history, load_local_cert_mappings,
    record_local_sign_history, remove_local_sign_history, resolve_active_signing_keystore,
    upsert_local_cert_mapping, LocalCertMapping, LocalSignHistoryView,
};
pub use session::{
    active_session_and_autosign_dir, decrypt_arksync_with_pin, export_arksync_with_pin,
    load_app_preferences, load_local_session, local_p12_path, repo_local_dir,
    resolve_bundled_mobile_hap, resolve_core_cli, resolve_user_home_dir, save_app_preferences,
    sign_out_local_session, AppPreferences, LocalSessionSummary,
};

use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

pub const LEGACY_BUILTIN_REPO_URL: &str = "local://repo/default-source.json";
pub const OFFICIAL_REMOTE_REPO_URL: &str =
    "https://raw.githubusercontent.com/ba0gu0/ArkDock/main/repo/default-source.json";

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RepoSubscription {
    pub name: String,
    pub url: String,
    pub apps: usize,
    pub updated: String,
    pub builtin: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManagedAppRecord {
    pub bundle_name: String,
    pub display_name: String,
    pub version_name: String,
    pub source_type: String,
    pub days_left: i32,
    pub status: String,
    pub auto_renew: bool,
    pub cache_mb: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KnownDeviceRecord {
    pub udid: String,
    pub short_udid: String,
    pub model: String,
    pub api_version: String,
    pub bootstrapped: bool,
    pub first_transport: Option<String>,
    pub last_transport: String,
    pub last_wireless_addr: Option<String>,
    pub last_synced_at: Option<u64>,
    pub last_seen_at: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CacheStats {
    pub file_count: usize,
    pub total_bytes: u64,
    pub cache_dir: String,
}

pub fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn try_writable_data_dir(dir: PathBuf) -> Option<PathBuf> {
    std::fs::create_dir_all(&dir).ok()?;
    let probe = dir.join(".write_probe");
    std::fs::write(&probe, b"ok").ok()?;
    let _ = std::fs::remove_file(&probe);
    Some(dir)
}

pub fn arkdock_data_dir() -> PathBuf {
    if let Some(home) = resolve_user_home_dir() {
        if let Some(dir) = try_writable_data_dir(home.join(".arkdock")) { return dir; }
    }
    #[cfg(target_os = "windows")]
    if let Some(local) = std::env::var_os("LOCALAPPDATA").filter(|v| !v.is_empty()) {
        if let Some(dir) = try_writable_data_dir(PathBuf::from(local).join("ArkDock")) { return dir; }
    }
    #[cfg(debug_assertions)]
    if let Some(dir) = try_writable_data_dir(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../.arkdock-local/runtime")) {
        return dir;
    }
    let fallback = std::env::temp_dir().join("arkdock");
    let _ = std::fs::create_dir_all(&fallback);
    fallback
}

pub fn load_known_devices() -> Vec<KnownDeviceRecord> {
    crate::db::with_db(|conn| {
        conn.query_map(
            "SELECT udid, short_udid, model, api_version, bootstrapped, first_transport, last_transport, last_wireless_addr, last_synced_at, last_seen_at
             FROM known_devices ORDER BY last_seen_at DESC",
            &[],
            |r| KnownDeviceRecord {
                udid: r.get_text(0),
                short_udid: r.get_text(1),
                model: crate::hdc::resolve_huawei_market_name("", "", &r.get_text(2)),
                api_version: r.get_text(3),
                bootstrapped: r.get_i64(4) != 0,
                first_transport: r.get_opt_text(5),
                last_transport: r.get_text(6),
                last_wireless_addr: r.get_opt_text(7),
                last_synced_at: r.get_opt_u64(8),
                last_seen_at: r.get_i64(9).max(0) as u64,
            },
        )
    })
    .unwrap_or_default()
}

pub fn save_known_devices(list: &[KnownDeviceRecord]) -> Result<(), String> {
    use crate::db::SqlParam;
    crate::db::with_db(|conn| {
        conn.exec_batch("BEGIN IMMEDIATE;")?;
        let res = (|| {
            conn.execute("DELETE FROM known_devices", &[])?;
            for d in list {
                conn.execute(
                    "INSERT INTO known_devices (udid, short_udid, model, api_version, bootstrapped, first_transport, last_transport, last_wireless_addr, last_synced_at, last_seen_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                    &[
                        SqlParam::Text(&d.udid),
                        SqlParam::Text(&d.short_udid),
                        SqlParam::Text(&d.model),
                        SqlParam::Text(&d.api_version),
                        SqlParam::Int(if d.bootstrapped { 1 } else { 0 }),
                        SqlParam::OptText(d.first_transport.as_deref()),
                        SqlParam::Text(&d.last_transport),
                        SqlParam::OptText(d.last_wireless_addr.as_deref()),
                        SqlParam::OptInt(d.last_synced_at.map(|v| v as i64)),
                        SqlParam::Int(d.last_seen_at as i64),
                    ],
                )?;
            }
            Ok(())
        })();
        if res.is_ok() {
            conn.exec_batch("COMMIT;")?;
        } else {
            let _ = conn.exec_batch("ROLLBACK;");
        }
        res
    })
}

pub fn remove_known_device(udid: &str) -> Result<Vec<KnownDeviceRecord>, String> {
    use crate::db::SqlParam;
    crate::db::with_db(|conn| {
        conn.execute(
            "DELETE FROM known_devices WHERE LOWER(udid) = LOWER(?1)",
            &[SqlParam::Text(udid)],
        )
    })?;
    Ok(load_known_devices())
}

pub fn record_device_seen(
    udid: &str,
    short_udid: &str,
    model: &str,
    api_version: &str,
    transport: &str,
    wireless_addr: Option<&str>,
) -> KnownDeviceRecord {
    let mut list = load_known_devices();
    let ts = now_unix_secs();
    if let Some(existing) = list.iter_mut().find(|d| d.udid.eq_ignore_ascii_case(udid)) {
        existing.short_udid = short_udid.to_string();
        existing.model = model.to_string();
        existing.api_version = api_version.to_string();
        if existing.first_transport.is_none() {
            existing.first_transport = Some(transport.to_string());
        }
        existing.last_transport = transport.to_string();
        if let Some(addr) = wireless_addr.filter(|a| !a.trim().is_empty()) {
            existing.last_wireless_addr = Some(addr.to_string());
        }
        existing.last_seen_at = ts;
        let cloned = existing.clone();
        let _ = save_known_devices(&list);
        return cloned;
    }

    let rec = KnownDeviceRecord {
        udid: udid.to_string(),
        short_udid: short_udid.to_string(),
        model: model.to_string(),
        api_version: api_version.to_string(),
        bootstrapped: false,
        first_transport: Some(transport.to_string()),
        last_transport: transport.to_string(),
        last_wireless_addr: wireless_addr.map(|s| s.to_string()),
        last_synced_at: None,
        last_seen_at: ts,
    };
    list.push(rec.clone());
    let _ = save_known_devices(&list);
    rec
}

pub fn mark_device_bootstrapped(
    udid: &str,
    short_udid: &str,
    model: &str,
    api_version: &str,
    transport: &str,
    wireless_addr: Option<&str>,
) -> KnownDeviceRecord {
    let mut list = load_known_devices();
    let ts = now_unix_secs();
    if let Some(existing) = list.iter_mut().find(|d| d.udid.eq_ignore_ascii_case(udid)) {
        existing.bootstrapped = true;
        if existing.first_transport.is_none() {
            existing.first_transport = Some(transport.to_string());
        }
        existing.last_transport = transport.to_string();
        if let Some(addr) = wireless_addr.filter(|a| !a.trim().is_empty()) {
            existing.last_wireless_addr = Some(addr.to_string());
        }
        existing.last_synced_at = Some(ts);
        existing.last_seen_at = ts;
        let cloned = existing.clone();
        let _ = save_known_devices(&list);
        return cloned;
    }

    let rec = KnownDeviceRecord {
        udid: udid.to_string(),
        short_udid: short_udid.to_string(),
        model: model.to_string(),
        api_version: api_version.to_string(),
        bootstrapped: true,
        first_transport: Some(transport.to_string()),
        last_transport: transport.to_string(),
        last_wireless_addr: wireless_addr.map(|s| s.to_string()),
        last_synced_at: Some(ts),
        last_seen_at: ts,
    };
    list.push(rec.clone());
    let _ = save_known_devices(&list);
    rec
}

pub fn load_repos() -> Vec<RepoSubscription> {
    let mut list = crate::db::with_db(|conn| {
        conn.query_map(
            "SELECT name, url, apps, updated, builtin FROM repo_subscriptions ORDER BY builtin DESC, sort_order ASC",
            &[],
            |r| RepoSubscription {
                name: r.get_text(0),
                url: r.get_text(1),
                apps: r.get_i64(2).max(0) as usize,
                updated: r.get_text(3),
                builtin: r.get_i64(4) != 0,
            },
        )
    })
    .unwrap_or_default();
    if !list.is_empty() {
        let mut migrated = false;
        for repo in list.iter_mut() {
            if repo.builtin && repo.url == LEGACY_BUILTIN_REPO_URL {
                repo.url = OFFICIAL_REMOTE_REPO_URL.to_string();
                migrated = true;
            }
        }
        if migrated {
            let _ = save_repos(&list);
        }
        return list;
    }
    let defaults = vec![RepoSubscription {
        name: "ArkDock 官方开源主源".to_string(),
        url: OFFICIAL_REMOTE_REPO_URL.to_string(),
        apps: 65,
        updated: "官方远程源".to_string(),
        builtin: true,
    }];
    let _ = save_repos(&defaults);
    defaults
}

pub fn save_repos(list: &[RepoSubscription]) -> Result<(), String> {
    use crate::db::SqlParam;
    crate::db::with_db(|conn| {
        conn.exec_batch("BEGIN IMMEDIATE;")?;
        let res = (|| {
            conn.execute("DELETE FROM repo_subscriptions", &[])?;
            for (idx, r) in list.iter().enumerate() {
                conn.execute(
                    "INSERT INTO repo_subscriptions (url, name, apps, updated, builtin, sort_order) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                    &[
                        SqlParam::Text(&r.url),
                        SqlParam::Text(&r.name),
                        SqlParam::Int(r.apps as i64),
                        SqlParam::Text(&r.updated),
                        SqlParam::Int(if r.builtin { 1 } else { 0 }),
                        SqlParam::Int(idx as i64),
                    ],
                )?;
            }
            Ok(())
        })();
        if res.is_ok() {
            conn.exec_batch("COMMIT;")?;
        } else {
            let _ = conn.exec_batch("ROLLBACK;");
        }
        res
    })
}

fn managed_device_key(device_udid: Option<&str>) -> String {
    if let Some(udid) = device_udid.map(str::trim).filter(|s| !s.is_empty()) {
        let safe_id: String = udid
            .chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .take(16)
            .collect();
        if !safe_id.is_empty() {
            return safe_id;
        }
    }
    "desktop".to_string()
}

pub fn load_managed_apps_for_device(device_udid: Option<&str>) -> Vec<ManagedAppRecord> {
    use crate::db::SqlParam;
    let dev_key = managed_device_key(device_udid);
    crate::db::with_db(|conn| {
        conn.query_map(
            "SELECT bundle_name, display_name, version_name, source_type, days_left, status, auto_renew, cache_mb
             FROM managed_apps WHERE device_key = ?1 ORDER BY CASE WHEN status = 'self' THEN 1 ELSE 0 END, display_name ASC",
            &[SqlParam::Text(&dev_key)],
            |r| ManagedAppRecord {
                bundle_name: r.get_text(0),
                display_name: r.get_text(1),
                version_name: r.get_text(2),
                source_type: r.get_text(3),
                days_left: r.get_i64(4) as i32,
                status: r.get_text(5),
                auto_renew: r.get_i64(6) != 0,
                cache_mb: r.get_f64(7),
            },
        )
    })
    .unwrap_or_default()
}

pub fn save_managed_apps_for_device(
    device_udid: Option<&str>,
    list: &[ManagedAppRecord],
) -> Result<(), String> {
    use crate::db::SqlParam;
    let dev_key = managed_device_key(device_udid);
    crate::db::with_db(|conn| {
        conn.exec_batch("BEGIN IMMEDIATE;")?;
        let res = (|| {
            conn.execute(
                "DELETE FROM managed_apps WHERE device_key = ?1",
                &[SqlParam::Text(&dev_key)],
            )?;
            for m in list {
                conn.execute(
                    "INSERT INTO managed_apps (device_key, bundle_name, display_name, version_name, source_type, days_left, status, auto_renew, cache_mb)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
                    &[
                        SqlParam::Text(&dev_key),
                        SqlParam::Text(&m.bundle_name),
                        SqlParam::Text(&m.display_name),
                        SqlParam::Text(&m.version_name),
                        SqlParam::Text(&m.source_type),
                        SqlParam::Int(m.days_left as i64),
                        SqlParam::Text(&m.status),
                        SqlParam::Int(if m.auto_renew { 1 } else { 0 }),
                        SqlParam::Real(m.cache_mb),
                    ],
                )?;
            }
            Ok(())
        })();
        if res.is_ok() {
            conn.exec_batch("COMMIT;")?;
        } else {
            let _ = conn.exec_batch("ROLLBACK;");
        }
        res
    })
}

pub fn sync_managed_apps_with_device(device_udid: Option<&str>) -> Vec<ManagedAppRecord> {
    let mut list = load_managed_apps_for_device(device_udid);
    let Some(installed) = crate::hdc::list_installed_bundles(device_udid) else {
        return list;
    };

    let mut changed = false;
    let before_len = list.len();
    list.retain(|m| installed.contains(&m.bundle_name));
    if list.len() != before_len {
        changed = true;
    }

    let session = load_local_session();
    for item in list.iter_mut() {
        if let Some(info) = crate::hdc::bm_dump_bundle(device_udid, &item.bundle_name) {
            if !info.version_name.is_empty() && info.version_name != item.version_name {
                item.version_name = info.version_name;
                changed = true;
            }
        }
        if item.days_left > 1000 && session.cert_valid_days > 0 {
            item.days_left = session.cert_valid_days;
            changed = true;
        }
    }

    if installed.contains("dev.arkdock.app")
        && !list.iter().any(|m| m.bundle_name == "dev.arkdock.app")
    {
        let ver = crate::hdc::bm_dump_bundle(device_udid, "dev.arkdock.app")
            .map(|i| i.version_name)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "2.0.0".to_string());
        list.push(ManagedAppRecord {
            bundle_name: "dev.arkdock.app".to_string(),
            display_name: "方舟坞 ArkDock".to_string(),
            version_name: ver,
            source_type: "本体".to_string(),
            days_left: session.cert_valid_days,
            status: "self".to_string(),
            auto_renew: true,
            cache_mb: 2.0,
        });
        changed = true;
    }

    if changed {
        let _ = save_managed_apps_for_device(device_udid, &list);
    }
    list
}

fn accumulate_dir_stats(dir: &PathBuf, count: &mut usize, bytes: &mut u64) {
    if let Ok(entries) = std::fs::read_dir(dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            if p.is_dir() {
                accumulate_dir_stats(&p, count, bytes);
            } else if let Ok(meta) = entry.metadata() {
                *count += 1;
                *bytes += meta.len();
            }
        }
    }
}

pub fn get_cache_stats() -> CacheStats {
    let base = arkdock_data_dir();
    let cache_dir = base.join("cache");
    let sign_dir = base.join("sign_work");
    let mut file_count = 0usize;
    let mut total_bytes = 0u64;
    accumulate_dir_stats(&cache_dir, &mut file_count, &mut total_bytes);
    accumulate_dir_stats(&sign_dir, &mut file_count, &mut total_bytes);
    CacheStats {
        file_count,
        total_bytes,
        cache_dir: cache_dir.to_string_lossy().to_string(),
    }
}

pub fn clear_install_cache() -> Result<CacheStats, String> {
    let base = arkdock_data_dir();
    for sub in ["cache", "sign_work"] {
        let dir = base.join(sub);
        if dir.exists() {
            std::fs::remove_dir_all(&dir)
                .map_err(|e| format!("清理缓存目录 {} 失败: {e}", dir.display()))?;
        }
        let _ = std::fs::create_dir_all(&dir);
    }
    Ok(get_cache_stats())
}

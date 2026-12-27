use crate::commands::hap::{extract_auto_acls_from_hap, inspect_hap_bundle_and_version};
use crate::{hdc, storage, updater};
use serde::Serialize;
use std::path::PathBuf;

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncDebugAppsResult {
    pub apps: Vec<storage::ManagedAppRecord>,
    pub newly_added: usize,
    pub scanned_total: usize,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchRenewResult {
    pub apps: Vec<storage::ManagedAppRecord>,
    pub renewed_count: usize,
    pub target_days: i32,
    pub message: String,
}

#[tauri::command]
pub async fn list_managed_apps(
    device_udid: Option<String>,
) -> Result<Vec<storage::ManagedAppRecord>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        storage::sync_managed_apps_with_device(device_udid.as_deref())
    })
    .await
    .map_err(|e| format!("读取并双向同步托管应用清单失败: {e}"))
}

#[tauri::command]
pub async fn sync_device_debug_apps(
    device_udid: Option<String>,
) -> Result<SyncDebugAppsResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let debug_apps = hdc::list_device_debug_apps(device_udid.as_deref())?;
        let scanned_total = debug_apps.len();
        let mut list = storage::sync_managed_apps_with_device(device_udid.as_deref());
        let session = storage::load_local_session();
        let default_days = if session.cert_valid_days > 0 {
            session.cert_valid_days
        } else if session.real_name {
            365
        } else {
            14
        };
        let store_apps = updater::load_all_store_apps(device_udid.as_deref());
        let local_hist = storage::list_local_sign_history(device_udid.as_deref());

        let mut newly_added = 0usize;
        for info in debug_apps {
            if let Some(existing) = list.iter_mut().find(|m| m.bundle_name == info.bundle_name) {
                if !info.version_name.is_empty() && existing.version_name != info.version_name {
                    existing.version_name = info.version_name;
                }
                continue;
            }
            let (display_name, source_type, status) = if info.bundle_name == "dev.arkdock.app" {
                ("方舟坞 ArkDock".to_string(), "本体".to_string(), "self".to_string())
            } else if let Some(sa) = store_apps
                .iter()
                .find(|s| s.original_bundle_name == info.bundle_name)
            {
                (sa.name.clone(), "开源商店".to_string(), "ok".to_string())
            } else if let Some(lh) = local_hist
                .iter()
                .find(|h| h.signed_bundle_name == info.bundle_name)
            {
                (lh.display_name.clone(), "本地自签".to_string(), "ok".to_string())
            } else {
                let short = info
                    .bundle_name
                    .rsplit('.')
                    .next()
                    .filter(|s| !s.is_empty())
                    .unwrap_or(&info.bundle_name)
                    .to_string();
                (short, "设备导入".to_string(), "ok".to_string())
            };
            list.push(storage::ManagedAppRecord {
                bundle_name: info.bundle_name,
                display_name,
                version_name: if info.version_name.is_empty() {
                    "1.0.0".to_string()
                } else {
                    info.version_name
                },
                source_type,
                days_left: default_days,
                status,
                auto_renew: true,
                cache_mb: 0.0,
            });
            newly_added += 1;
        }
        let _ = storage::save_managed_apps_for_device(device_udid.as_deref(), &list);
        Ok(SyncDebugAppsResult {
            apps: list,
            newly_added,
            scanned_total,
        })
    })
    .await
    .map_err(|e| format!("扫描设备自签应用线程异常: {e}"))?
}

#[tauri::command]
pub async fn toggle_auto_renew(
    bundle_name: String,
    device_udid: Option<String>,
) -> Result<Vec<storage::ManagedAppRecord>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let mut list = storage::load_managed_apps_for_device(device_udid.as_deref());
        for item in &mut list {
            if item.bundle_name == bundle_name {
                item.auto_renew = !item.auto_renew;
            }
        }
        storage::save_managed_apps_for_device(device_udid.as_deref(), &list)?;
        Ok(list)
    })
    .await
    .map_err(|e| format!("更新自动续签状态失败: {e}"))?
}

#[tauri::command]
pub async fn remove_managed_app(
    bundle_name: String,
    device_udid: Option<String>,
) -> Result<Vec<storage::ManagedAppRecord>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let mut list = storage::load_managed_apps_for_device(device_udid.as_deref());
        list.retain(|m| m.bundle_name != bundle_name);
        storage::save_managed_apps_for_device(device_udid.as_deref(), &list)?;
        Ok(list)
    })
    .await
    .map_err(|e| format!("移除托管应用线程异常: {e}"))?
}

fn resolve_cached_hap_for_bundle(bundle_name: &str) -> Option<PathBuf> {
    let history = storage::list_local_sign_history(None);
    if let Some(rec) = history.iter().find(|h| h.signed_bundle_name == bundle_name) {
        if !rec.cached_hap_path.is_empty() {
            let p = PathBuf::from(&rec.cached_hap_path);
            if p.exists() {
                return Some(p);
            }
        }
        if !rec.source_path.is_empty() {
            let p = PathBuf::from(&rec.source_path);
            if p.exists() {
                return Some(p);
            }
        }
    }

    let cache_dir = storage::arkdock_data_dir().join("cache");
    let safe_file = bundle_name.replace(['/', '\\', ' ', ':'], "_");
    let direct = cache_dir.join(format!("{safe_file}.hap"));
    if direct.exists() {
        return Some(direct);
    }
    if let Ok(entries) = std::fs::read_dir(&cache_dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            if p.extension()
                .and_then(|s| s.to_str())
                .map(|s| s.eq_ignore_ascii_case("hap"))
                .unwrap_or(false)
            {
                if let Some((bn, _)) = inspect_hap_bundle_and_version(&p) {
                    if bn == bundle_name {
                        return Some(p);
                    }
                }
            }
        }
    }

    if bundle_name == "dev.arkdock.app" {
        if let Some(bundled) = storage::resolve_bundled_mobile_hap() {
            return Some(bundled);
        }
    }
    None
}

fn resolve_online_device_for_renew(device_udid: Option<&str>) -> Result<(String, String), String> {
    let devices = hdc::list_devices();
    let matched = crate::commands::install::select_target_device(&devices, device_udid)?;
    Ok((matched.udid.clone(), matched.connect_key.clone()))
}

fn renew_managed_app_real(
    item: &mut storage::ManagedAppRecord,
    resolved_udid: &str,
    connect_key: &str,
    target_days: i32,
) -> Result<String, String> {
    let hap_path = resolve_cached_hap_for_bundle(&item.bundle_name).ok_or_else(|| {
        format!(
            "未找到 {} ({}) 的本地缓存 .hap，请先在「本地自签」或「软件源」重新安装一次以建立缓存",
            item.display_name, item.bundle_name
        )
    })?;

    let sign_work_dir = storage::arkdock_data_dir().join("sign_work");
    let _ = std::fs::create_dir_all(&sign_work_dir);
    let safe_file = item.bundle_name.replace(['/', '\\', ' ', ':'], "_");
    let signed_hap = sign_work_dir.join(format!("{safe_file}_renew_signed.hap"));

    let orig_bundle = inspect_hap_bundle_and_version(&hap_path).map(|(b, _)| b);
    let new_bundle_opt = match orig_bundle.as_deref() {
        Some(orig) if orig != item.bundle_name => Some(item.bundle_name.as_str()),
        _ => None,
    };
    let auto_acls = extract_auto_acls_from_hap(&hap_path);

    let sign_msg = updater::sign_unsigned_hap_for_device(
        &hap_path,
        &signed_hap,
        &item.bundle_name,
        resolved_udid,
        new_bundle_opt,
        &auto_acls,
    )?;
    hdc::install_hap(connect_key, signed_hap.to_str().unwrap_or(""))?;

    item.days_left = target_days;
    if item.status != "self" {
        item.status = "ok".to_string();
    }
    Ok(sign_msg)
}

#[tauri::command]
pub async fn batch_renew_apps(
    real_name: bool,
    device_udid: Option<String>,
) -> Result<BatchRenewResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let (resolved_udid, connect_key) =
            resolve_online_device_for_renew(device_udid.as_deref())?;
        let mut list = storage::load_managed_apps_for_device(Some(&resolved_udid));
        let session = storage::load_local_session();
        let target_days = if session.cert_valid_days > 0 {
            session.cert_valid_days
        } else if real_name {
            365
        } else {
            14
        };
        list.sort_by_key(|m| {
            if m.status == "self" || m.bundle_name == "dev.arkdock.app" {
                1
            } else {
                0
            }
        });

        let mut succeeded = 0usize;
        let mut failures: Vec<String> = Vec::new();
        for item in &mut list {
            if item.auto_renew
                && (item.status == "soon" || item.status == "expired" || item.days_left <= 7)
            {
                match renew_managed_app_real(item, &resolved_udid, &connect_key, target_days) {
                    Ok(_) => succeeded += 1,
                    Err(e) => failures.push(format!("{}: {e}", item.display_name)),
                }
            }
        }
        if succeeded > 0 {
            storage::save_managed_apps_for_device(Some(&resolved_udid), &list)?;
        }
        if !failures.is_empty() {
            if succeeded == 0 {
                return Err(format!("批量续签失败：{}", failures.join("；")));
            }
            return Err(format!(
                "已完成 {succeeded} 项重签安装，{} 项失败：{}",
                failures.len(),
                failures.join("；")
            ));
        }
        let message = if succeeded == 0 {
            "当前没有开启自动续签且临期（≤7 天）或已过期的应用，无需批量重签".to_string()
        } else {
            format!("已完成 {succeeded} 个应用的批量重签续期（有效期 {target_days} 天，普通 App 优先、本体置底）")
        };
        Ok(BatchRenewResult {
            apps: list,
            renewed_count: succeeded,
            target_days,
            message,
        })
    })
    .await
    .map_err(|e| format!("批量续签后台线程异常: {e}"))?
}

#[tauri::command]
pub async fn renew_single_app(
    real_name: bool,
    bundle_name: String,
    device_udid: Option<String>,
) -> Result<Vec<storage::ManagedAppRecord>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let (resolved_udid, connect_key) =
            resolve_online_device_for_renew(device_udid.as_deref())?;
        let mut list = storage::load_managed_apps_for_device(Some(&resolved_udid));
        let session = storage::load_local_session();
        let target_days = if session.cert_valid_days > 0 {
            session.cert_valid_days
        } else if real_name {
            365
        } else {
            14
        };
        let Some(item) = list.iter_mut().find(|m| m.bundle_name == bundle_name) else {
            return Err(format!("未在托管账本中找到应用: {bundle_name}"));
        };
        renew_managed_app_real(item, &resolved_udid, &connect_key, target_days)?;
        storage::save_managed_apps_for_device(Some(&resolved_udid), &list)?;
        Ok(list)
    })
    .await
    .map_err(|e| format!("单应用续签后台线程异常: {e}"))?
}

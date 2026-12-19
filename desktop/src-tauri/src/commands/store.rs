use crate::{storage, updater};

#[tauri::command]
pub async fn load_default_source(
    device_udid: Option<String>,
) -> Result<Vec<updater::StoreAppItem>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        updater::load_all_store_apps(device_udid.as_deref())
    })
    .await
    .map_err(|e| format!("读取软件源线程异常: {e}"))
}

#[tauri::command]
pub async fn refresh_store_sources(
    device_udid: Option<String>,
) -> Result<Vec<updater::StoreAppItem>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        updater::refresh_all_store_apps(device_udid.as_deref())
    })
    .await
    .map_err(|e| format!("并发检查软件源更新线程异常: {e}"))
}

#[tauri::command]
pub async fn list_repos() -> Result<Vec<storage::RepoSubscription>, String> {
    tauri::async_runtime::spawn_blocking(storage::load_repos)
        .await
        .map_err(|e| format!("读取软件源列表失败: {e}"))
}

#[tauri::command]
pub async fn add_repo(name: String, url: String) -> Result<Vec<storage::RepoSubscription>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let trimmed_url = url.trim().to_string();
        if trimmed_url.is_empty() {
            return Err("软件源 JSON 地址不能为空".to_string());
        }
        let (detected_name, app_count) = updater::validate_and_inspect_source_json(&trimmed_url)?;
        let final_name = if !name.trim().is_empty() {
            name.trim().to_string()
        } else {
            detected_name.unwrap_or_else(|| "自定义 JSON 软件源".to_string())
        };

        let mut list = storage::load_repos();
        if let Some(existing) = list.iter_mut().find(|r| r.url == trimmed_url) {
            existing.name = final_name;
            existing.apps = app_count;
            existing.updated = "刚刚".to_string();
        } else {
            list.push(storage::RepoSubscription {
                name: final_name,
                url: trimmed_url,
                apps: app_count,
                updated: "刚刚".to_string(),
                builtin: false,
            });
        }
        storage::save_repos(&list)?;
        Ok(list)
    })
    .await
    .map_err(|e| format!("保存软件源线程异常: {e}"))?
}

#[tauri::command]
pub async fn remove_repo(url: String) -> Result<Vec<storage::RepoSubscription>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let mut list = storage::load_repos();
        list.retain(|r| r.builtin || r.url != url);
        storage::save_repos(&list)?;
        Ok(list)
    })
    .await
    .map_err(|e| format!("移除软件源线程异常: {e}"))?
}

#[tauri::command]
pub async fn probe_update_source(
    url: String,
    installed_version: Option<String>,
    pattern_override: Option<String>,
    prev_etag: Option<String>,
    prev_last_modified: Option<String>,
    prev_content_length: Option<u64>,
) -> Result<updater::UpdateProbeResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        updater::probe_update_source(
            &url,
            installed_version.as_deref(),
            pattern_override.as_deref(),
            prev_etag.as_deref(),
            prev_last_modified.as_deref(),
            prev_content_length,
        )
    })
    .await
    .map_err(|e| format!("更新探测后台线程异常: {e}"))?
}

#[tauri::command]
pub async fn list_tracked_updates() -> Result<Vec<updater::TrackedUpdateItem>, String> {
    tauri::async_runtime::spawn_blocking(updater::load_tracked_updates)
        .await
        .map_err(|e| format!("读取更新跟踪列表失败: {e}"))
}

#[tauri::command]
pub async fn save_tracked_update(
    item: updater::TrackedUpdateItem,
) -> Result<Vec<updater::TrackedUpdateItem>, String> {
    tauri::async_runtime::spawn_blocking(move || updater::upsert_tracked_update(item))
        .await
        .map_err(|e| format!("保存更新跟踪项失败: {e}"))?
}

#[tauri::command]
pub async fn remove_tracked_update(
    id: String,
) -> Result<Vec<updater::TrackedUpdateItem>, String> {
    tauri::async_runtime::spawn_blocking(move || updater::remove_tracked_update(&id))
        .await
        .map_err(|e| format!("移除更新跟踪项失败: {e}"))?
}

#[tauri::command]
pub async fn check_all_tracked_updates() -> Result<Vec<updater::TrackedUpdateItem>, String> {
    tauri::async_runtime::spawn_blocking(updater::check_all_tracked_updates)
        .await
        .map_err(|e| format!("批量检查更新失败: {e}"))
}

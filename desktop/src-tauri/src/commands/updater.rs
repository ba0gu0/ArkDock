use crate::updater::release_feed;
use serde::Serialize;
use std::sync::{Arc, Mutex, OnceLock};
use tauri::{Emitter, Url};
use tauri_plugin_updater::{Update, UpdaterExt};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DesktopUpdateCheckResult {
    pub available: bool,
    pub version: String,
    pub body: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DesktopUpdateProgressEvent {
    pub event: String,
    pub downloaded: u64,
    pub content_length: Option<u64>,
    pub pct: u8,
}

static PENDING_UPDATE: OnceLock<Mutex<Option<Update>>> = OnceLock::new();

fn pending_slot() -> &'static Mutex<Option<Update>> {
    PENDING_UPDATE.get_or_init(|| Mutex::new(None))
}

#[tauri::command]
pub async fn check_desktop_update(app: tauri::AppHandle) -> Result<DesktopUpdateCheckResult, String> {
    if let Ok(mut guard) = pending_slot().lock() {
        *guard = None;
    }

    let raw_urls = tauri::async_runtime::spawn_blocking(release_feed::discover_arkdock_release_manifest_urls)
        .await
        .map_err(|e| format!("发现 Release 更新清单线程异常: {e}"))?;

    let endpoints: Vec<Url> = raw_urls
        .iter()
        .filter_map(|u| Url::parse(u).ok())
        .collect();
    if endpoints.is_empty() {
        return Err("未找到有效的 GitHub Release 更新端点".to_string());
    }

    let updater = app
        .updater_builder()
        .endpoints(endpoints)
        .map_err(|e| format!("配置更新端点失败: {e}"))?
        .build()
        .map_err(|e| format!("初始化桌面更新器失败: {e}"))?;

    match updater
        .check()
        .await
        .map_err(|e| format!("检查桌面端 Release 更新失败: {e}"))?
    {
        Some(update) => {
            let res = DesktopUpdateCheckResult {
                available: true,
                version: update.version.clone(),
                body: update.body.clone().unwrap_or_default(),
            };
            if let Ok(mut guard) = pending_slot().lock() {
                *guard = Some(update);
            }
            Ok(res)
        }
        None => Ok(DesktopUpdateCheckResult {
            available: false,
            version: String::new(),
            body: String::new(),
        }),
    }
}

#[tauri::command]
pub async fn install_desktop_update(app: tauri::AppHandle) -> Result<(), String> {
    let update = pending_slot()
        .lock()
        .map_err(|_| "更新状态锁异常".to_string())?
        .take()
        .ok_or_else(|| "当前没有待安装的桌面端更新，请先重新检查更新".to_string())?;

    let downloaded = Arc::new(Mutex::new(0u64));
    let started = Arc::new(Mutex::new(false));
    let app_progress = app.clone();
    let app_finish = app.clone();
    let dl_ref = downloaded.clone();
    let started_ref = started.clone();

    update
        .download_and_install(
            move |chunk_len, content_len| {
                let mut is_started = started_ref.lock().unwrap_or_else(|e| e.into_inner());
                if !*is_started {
                    *is_started = true;
                    let _ = app_progress.emit(
                        "desktop-update-progress",
                        DesktopUpdateProgressEvent {
                            event: "Started".to_string(),
                            downloaded: 0,
                            content_length: content_len,
                            pct: 2,
                        },
                    );
                }
                let mut total = dl_ref.lock().unwrap_or_else(|e| e.into_inner());
                *total = total.saturating_add(chunk_len as u64);
                let pct = match content_len {
                    Some(len) if len > 0 => ((*total as f64 / len as f64) * 100.0).round().clamp(2.0, 99.0) as u8,
                    _ => 50,
                };
                let _ = app_progress.emit(
                    "desktop-update-progress",
                    DesktopUpdateProgressEvent {
                        event: "Progress".to_string(),
                        downloaded: *total,
                        content_length: content_len,
                        pct,
                    },
                );
            },
            move || {
                let _ = app_finish.emit(
                    "desktop-update-progress",
                    DesktopUpdateProgressEvent {
                        event: "Finished".to_string(),
                        downloaded: 0,
                        content_length: None,
                        pct: 100,
                    },
                );
            },
        )
        .await
        .map_err(|e| format!("下载或安装桌面端更新失败: {e}"))
}

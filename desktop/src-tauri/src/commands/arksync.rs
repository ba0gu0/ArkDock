use crate::commands::sync::BootstrapSyncResult;
use crate::commands::sync_envelope::{attach_credential_fields, build_sync_repos_and_apps};
use crate::{hdc, storage};
use std::time::{SystemTime, UNIX_EPOCH};

#[tauri::command]
pub async fn export_arksync(
    udid: String,
    connect_key: Option<String>,
    pin6: String,
) -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(move || {
        if pin6.trim().len() != 6 || !pin6.chars().all(|c| c.is_ascii_digit()) {
            return Err("PIN 码必须为 6 位数字".to_string());
        }
        let session = storage::load_local_session();
        let now_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
        let (repos_json, store_apps_json) = build_sync_repos_and_apps(Some(&udid));
        let managed_json: Vec<serde_json::Value> =
            storage::load_managed_apps_for_device(Some(&udid))
                .into_iter()
                .map(|m| {
                    let expire_at =
                        now_ms.saturating_add((m.days_left.max(0) as u64) * 86_400_000);
                    serde_json::json!({
                        "bundleName": m.bundle_name,
                        "appName": m.display_name,
                        "version": m.version_name,
                        "originalBundleName": m.bundle_name,
                        "coexist": false,
                        "expireAt": expire_at,
                        "renewTrack": if session.real_name { "long_365" } else { "short_14" }
                    })
                })
                .collect();

        let mut payload_obj = serde_json::json!({
            "schemaVersion": 3,
            "channel": "arksync_offline",
            "deviceUdid": udid,
            "userName": session.user_name,
            "realName": session.real_name,
            "countryCode": session.country_code,
            "certSha256": session.cert_sha256,
            "certValidDays": session.cert_valid_days,
            "repos": repos_json,
            "storeApps": store_apps_json,
            "managedApps": managed_json,
            "exportedAt": SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
        });
        attach_credential_fields(&mut payload_obj, true, true);
        let out_path = storage::export_arksync_with_pin(&payload_obj.to_string(), &pin6)?;
        let live_target = connect_key
            .filter(|s| !s.trim().is_empty())
            .or_else(|| hdc::resolve_live_connect_key(Some(&udid)));
        if let Some(target) = live_target {
            let _ = hdc::send_file(&target, &out_path, "/data/local/tmp/arkdock-export.arksync");
        }
        Ok(out_path)
    })
    .await
    .map_err(|e| format!("导出同步包后台线程异常: {e}"))?
}

#[tauri::command]
pub async fn import_arksync(file_path: String, pin6: String) -> Result<BootstrapSyncResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        if pin6.trim().len() != 6 || !pin6.chars().all(|c| c.is_ascii_digit()) {
            return Err("PIN 码必须为 6 位数字".to_string());
        }
        let raw_json = storage::decrypt_arksync_with_pin(file_path.trim(), pin6.trim())?;
        let val: serde_json::Value =
            serde_json::from_str(&raw_json).map_err(|e| format!("同步包 JSON 解析失败: {e}"))?;

        let udid = val
            .get("deviceUdid")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        let model = val
            .get("model")
            .and_then(|v| v.as_str())
            .unwrap_or("HarmonyOS Device")
            .to_string();
        let api_version = val
            .get("apiVersion")
            .and_then(|v| v.as_str())
            .unwrap_or("API 20+")
            .to_string();

        let mut logs = Vec::new();
        if !udid.is_empty() {
            let short = hdc::shorten_udid(&udid);
            storage::mark_device_bootstrapped(
                &udid,
                &short,
                &model,
                &api_version,
                "arksync_offline",
                None,
            );
            logs.push(format!("[1/3] 已识别离线同步设备：{model} ({short})"));
        } else {
            logs.push("[1/3] 已解密手机端离线同步包".to_string());
        }

        let mut repo_added = 0usize;
        if let Some(arr) = val.get("repos").and_then(|v| v.as_array()) {
            let mut repos = storage::load_repos();
            for item in arr {
                let url = item.get("url").and_then(|v| v.as_str()).unwrap_or("").trim();
                let name = item.get("name").and_then(|v| v.as_str()).unwrap_or("自定义源").trim();
                if !url.is_empty() && !repos.iter().any(|r| r.url == url) {
                    repos.push(storage::RepoSubscription {
                        name: name.to_string(),
                        url: url.to_string(),
                        apps: 0,
                        updated: "离线同步".to_string(),
                        builtin: false,
                    });
                    repo_added += 1;
                }
            }
            if repo_added > 0 {
                let _ = storage::save_repos(&repos);
            }
        }
        logs.push(format!("[2/3] 软件源合并完成（新增 {repo_added} 个订阅源）"));

        let mut app_merged = 0usize;
        if let Some(arr) = val.get("managedApps").and_then(|v| v.as_array()) {
            let target_udid = if udid.is_empty() { None } else { Some(udid.as_str()) };
            let mut managed = storage::load_managed_apps_for_device(target_udid);
            let now_ms = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_millis() as u64)
                .unwrap_or(0);
            for item in arr {
                let bn = item
                    .get("bundleName")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim();
                if bn.is_empty() {
                    continue;
                }
                let display_name = item
                    .get("appName")
                    .or_else(|| item.get("displayName"))
                    .and_then(|v| v.as_str())
                    .unwrap_or(bn)
                    .to_string();
                let version_name = item
                    .get("version")
                    .or_else(|| item.get("versionName"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("1.0.0")
                    .to_string();
                let days_left = item
                    .get("daysLeft")
                    .and_then(|v| v.as_i64())
                    .map(|d| d as i32)
                    .unwrap_or_else(|| {
                        let exp = item.get("expireAt").and_then(|v| v.as_u64()).unwrap_or(0);
                        if exp > now_ms {
                            ((exp - now_ms) / 86_400_000) as i32
                        } else {
                            14
                        }
                    });
                let status = if bn == "dev.arkdock.app" {
                    "self"
                } else if days_left <= 0 {
                    "expired"
                } else if days_left <= 7 {
                    "soon"
                } else {
                    "ok"
                }
                .to_string();
                if let Some(existing) = managed.iter_mut().find(|m| m.bundle_name == bn) {
                    existing.display_name = display_name;
                    existing.version_name = version_name;
                    existing.days_left = days_left;
                    existing.status = status;
                } else {
                    managed.push(storage::ManagedAppRecord {
                        bundle_name: bn.to_string(),
                        display_name,
                        version_name,
                        source_type: "离线同步".to_string(),
                        days_left,
                        status,
                        auto_renew: true,
                        cache_mb: 0.0,
                    });
                }
                app_merged += 1;
            }
            if app_merged > 0 {
                let _ = storage::save_managed_apps_for_device(target_udid, &managed);
            }
        }
        logs.push(format!("[3/3] 托管应用状态已合并（同步 {app_merged} 个应用）"));

        Ok(BootstrapSyncResult {
            task_id: format!("arksync_in_{}", storage::now_unix_secs()),
            channel: "arksync_offline".to_string(),
            sync_mode: "bidirectional_sync".to_string(),
            transport: "arksync_offline".to_string(),
            require_confirm: false,
            ack_status: "confirmed".to_string(),
            logs,
        })
    })
    .await
    .map_err(|e| format!("导入离线同步包后台线程异常: {e}"))?
}

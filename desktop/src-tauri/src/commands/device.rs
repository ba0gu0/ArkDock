use crate::{hdc, storage};
use serde::Serialize;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HdcToolchainInfo {
    pub available: bool,
    pub bundled: bool,
    pub path: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BundledMobileInfo {
    pub version_name: String,
    pub version_code: u64,
    pub hap_path: Option<String>,
    pub source: String,
}

fn prune_phantom_known_devices(
    connect_key: &str,
    usb_key: Option<&str>,
    wireless_addr: Option<&str>,
) {
    let known = storage::load_known_devices();
    let endpoints: Vec<&str> = [Some(connect_key), usb_key, wireless_addr]
        .into_iter()
        .flatten()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect();
    for k in known {
        if hdc::is_valid_hardware_udid(&k.udid) {
            continue;
        }
        let matches_endpoint = endpoints.iter().any(|ep| k.udid.eq_ignore_ascii_case(ep));
        let is_orphan_placeholder =
            !k.bootstrapped && (k.model == "HarmonyOS Device" || k.model.starts_with("待授权设备"));
        if matches_endpoint || is_orphan_placeholder {
            let _ = storage::remove_known_device(&k.udid);
        }
    }
}

fn enrich_and_record_devices(raw: Vec<hdc::DeviceInfo>) -> Vec<hdc::DeviceInfo> {
    let known_before = storage::load_known_devices();
    let mut out = Vec::with_capacity(raw.len());
    for mut d in raw {
        if !hdc::is_valid_hardware_udid(&d.udid) {
            // 未授权或 bm get --udid 暂未拿到 64 位真 UDID 时，仅做在线展示，不写入持久化设备库
            out.push(d);
            continue;
        }
        prune_phantom_known_devices(
            &d.connect_key,
            d.usb_key.as_deref(),
            d.wireless_addr.as_deref(),
        );
        let prev = known_before
            .iter()
            .find(|k| k.udid.eq_ignore_ascii_case(&d.udid));
        let prev_first = prev.and_then(|k| k.first_transport.clone());
        let prev_last = prev.map(|k| k.last_transport.clone());

        let mut rec = storage::record_device_seen(
            &d.udid,
            &d.short_udid,
            &d.model,
            &d.api_version,
            &d.transport,
            d.wireless_addr.as_deref(),
        );
        if let Some(app_info) = hdc::bm_dump_bundle(Some(&d.connect_key), "dev.arkdock.app") {
            let ver = app_info.version_name.trim().to_string();
            if !ver.is_empty() {
                d.arkdock_version = Some(ver);
            }
            if app_info.version_code > 0 {
                d.arkdock_version_code = Some(app_info.version_code);
            }
            if !rec.bootstrapped {
                rec = storage::mark_device_bootstrapped(
                    &d.udid,
                    &d.short_udid,
                    &d.model,
                    &d.api_version,
                    &d.transport,
                    d.wireless_addr.as_deref(),
                );
            }
        }
        d.bootstrapped = rec.bootstrapped;
        d.first_transport = rec.first_transport.clone();
        d.last_transport = Some(rec.last_transport.clone());
        d.last_synced_at = rec.last_synced_at;
        if d.wireless_addr.is_none() {
            d.wireless_addr = rec.last_wireless_addr.clone();
        }
        d.transport_switched = prev_first
            .as_deref()
            .map(|ft| ft != d.transport)
            .unwrap_or(false)
            || prev_last
                .as_deref()
                .map(|lt| lt != d.transport)
                .unwrap_or(false);
        out.push(d);
    }
    out
}

fn refresh_devices_and_rports(force: bool) -> Vec<hdc::DeviceInfo> {
    let devices = hdc::auto_reconnect::get_or_refresh_enriched_devices(force, enrich_and_record_devices);
    // 为所有在线 USB/无线调试设备维护反向端口转发 (手机 127.0.0.1:18996 -> PC :18996)
    let mut active_keys: Vec<String> = Vec::new();
    for d in &devices {
        if !d.connect_key.trim().is_empty() && !active_keys.contains(&d.connect_key) {
            active_keys.push(d.connect_key.clone());
        }
        if let Some(uk) = &d.usb_key {
            if !uk.trim().is_empty() && !active_keys.contains(uk) {
                active_keys.push(uk.clone());
            }
        }
    }
    let pc_port = crate::sync_server::active_lan_port();
    hdc::sync_rports_for_online_targets(&active_keys, pc_port);
    devices
}

#[tauri::command]
pub async fn detect_hdc_devices(force_refresh: Option<bool>) -> Result<Vec<hdc::DeviceInfo>, String> {
    let force = force_refresh.unwrap_or(false);
    tauri::async_runtime::spawn_blocking(move || refresh_devices_and_rports(force))
        .await
        .map_err(|e| format!("后台设备探测线程异常: {e}"))
}

#[tauri::command]
pub async fn list_known_devices() -> Result<Vec<storage::KnownDeviceRecord>, String> {
    tauri::async_runtime::spawn_blocking(|| {
        let list = storage::load_known_devices();
        let mut pruned = false;
        for k in &list {
            if !hdc::is_valid_hardware_udid(&k.udid)
                && !k.bootstrapped
                && (k.model == "HarmonyOS Device" || k.model.starts_with("待授权设备"))
            {
                let _ = storage::remove_known_device(&k.udid);
                pruned = true;
            }
        }
        if pruned {
            storage::load_known_devices()
        } else {
            list
        }
    })
    .await
    .map_err(|e| format!("读取已记忆设备失败: {e}"))
}

#[tauri::command]
pub async fn remove_known_device(udid: String) -> Result<Vec<storage::KnownDeviceRecord>, String> {
    tauri::async_runtime::spawn_blocking(move || storage::remove_known_device(&udid))
        .await
        .map_err(|e| format!("移除设备记录线程异常: {e}"))?
}

#[tauri::command]
pub async fn connect_wireless_device(addr: String) -> Result<Vec<hdc::DeviceInfo>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        hdc::connect_wireless(&addr)?;
        let want = addr.trim().to_string();
        for _ in 0..5 {
            if hdc::list_raw_targets()
                .iter()
                .any(|t| t.eq_ignore_ascii_case(&want))
            {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(300));
        }
        Ok(refresh_devices_and_rports(true))
    })
    .await
    .map_err(|e| format!("无线连接线程异常: {e}"))?
}

#[tauri::command]
pub async fn disconnect_wireless_device(addr: String) -> Result<Vec<hdc::DeviceInfo>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        hdc::disconnect_wireless(&addr)?;
        Ok(refresh_devices_and_rports(true))
    })
    .await
    .map_err(|e| format!("断开无线连接线程异常: {e}"))?
}

#[tauri::command]
pub async fn discover_wireless_hdc() -> Result<Vec<hdc::DiscoveredWirelessHdc>, String> {
    tauri::async_runtime::spawn_blocking(hdc::discover_wireless_hdc_devices)
        .await
        .map_err(|e| format!("扫描无线调试设备线程异常: {e}"))
}

#[tauri::command]
pub async fn auto_reconnect_known_wireless() -> Result<Vec<String>, String> {
    tauri::async_runtime::spawn_blocking(hdc::auto_reconnect::try_auto_reconnect_known_wireless)
        .await
        .map_err(|e| format!("历史无线设备探针重连线程异常: {e}"))
}

#[tauri::command]
pub async fn background_discover_wireless() -> Result<hdc::BackgroundDiscoverResult, String> {
    tauri::async_runtime::spawn_blocking(hdc::auto_reconnect::background_discover_and_reconnect)
        .await
        .map_err(|e| format!("后台无线调试发现线程异常: {e}"))
}

#[tauri::command]
pub async fn launch_installed_app(
    udid: Option<String>,
    bundle_name: String,
) -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let target = hdc::resolve_live_connect_key(udid.as_deref())
            .ok_or_else(|| "未检测到在线设备，无法拉起应用".to_string())?;
        hdc::launch_app(&target, &bundle_name)
    })
    .await
    .map_err(|e| format!("拉起应用后台线程异常: {e}"))?
}

#[tauri::command]
pub async fn get_hdc_toolchain_info() -> Result<HdcToolchainInfo, String> {
    tauri::async_runtime::spawn_blocking(|| {
        if let Some(p) = hdc::resolve_hdc_binary() {
            let s = p.to_string_lossy().to_string();
            let bundled = p.parent().and_then(|dir| dir.file_name())
                .is_some_and(|dir| dir == "hdc-runtime" || dir == env!("ARKDOCK_TARGET_TRIPLE"));
            HdcToolchainInfo {
                available: true,
                bundled,
                path: s,
            }
        } else {
            HdcToolchainInfo {
                available: false,
                bundled: false,
                path: String::new(),
            }
        }
    })
    .await
    .map_err(|e| format!("读取 hdc 工具链状态失败: {e}"))
}

#[tauri::command]
pub async fn get_bundled_mobile_info() -> Result<BundledMobileInfo, String> {
    tauri::async_runtime::spawn_blocking(|| {
        let resolved = crate::updater::mobile_hap::resolve_best_mobile_hap();
        BundledMobileInfo {
            version_name: resolved.version_name,
            version_code: resolved.version_code,
            hap_path: resolved.path.map(|p| p.to_string_lossy().to_string()),
            source: resolved.source,
        }
    })
    .await
    .map_err(|e| format!("读取内置手机端信息失败: {e}"))
}

#[tauri::command]
pub async fn sync_latest_mobile_hap(
    repo_url: Option<String>,
    force: Option<bool>,
) -> Result<crate::updater::mobile_hap::MobileHapSyncResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        crate::updater::mobile_hap::sync_latest_mobile_hap(repo_url, force.unwrap_or(false))
    })
    .await
    .map_err(|e| format!("检查/下载手机端 HAP 线程异常: {e}"))?
}

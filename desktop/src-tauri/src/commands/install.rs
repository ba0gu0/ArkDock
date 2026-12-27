use crate::commands::hap::inspect_local_hap_sync;
use crate::commands::install_stages::{stage1_prepare_hap, stage5_record_ledger};
use crate::{hap_transfer, hdc, storage, sync_server, updater};
use serde::Serialize;
use std::time::Duration;
use tauri::Emitter;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InstallProgressEvent {
    pub bundle_name: String,
    pub display_name: String,
    pub stage_index: u8,
    pub total_stages: u8,
    pub stage_label: String,
    pub detail: String,
    pub pct: u8,
    pub status: String,
    pub device_udid: String,
    pub connect_key: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub transfer_pct: Option<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub transfer_speed: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub transfer_size: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InstallPipelineResult {
    pub bundle_name: String,
    pub display_name: String,
    pub device_udid: String,
    pub connect_key: String,
    pub installed_on_device: bool,
    pub pushed_to_phone: bool,
    pub summary: String,
}

#[allow(clippy::too_many_arguments)]
pub fn emit_install_progress(
    app: &tauri::AppHandle,
    display_name: &str,
    cur_bundle: &str,
    stage_index: u8,
    stage_label: &str,
    detail: &str,
    pct: u8,
    status: &str,
    dev_udid: &str,
    conn_key: &str,
) {
    emit_install_event(app, display_name, cur_bundle, stage_index, stage_label, detail, pct, status, dev_udid, conn_key, None, None, None);
}

#[allow(clippy::too_many_arguments)]
pub fn emit_install_transfer_progress(
    app: &tauri::AppHandle,
    display_name: &str,
    cur_bundle: &str,
    stage_index: u8,
    stage_label: &str,
    detail: &str,
    pct: u8,
    dev_udid: &str,
    conn_key: &str,
    transfer_pct: Option<u8>,
    transfer_speed: Option<String>,
    transfer_size: Option<String>,
) {
    emit_install_event(app, display_name, cur_bundle, stage_index, stage_label, detail, pct, "running", dev_udid, conn_key, transfer_pct, transfer_speed, transfer_size);
}

#[allow(clippy::too_many_arguments)]
fn emit_install_event(
    app: &tauri::AppHandle, display_name: &str, cur_bundle: &str, stage_index: u8,
    stage_label: &str, detail: &str, pct: u8, status: &str, dev_udid: &str, conn_key: &str,
    transfer_pct: Option<u8>, transfer_speed: Option<String>, transfer_size: Option<String>,
) {
    let _ = app.emit("install-progress", InstallProgressEvent {
        bundle_name: cur_bundle.to_string(), display_name: display_name.to_string(),
        stage_index, total_stages: 5, stage_label: stage_label.to_string(),
        detail: detail.to_string(), pct, status: status.to_string(),
        device_udid: dev_udid.to_string(), connect_key: conn_key.to_string(),
        transfer_pct, transfer_speed, transfer_size,
    });
}

pub(crate) fn select_target_device<'a>(
    devices: &'a [hdc::DeviceInfo],
    requested_udid: Option<&str>,
) -> Result<&'a hdc::DeviceInfo, String> {
    if let Some(req) = requested_udid.map(str::trim).filter(|s| !s.is_empty()) {
        devices
            .iter()
            .find(|d| d.udid.eq_ignore_ascii_case(req) || d.connect_key == req)
            .ok_or_else(|| {
                "选定的目标设备已离线或断开，已取消操作以避免误装到其他设备；请重新连接或切换目标设备"
                    .to_string()
            })
    } else {
        devices.first().ok_or_else(|| {
            "未检测到在线设备，请先通过 USB 或无线调试连接手机".to_string()
        })
    }
}

#[allow(clippy::too_many_arguments)]
fn run_lan_hap_push_fallback(
    app: &tauri::AppHandle,
    peer: &sync_server::LanPeerInfo,
    bundle_name: String,
    display_name: String,
    version_name: Option<String>,
    size_mb: Option<f64>,
    local_hap_path: Option<String>,
    remote_hap_url: Option<String>,
    keep_original_bundle: bool,
    allow_cache: bool,
) -> Result<InstallPipelineResult, String> {
    let resolved_udid = peer.device_udid.clone();
    let conn_label = format!("LAN {}", peer.ip);
    let cache_dir = storage::arkdock_data_dir().join("cache");
    let _ = std::fs::create_dir_all(&cache_dir);
    let safe_file = bundle_name.replace(['/', '\\', ' ', ':'], "_");
    let cached_hap = cache_dir.join(format!("{safe_file}.hap"));

    let prepared = stage1_prepare_hap(
        app,
        &display_name,
        bundle_name,
        version_name.unwrap_or_else(|| "1.0.0".to_string()),
        size_mb.unwrap_or(12.0),
        local_hap_path.as_deref(),
        remote_hap_url.as_deref(),
        &resolved_udid,
        keep_original_bundle,
        allow_cache,
        &cache_dir,
        &cached_hap,
    )?;
    let resolved_bundle = prepared.bundle_name;
    let resolved_version = prepared.version_name;
    let is_self_update = resolved_bundle == "dev.arkdock.app";

    emit_install_progress(
        app,
        &display_name,
        &resolved_bundle,
        2,
        "准备局域网推送包",
        "未连接调试模式，已自动降级为电脑局域网同步推送（跳过电脑端签名，由手机端自签安装）",
        42,
        "running",
        &resolved_udid,
        &conn_label,
    );

    let notice = hap_transfer::stage_hap_transfer(
        &resolved_udid,
        &prepared.hap_path,
        &display_name,
        &resolved_bundle,
        &resolved_version,
        is_self_update,
        keep_original_bundle,
    )
    .map_err(|e| {
        emit_install_progress(
            app, &display_name, &resolved_bundle, 2, "准备局域网推送包", &e, 42, "error", &resolved_udid, &conn_label,
        );
        e
    })?;

    emit_install_progress(
        app, &display_name, &resolved_bundle, 3, "锁定局域网在线手机",
        &format!("已锁定已配对手机 {}（{} · {:.1} MB），等待手机心跳接单…", peer.model, peer.ip, prepared.size_mb),
        62, "running", &resolved_udid, &conn_label,
    );
    emit_install_progress(
        app, &display_name, &resolved_bundle, 4, "推送安装包至手机自签列表",
        &format!("正在通过局域网传输 {} 至 {}…", display_name, peer.model),
        80, "running", &resolved_udid, &conn_label,
    );

    let ack = hap_transfer::wait_for_hap_transfer_ack(
        &resolved_udid, &notice.transfer_id, Duration::from_secs(180),
        |p| {
            let detail = if p.verifying {
                format!("已传输 {}，等待手机端 {} 校验 SHA-256 并加入自签列表…", p.size_label, peer.model)
            } else {
                format!("正在向 {} 传输安装包…", peer.model)
            };
            emit_install_transfer_progress(
                app, &display_name, &resolved_bundle, 4, "推送安装包至手机自签列表",
                &detail, 80, &resolved_udid, &conn_label,
                Some(p.percent), Some(p.speed_label), Some(p.size_label),
            );
        },
    ).map_err(|e| {
        emit_install_progress(
            app, &display_name, &resolved_bundle, 4, "推送安装包至手机自签列表", &e, 80, "error", &resolved_udid, &conn_label,
        );
        e
    })?;

    if !ack.ok {
        let err = if ack.message.is_empty() { "手机端接收安装包校验失败".to_string() } else { ack.message };
        emit_install_progress(
            app, &display_name, &resolved_bundle, 4, "推送安装包至手机自签列表", &err, 88, "error", &resolved_udid, &conn_label,
        );
        return Err(err);
    }

    let summary = format!(
        "已通过局域网将 {} v{} 推送至 {}「本地自签」列表，请在手机端弹窗点击安装",
        display_name, resolved_version, peer.model
    );
    emit_install_progress(
        app, &display_name, &resolved_bundle, 5, "已推送至手机端", &summary, 100, "done", &resolved_udid, &conn_label,
    );

    Ok(InstallPipelineResult {
        bundle_name: resolved_bundle,
        display_name,
        device_udid: resolved_udid,
        connect_key: conn_label,
        installed_on_device: false,
        pushed_to_phone: true,
        summary,
    })
}

#[tauri::command]
#[allow(clippy::too_many_arguments)]
pub async fn run_app_install_pipeline(
    app: tauri::AppHandle,
    bundle_name: String,
    display_name: String,
    source_type: String,
    version_name: Option<String>,
    size_mb: Option<f64>,
    local_hap_path: Option<String>,
    remote_hap_url: Option<String>,
    udid: Option<String>,
    keep_original_bundle: bool,
    use_cache: Option<bool>,
    prefer_lan_push: Option<bool>,
) -> Result<InstallPipelineResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let target_udid_hint = udid.clone().unwrap_or_default();
        let allow_cache = use_cache.unwrap_or(true);
        let devices = hdc::list_devices();
        let debug_match = if prefer_lan_push.unwrap_or(false) {
            Err("prefer_lan_push".to_string())
        } else {
            select_target_device(&devices, udid.as_deref())
        };
        let matched = match debug_match {
            Ok(d) => d,
            Err(debug_err) => {
                let lan_status = sync_server::get_lan_sync_status();
                match hap_transfer::select_lan_fallback_peer(&lan_status.peers, udid.as_deref()) {
                    Ok(peer) => {
                        return run_lan_hap_push_fallback(
                            &app,
                            peer,
                            bundle_name,
                            display_name,
                            version_name,
                            size_mb,
                            local_hap_path,
                            remote_hap_url,
                            keep_original_bundle,
                            allow_cache,
                        );
                    }
                    Err(lan_err) => {
                        let err = if prefer_lan_push.unwrap_or(false) || !lan_status.peers.is_empty() || devices.is_empty() {
                            lan_err
                        } else {
                            debug_err
                        };
                        emit_install_progress(
                            &app, &display_name, &bundle_name, 1, "校验目标设备", &err, 10, "error", &target_udid_hint, "",
                        );
                        return Err(err);
                    }
                }
            }
        };
        let resolved_udid = matched.udid.clone();
        let connect_key = matched.connect_key.clone();
        let transport_label = if matched.transport == "wireless" { "无线调试" } else { "有线 USB" };

        let cache_dir = storage::arkdock_data_dir().join("cache");
        let sign_work_dir = storage::arkdock_data_dir().join("sign_work");
        let _ = std::fs::create_dir_all(&cache_dir);
        let _ = std::fs::create_dir_all(&sign_work_dir);
        let safe_file = bundle_name.replace(['/', '\\', ' ', ':'], "_");
        let cached_hap = cache_dir.join(format!("{safe_file}.hap"));

        let prepared = stage1_prepare_hap(
            &app,
            &display_name,
            bundle_name.clone(),
            version_name.unwrap_or_else(|| "1.0.0".to_string()),
            size_mb.unwrap_or(12.0),
            local_hap_path.as_deref(),
            remote_hap_url.as_deref(),
            &resolved_udid,
            keep_original_bundle,
            allow_cache,
            &cache_dir,
            &cached_hap,
        )?;
        let resolved_bundle = prepared.bundle_name;
        let resolved_version = prepared.version_name;
        let resolved_size_mb = prepared.size_mb;

        let session = storage::load_local_session();
        let bundle_mode = if keep_original_bundle { "保留原包名" } else { "共存包名改写" };
        // 自签工具始终使用当前用户调试证书与目标设备 UDID 执行真实重签（arkdock-hapsigner 自动剥离旧签名块）
        let is_non_hap_archive = prepared
            .hap_path
            .extension()
            .and_then(|e| e.to_str())
            .map(|e| e.eq_ignore_ascii_case("har"))
            .unwrap_or(false);
        let hap_file_for_install = if !is_non_hap_archive {
            emit_install_progress(
                &app, &display_name, &resolved_bundle, 2, "获取证书并签名",
                &format!("正在为 {} 签发调试描述文件并执行{}重签…", resolved_bundle, bundle_mode),
                42, "running", &resolved_udid, &connect_key,
            );
            let signed_hap = sign_work_dir.join(format!(
                "{}_signed.hap",
                resolved_bundle.replace(['/', '\\', ' ', ':'], "_")
            ));
            let new_bundle_opt = if keep_original_bundle { None } else { Some(resolved_bundle.as_str()) };
            let auto_acls = inspect_local_hap_sync(&prepared.hap_path.to_string_lossy())
                .ok()
                .and_then(|v| {
                    v.get("autoAclList").and_then(|arr| arr.as_array()).map(|items| {
                        items.iter().filter_map(|x| x.as_str().map(str::to_string)).collect::<Vec<_>>()
                    })
                })
                .unwrap_or_default();
            match updater::sign_unsigned_hap_for_device(
                &prepared.hap_path,
                &signed_hap,
                &resolved_bundle,
                &resolved_udid,
                new_bundle_opt,
                &auto_acls,
            ) {
                Ok(msg) => {
                    emit_install_progress(
                        &app, &display_name, &resolved_bundle, 2, "获取证书并签名", &msg, 52, "running", &resolved_udid, &connect_key,
                    );
                    signed_hap
                }
                Err(e) => {
                    emit_install_progress(
                        &app, &display_name, &resolved_bundle, 2, "获取证书并签名", &e, 42, "error", &resolved_udid, &connect_key,
                    );
                    return Err(e);
                }
            }
        } else {
            emit_install_progress(
                &app, &display_name, &resolved_bundle, 2, "获取证书并签名",
                "检测到静态库包 (.har)，跳过 HAP 签名阶段",
                46, "running", &resolved_udid, &connect_key,
            );
            prepared.hap_path.clone()
        };

        emit_install_progress(
            &app, &display_name, &resolved_bundle, 3, "校验目标设备",
            &format!(
                "已锁定目标设备 {}（{} · {}）",
                hdc::shorten_udid(&resolved_udid),
                transport_label,
                connect_key
            ),
            66, "running", &resolved_udid, &connect_key,
        );

        emit_install_progress(
            &app, &display_name, &resolved_bundle, 4, "推送并安装到手机",
            &format!("正在通过 {} 执行 hdc install -r 安装 {}…", transport_label, display_name),
            84, "running", &resolved_udid, &connect_key,
        );

        if let Err(e) = hdc::install_hap(&connect_key, hap_file_for_install.to_str().unwrap_or("")) {
            emit_install_progress(
                &app, &display_name, &resolved_bundle, 4, "推送并安装到手机", &e, 84, "error", &resolved_udid, &connect_key,
            );
            return Err(e);
        }

        let effective_cache_path = if cached_hap.exists() {
            cached_hap.as_path()
        } else {
            prepared.hap_path.as_path()
        };
        stage5_record_ledger(
            &resolved_udid,
            &resolved_bundle,
            &bundle_name,
            &display_name,
            &resolved_version,
            resolved_size_mb,
            source_type,
            local_hap_path.as_deref(),
            effective_cache_path,
            keep_original_bundle,
            session.cert_valid_days,
        );

        let summary = format!(
            "{} v{} 已安装至设备 {}（{}）",
            display_name,
            resolved_version,
            hdc::shorten_udid(&resolved_udid),
            transport_label
        );
        emit_install_progress(
            &app, &display_name, &resolved_bundle, 5, "安装完成", &summary, 100, "done", &resolved_udid, &connect_key,
        );

        Ok(InstallPipelineResult {
            bundle_name: resolved_bundle,
            display_name,
            device_udid: resolved_udid,
            connect_key,
            installed_on_device: true,
            pushed_to_phone: false,
            summary,
        })
    })
    .await
    .map_err(|e| format!("安装流水线后台线程异常: {e}"))?
}

#[cfg(test)]
mod tests {
    use super::select_target_device;
    use crate::hdc::DeviceInfo;

    fn fake_device(udid: &str, ck: &str) -> DeviceInfo {
        DeviceInfo {
            udid: udid.to_string(),
            short_udid: udid[..8.min(udid.len())].to_string(),
            connect_key: ck.to_string(),
            transport: "usb".to_string(),
            available_transports: vec!["usb".to_string()],
            usb_key: Some(ck.to_string()),
            wireless_addr: None,
            model: "TestPhone".to_string(),
            api_version: "API 26".to_string(),
            connected: true,
            hdc_path: "hdc".to_string(),
            bootstrapped: true,
            arkdock_version: Some("2.0.0".to_string()),
            arkdock_version_code: Some(2000003),
            first_transport: None,
            last_transport: Some("usb".to_string()),
            transport_switched: false,
            last_synced_at: None,
        }
    }

    #[test]
    fn explicit_offline_udid_never_falls_back_to_other_device() {
        let devs = vec![fake_device("UDID_PHONE_B", "usb_b")];
        let err = select_target_device(&devs, Some("UDID_PHONE_A"))
            .expect_err("offline explicit UDID must error instead of installing onto phone B");
        assert!(err.contains("离线"));
        let ok = select_target_device(&devs, Some("udid_phone_b")).expect("case-insensitive match");
        assert_eq!(ok.udid, "UDID_PHONE_B");
        let def = select_target_device(&devs, None).expect("empty udid defaults to first");
        assert_eq!(def.udid, "UDID_PHONE_B");
    }
}

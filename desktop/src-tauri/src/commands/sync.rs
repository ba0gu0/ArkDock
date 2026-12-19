use crate::commands::sync_envelope::{
    attach_credential_fields, build_sync_repos_and_apps, encode_base64_std,
};
use crate::{hdc, storage, sync_server};
use serde::Serialize;
use std::time::{SystemTime, UNIX_EPOCH};
use tauri::Emitter;

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BootstrapSyncResult {
    pub task_id: String,
    pub channel: String,
    pub sync_mode: String,
    pub transport: String,
    pub require_confirm: bool,
    pub ack_status: String,
    pub logs: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BootstrapProgressEvent {
    pub pct: u8,
    pub title: String,
    pub log: String,
    pub phase: String, // "running" | "waiting_confirm" | "waiting_ack" | "done" | "error"
}

fn emit_bootstrap_step(app: &tauri::AppHandle, pct: u8, title: &str, log: &str, phase: &str) {
    let _ = app.emit(
        "bootstrap-progress",
        BootstrapProgressEvent {
            pct,
            title: title.to_string(),
            log: log.to_string(),
            phase: phase.to_string(),
        },
    );
}

#[tauri::command]
pub async fn start_bootstrap_sync(
    app: tauri::AppHandle,
    udid: String,
    connect_key: Option<String>,
    sync_credentials: bool,
    force_confirm: Option<bool>,
    force_install_app: Option<bool>,
) -> Result<BootstrapSyncResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let devices = hdc::list_devices();
        let matched = devices
            .iter()
            .find(|d| d.udid.eq_ignore_ascii_case(&udid) || d.connect_key == udid);

        let active_key = connect_key
            .filter(|s| !s.trim().is_empty())
            .or_else(|| matched.map(|d| d.connect_key.clone()))
            .unwrap_or_else(|| udid.clone());
        let hw_udid = matched.map(|d| d.udid.clone()).unwrap_or_else(|| udid.clone());
        let short_udid = hdc::shorten_udid(&hw_udid);
        let model = matched.map(|d| d.model.clone()).unwrap_or_else(|| "HarmonyOS Device".to_string());
        let api_version = matched.map(|d| d.api_version.clone()).unwrap_or_else(|| "API 20+".to_string());
        let transport = hdc::classify_transport(&active_key).to_string();
        let transport_label = if transport == "wireless" { "无线调试 (TCP/IP)" } else { "有线 USB" };
        let wireless_addr = if transport == "wireless" {
            Some(active_key.clone())
        } else {
            matched.and_then(|d| d.wireless_addr.clone())
        };

        let known = storage::load_known_devices();
        let prev_record = known.iter().find(|k| k.udid.eq_ignore_ascii_case(&hw_udid));
        let already_installed = hdc::bm_dump_bundle(Some(&active_key), "dev.arkdock.app").is_some();
        let is_paired = prev_record.map(|k| k.bootstrapped).unwrap_or(false) && already_installed;
        let sync_mode = if is_paired { "bidirectional_sync" } else { "first_bootstrap" };
        let require_confirm = !is_paired || force_confirm.unwrap_or(false);

        let ts = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
        let task_id = format!("sync_{ts:x}");
        let session = storage::load_local_session();
        let lan_status = sync_server::get_lan_sync_status();
        let _ = hdc::ensure_rport_to_pc(&active_key, lan_status.lan_port);
        let lan_ack_url = sync_server::lan_ack_callback_url();
        let managed = storage::sync_managed_apps_with_device(Some(&hw_udid));

        let step1 = format!(
            "[1/5] 识别硬件 UDID {} · 通道：{} · 模式：{}（已同步 {} 个在机托管应用）",
            short_udid,
            transport_label,
            if is_paired { "双向同步（App 自动回包）" } else { "首次装机配对（需手机端确认）" },
            managed.len()
        );
        emit_bootstrap_step(&app, 20, "已识别物理设备", &step1, "running");
        let mut logs = vec![step1];

        if matched.is_none() {
            let err = format!(
                "目标设备 {} 当前不在线或无线调试端口已变化（Not match target），请先刷新设备列表或重新连接无线调试。",
                active_key
            );
            emit_bootstrap_step(&app, 25, "设备连接已失效", &err, "error");
            return Err(err);
        }

        let bundled_hap = storage::resolve_bundled_mobile_hap();
        let should_install_hap = !is_paired || force_install_app.unwrap_or(false);
        let step2 = if !should_install_hap {
            "[2/5] 目标设备已安装 dev.arkdock.app 且已完成配对，准备推送 HDC 同步信封".to_string()
        } else if let Some(raw_hap) = bundled_hap {
            emit_bootstrap_step(&app, 32, "正在签发 ArkDock 安装包…", "[2/5] 正在按目标设备 UDID 签发 ArkDock.hap…", "running");
            let sign_dir = storage::arkdock_data_dir().join("sign_work");
            let _ = std::fs::create_dir_all(&sign_dir);
            let signed_hap = sign_dir.join("dev.arkdock.app_bootstrap_signed.hap");
            match crate::updater::sign_unsigned_hap_for_device(&raw_hap, &signed_hap, "dev.arkdock.app", &hw_udid, None, &[]) {
                Ok(sign_note) => {
                    emit_bootstrap_step(&app, 40, "正在推送安装 ArkDock…", &format!("[2/5] {sign_note}，正在执行 hdc install -r…"), "running");
                    match hdc::install_hap(&active_key, signed_hap.to_str().unwrap_or("")) {
                        Ok(_) => format!("[2/5] 已通过 {} 通道签发并装入 ArkDock.hap", transport_label),
                        Err(e) if already_installed => format!("[2/5] 覆盖安装跳过（{e}），继续使用机内已装 dev.arkdock.app"),
                        Err(e) => {
                            let err = format!("安装 ArkDock.hap 到 {} 失败：{e}", active_key);
                            emit_bootstrap_step(&app, 45, "装机失败", &err, "error");
                            return Err(err);
                        }
                    }
                }
                Err(e) if already_installed => format!("[2/5] 签名跳过（{e}），继续使用机内已装 dev.arkdock.app"),
                Err(e) => {
                    let err = format!("签发 ArkDock.hap 失败：{e}");
                    emit_bootstrap_step(&app, 45, "签发失败", &err, "error");
                    return Err(err);
                }
            }
        } else if already_installed {
            "[2/5] 检测到目标设备已安装 dev.arkdock.app".to_string()
        } else {
            let err = "未找到随包内置的 ArkDock 移动端安装包，请先编译移动端或使用正式安装包".to_string();
            emit_bootstrap_step(&app, 45, "缺少移动端安装包", &err, "error");
            return Err(err);
        };
        emit_bootstrap_step(&app, 45, "装机校验完成", &step2, "running");
        logs.push(step2);

        let (repos, store_apps) = build_sync_repos_and_apps(Some(&hw_udid));
        let mut envelope_val = serde_json::json!({
            "schemaVersion": 3,
            "taskId": task_id,
            "channel": "hdc_envelope",
            "deviceUdid": hw_udid,
            "transport": transport,
            "syncMode": sync_mode,
            "requireConfirm": require_confirm,
            "syncCredentials": sync_credentials,
            "userName": session.user_name,
            "realName": session.real_name,
            "countryCode": session.country_code,
            "certSha256": session.cert_sha256,
            "certValidDays": session.cert_valid_days,
            "lanIp": lan_status.lan_ip,
            "lanPort": lan_status.lan_port,
            "lanAckUrl": lan_ack_url,
            "lanPairKey": crate::lan_pair::ensure_device_lan_pair_key(&hw_udid, matched.map(|d| d.model.as_str()).unwrap_or("HarmonyOS Device")),
            "repos": repos,
            "storeApps": store_apps,
            "managedApps": managed,
            "sentAt": SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
        });
        if sync_credentials {
            attach_credential_fields(&mut envelope_val, true, false);
        }

        let host_ack_path = "/data/app/el2/100/base/dev.arkdock.app/haps/entry/files/arkdock_sync_ack.json";
        let app_ack_path = "/data/storage/el2/base/haps/entry/files/arkdock_sync_ack.json";
        let payload_b64 = encode_base64_std(envelope_val.to_string().as_bytes());
        hdc::remove_remote_file(&active_key, host_ack_path);

        let step3 = "[3/5] 方案 1（HDC 同步信封）已编码并准备投递至手机端（零端口转发）".to_string();
        emit_bootstrap_step(&app, 62, "正在投递同步信封…", &step3, "running");
        logs.push(step3);

        if let Err(e) = hdc::start_ability_envelope_sync(
            &active_key,
            "dev.arkdock.app",
            "EntryAbility",
            &task_id,
            &payload_b64,
            app_ack_path,
            require_confirm,
            lan_ack_url.as_deref(),
        ) {
            let err = format!("拉起手机端方舟坞失败：{e}");
            emit_bootstrap_step(&app, 70, "拉起手机端失败", &err, "error");
            return Err(err);
        }

        let step4 = if require_confirm {
            "[4/5] ⏳ 请在手机端方舟坞点击「确认」以授权首次配对/高敏凭据写入（确认前任务未完成）".to_string()
        } else {
            "[4/5] 已投递同步信封至手机端方舟坞，正在等待 App 自动处理并回包确认…".to_string()
        };
        emit_bootstrap_step(
            &app,
            78,
            if require_confirm { "等待手机端用户确认…" } else { "等待手机端 App 回包…" },
            &step4,
            if require_confirm { "waiting_confirm" } else { "waiting_ack" },
        );
        logs.push(step4);

        let timeout = std::time::Duration::from_secs(if require_confirm { 90 } else { 25 });
        let ack = sync_server::wait_for_sync_ack(&task_id, Some(&active_key), Some(host_ack_path), timeout)
            .map_err(|e| {
                emit_bootstrap_step(&app, 85, "未收到手机端确认回包", &e, "error");
                e
            })?;

        if ack.status != "confirmed" {
            let reason = ack.message.unwrap_or_else(|| "手机端已拒绝本次同步请求".to_string());
            emit_bootstrap_step(&app, 90, "手机端已拒绝同步", &reason, "error");
            return Err(reason);
        }

        let step5 = format!(
            "[5/5] 已收到手机端 App 确认回包（{}），双向同步正式完成",
            if ack.user_confirmed.unwrap_or(require_confirm) { "用户已手动确认" } else { "App 自动静默回包" }
        );
        emit_bootstrap_step(&app, 100, "双向同步完成（手机已确认）", &step5, "done");
        logs.push(step5);

        storage::mark_device_bootstrapped(
            &hw_udid,
            &short_udid,
            &model,
            &api_version,
            &transport,
            wireless_addr.as_deref(),
        );

        Ok(BootstrapSyncResult {
            task_id,
            channel: "hdc_envelope".to_string(),
            sync_mode: sync_mode.to_string(),
            transport,
            require_confirm,
            ack_status: ack.status,
            logs,
        })
    })
    .await
    .map_err(|e| format!("双向同步后台线程异常: {e}"))?
}

#[tauri::command]
pub async fn get_lan_sync_status() -> Result<sync_server::LanSyncStatus, String> {
    tauri::async_runtime::spawn_blocking(sync_server::get_lan_sync_status)
        .await
        .map_err(|e| format!("读取局域网同步状态失败: {e}"))
}

#[tauri::command]
pub async fn scan_lan_peers() -> Result<sync_server::LanSyncStatus, String> {
    tauri::async_runtime::spawn_blocking(sync_server::scan_lan_peers)
        .await
        .map_err(|e| format!("扫描局域网设备失败: {e}"))
}

#[tauri::command]
pub async fn sync_via_lan(
    app: tauri::AppHandle,
    peer_ip: String,
    peer_port: u16,
    device_udid: String,
    require_confirm: Option<bool>,
) -> Result<BootstrapSyncResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let _ = (peer_ip, peer_port);
        let known = storage::load_known_devices();
        let is_paired = known
            .iter()
            .any(|k| k.udid.eq_ignore_ascii_case(&device_udid) && k.bootstrapped);
        let need_confirm = !is_paired || require_confirm.unwrap_or(false);
        let ts = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
        let task_id = format!("lan_{ts:x}");
        let _ = crate::lan_pair::get_device_lan_pair_key(&device_udid).ok_or_else(|| {
            let err = "该局域网设备尚未完成安全配对（缺少 lanPairKey），请先点击「6 位码配对」或连接 USB/无线调试完成首次配对".to_string();
            emit_bootstrap_step(&app, 20, "未完成安全配对", &err, "error");
            err
        })?;

        crate::sync_pull::enqueue_pending_sync(&device_udid, task_id.clone(), need_confirm);
        let step1 = "[1/3] 已登记局域网加密同步任务，等待在线的手机端 App 心跳拉取（约 1–5 秒）…".to_string();
        emit_bootstrap_step(
            &app,
            45,
            if need_confirm { "等待手机端拉取并确认…" } else { "等待手机端 App 心跳拉取…" },
            &step1,
            if need_confirm { "waiting_confirm" } else { "waiting_ack" },
        );
        let mut logs = vec![step1];

        let timeout = std::time::Duration::from_secs(if need_confirm { 90 } else { 20 });
        let ack = match sync_server::wait_for_sync_ack(&task_id, None, None, timeout) {
            Ok(a) => a,
            Err(e) => {
                crate::sync_pull::clear_pending_sync(&device_udid, &task_id);
                emit_bootstrap_step(&app, 80, "未收到手机端拉取回包", &e, "error");
                return Err(e);
            }
        };

        if ack.status != "confirmed" {
            let reason = ack.message.unwrap_or_else(|| "手机端已拒绝本次局域网同步".to_string());
            emit_bootstrap_step(&app, 88, "手机端已拒绝", &reason, "error");
            return Err(reason);
        }

        let step2 = "[2/3] 手机端 App 已完成 AES-GCM 加密增量拉取与本地落盘".to_string();
        let step3 = "[3/3] 已收到手机端局域网确认回包，双向同步完成".to_string();
        emit_bootstrap_step(&app, 100, "局域网同步完成（手机已确认）", &step3, "done");
        logs.push(step2);
        logs.push(step3);

        Ok(BootstrapSyncResult {
            task_id,
            channel: "lan_wifi".to_string(),
            sync_mode: if is_paired {
                "bidirectional_sync".to_string()
            } else {
                "first_bootstrap".to_string()
            },
            transport: "lan_wifi".to_string(),
            require_confirm: need_confirm,
            ack_status: ack.status,
            logs,
        })
    })
    .await
    .map_err(|e| format!("局域网同步线程异常: {e}"))?
}

#[tauri::command]
pub async fn start_lan_pin_pair(
    peer_ip: String,
    peer_port: u16,
    device_udid: String,
) -> Result<crate::lan_pair::LanPinPairInitResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        crate::lan_pair::start_lan_pin_pair(&peer_ip, peer_port, &device_udid)
    })
    .await
    .map_err(|e| format!("发起局域网配对线程异常: {e}"))?
}

#[tauri::command]
pub async fn confirm_lan_pin_pair(
    peer_ip: String,
    peer_port: u16,
    device_udid: String,
    model: String,
    session_id: String,
    phone_pub_hex: String,
    salt_hex: String,
    pin6: String,
) -> Result<crate::lan_pair::LanPinPairConfirmResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        crate::lan_pair::confirm_lan_pin_pair(
            &peer_ip,
            peer_port,
            &device_udid,
            &model,
            &session_id,
            &phone_pub_hex,
            &salt_hex,
            &pin6,
        )
    })
    .await
    .map_err(|e| format!("确认局域网 6 位码配对线程异常: {e}"))?
}

#[tauri::command]
pub fn create_lan_qr_token() -> Result<crate::lan_pair::QrPairTokenInfo, String> {
    let status = sync_server::refresh_lan_sync_status();
    if !status.running || status.lan_port == 0 {
        return Err("局域网同步服务尚未就绪".to_string());
    }
    crate::lan_pair::create_qr_pair_token(status.lan_ips, status.lan_port)
}

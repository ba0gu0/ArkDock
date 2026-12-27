use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use crate::hdc;
use crate::storage;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncAckPayload {
    pub task_id: String,
    pub status: String, // "confirmed" | "rejected" | "error"
    pub device_udid: Option<String>,
    pub message: Option<String>,
    pub synced_at: Option<u64>,
    pub user_confirmed: Option<bool>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LanPeerInfo {
    pub device_udid: String,
    pub short_udid: String,
    pub model: String,
    pub ip: String,
    pub port: u16,
    pub paired: bool,
    pub has_lan_pair_key: bool,
    pub app_version: Option<String>,
    #[serde(default)]
    pub app_version_code: Option<u64>,
    #[serde(default)]
    pub channel: Option<String>,
    pub last_seen_at: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LanSyncStatus {
    pub running: bool,
    pub lan_ip: String,
    pub lan_ips: Vec<String>,
    pub lan_port: u16,
    pub discovery_port: u16,
    pub peers: Vec<LanPeerInfo>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LanQrBeaconEvent {
    pub device_udid: String,
    pub model: String,
    pub ip: String,
    pub port: u16,
    pub already_paired: bool,
    pub has_lan_pair_key: bool,
}

/// 强制等待手机端 App 回传 ACK（同时监听局域网 HTTP ACK 回调与 HDC 文件回包）
pub(crate) fn poll_sync_ack(
    acks: &Arc<Mutex<HashMap<String, SyncAckPayload>>>,
    task_id: &str,
    connect_key: Option<&str>,
    remote_ack_path: Option<&str>,
    timeout: Duration,
) -> Result<SyncAckPayload, String> {
    if let Ok(mut map) = acks.lock() {
        map.remove(task_id);
    }

    let local_ack_tmp = storage::arkdock_data_dir()
        .join("sign_work")
        .join(format!("ack_{task_id}.json"));
    if let Some(parent) = local_ack_tmp.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let _ = std::fs::remove_file(&local_ack_tmp);

    let deadline = Instant::now() + timeout;
    while Instant::now() < deadline {
        if let Ok(mut map) = acks.lock() {
            if let Some(ack) = map.remove(task_id) {
                return Ok(ack);
            }
        }

        if let (Some(ck), Some(r_ack)) = (connect_key, remote_ack_path) {
            let local_str = local_ack_tmp.to_string_lossy().to_string();
            if hdc::recv_file(ck, r_ack, &local_str).is_ok() {
                if let Ok(raw) = std::fs::read_to_string(&local_ack_tmp) {
                    if let Ok(ack) = serde_json::from_str::<SyncAckPayload>(&raw) {
                        if ack.task_id == task_id {
                            let _ = std::fs::remove_file(&local_ack_tmp);
                            hdc::remove_remote_file(ck, r_ack);
                            return Ok(ack);
                        }
                    }
                }
                let _ = std::fs::remove_file(&local_ack_tmp);
            }
        }

        thread::sleep(Duration::from_millis(600));
    }

    Err("等待手机端 App 回包确认超时，本次同步未完成（请确认手机端方舟坞已打开并在前台）".to_string())
}

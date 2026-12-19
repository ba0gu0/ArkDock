use crate::storage::LocalSessionSummary;
use serde::Serialize;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AgcCertItem {
    pub id: String,
    pub cert_name: String,
    pub cert_type: String,
    pub cert_object_id: String,
    pub sha256: String,
    pub expire_time: String,
    pub paired: bool,
    pub can_direct_use: bool,
    pub mapping_source: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AgcCertListResult {
    pub certs: Vec<AgcCertItem>,
    pub debug_cert_count: usize,
    pub max_debug_certs: usize,
    pub quota_full: bool,
    pub has_usable_local_cert: bool,
    pub needs_slot_resolution: bool,
    pub refreshed_token: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AgcDeviceItem {
    pub id: String,
    pub device_name: String,
    pub udid: String,
    pub short_udid: String,
    pub device_type: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AgcPairP12Result {
    pub ok: bool,
    pub matched: bool,
    pub pub_key_sha256: String,
    pub cert_id: String,
    pub cert_name: String,
    pub cert_path: String,
    pub remote_debug_cert_count: i32,
    pub error: String,
    pub session: LocalSessionSummary,
}

pub(crate) fn normalize_hex(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_ascii_hexdigit())
        .collect::<String>()
        .to_ascii_uppercase()
}

/// 将 AGC 返回的 13 位毫秒或 10 位秒时间戳格式化为 YYYY-MM-DD
pub(crate) fn format_agc_expire_time(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return "-".to_string();
    }
    if let Ok(num) = trimmed.parse::<i64>() {
        let secs = if num > 1_000_000_000_000 {
            num / 1000
        } else {
            num
        };
        let z = (secs + 8 * 3600).div_euclid(86400) + 719468;
        let era = if z >= 0 { z } else { z - 146096 } / 146097;
        let doe = (z - era * 146097) as u64;
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
        let y = (yoe as i64) + era * 400;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let d = doy - (153 * mp + 2) / 5 + 1;
        let m = if mp < 10 { mp + 3 } else { mp - 9 };
        let year = if m <= 2 { y + 1 } else { y };
        return format!("{year:04}-{m:02}-{d:02}");
    }
    trimmed.to_string()
}

pub(crate) fn format_agc_device_type(raw: &str) -> String {
    match raw.trim() {
        "4" => "手机 (Phone)".to_string(),
        "5" => "平板 (Tablet)".to_string(),
        "7" => "2in1 / PC".to_string(),
        "6" => "穿戴设备".to_string(),
        other if !other.is_empty() => other.to_string(),
        _ => "未知类型".to_string(),
    }
}
